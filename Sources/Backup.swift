import Foundation

struct Backup: Identifiable, Equatable, Sendable {
    let url: URL
    let issue: String?
    var id: String { url.path }
    var name: String { url.lastPathComponent }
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
        let root = url.standardizedFileURL.resolvingSymlinksInPath()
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
    let group: String
    let time: String
    let text: String
}

enum Reader {
    static func recent(_ source: Backup, filter:String, contacts:Bool, script:URL) throws -> [Entry] {
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath:"/usr/bin/python3")
        task.arguments = ["-I","-B",script.path,source.url.path,"--source=preview","--recent","--group="+filter] + (contacts ? ["--contacts"] : [])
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
