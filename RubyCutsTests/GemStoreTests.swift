import Foundation
@testable import RubyCuts
import Testing

// Tests for the installed-gem store, mirroring `ScriptStoreTests`. Each test
// builds its own store on a unique temp directory and defers its removal:
// isolated, safe to run concurrently, no `.serialized` needed.
struct GemStoreTests {

    /// Builds a store on a fresh unique temp directory and ensures it exists.
    private func makeStore() throws -> GemStore {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "RubyCutsTests-\(UUID().uuidString)")
        let store = GemStore(directoryURL: dir)
        try store.ensureDirectory()
        return store
    }

    /// Builds an already-extracted gem payload (just a `lib/` dir) at a fresh
    /// temp location, for feeding into `install(from:name:version:)`.
    private func makeExtractedPayload() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "RubyCutsTests-extracted-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: dir.appending(component: "lib"), withIntermediateDirectories: true
        )
        return dir
    }

    @Test func ensureDirectoryIsIdempotent() throws {
        let store = try makeStore()
        defer { try? FileManager.default.removeItem(at: store.directoryURL) }

        #expect(FileManager.default.fileExists(atPath: store.directoryURL.path))
        try store.ensureDirectory()
        try store.ensureDirectory()
    }

    @Test func installThenListRoundTrips() throws {
        let store = try makeStore()
        defer { try? FileManager.default.removeItem(at: store.directoryURL) }
        let payload = try makeExtractedPayload()

        let gem = try store.install(from: payload, name: "httparty", version: "0.21.0")

        #expect(gem.name == "httparty")
        #expect(gem.version == "0.21.0")
        #expect(try store.list() == [gem])
    }

    @Test func libURLPointsAtTheLibSubdirectory() throws {
        let store = try makeStore()
        defer { try? FileManager.default.removeItem(at: store.directoryURL) }
        let payload = try makeExtractedPayload()

        let gem = try store.install(from: payload, name: "httparty", version: "0.21.0")

        #expect(gem.libURL == gem.directoryURL.appending(component: "lib"))
    }

    @Test func hyphenatedGemNameSplitsOnTheLastDash() throws {
        let store = try makeStore()
        defer { try? FileManager.default.removeItem(at: store.directoryURL) }
        let payload = try makeExtractedPayload()

        let gem = try store.install(from: payload, name: "mini-portile2", version: "2.8.5")

        #expect(gem.name == "mini-portile2")
        #expect(gem.version == "2.8.5")
    }

    @Test func installingAnAlreadyInstalledNameThrows() throws {
        let store = try makeStore()
        defer { try? FileManager.default.removeItem(at: store.directoryURL) }
        _ = try store.install(from: try makeExtractedPayload(), name: "httparty", version: "0.21.0")

        #expect(throws: GemStoreError.alreadyInstalled("httparty")) {
            _ = try store.install(
                from: try makeExtractedPayload(), name: "httparty", version: "0.22.0"
            )
        }
    }

    @Test func isInstalledReflectsWhatsOnDisk() throws {
        let store = try makeStore()
        defer { try? FileManager.default.removeItem(at: store.directoryURL) }

        #expect(try !store.isInstalled("httparty"))
        _ = try store.install(from: try makeExtractedPayload(), name: "httparty", version: "0.21.0")
        #expect(try store.isInstalled("httparty"))
    }

    @Test func deleteRemovesTheDirectory() throws {
        let store = try makeStore()
        defer { try? FileManager.default.removeItem(at: store.directoryURL) }
        let gem = try store.install(
            from: try makeExtractedPayload(), name: "httparty", version: "0.21.0"
        )

        try store.delete(gem)

        #expect(try store.list().isEmpty)
    }

    @Test func listSortsByNameThenVersion() throws {
        let store = try makeStore()
        defer { try? FileManager.default.removeItem(at: store.directoryURL) }
        _ = try store.install(from: try makeExtractedPayload(), name: "csv", version: "3.3.0")
        _ = try store.install(
            from: try makeExtractedPayload(), name: "httparty", version: "0.21.0"
        )

        let names = try store.list().map(\.name)

        #expect(names == ["csv", "httparty"])
    }

    @Test func listSkipsNonDirectoryEntries() throws {
        let store = try makeStore()
        defer { try? FileManager.default.removeItem(at: store.directoryURL) }
        _ = try store.install(from: try makeExtractedPayload(), name: "httparty", version: "0.21.0")
        let stray = store.directoryURL.appending(component: "stray.txt")
        try "not a gem".write(to: stray, atomically: true, encoding: .utf8)

        let listed = try store.list()

        #expect(listed.count == 1)
        #expect(listed.first?.name == "httparty")
    }
}

