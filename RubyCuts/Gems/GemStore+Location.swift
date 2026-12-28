import Foundation
import Security

// Where the gem store lives, and the one-time move there from its old place.
extension GemStore {
    /// The store the app and the widget extension share: `Library/Application Support/Gems` in the App Group container, or the process's own `Application Support/Gems` in a build without the group (unsigned CI builds).
    ///
    /// Resolved once per process. In the app, the first access also migrates gems installed by RubyCuts 1.1.0 and earlier, which kept them in the app's own folder, so nothing can read the store before they're in it.
    nonisolated static var installedGems: GemStore { location.store }

    /// Whether resolving ``installedGems`` moved gems into it, in which case widgets that ran before the app was opened may have failed to load them.
    nonisolated static var didMigrateGems: Bool { location.didMigrate }

    nonisolated private static let location = resolve(
        groupContainer: appGroupContainer(),
        privateDirectoryURL: URL.applicationSupportDirectory.appending(component: "Gems"),
        host: .current)

    /// Picks the store for `host` and, in the app, migrates the gems in `privateDirectoryURL` into it. Falls back to `privateDirectoryURL` if there is no `groupContainer` or it can't be written to.
    nonisolated static func resolve(
        groupContainer: URL?, privateDirectoryURL: URL, host: ScriptHost
    ) -> (store: GemStore, didMigrate: Bool) {
        let privateStore = GemStore(directoryURL: privateDirectoryURL)
        guard let groupContainer else { return (privateStore, false) }
        // The widget extension can't see the app's private folder, and its own never had gems.
        let shared = GemStore(
            directoryURL: groupContainer.appending(path: "Library/Application Support/Gems"),
            oldDirectoryURL: host == .app ? privateDirectoryURL : nil)
        do {
            try shared.ensureDirectory()
        } catch {
            return (privateStore, false)
        }
        return (shared, shared.migrate())
    }

    /// Moves every gem in ``oldDirectoryURL`` into ``directoryURL``, then removes the old folder if that emptied it. Returns whether any gem was moved.
    ///
    /// A gem whose name is already installed is set aside instead, see ``setAside(_:)``. So is one that couldn't be set aside before, even if the installed gem has been deleted since.
    ///
    /// Each gem moves with a single rename, so an interrupted migration leaves every gem whole in one place or the other, and the next launch continues. A gem that can't be moved stays where it was and stays installed.
    nonisolated func migrate() -> Bool {
        guard let oldDirectoryURL else { return false }
        // rmdir, unlike FileManager.removeItem, refuses to delete a folder that still has something in it.
        defer {
            _ = oldDirectoryURL.withUnsafeFileSystemRepresentation { path in
                path.map { rmdir($0) }
            }
        }
        // Read once: this runs while the app launches, and listing the store again for every gem adds up. If anything can't be read, leave it all for the next launch.
        guard let candidates = try? oldGems(), !candidates.isEmpty,
            let installed = try? Self.gems(in: directoryURL),
            let superseded = try? supersededFolderNames()
        else { return false }
        var names = Set(installed.map(\.name))
        var movedAny = false
        for gem in candidates {
            if names.contains(gem.name) || superseded.contains(gem.directoryURL.lastPathComponent) {
                try? setAside(gem)
                continue
            }
            let target = destinationURL(name: gem.name, version: gem.version)
            guard (try? FileManager.default.moveItem(at: gem.directoryURL, to: target)) != nil
            else { continue }
            names.insert(gem.name)
            movedAny = true
        }
        return movedAny
    }

