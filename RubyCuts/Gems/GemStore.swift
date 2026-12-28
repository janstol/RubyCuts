import Foundation

/// An error raised while managing gems through ``GemStore``.
enum GemStoreError: Error, Sendable, Equatable {
    /// A gem with this name (any version) is already installed. V1 doesn't
    /// support side-by-side versions or upgrading in place. Delete the
    /// existing install first.
    case alreadyInstalled(String)
}

/// A value-type store over a directory of installed gems, the
/// ``ScriptStore`` pattern applied to gems instead of scripts: one
/// subdirectory per gem, named `<name>-<version>`.
///
/// Gems live in **Application Support** of the App Group container (see ``installedGems``), so the widget extension can load them too. Not in Documents: that is the user's local script folder (``ScriptStore/local``), the iCloud container's Documents folder holds synced scripts, and gem payloads belong in neither and must not sync.
///
/// `Sendable`, and every member `nonisolated`, matching ``ScriptStore``: the
/// only stored state is where the gems are, so there's no in-process state to guard.
struct GemStore: Sendable {
    /// The directory this store installs into.
    nonisolated let directoryURL: URL

    /// The folder gems were migrated from, if there is one. A gem that couldn't be moved out of it is still installed as far as every method here is concerned, so the runtime, the gem list and dependency resolution agree on what is available.
    nonisolated let oldDirectoryURL: URL?

    nonisolated init(directoryURL: URL, oldDirectoryURL: URL? = nil) {
        self.directoryURL = directoryURL
        self.oldDirectoryURL = oldDirectoryURL
    }

    /// Creates the backing directory if it doesn't exist. Idempotent.
    nonisolated func ensureDirectory() throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    }

    /// Lists every installed gem, sorted by name then version, including those the migration had to leave in ``oldDirectoryURL``.
    nonisolated func list() throws -> [InstalledGem] {
        try ensureDirectory()
        var gems = try Self.gems(in: directoryURL)
        if oldDirectoryURL == nil {
            // This may be the private folder standing in for the shared one, with gems in it that were set aside but couldn't be moved.
            let superseded = try supersededFolderNames()
            gems.removeAll { superseded.contains($0.directoryURL.lastPathComponent) }
        }
        // Best effort: gems that can be read stay usable when the old folder can't be.
        let leftBehind = (try? leftBehindGems(besides: gems)) ?? []
        return (gems + leftBehind).sorted(by: Self.byNameThenVersion)
    }

    /// The gem folders in `directoryURL`, unsorted. Uses
    /// `contentsOfDirectory` (not a recursive enumerator), matching
    /// ``ScriptStore/list()``: one directory per gem, no nesting to walk.
    nonisolated static func gems(in directoryURL: URL) throws -> [InstalledGem] {
        let urls = try FileManager.default.contentsOfDirectory(
            at: directoryURL, includingPropertiesForKeys: nil
        )
        // Rebuilt from `directoryURL` like ``destinationURL(name:version:)``,
        // not taken from the listing, which can spell the same folder
        // differently (`/private/var/...` for `/var/...`) and would then
        // compare unequal to the gem ``install(from:name:version:)`` returned.
        return urls.filter(isDirectory).map { listed in
            InstalledGem(
                directoryURL: directoryURL.appending(
                    component: listed.lastPathComponent, directoryHint: .isDirectory))
        }
    }

    nonisolated private static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        return exists && isDirectory.boolValue
    }

    nonisolated static func byNameThenVersion(_ lhs: InstalledGem, _ rhs: InstalledGem)
        -> Bool
    {
        lhs.name == rhs.name ? lhs.version < rhs.version : lhs.name < rhs.name
    }

    /// Whether any version of `name` is currently installed.
    nonisolated func isInstalled(_ name: String) throws -> Bool {
        try list().contains { $0.name == name }
    }

    /// The directory a fresh install of `name`/`version` belongs at. Doesn't
    /// create it: ``GemInstaller`` extracts into a temp directory first and
    /// moves it here only on success, so a failed or interrupted install
    /// never leaves a half-extracted gem that `$LOAD_PATH` would pick up.
    ///
    /// `directoryHint: .isDirectory` matters here: without it, this URL
    /// carries no trailing slash while `list()`'s `contentsOfDirectory`
    /// entries for the same path do, which makes an `InstalledGem` built
    /// from this URL compare unequal (`URL`'s `==`) to the one `list()`
    /// reads back after the install.
    nonisolated func destinationURL(name: String, version: String) -> URL {
        directoryURL.appending(component: "\(name)-\(version)", directoryHint: .isDirectory)
    }

    /// Moves an already-extracted gem directory into place. Throws
    /// ``GemStoreError/alreadyInstalled(_:)`` if `name` is already installed
    /// at any version.
    nonisolated func install(from extractedURL: URL, name: String, version: String) throws
        -> InstalledGem
    {
        try ensureDirectory()
        if try isInstalled(name) {
            throw GemStoreError.alreadyInstalled(name)
        }
        let target = destinationURL(name: name, version: version)
        if oldDirectoryURL == nil, try supersededFolderNames().contains(target.lastPathComponent) {
            // The same version was set aside right where this one goes.
            if FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.removeItem(at: target)
            }
            try updateSupersededFolderNames { $0.remove(target.lastPathComponent) }
        }
        try FileManager.default.moveItem(at: extractedURL, to: target)
        return InstalledGem(directoryURL: target)
    }

    /// The gem's ``GemMetadata``, or `nil` if it has none yet (installed
    /// before metadata existed) or the file can't be read.
    nonisolated func metadata(for gem: InstalledGem) -> GemMetadata? {
        let url = gem.directoryURL.appending(component: GemMetadata.fileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(GemMetadata.self, from: data)
    }

    /// Writes `metadata` into the gem directory at `directoryURL`, either an
    /// installed gem's or a staged one about to be moved in.
    nonisolated static func writeMetadata(_ metadata: GemMetadata, into directoryURL: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(metadata).write(
            to: directoryURL.appending(component: GemMetadata.fileName), options: .atomic)
    }

    /// Deletes the gem's directory from disk. Any other copy of the gem in ``oldDirectoryURL`` is set aside first, since it would otherwise take the deleted one's place; if that isn't possible, this throws without deleting anything.
    nonisolated func delete(_ gem: InstalledGem) throws {
        let leftBehind = try oldGems()
        for copy in leftBehind where copy.name == gem.name && copy != gem {
            try setAside(copy)
        }
        do {
            try FileManager.default.removeItem(at: gem.directoryURL)
        } catch {
            // A gem that couldn't be moved out of the old folder often can't be deleted from it either.
            guard leftBehind.contains(gem) else { throw error }
            try setAside(gem)
        }
    }
}