// Where the shared store lives and the move out of the app's private folder, on temp directories standing in for both.
struct GemStoreLocationTests {
    /// Runs `body` with an App Group container and a private store that has no folder yet, then removes both.
    private func withLocations(_ body: (_ container: URL, _ old: GemStore) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory
            .appending(component: "RubyCutsTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let container = root.appending(component: "group", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        try body(container, GemStore(directoryURL: root.appending(path: "private/Gems")))
    }

    /// Puts a gem with metadata and one library file into `store`.
    @discardableResult
    private func addGem(_ name: String, _ version: String, to store: GemStore) throws
        -> InstalledGem
    {
        let gem = InstalledGem(directoryURL: store.destinationURL(name: name, version: version))
        try FileManager.default.createDirectory(at: gem.libURL, withIntermediateDirectories: true)
        try "VERSION = '\(version)'".write(
            to: gem.libURL.appending(component: "\(name).rb"), atomically: true, encoding: .utf8)
        try GemStore.writeMetadata(
            GemMetadata(requested: true, dependencies: ["dep"]), into: gem.directoryURL)
        return gem
    }

    /// What an app launch does.
    private func resolveInApp(_ container: URL, _ old: GemStore) -> (
        store: GemStore, didMigrate: Bool
    ) {
        GemStore.resolve(
            groupContainer: container, privateDirectoryURL: old.directoryURL, host: .app)
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    private func supersededGems(of store: GemStore) throws -> [InstalledGem] {
        try GemStore.gems(in: try #require(store.supersededDirectoryURL))
    }

    private func names(in store: GemStore) throws -> [String] {
        try store.list().map { "\($0.name)-\($0.version)" }
    }

    @Test func theAppMovesEveryGemWithItsContents() throws {
        try withLocations { container, old in
            try addGem("httparty", "0.21.0", to: old)
            try addGem("mini-portile2", "2.8.5", to: old)

            let store = resolveInApp(container, old).store

            #expect(
                store.directoryURL.path
                    == container.appending(path: "Library/Application Support/Gems").path)
            #expect(try names(in: store) == ["httparty-0.21.0", "mini-portile2-2.8.5"])
            let gem = try #require(try store.list().first)
            #expect(store.metadata(for: gem)?.requested == true)
            #expect(store.metadata(for: gem)?.dependencies == ["dep"])
            #expect(exists(gem.libURL.appending(component: "httparty.rb")))
            #expect(!exists(old.directoryURL))
        }
    }

    @Test func aFreshInstallStartsEmptyAndCreatesNoPrivateFolder() throws {
        try withLocations { container, old in
            let store = resolveInApp(container, old).store

            let gems = try store.list()
            #expect(gems.isEmpty)
            #expect(!exists(old.directoryURL))
        }
    }

    @Test func resolvingAgainChangesNothing() throws {
        try withLocations { container, old in
            try addGem("httparty", "0.21.0", to: old)
            #expect(resolveInApp(container, old).didMigrate)

            let (store, didMigrate) = resolveInApp(container, old)

            #expect(!didMigrate)
            #expect(try names(in: store) == ["httparty-0.21.0"])
        }
    }

    @Test func anInterruptedMigrationContinues() throws {
        try withLocations { container, old in
            // As if the app was killed after moving the first of two gems.
            try addGem("csv", "3.3.0", to: old)
            let store = resolveInApp(container, old).store
            try addGem("httparty", "0.21.0", to: old)

            #expect(store.migrate())

            #expect(try names(in: store) == ["csv-3.3.0", "httparty-0.21.0"])
            #expect(!exists(old.directoryURL))
        }
    }

    @Test func aSupersededGemStaysGoneAfterDeletionAndRelaunch() throws {
        try withLocations { container, old in
            let store = resolveInApp(container, old).store
            let current = try addGem("httparty", "0.22.0", to: store)
            try addGem("httparty", "0.21.0", to: old)

            // Nothing new became available, so there is nothing to tell widgets.
            #expect(!resolveInApp(container, old).didMigrate)
            #expect(try store.list() == [current])
            #expect(try supersededGems(of: store).map(\.version) == ["0.21.0"])

            try store.delete(current)
            #expect(try store.list() == [])
            #expect(!resolveInApp(container, old).didMigrate)
            #expect(try store.list() == [])
        }
    }

    /// Runs `body` while nothing can be moved out of `store`'s folder.
    private func withReadOnlyFolder(of store: GemStore, _ body: () throws -> Void) throws {
        try withPermissions(0o555, on: store.directoryURL, body)
    }

    private func withPermissions(_ permissions: Int, on url: URL, _ body: () throws -> Void) throws
    {
        let path = url.path
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        }
        try body()
    }

    @Test func aSupersededGemThatCannotBeSetAsideStaysGoneAfterDeletion() throws {
        try withLocations { container, old in
            let store = resolveInApp(container, old).store
            let current = try addGem("httparty", "0.22.0", to: store)
            let stuck = try addGem("httparty", "0.21.0", to: old)
            try withReadOnlyFolder(of: old) {
                #expect(!resolveInApp(container, old).didMigrate)
                try store.delete(current)
                #expect(try store.list() == [])

                #expect(!resolveInApp(container, old).didMigrate)
                #expect(try store.list() == [])
                #expect(exists(stuck.directoryURL))
            }

            // Once it can be moved, it is set aside rather than installed.
            #expect(!resolveInApp(container, old).didMigrate)
            #expect(try store.list().isEmpty)
            #expect(try supersededGems(of: store).map(\.version) == ["0.21.0"])
            #expect(!exists(old.directoryURL))
        }
    }

    @Test func deletingAGemInstalledOverOneThatCouldNotMoveDeletesBoth() throws {
        try withLocations { container, old in
            try addGem("csv", "3.3.0", to: old)
            try addGem("httparty", "0.21.0", to: old)
            try withReadOnlyFolder(of: old) {
                let store = resolveInApp(container, old).store
                // Installed in the same session, so no launch has seen both copies.
                let current = try addGem("httparty", "0.22.0", to: store)

                try store.delete(current)

                #expect(try store.list().map(\.name) == ["csv"])
            }

            let (store, didMigrate) = resolveInApp(container, old)
            #expect(didMigrate)
            #expect(try names(in: store) == ["csv-3.3.0"])
        }
    }

    @Test func aGemReinstalledByAnOlderBuildIsMigratedAgain() throws {
        try withLocations { container, old in
            let store = resolveInApp(container, old).store
            let current = try addGem("httparty", "0.22.0", to: store)
            try addGem("httparty", "0.21.0", to: old)
            try withReadOnlyFolder(of: old) {
                try store.delete(current)
            }
            #expect(!resolveInApp(container, old).didMigrate)

            try addGem("httparty", "0.21.0", to: old)

            #expect(resolveInApp(container, old).didMigrate)
            #expect(try names(in: store) == ["httparty-0.21.0"])
        }
    }

    @Test func supersedingTheSameVersionTwiceKeepsBothCopies() throws {
        try withLocations { container, old in
            let store = resolveInApp(container, old).store
            try addGem("httparty", "0.22.0", to: store)
            for _ in 1...2 {
                try addGem("httparty", "0.21.0", to: old)
                _ = store.migrate()
                #expect(!exists(old.directoryURL))
            }

            let kept = try supersededGems(of: store)
            #expect(kept.count == 2)
        }
    }

    @Test func aGemThatCannotMoveStaysInstalled() throws {
        try withLocations { container, old in
            let stuck = try addGem("httparty", "0.21.0", to: old)
            try withReadOnlyFolder(of: old) {
                let (store, didMigrate) = resolveInApp(container, old)

                let gems = try store.list()
                #expect(!didMigrate)
                #expect(gems == [stuck])
                #expect(store.metadata(for: stuck)?.requested == true)
                #expect(throws: GemStoreError.alreadyInstalled("httparty")) {
                    try store.install(
                        from: container.appending(component: "unused"), name: "httparty",
                        version: "0.22.0")
                }
            }
        }
    }

