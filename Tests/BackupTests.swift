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
        if let arg=CommandLine.arguments.dropFirst().first {
            for item in Backup.scan() {
                if item.issue != nil { print("Missing database");continue }
                let rows=try Reader.recent(item,filter:"",contacts:true,script:URL(fileURLWithPath:arg))
                print(rows.count,rows.first?.time ?? "none")
            }
        }
    }
}
