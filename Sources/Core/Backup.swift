import Foundation

struct Backup: Identifiable, Equatable, Sendable {
    let url: URL
    let issue: String?
    var id: String { url.path }
    var name: String { url.lastPathComponent }
    var isArchive: Bool { Self.formats.contains(url.pathExtension.lowercased()) && !url.hasDirectoryPath }
    static let formats = ["jsonl","ndjson","csv","json"]
    static var base: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".wechat_exporter/decrypted")
    }
    static func scan(_ root: URL = base) -> [Backup] {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at:root, includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey],options:[.skipsHiddenFiles])) ?? []
        return dirs.sorted { $0.path < $1.path }.compactMap { url in
            guard let flags = try? url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]),
                  flags.isDirectory == true, flags.isSymbolicLink != true else { return nil }
            return inspect(url)
        }
    }
    static func inspect(_ url: URL) -> Backup {
        if (try? url.resourceValues(forKeys:[.isSymbolicLinkKey]))?.isSymbolicLink == true {
            return Backup(url:url, issue:"请直接选择原始备份，不要使用符号链接。")
        }
        let root = url.standardizedFileURL.resolvingSymlinksInPath()
        let fm = FileManager.default
        var folder: ObjCBool = false
        guard fm.fileExists(atPath:root.path,isDirectory:&folder) else {
            return Backup(url:root,issue:"来源已移动或不可访问，请重新选择。")
        }
        if !folder.boolValue {
            let allowed = formats.contains(root.pathExtension.lowercased()) &&
                (try? root.resourceValues(forKeys:[.isRegularFileKey]))?.isRegularFile == true
            return Backup(url:root,issue:allowed ? nil : "请选择 CSV、JSON、JSONL 文件或静态备份目录。")
        }
        func exists(_ p:String) -> Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent(p).path) }
        let flat = exists("contact.db") && exists("message_0.db")
        let nested = exists("contact/contact.db") && exists("message/message_0.db")
        let issue: String?
        if flat && nested { issue = "包含多个来源，请选择独立目录" }
        else if flat || nested { issue = nil }
        else if !exists("message_0.db") && !exists("message/message_0.db") { issue = "未找到消息分库 message_0.db" }
        else { issue = "找不到对应的 contact.db" }
        return Backup(url:root,issue:issue)
    }
}

struct Entry: Decodable, Sendable {
    let source: String?
    let group: String
    let time: String
    let text: String
}

enum Reader {
    static func recent(_ source: Backup, filter:String, contacts:Bool, script:URL, expected:[String] = []) throws -> [Entry] {
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath:"/usr/bin/python3")
        task.arguments = ["-I","-B",script.path,source.url.path,"--source=preview","--recent","--group="+filter] + (contacts ? ["--contacts"] : [])
        task.arguments = (task.arguments ?? []) + expected.map { "--expect-source="+$0 }
        task.standardOutput=pipe
        task.standardError=pipe
        try task.run()
        let data=pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        if task.terminationStatus != 0 {
            let reason = String(decoding:data,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
            let message = reason.hasPrefix("导出未完成。") ? String(reason.dropFirst(6)) : "请检查 Python 3 和备份格式。"
            throw NSError(domain:"Reader",code:1,userInfo:[NSLocalizedDescriptionKey:message])
        }
        return try JSONDecoder().decode([Entry].self,from:data)
    }
}
