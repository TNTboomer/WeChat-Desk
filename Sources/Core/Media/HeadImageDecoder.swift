import Foundation
import SQLite3
import AppKit

/// Offline avatar decoder reading local `head_image.db` blobs with automatic fallback
/// to `MonogramAvatar`. Never performs network requests.
public final class HeadImageDecoder: @unchecked Sendable {
    private let lock = NSLock()
    private var cache: [String: NSImage] = [:]
    private let dbURL: URL?

    public init(cacheDir: URL) {
        let candidates = [
            cacheDir.appendingPathComponent("head_image.db"),
            cacheDir.appendingPathComponent("head_image/head_image.db"),
        ]
        self.dbURL = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) })
    }

    public func avatar(for username: String) -> NSImage? {
        guard !username.isEmpty else { return nil }
        lock.lock()
        if let hit = cache[username] { lock.unlock(); return hit }
        lock.unlock()

        guard let dbURL else { return nil }
        var db: OpaquePointer?
        let uri = dbURL.absoluteString + "?mode=ro&immutable=1"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK, let handle = db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(handle) }

        // Probe available schema dynamically (never hardcode a single WeChat build)
        let queries = [
            "SELECT image_buffer FROM head_image WHERE username = ? LIMIT 1",
            "SELECT small_head_img FROM head_img WHERE username = ? LIMIT 1",
            "SELECT data FROM head_image WHERE username = ? LIMIT 1",
        ]
        for sql in queries {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else { continue }
            defer { sqlite3_finalize(stmt) }
            _ = username.withCString { cstr in
                sqlite3_bind_text(stmt, 1, cstr, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
            if sqlite3_step(stmt) == SQLITE_ROW {
                let len = Int(sqlite3_column_bytes(stmt, 0))
                if len > 64, let ptr = sqlite3_column_blob(stmt, 0) {
                    let data = Data(bytes: ptr, count: len)
                    if let img = NSImage(data: data) {
                        lock.lock(); cache[username] = img; lock.unlock()
                        return img
                    }
                }
            }
        }
        return nil
    }
}