    @Test func deletingFailsWhileTheOldFolderCannotBeRead() throws {
        try withLocations { container, old in
            let store = resolveInApp(container, old).store
            let current = try addGem("httparty", "0.22.0", to: store)
            try addGem("httparty", "0.21.0", to: old)

            try withPermissions(0o000, on: old.directoryURL) {
                #expect(throws: CocoaError.self) { try store.delete(current) }
                // The gems that can be read stay usable.
                let gems = try store.list()
                #expect(gems == [current])
            }

            try store.delete(current)
            #expect(!resolveInApp(container, old).didMigrate)
            #expect(try store.list() == [])
        }
    }

    @Test func aDeletedGemStaysGoneWithoutTheContainer() throws {
        try withLocations { container, old in
            let stuck = try addGem("httparty", "0.21.0", to: old)
            try addGem("csv", "3.3.0", to: old)
            try withReadOnlyFolder(of: old) {
                try resolveInApp(container, old).store.delete(stuck)
            }

            let fallback = GemStore.resolve(
                groupContainer: nil, privateDirectoryURL: old.directoryURL, host: .app
            ).store

            #expect(try names(in: fallback) == ["csv-3.3.0"])

            // Installing the same version there is a new choice, which counts.
            let payload = container.appending(component: "payload")
            try FileManager.default.createDirectory(
                at: payload.appending(component: "lib"), withIntermediateDirectories: true)
            _ = try fallback.install(from: payload, name: "httparty", version: "0.21.0")
            #expect(try names(in: fallback) == ["csv-3.3.0", "httparty-0.21.0"])
            let (store, didMigrate) = resolveInApp(container, old)
            #expect(didMigrate)
            #expect(try names(in: store) == ["csv-3.3.0", "httparty-0.21.0"])
        }
    }

