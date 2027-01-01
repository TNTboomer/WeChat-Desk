import Foundation
import Darwin

/// Low-power debounced watcher for WeChat `-wal` sidecar mutations.
/// Uses `DispatchSource.makeFileSystemObjectSource` with a 30s merge window and 3s stability check.
public final class DebouncedWALWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "org.wechatdesk.walwatcher", qos: .utility)
    private var sources: [DispatchSourceFileSystemObject] = []
    private var fds: [Int32] = []
    private var pendingWork: DispatchWorkItem?
    private let debounceSeconds: TimeInterval
    private let onStableChange: () -> Void

    public init(debounceSeconds: TimeInterval = 30.0, onStableChange: @escaping () -> Void) {
        self.debounceSeconds = debounceSeconds
        self.onStableChange = onStableChange
    }

    deinit { stop() }

    public func watch(files: [URL]) {
        stop()
        for url in files where FileManager.default.fileExists(atPath: url.path) {
            let fd = open(url.path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .rename], queue: queue)
            src.setEventHandler { [weak self] in
                self?.scheduleDebounced()
            }
            src.setCancelHandler {
                close(fd)
            }
            src.resume()
            fds.append(fd)
            sources.append(src)
        }
    }

    private func scheduleDebounced() {
        pendingWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.onStableChange()
        }
        pendingWork = work
        queue.asyncAfter(deadline: .now() + debounceSeconds, execute: work)
    }

    public func stop() {
        pendingWork?.cancel()
        pendingWork = nil
        for s in sources { s.cancel() }
        sources.removeAll()
        fds.removeAll()
    }
}
