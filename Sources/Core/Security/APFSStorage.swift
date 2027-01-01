import Foundation
import Darwin

/// APFS Copy-on-Write storage helpers and macOS backup/Spotlight hardening.
public enum APFSStorage {
    /// Clones a file or directory instantaneously using APFS `clonefile(2)`.
    /// Falls back to `FileManager.copyItem` only when the filesystem returns `ENOTSUP`/`EXDEV`.
    public static func cloneItem(at source: URL, to destination: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let rc = clonefile(source.path, destination.path, 0)
        if rc == 0 { return }
        let code = POSIXErrorCode(rawValue: errno) ?? .EIO
        if code == .ENOTSUP || code == .EXDEV {
            try fm.copyItem(at: source, to: destination)
            return
        }
        throw POSIXError(code)
    }

    /// Marks the app's data directory as excluded from Time Machine backups and Spotlight indexing.
    public static func hardenDataDirectory(_ dirURL: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dirURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dirURL.path)

        var mutableURL = dirURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try mutableURL.setResourceValues(values)

        let noIndex = dirURL.appendingPathComponent(".metadata_never_index")
        if !fm.fileExists(atPath: noIndex.path) {
            fm.createFile(atPath: noIndex.path, contents: Data(), attributes: [.posixPermissions: 0o600])
        }
    }

    /// Runs a closure with a temporary APFS workspace directory that is ALWAYS deleted on exit.
    public static func withEphemeralWorkspace<T>(
        prefix: String = "wdesk-ephemeral-",
        in parentDir: URL,
        _ body: (URL) throws -> T
    ) rethrows -> T {
        let dir = parentDir.appendingPathComponent("\(prefix)\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        return try body(dir)
    }

    /// Computes total allocated bytes under `url` (0 if missing).
    public static func directorySizeBytes(_ url: URL) -> Int64 {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return 0 }
        var total: Int64 = 0
        if let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let fileURL as URL in enumerator {
                guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]),
                      vals.isRegularFile == true else { continue }
                total += Int64(vals.totalFileAllocatedSize ?? vals.fileSize ?? 0)
            }
        }
        return total
    }

    /// Sweeps leftover temporary capture copies (`readable-clients/` and `wdesk-ephemeral-*`) on cold start.
    /// Never touches `keys/`, `vault/`, `logs/`, or any original WeChat app.
    @discardableResult
    public static func sweepOrphanTempDirs(in appSupportRoot: URL) -> Int64 {
        let fm = FileManager.default
        var freed: Int64 = 0
        let legacyReadable = appSupportRoot.appendingPathComponent("readable-clients")
        if fm.fileExists(atPath: legacyReadable.path) {
            freed += directorySizeBytes(legacyReadable)
            try? fm.removeItem(at: legacyReadable)
        }
        if let entries = try? fm.contentsOfDirectory(at: appSupportRoot, includingPropertiesForKeys: nil) {
            for entry in entries where entry.lastPathComponent.hasPrefix("wdesk-ephemeral-") || entry.lastPathComponent.hasPrefix(".tmp-") {
                freed += directorySizeBytes(entry)
                try? fm.removeItem(at: entry)
            }
        }
        return freed
    }

    /// Returns the default hardened WeChat Desk data root (`~/Library/Application Support/WeChat Desk`).
    public static var defaultDataRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("WeChat Desk")
    }
}
