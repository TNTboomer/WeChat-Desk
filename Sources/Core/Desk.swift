import SwiftUI
import AppKit
import ServiceManagement
import UniformTypeIdentifiers

@MainActor final class Desk: ObservableObject {
    @Published var clients: [Client] = [] {
        didSet { if let data = try? JSONEncoder().encode(clients) { defaults.set(data, forKey:"clients.v1") } }
    }
    @Published var running = Set<String>()
    @Published var checks: [String: Check] = [:]
    @Published var busy = false
    @Published var inspecting = false
    @Published var lastChecked: Date?
    @Published var message = "正在检查本机应用…"
    @Published var login = SMAppService.mainApp.status
    @Published var log: [String] = []
    @AppStorage("openSelected") var openSelected = false
    @AppStorage("daily") var daily = false
    @AppStorage("minute") var minute = 540
    @AppStorage("checkedDay") private var checkedDay = ""
    @Published var backupPaths = UserDefaults.standard.dictionary(forKey:"clientBackupPaths") as? [String:String] ?? [:] {
        didSet { UserDefaults.standard.set(backupPaths,forKey:"clientBackupPaths") }
    }
    @Published var accountLabels = UserDefaults.standard.dictionary(forKey:"accountCustomLabels") as? [String:String] ?? [:] {
        didSet { UserDefaults.standard.set(accountLabels,forKey:"accountCustomLabels") }
    }
    @Published var privacyMode = false
    @Published var demoMode = CommandLine.arguments.contains("--demo")
    let aiGate = MCPApprovalGate()
    @Published var lastFreedBytes: Int64 = 0
    @AppStorage("autoResignCheck") var autoResignCheck = true
    func chooseBackup(for client:Client) {
        let panel=NSOpenPanel()
        panel.title="选择 "+client.name+" 的独立备份或导出文件"
        panel.directoryURL=Backup.base
        panel.canChooseDirectories=true
        panel.canChooseFiles=true
        guard panel.runModal() == .OK, let url=panel.url else { return }
        let source=Backup.inspect(url)
        if let issue=source.issue { note(issue); return }
        guard !backupPaths.contains(where:{ $0.key != client.id && $0.value == source.id }) else {
            note("该来源已绑定其他客户端。"); return
        }
        backupPaths[client.id]=source.id
        note("已保存 "+client.name+" 的记录来源")
    }
    private let defaults = UserDefaults.standard
    private var started = false
    private var ticker: Timer?
    static var dirs: [URL] {
        [URL(fileURLWithPath:"/Applications"),FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
    }
    var selected: [Client] { clients.filter(\.selected) }

    func start() {
        guard !started else { return }
        started = true
        // M1 hardening: Time Machine & Spotlight exclusion + sweep orphan capture copies
        let root = APFSStorage.defaultDataRoot
        try? APFSStorage.hardenDataDirectory(root)
        let freed = APFSStorage.sweepOrphanTempDirs(in: root)
        if freed > 0 { lastFreedBytes = freed }
        if let data = defaults.data(forKey:"clients.v1"),
           let list = try? JSONDecoder().decode([Client].self, from:data) { clients = list }
        else { clients = Client.scan(in:Self.dirs) }
        updateRunning()
        refresh()
        if openSelected { launchSelected() }
        ticker = Timer.scheduledTimer(withTimeInterval:10, repeats:true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        tick()
    }
    func note(_ text:String) {
        message = text
        log.insert(Date().formatted(date:.omitted,time:.standard)+"   "+text, at:0)
        if log.count > 35 { log.removeLast() }
        DeskLog.append("status", message: text)
    }
    func tick() {
        let now = Date()
        updateRunning()
        login = SMAppService.mainApp.status
        if let lastChecked, now.timeIntervalSince(lastChecked) >= 1800 { refresh() }
        if daily && !busy, let today = Schedule.due(now:now, minute:minute, lastDay:checkedDay) {
            checkedDay = today
            launchSelected()
        }
    }
    func updateRunning() {
        let paths = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.resolvingSymlinksInPath().path })
        running = paths.intersection(Set(clients.map(\.path)))
    }
    func refresh() {
        guard !inspecting else { return }
        inspecting = true
        let list = clients
        Task {
            let values = await Task.detached(priority:.utility) {
                list.map { ($0.id, Check.inspect($0)) }
            }.value
            checks = Dictionary(values,uniquingKeysWith:{ first,_ in first })
            inspecting = false
            lastChecked = Date()
            let failures = values.filter { !$0.1.status.ok }
            if !busy {
                if !failures.isEmpty {
                    let cloneIds = Set(list.filter { $0.bundle != "com.tencent.xinWeChat" }.map(\.id))
                    let brokenClones = failures.filter { cloneIds.contains($0.0) }
                    if autoResignCheck && !brokenClones.isEmpty {
                        note("\(brokenClones.count) 个分身签名需要续签，可在「多开」一键续签。")
                    } else {
                        note("\(failures.count) 个客户端需要检查，已暂停其启动。")
                    }
                } else {
                    note("已检查 \(list.count) 个客户端")
                }
            }
            if clients.map(\.id) != list.map(\.id) { refresh() }
        }
    }
    func add(_ c: Client) {
        guard !clients.contains(where: { $0.bundle == c.bundle || $0.id == c.id }) else {
            note("应用或标识重复，未添加。"); return
        }
        var item = c
        item.selected = !daily && !openSelected
        clients.append(item)
    }
    func scan() {
        let n = clients.count
        for c in Client.scan(in:Self.dirs) where !clients.contains(where: { $0.bundle == c.bundle }) { add(c) }
        note("新增 \(clients.count - n) 个客户端")
        refresh()
    }
    func choose() {
        let p = NSOpenPanel()
        p.directoryURL = Self.dirs.first
        p.allowedContentTypes = [.applicationBundle]
        p.allowsMultipleSelection = true
        p.prompt = "添加"
        guard p.runModal() == .OK else { return }
        for url in p.urls {
            guard let c = Client.load(url) else {
                note("请选择带有独立标识的微信应用。");continue
            }
            add(c)
        }
        refresh()
    }
    func remove(_ c:Client) {
        backupPaths.removeValue(forKey:c.id)
        clients.removeAll { $0.id == c.id }
        checks[c.id] = nil
        note("已从列表移除，磁盘上的应用保持不变。")
    }
    func setLogin(_ value:Bool) {
        Task {
            do {
                if value { try SMAppService.mainApp.register() }
                else { try await SMAppService.mainApp.unregister() }
                login = SMAppService.mainApp.status
                note(login == .requiresApproval ? "请在系统设置中允许登录项目。" : "已更新登录项。")
            } catch {
                login = SMAppService.mainApp.status
                note("无法更新登录项。请先将本工具移至“应用程序”后再试。")
            }
        }
    }
    func launchSelected() {
        updateRunning()
        let items = LaunchPlan.pending(clients,running:running)
        guard !items.isEmpty else {
            note(selected.isEmpty ? "请先勾选一个客户端。" : "所选客户端已在运行。")
            return
        }
        launch(items,focus:false)
    }
    func launch(_ items:[Client],focus:Bool=true,newInstance:Bool=false) {
        guard !busy else { return }
        busy = true
        Task {
            var ok=0, failed=0
            for c in items {
                guard clients.contains(where: { $0.id == c.id && (focus || $0.selected) }) else {continue}
                let apps=NSRunningApplication.runningApplications(withBundleIdentifier:c.bundle)
                let active=apps.first { $0.bundleURL?.resolvingSymlinksInPath().path == c.path }
                if let active, !newInstance {
                    if focus { active.activate(options:[]) }
                    ok+=1; continue
                }
                guard apps.isEmpty || active != nil else {
                    note("\(c.name) 有其他同标识副本正在运行，已跳过。"); failed+=1; continue
                }
                let record=await Task.detached(priority:.userInitiated) { Check.inspect(c) }.value
                checks[c.id]=record
                guard record.status.ok else { note("\(c.name) 未启动 · \(record.status.rawValue)"); failed+=1; continue }
                guard clients.contains(where: { $0.id == c.id && (focus || $0.selected) }) else { continue }
                let config=NSWorkspace.OpenConfiguration()
                config.activates=focus
                config.createsNewApplicationInstance=newInstance
                do {
                    let launched = try await NSWorkspace.shared.openApplication(at:c.url,configuration:config)
                    guard launched.bundleURL?.resolvingSymlinksInPath().path == c.path else {
                        failed+=1; note("系统返回的应用路径不符。"); continue
                    }
                    try? await Task.sleep(nanoseconds:900_000_000)
                    if launched.isTerminated || (newInstance && launched.processIdentifier == active?.processIdentifier) {
                        failed+=1; note("\(c.name) 未保持新实例运行。")
                    } else { ok+=1 }
                } catch { failed+=1; note("\(c.name) 未能启动 · \(error.localizedDescription)") }
            }
            updateRunning()
            busy=false
            if failed == 0 { note("\(ok) 个启动请求完成，请在客户端确认登录状态。") }
            else if items.count > 1 { note("\(ok) 个完成，\(failed) 个未启动。请查看活动记录。") }
        }
    }
    @Published var exporting = false
    @Published var exportResult = ""
    func exportBackup(label:String, contacts:Bool, filter:String, source:URL, expected:[String] = [], bundleId:String = "") {
        guard !exporting, let script=Bundle.main.url(forResource:"snapshot",withExtension:"py") else { return }
        let output=NSSavePanel()
        output.nameFieldStringValue="Archive-\(Int(Date().timeIntervalSince1970)).jsonl"
        output.prompt="导出到新文件"
        guard output.runModal() == .OK, let file=output.url else { return }
        var baseArgs=["-I","-B",script.path,source.path,"--source="+label,"--output="+file.path,"--group="+filter,"--write-manifest","--log-file="+DeskLog.fileURL.path] + (contacts ? ["--contacts"] : [])
        if !bundleId.isEmpty { baseArgs.append("--bundle-id="+bundleId) }
        let args=baseArgs + expected.map { "--expect-source="+$0 }
        exporting=true
        exportResult="正在只读解析备份…"
        Task {
            let result=await Task.detached(priority:.userInitiated) { () -> (Bool,String) in
                let task=Process(), pipe=Pipe()
                task.executableURL=URL(fileURLWithPath:"/usr/bin/python3")
                task.arguments=args
                task.standardOutput=pipe
                task.standardError=pipe
                do { try task.run() } catch { return (false,"无法运行系统 Python 3，请检查命令行工具。") }
                let data=pipe.fileHandleForReading.readDataToEndOfFile()
                task.waitUntilExit()
                let msg=String(decoding:data,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
                let ok=task.terminationStatus == 0
                return (ok,ok || msg.hasPrefix("导出未完成") ? msg : "解析失败，请检查 Python 3 和备份格式。")
            }.value
            exporting=false
            exportResult=result.1
            note(result.1)
            if result.0 { NSWorkspace.shared.activateFileViewerSelecting([file]) }
        }
    }
    func openArchive() {
        guard let url=Bundle.main.url(forResource:"ArchiveView",withExtension:"html"),
              NSWorkspace.shared.open(url) else { note("未找到阅档页面或可用的浏览器。"); return }
        note("已请求用本机浏览器打开阅档。")
    }
}

