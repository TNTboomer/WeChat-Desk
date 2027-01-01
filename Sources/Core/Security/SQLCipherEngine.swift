import Foundation
import Darwin

public enum SQLCipherError: Error, LocalizedError {
    case libraryUnavailable
    case openFailed(String)
    case execFailed(String)
    case prepareFailed(String)
    case invalidKey

    public var errorDescription: String? {
        switch self {
        case .libraryUnavailable: return "内置加密引擎未就绪"
        case .openFailed(let m): return "无法打开加密档案库：\(m)"
        case .execFailed(let m): return "执行失败：\(m)"
        case .prepareFailed(let m): return "查询准备失败：\(m)"
        case .invalidKey: return "加密密钥无效或与档案库不匹配"
        }
    }
}

/// Dynamic C-ABI loader over the embedded `libsqlcipher.dylib` (inside `.app/Contents/Frameworks/`).
/// Avoids link-time dependency on Homebrew while supporting instant raw-key (`x'<64hex>'`) open.
public final class SQLCipherRuntime: @unchecked Sendable {
    public static let shared = SQLCipherRuntime()

    public typealias OpenV2Fn = @convention(c) (UnsafePointer<CChar>, UnsafeMutablePointer<OpaquePointer?>, Int32, UnsafePointer<CChar>?) -> Int32
    public typealias CloseFn = @convention(c) (OpaquePointer?) -> Int32
    public typealias ExecFn = @convention(c) (OpaquePointer?, UnsafePointer<CChar>, UnsafeRawPointer?, UnsafeMutableRawPointer?, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Int32
    public typealias PrepareV2Fn = @convention(c) (OpaquePointer?, UnsafePointer<CChar>, Int32, UnsafeMutablePointer<OpaquePointer?>, UnsafeMutablePointer<UnsafePointer<CChar>?>?) -> Int32
    public typealias StepFn = @convention(c) (OpaquePointer?) -> Int32
    public typealias ResetFn = @convention(c) (OpaquePointer?) -> Int32
    public typealias ClearBindingsFn = @convention(c) (OpaquePointer?) -> Int32
    public typealias FinalizeFn = @convention(c) (OpaquePointer?) -> Int32
    public typealias BindTextFn = @convention(c) (OpaquePointer?, Int32, UnsafePointer<CChar>, Int32, UnsafeRawPointer?) -> Int32
    public typealias BindInt64Fn = @convention(c) (OpaquePointer?, Int32, Int64) -> Int32
    public typealias BindNullFn = @convention(c) (OpaquePointer?, Int32) -> Int32
    public typealias ColTextFn = @convention(c) (OpaquePointer?, Int32) -> UnsafePointer<UInt8>?
    public typealias ColInt64Fn = @convention(c) (OpaquePointer?, Int32) -> Int64
    public typealias ColTypeFn = @convention(c) (OpaquePointer?, Int32) -> Int32
    public typealias ErrmsgFn = @convention(c) (OpaquePointer?) -> UnsafePointer<CChar>?
    public typealias FreeFn = @convention(c) (UnsafeMutableRawPointer?) -> Void

    public static let SQLITE_OK: Int32 = 0
    public static let SQLITE_ROW: Int32 = 100
    public static let SQLITE_DONE: Int32 = 101
    public static let SQLITE_NULL: Int32 = 5
    public static let SQLITE_OPEN_READONLY: Int32 = 1
    public static let SQLITE_OPEN_READWRITE_CREATE: Int32 = 6 // 2 | 4
    public static let SQLITE_OPEN_FULLMUTEX: Int32 = 0x00010000
    public static let SQLITE_TRANSIENT: UnsafeRawPointer? = UnsafeRawPointer(bitPattern: -1)

    public let libraryPath: String?
    private let handle: UnsafeMutableRawPointer?

    public let openV2: OpenV2Fn?
    public let close: CloseFn?
    public let exec: ExecFn?
    public let prepareV2: PrepareV2Fn?
    public let step: StepFn?
    public let reset: ResetFn?
    public let clearBindings: ClearBindingsFn?
    public let finalize: FinalizeFn?
    public let bindText: BindTextFn?
    public let bindInt64: BindInt64Fn?
    public let bindNull: BindNullFn?
    public let colText: ColTextFn?
    public let colInt64: ColInt64Fn?
    public let colType: ColTypeFn?
    public let errmsg: ErrmsgFn?
    public let free: FreeFn?

    public var isAvailable: Bool { openV2 != nil && close != nil && exec != nil && prepareV2 != nil && step != nil && finalize != nil }

    private init() {
        var candidates = [String]()
        if let fw = Bundle.main.privateFrameworksPath {
            candidates.append((fw as NSString).appendingPathComponent("libsqlcipher.dylib"))
        }
        if let envPath = ProcessInfo.processInfo.environment["WECHAT_DESK_SQLCIPHER_LIB"], !envPath.isEmpty {
            candidates.append(envPath)
        }
        // Embedded relative fallback for CLI/test binaries sitting next to Frameworks/
        let exeDir = (CommandLine.arguments.first.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path }) ?? ""
        if !exeDir.isEmpty {
            candidates.append((exeDir as NSString).appendingPathComponent("../Frameworks/libsqlcipher.dylib"))
        }
        // Development-only fallback when running unbundled tests
        candidates.append("/opt/homebrew/lib/libsqlcipher.dylib")
        candidates.append("/usr/local/lib/libsqlcipher.dylib")

        var opened: UnsafeMutableRawPointer?
        var chosen: String?
        for path in candidates where FileManager.default.fileExists(atPath: path) {
            if let h = dlopen(path, RTLD_LAZY | RTLD_LOCAL) {
                opened = h
                chosen = path
                break
            }
        }
        handle = opened
        libraryPath = chosen

        func sym<T>(_ name: String, as type: T.Type) -> T? {
            guard let h = opened, let p = dlsym(h, name) else { return nil }
            return unsafeBitCast(p, to: type)
        }
        openV2 = sym("sqlite3_open_v2", as: OpenV2Fn.self)
        close = sym("sqlite3_close", as: CloseFn.self)
        exec = sym("sqlite3_exec", as: ExecFn.self)
        prepareV2 = sym("sqlite3_prepare_v2", as: PrepareV2Fn.self)
        step = sym("sqlite3_step", as: StepFn.self)
        reset = sym("sqlite3_reset", as: ResetFn.self)
        clearBindings = sym("sqlite3_clear_bindings", as: ClearBindingsFn.self)
        finalize = sym("sqlite3_finalize", as: FinalizeFn.self)
        bindText = sym("sqlite3_bind_text", as: BindTextFn.self)
        bindInt64 = sym("sqlite3_bind_int64", as: BindInt64Fn.self)
        bindNull = sym("sqlite3_bind_null", as: BindNullFn.self)
        colText = sym("sqlite3_column_text", as: ColTextFn.self)
        colInt64 = sym("sqlite3_column_int64", as: ColInt64Fn.self)
        colType = sym("sqlite3_column_type", as: ColTypeFn.self)
        errmsg = sym("sqlite3_errmsg", as: ErrmsgFn.self)
        free = sym("sqlite3_free", as: FreeFn.self)
    }