    @Test func anUnreadableRecordOfDeletedGemsBringsNothingBack() throws {
        try withLocations { container, old in
            let stuck = try addGem("httparty", "0.21.0", to: old)
            let store = GemStore(
                directoryURL: container.appending(component: "Gems"),
                oldDirectoryURL: old.directoryURL)
            try withReadOnlyFolder(of: old) { try store.delete(stuck) }
            let record = old.directoryURL.deletingLastPathComponent()
                .appending(component: "Gems-superseded.json")

            try withPermissions(0o000, on: record) {
                let gems = try store.list()
                #expect(gems == [])
                #expect(!store.migrate())
                #expect(throws: CocoaError.self) { try old.list() }
            }
            #expect(!store.migrate())
            #expect(try store.list() == [])
        }
    }

    @Test func aGemThatCannotMoveCanBeDeleted() throws {
        try withLocations { container, old in
            let stuck = try addGem("httparty", "0.21.0", to: old)
            try withReadOnlyFolder(of: old) {
                let store = resolveInApp(container, old).store

                try store.delete(stuck)

                #expect(try store.list() == [])
            }

            let (store, didMigrate) = resolveInApp(container, old)
            #expect(!didMigrate)
            #expect(try store.list() == [])
        }
    }

    @Test func theWidgetNeverMigrates() throws {
        try withLocations { container, old in
            let gem = try addGem("httparty", "0.21.0", to: old)

            let (store, didMigrate) = GemStore.resolve(
                groupContainer: container, privateDirectoryURL: old.directoryURL, host: .widget)

            #expect(!didMigrate)
            #expect(try store.list().isEmpty)
            #expect(exists(gem.directoryURL))
        }
    }

    @Test func withoutAUsableContainerThePrivateStoreIsUsed() throws {
        try withLocations { container, old in
            try addGem("httparty", "0.21.0", to: old)
            // A file where the container should be, so no folder can be created in it.
            let unusable = container.appending(component: "file")
            try Data().write(to: unusable)

            for candidate in [nil, unusable] {
                let store = GemStore.resolve(
                    groupContainer: candidate, privateDirectoryURL: old.directoryURL, host: .app
                ).store
                #expect(store.directoryURL == old.directoryURL)
            }
            #expect(try names(in: old) == ["httparty-0.21.0"])
        }
    }
}
