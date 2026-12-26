import Foundation

struct Client: Codable, Identifiable, Equatable, Sendable {
    let path: String
    let bundle: String
    var name: String
    var selected: Bool = true
    var id: String { path }
    var url: URL { URL(fileURLWithPath: path) }

    static func load(_ url: URL) -> Client? {
        let u = url.standardizedFileURL.resolvingSymlinksInPath()
        guard u.pathExtension.lowercased() == "app", let info = metadata(u),
              let id = info["CFBundleIdentifier"] as? String,
              id.range(of: #"^com[.]tencent[.]xinWeChat[A-Za-z0-9._-]*$"#, options: .regularExpression) != nil,
              let exe = info["CFBundleExecutable"] as? String,
              !exe.isEmpty, !exe.contains("/"),
              FileManager.default.isExecutableFile(atPath: u.appendingPathComponent("Contents/MacOS/" + exe).path)
        else { return nil }
        return Client(path: u.path, bundle: id, name: u.deletingPathExtension().lastPathComponent)
    }

    static func metadata(_ url: URL) -> [String:Any]? {
        guard let data = try? Data(contentsOf: url.appendingPathComponent("Contents/Info.plist")) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String:Any]
    }

    static func scan(in dirs: [URL]) -> [Client] {
        var result = [Client]()
        for dir in dirs {
            let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil,
                                                                     options: [.skipsHiddenFiles])) ?? []
            for u in urls.sorted(by: { $0.path.localizedStandardCompare($1.path) == .orderedAscending }) {
                let file = u.lastPathComponent.lowercased()
                guard file.hasPrefix("wechat") || file.hasPrefix("微信"), let c = load(u),
                      !result.contains(where: { $0.bundle == c.bundle || $0.id == c.id }) else { continue }
                result.append(c)
            }
        }
        return result
    }
}

enum Integrity: String, Sendable {
    case checking = "检查中"
    case missing = "应用已移动"
    case changed = "标识已变化"
    case invalid = "签名异常"
    case local = "本机签名"
    case signed = "签名完整"
    var ok: Bool { self == .local || self == .signed }
}

struct Check: Sendable {
    var status: Integrity = .checking
    var version = ""
    var build = ""
    var signer = ""

    private static func codesign(_ args: [String]) -> (Int32, String) {
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        task.arguments = args
        task.standardError = pipe
        task.standardOutput = pipe
        do { try task.run() } catch { return (-1, "") }
        let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return (task.terminationStatus, String(decoding: bytes, as: UTF8.self))
    }
    static func inspect(_ c: Client) -> Check {
        guard let fresh = Client.load(c.url) else { return Check(status: .missing) }
        guard fresh.bundle == c.bundle && fresh.path == c.path else { return Check(status: .changed) }
        let info = Client.metadata(c.url) ?? [:]
        var record = Check(status: .invalid, version: info["CFBundleShortVersionString"] as? String ?? "",
                           build: info["CFBundleVersion"] as? String ?? "")
        let (status, report) = codesign(["--display","--verbose=2",c.path])
        guard status == 0, report.components(separatedBy:"\n").contains("Identifier=" + c.bundle),
              codesign(["--verify","--strict",c.path]).0 == 0 else { return record }
        let local = report.contains("Signature=adhoc")
        record.status = local ? .local : .signed
        record.signer = local ? "本机临时签名，未验证发布者" :
            report.components(separatedBy:"\n").first(where: { $0.hasPrefix("Authority=") })
                .map { String($0.dropFirst(10)) } ?? "未提供签发者"
        return record
    }
}

struct Schedule {
    static func due(now: Date, minute: Int, lastDay: String, calendar: Calendar = .current) -> String? {
        let c = calendar.dateComponents([.year,.month,.day,.hour,.minute], from: now)
        guard let y=c.year, let m=c.month, let d=c.day, let hh=c.hour, let mm=c.minute,
              (0..<1440).contains(minute) else { return nil }
        let key = "\(y)-\(m)-\(d)"
        return hh * 60 + mm == minute && lastDay != key ? key : nil
    }
}

enum LaunchPlan {
    static func pending(_ clients: [Client], running: Set<String>) -> [Client] {
        var seen = Set<String>()
        return clients.filter { $0.selected && !running.contains($0.path) && seen.insert($0.bundle).inserted }
    }
}