    /// Every gem folder in ``oldDirectoryURL``, sorted. Empty if there is no such folder; throws if there is one that can't be read.
    nonisolated func oldGems() throws -> [InstalledGem] {
        guard let oldDirectoryURL else { return [] }
        do {
            return try Self.gems(in: oldDirectoryURL).sorted(by: Self.byNameThenVersion)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
    }

    /// The gems in ``oldDirectoryURL`` that are still installed: not replaced by one in `installed`, and not set aside.
    nonisolated func leftBehindGems(besides installed: [InstalledGem]) throws -> [InstalledGem] {
        let candidates = try oldGems()
        guard !candidates.isEmpty else { return [] }
        let names = Set(installed.map(\.name))
        let superseded = try supersededFolderNames()
        return candidates.filter {
            !names.contains($0.name) && !superseded.contains($0.directoryURL.lastPathComponent)
        }
    }

    /// Makes sure `gem`, a folder in ``oldDirectoryURL``, no longer counts as installed: moves it to ``supersededDirectoryURL`` or, if it can't be moved, records its folder name.
    nonisolated func setAside(_ gem: InstalledGem) throws {
        let folderName = gem.directoryURL.lastPathComponent
        do {
            try moveToSuperseded(gem)
        } catch {
            try updateSupersededFolderNames { $0.insert(folderName) }
            return
        }
        // Forget it, so that the same version installed again by an older build isn't mistaken for this copy.
        try updateSupersededFolderNames { $0.remove(folderName) }
    }

    /// Where ``setAside(_:)`` puts gems, next to ``oldDirectoryURL``. Nothing loads or migrates gems from here; they are only kept so the migration never deletes anything.
    nonisolated var supersededDirectoryURL: URL? {
        oldDirectoryURL?.deletingLastPathComponent().appending(component: "SupersededGems")
    }

    /// Moves `gem` to ``supersededDirectoryURL``, under a unique name if the same version is already there.
    nonisolated private func moveToSuperseded(_ gem: InstalledGem) throws {
        guard let supersededDirectoryURL else { return }
        try FileManager.default.createDirectory(
            at: supersededDirectoryURL, withIntermediateDirectories: true)
        let folderName = gem.directoryURL.lastPathComponent
        var target = supersededDirectoryURL.appending(component: folderName)
        if FileManager.default.fileExists(atPath: target.path) {
            target = supersededDirectoryURL.appending(
                component: "\(folderName)-\(UUID().uuidString)")
        }
        try FileManager.default.moveItem(at: gem.directoryURL, to: target)
    }

    /// The folder names ``setAside(_:)`` recorded. Throws if there are any but they can't be read, since treating that as none would bring those gems back.
    nonisolated func supersededFolderNames() throws -> Set<String> {
        let data: Data
        do {
            data = try Data(contentsOf: supersededListURL)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
        // Written atomically, so this only fails on a damaged file, which must not block the store for good.
        return (try? JSONDecoder().decode(Set<String>.self, from: data)) ?? []
    }

    /// Applies `change` to ``supersededFolderNames()`` and saves the result if it differs.
    nonisolated func updateSupersededFolderNames<T>(_ change: (inout Set<String>) -> T) throws {
        let current = try supersededFolderNames()
        var updated = current
        _ = change(&updated)
        guard updated != current else { return }
        try JSONEncoder().encode(updated.sorted()).write(to: supersededListURL, options: .atomic)
    }

    /// Next to the folder the recorded gems are in rather than in the shared store, so it still applies when the App Group container is unavailable and that folder is used directly.
    nonisolated private var supersededListURL: URL {
        let folder = oldDirectoryURL ?? directoryURL
        return folder.deletingLastPathComponent()
            .appending(component: "\(folder.lastPathComponent)-superseded.json")
    }

    /// The App Group container named by the `AppGroup` Info.plist key, or `nil` if this build isn't entitled to it.
    nonisolated private static func appGroupContainer() -> URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "AppGroup") as? String,
            !group.isEmpty
        else { return nil }
        #if os(macOS)
            // On macOS, containerURL returns a URL even for a group the app doesn't have, and touching that folder can prompt for access to other apps' data. Check the entitlement instead.
            guard let task = SecTaskCreateFromSelf(nil),
                let groups = SecTaskCopyValueForEntitlement(
                    task, "com.apple.security.application-groups" as CFString, nil) as? [String],
                groups.contains(group)
            else { return nil }
        #endif
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    }
}
