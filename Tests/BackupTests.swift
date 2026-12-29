import Foundation
@main struct CheckSources {
    static func main() throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:temp,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:temp) }
        for name in ["one", "two"] {
            let dir = temp.appendingPathComponent(name)
            try fm.createDirectory(at:dir,withIntermediateDirectories:true)
            if name == "one" {
                for filename in ["message_0.db","contact.db"] {
                    try Data().write(to: dir.appendingPathComponent(filename))
                }
            }
        }
        try fm.createSymbolicLink(at:temp.appendingPathComponent("duplicate"),withDestinationURL:temp.appendingPathComponent("one"))
        let backups=Backup.scan(temp)
        precondition(backups.count==2 && backups[0].issue==nil && backups[1].issue != nil)
        print("Independent source detection OK")
        let script=URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("scripts/snapshot.py")
        let sample=temp.appendingPathComponent("records.jsonl")
        let content=#"{"source":"Second","group":"合成群","time":"2026-12-27T13:00:00+08:00","text":"模拟记录"}"#
        try Data(content.utf8).write(to:sample)
        let file=Backup.inspect(sample)
        precondition(file.issue == nil && file.isArchive)
        let result=try Reader.recent(file,filter:"合成",contacts:false,script:script,expected:["Second"])
        precondition(result.count == 1 && result[0].text == "模拟记录")
        do {
            _ = try Reader.recent(file,filter:"",contacts:true,script:script,expected:["First"])
            fatalError("Wrong client accepted")
        } catch {
            precondition(error.localizedDescription.contains("标签"))
        }
        print("Archive preview and client mismatch OK")
        if let arg=CommandLine.arguments.dropFirst().first {
            for item in Backup.scan() {
                if item.issue != nil { print("Missing database");continue }
                let rows=try Reader.recent(item,filter:"",contacts:true,script:URL(fileURLWithPath:arg))
                print(rows.count,rows.first?.time ?? "none")
            }
        }
    }
}