    public func openEncrypted(url: URL, rawKeyHex: String, readOnly: Bool = false) throws -> OpaquePointer {
        guard isAvailable, let openV2, let close else { throw SQLCipherError.libraryUnavailable }
        let hex = rawKeyHex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hex.count == 64, hex.allSatisfy(\.isHexDigit) else { throw SQLCipherError.invalidKey }

        var db: OpaquePointer?
        let flags = (readOnly ? Self.SQLITE_OPEN_READONLY : Self.SQLITE_OPEN_READWRITE_CREATE) | Self.SQLITE_OPEN_FULLMUTEX
        let rc = url.path.withCString { cpath in openV2(cpath, &db, flags, nil) }
        guard rc == Self.SQLITE_OK, let handle = db else {
            let msg = db.flatMap { self.errmsg?($0).map { String(cString: $0) } } ?? "code \(rc)"
            if let db { _ = close(db) }
            throw SQLCipherError.openFailed(msg)
        }
        do {
            // Raw 256-bit key bypasses slow PBKDF2 derivation -> sub-millisecond open!
            try execSQL(handle, "PRAGMA key = \"x'\(hex)'\";")
            try execSQL(handle, "PRAGMA cipher_memory_security = ON;")
            // Force header HMAC verification right away so wrong keys fail immediately.
            try execSQL(handle, "SELECT count(*) FROM sqlite_master;")
        } catch {
            _ = close(handle)
            throw SQLCipherError.invalidKey
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return handle
    }

    public func execSQL(_ db: OpaquePointer, _ sql: String) throws {
        guard let exec else { throw SQLCipherError.libraryUnavailable }
        var errPtr: UnsafeMutablePointer<CChar>?
        let rc = sql.withCString { csql in exec(db, csql, nil, nil, &errPtr) }
        if rc != Self.SQLITE_OK {
            let msg = errPtr.map { String(cString: $0) } ?? (errmsg?(db).map { String(cString: $0) } ?? "rc=\(rc)")
            if let errPtr { free?(errPtr) }
            throw SQLCipherError.execFailed(msg)
        }
    }

    public func prepare(_ db: OpaquePointer, _ sql: String) throws -> OpaquePointer {
        guard let prepareV2 else { throw SQLCipherError.libraryUnavailable }
        var stmt: OpaquePointer?
        let rc = sql.withCString { csql in prepareV2(db, csql, -1, &stmt, nil) }
        guard rc == Self.SQLITE_OK, let s = stmt else {
            let msg = errmsg?(db).map { String(cString: $0) } ?? "rc=\(rc)"
            throw SQLCipherError.prepareFailed(msg)
        }
        return s
    }

    public func bindString(_ stmt: OpaquePointer, _ idx: Int32, _ value: String) {
        _ = value.withCString { cstr in
            bindText?(stmt, idx, cstr, -1, Self.SQLITE_TRANSIENT)
        }
    }

    public func columnString(_ stmt: OpaquePointer, _ idx: Int32) -> String {
        guard let ptr = colText?(stmt, idx) else { return "" }
        return String(cString: ptr)
    }

    public func closeDB(_ db: OpaquePointer?) {
        guard let db else { return }
        _ = close?(db)
    }
}
