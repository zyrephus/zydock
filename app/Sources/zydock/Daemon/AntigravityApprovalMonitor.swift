import Foundation
import SQLite3

/// Runs on the hook server's serial queue for the lifetime of an active conversation.
final class AntigravityApprovalMonitor {
    private struct Watch {
        let id: UUID
        let source: any DispatchSourceFileSystemObject
    }

    private let database: URL
    private let wal: URL
    private let queue: DispatchQueue
    private let onChange: (Bool) -> Void
    private var watches: [URL: Watch] = [:]
    private var pendingRead: DispatchWorkItem?
    private var running = false

    init(database: URL, queue: DispatchQueue, onChange: @escaping (Bool) -> Void) {
        self.database = database
        self.wal = URL(fileURLWithPath: database.path + "-wal")
        self.queue = queue
        self.onChange = onChange
    }

    func start() {
        running = true
        refreshWatches()
        scheduleRead()
    }

    func stop() {
        running = false
        pendingRead?.cancel()
        pendingRead = nil
        for watch in watches.values { watch.source.cancel() }
        watches.removeAll()
    }

    private func refreshWatches() {
        // If agy has yet to create its conversations directory, watch the nearest
        // ancestor so we can move the watch down as the directory is created.
        var directory = database.deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: directory.path), directory.path != "/" {
            directory.deleteLastPathComponent()
        }
        let wanted = [directory, database, wal]
        for path in Array(watches.keys) where !wanted.contains(path) {
            watches.removeValue(forKey: path)?.source.cancel()
        }
        for path in wanted where watches[path] == nil {
            addWatch(path, isDirectory: path == directory)
        }
    }

    private func addWatch(_ path: URL, isDirectory: Bool) {
        let fd = open(path.path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return }

        let id = UUID()
        let replacement: DispatchSource.FileSystemEvent = [.delete, .rename, .revoke]
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .extend, replacement], queue: queue
        )
        source.setCancelHandler { close(fd) }
        source.setEventHandler { [weak self] in
            guard let self, let watch = self.watches[path], watch.id == id else { return }
            let replaced = !watch.source.data.intersection(replacement).isEmpty
            if replaced {
                self.watches.removeValue(forKey: path)?.source.cancel()
            }
            if isDirectory || replaced {
                let hadDatabase = self.watches[self.database] != nil
                let hadWAL = self.watches[self.wal] != nil
                self.refreshWatches()
                if isDirectory, !replaced,
                   hadDatabase == (self.watches[self.database] != nil),
                   hadWAL == (self.watches[self.wal] != nil) {
                    return
                }
            }
            self.scheduleRead()
        }
        watches[path] = Watch(id: id, source: source)
        source.resume()
    }

    // A fixed delay collapses a burst without postponing the read indefinitely.
    private func scheduleRead(attempt: Int = 0) {
        guard running, pendingRead == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.running else { return }
            self.pendingRead = nil
            if let waiting = Self.hasPendingApproval(in: self.database) {
                self.onChange(waiting)
            } else if attempt < 2, self.watches[self.database] != nil {
                self.scheduleRead(attempt: attempt + 1)
            }
        }
        pendingRead = item
        queue.asyncAfter(deadline: .now() + .milliseconds(attempt == 0 ? 75 : 150), execute: item)
    }

    private static func hasPendingApproval(in url: URL) -> Bool? {
        var database: OpaquePointer?
        let result = sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(database) }
        guard result == SQLITE_OK else { return nil }

        // agy stores CORTEX_STEP_STATUS_WAITING (9) while a tool awaits approval.
        let sql = "SELECT EXISTS(SELECT 1 FROM steps WHERE status = 9)"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return sqlite3_column_int(statement, 0) != 0
    }
}
