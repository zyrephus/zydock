import AppKit
import CoreServices
import Foundation
import SwiftUI
import UniformTypeIdentifiers

enum TrayItemKind {
    case text(String)
    case image
    case fileURL(URL)
    case screenshot(URL)
}

final class TrayItem: Identifiable {
    let id = UUID()
    let timestamp: Date
    var kind: TrayItemKind
    let thumbnail: NSImage?
    let rawData: Data?
    var isPinned = false

    init(timestamp: Date, kind: TrayItemKind, thumbnail: NSImage?, rawData: Data?) {
        self.timestamp = timestamp
        self.kind = kind
        self.thumbnail = thumbnail
        self.rawData = rawData
    }

    var previewText: String? {
        if case .text(let s) = kind { return s }
        return nil
    }

    var fileURL: URL? {
        switch kind {
        case .fileURL(let url), .screenshot(let url): return url
        default: return nil
        }
    }

    var isImage: Bool {
        switch kind {
        case .image, .screenshot: return true
        case .fileURL(let url): return TrayManager.imageExtensions.contains(url.pathExtension.lowercased())
        default: return false
        }
    }
}

final class TrayManager: ObservableObject {
    enum ScreenshotAuthorization {
        case notDetermined
        case denied
        case authorized
    }

    @Published var clipboardItems: [TrayItem] = []
    @Published var trayItems: [TrayItem] = []
    @Published var screenshotAccess: ScreenshotAuthorization = .notDetermined

    static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "tif", "bmp"
    ]

    private var clipboardTimer: Timer?
    private var lastChangeCount: Int = 0
    private let maxTrayItems = 12
    private let maxClipboardItems = 20
    private var fileMonitor: DispatchSourceFileSystemObject?
    private var monitorFD: Int32 = -1
    private var permissionObserver: NSObjectProtocol?

    func start() {
        lastChangeCount = NSPasteboard.general.changeCount
        clipboardTimer?.invalidate()
        clipboardTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.checkClipboard()
        }
        pruneCacheDir()
        if permissionObserver == nil {
            permissionObserver = NotificationCenter.default.addObserver(
                forName: .zydockPermissionsDidChange, object: nil, queue: .main
            ) { [weak self] _ in
                guard let self, self.fileMonitor == nil,
                      UserDefaults.standard.bool(forKey: PermissionsManager.filesRequestedKey) else { return }
                self.installScreenshotMonitor()
            }
        }
        if UserDefaults.standard.bool(forKey: PermissionsManager.filesRequestedKey) {
            installScreenshotMonitor()
        }
    }

    /// Re-attempt monitor setup after the user (presumably) granted Desktop
    /// access in System Settings. No-op if already authorized.
    func requestScreenshotAccess() {
        UserDefaults.standard.set(true, forKey: PermissionsManager.filesRequestedKey)
        installScreenshotMonitor()
    }

    func openScreenshotSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
            NSWorkspace.shared.open(url)
        }
    }

    private func installScreenshotMonitor() {
        // `defaults read` via fork+waitUntilExit blocks the caller — resolve
        // the screenshot directory on a background queue, then hop back to
        // main to install the DispatchSource.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let dir = Self.resolveScreenshotDirectory()
            DispatchQueue.main.async {
                self?.startScreenshotMonitor(in: dir)
            }
        }
    }

    func stop() {
        clipboardTimer?.invalidate()
        clipboardTimer = nil
        if let permissionObserver {
            NotificationCenter.default.removeObserver(permissionObserver)
            self.permissionObserver = nil
        }
        fileMonitor?.cancel()
        fileMonitor = nil
        if monitorFD >= 0 {
            close(monitorFD)
            monitorFD = -1
        }
    }

    // MARK: - Restore to clipboard (click action)

    func copyToClipboard(_ item: TrayItem) {
        let pb = NSPasteboard.general

        switch item.kind {
        case .text(let s):
            pb.clearContents()
            pb.setString(s, forType: .string)
        case .image:
            pb.clearContents()
            if let data = item.rawData, let image = NSImage(data: data) {
                pb.writeObjects([image])
            }
        case .fileURL(let url), .screenshot(let url):
            // File may have been moved/deleted since we captured it; don't
            // paste a dead URL that will fail silently in Finder / Mail.
            guard FileManager.default.fileExists(atPath: url.path) else {
                removeTrayItem(item)
                return
            }
            pb.clearContents()
            pb.writeObjects([url as NSURL])
        }

        lastChangeCount = pb.changeCount
    }

    // MARK: - Clipboard Monitoring

    private func checkClipboard() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastChangeCount else { return }
        lastChangeCount = pb.changeCount

        if let types = pb.types {
            let concealed: [NSPasteboard.PasteboardType] = [
                NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"),
                NSPasteboard.PasteboardType("com.agilebits.onepassword"),
            ]
            for c in concealed {
                if types.contains(c) { return }
            }
        }

        // Prefer raw image bytes over file URL: Preview / Safari / screenshot
        // tools put BOTH on the pasteboard, but the URL is often a temp path
        // that vanishes. Only take the image branch when the pasteboard
        // explicitly declares image content — Finder copies of image *files*
        // don't, so those still fall into the fileURL branch.
        let explicitImageTypes: Set<NSPasteboard.PasteboardType> = [
            .png, .tiff, NSPasteboard.PasteboardType("public.jpeg")
        ]
        let hasExplicitImage = pb.types?.contains(where: { explicitImageTypes.contains($0) }) ?? false

        if hasExplicitImage, let image = NSImage(pasteboard: pb) {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let thumbnail = image.resized(maxDimension: 200)
                let data = image.tiffRepresentation.flatMap {
                    NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:])
                }
                DispatchQueue.main.async {
                    self?.addTrayItem(TrayItem(timestamp: Date(), kind: .image, thumbnail: thumbnail, rawData: data))
                }
            }
            return
        }

        // File URL (goes to tray)
        if let urls = pb.readObjects(forClasses: [NSURL.self]) as? [URL], let url = urls.first {
            ingestFileURL(url)
            return
        }

        // String (goes to clipboard)
        if let string = pb.string(forType: .string), !string.isEmpty {
            let preview = String(string.prefix(100))
            addClipboardItem(TrayItem(timestamp: Date(), kind: .text(preview), thumbnail: nil, rawData: string.data(using: .utf8)))
            return
        }
    }

    // MARK: - Drop-in

    /// Handle dropped `NSItemProvider`s from a SwiftUI `.onDrop`. Returns true
    /// if at least one provider is accepted. Zero-copy: only URLs and (small)
    /// thumbnails are retained.
    @discardableResult
    func ingestDrop(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers {
            // Web URLs (an image dragged from a browser) fall through to the
            // image-data branch; only files on disk are kept by URL.
            let fileURLType = "public.file-url"
            if provider.hasItemConformingToTypeIdentifier(fileURLType) {
                accepted = true
                provider.loadDataRepresentation(forTypeIdentifier: fileURLType) { [weak self] data, _ in
                    guard let self, let data,
                          let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                    self.ingestFileURL(url)
                }
                continue
            }
            let imageTypes = ["public.png", "public.tiff", "public.jpeg", "public.image"]
            for type in imageTypes where provider.hasItemConformingToTypeIdentifier(type) {
                accepted = true
                provider.loadDataRepresentation(forTypeIdentifier: type) { [weak self] data, _ in
                    guard let self, let data, let url = self.writeCachedImage(data: data) else { return }
                    self.ingestFileURL(url)
                }
                break
            }
        }
        return accepted
    }

    // MARK: - Drag-out

    /// Vends an `NSItemProvider` for drag-out. Returns a URL-based provider so
    /// destinations (Finder, Mail, browsers) read directly from the original
    /// location on disk. If the item is a raw image without a URL, lazily
    /// writes the bytes to the cache directory on first drag.
    func makeDragProvider(for item: TrayItem) -> NSItemProvider {
        if let url = item.fileURL {
            if !FileManager.default.fileExists(atPath: url.path) {
                removeTrayItem(item)
                return NSItemProvider()
            }
            return NSItemProvider(object: url as NSURL)
        }

        if case .image = item.kind, let data = item.rawData, let url = writeCachedImage(data: data) {
            item.kind = .fileURL(url)
            return NSItemProvider(object: url as NSURL)
        }

        return NSItemProvider()
    }

    /// Resolves dropped files and images into file URLs for NSSharingService.
    /// Image representations without an existing file are normalized into the
    /// Tray cache so AirDrop receives a real URL.
    @discardableResult
    func prepareAirDropURLs(from providers: [NSItemProvider], onReady: @escaping ([URL]) -> Void) -> Bool {
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        var accepted = false

        for provider in providers {
            let fileURLType = UTType.fileURL.identifier
            if provider.hasItemConformingToTypeIdentifier(fileURLType) {
                accepted = true
                group.enter()
                provider.loadDataRepresentation(forTypeIdentifier: fileURLType) { data, _ in
                    defer { group.leave() }
                    guard let data, let rawURL = URL(dataRepresentation: data, relativeTo: nil), rawURL.isFileURL else { return }
                    let url = ((rawURL as NSURL).filePathURL ?? rawURL).standardizedFileURL
                    lock.lock()
                    urls.append(url)
                    lock.unlock()
                }
                continue
            }

            let imageTypes = [UTType.png.identifier, UTType.tiff.identifier, UTType.jpeg.identifier, UTType.image.identifier]
            guard let type = imageTypes.first(where: provider.hasItemConformingToTypeIdentifier) else { continue }
            accepted = true
            group.enter()
            provider.loadDataRepresentation(forTypeIdentifier: type) { [weak self] data, _ in
                defer { group.leave() }
                guard let self, let data, let url = self.writeCachedImage(data: data) else { return }
                lock.lock()
                urls.append(url)
                lock.unlock()
            }
        }

        guard accepted else { return false }
        group.notify(queue: .main) {
            lock.lock()
            let resolvedURLs = urls
            lock.unlock()
            if !resolvedURLs.isEmpty { onReady(resolvedURLs) }
        }
        return true
    }

    func fileURLForAirDrop(_ item: TrayItem) -> URL? {
        if let url = item.fileURL, FileManager.default.fileExists(atPath: url.path) { return url }
        if case .image = item.kind, let data = item.rawData, let url = writeCachedImage(data: data) {
            item.kind = .fileURL(url)
            return url
        }
        return nil
    }

    // MARK: - Screenshot Monitoring

    private func startScreenshotMonitor(in dir: String) {
        // Idempotent: a successful monitor stays — calling this again from
        // `requestScreenshotAccess` after a grant is a no-op.
        if screenshotAccess == .authorized && fileMonitor != nil { return }

        // Tear down any previous (failed) monitor before retrying.
        fileMonitor?.cancel()
        fileMonitor = nil
        if monitorFD >= 0 {
            Darwin.close(monitorFD)
            monitorFD = -1
        }

        monitorFD = Darwin.open(dir, O_EVTONLY)
        guard monitorFD >= 0 else {
            // EPERM/EACCES = TCC denied Desktop (or wherever screenshots land).
            // Other errors (ENOENT etc.) are environmental and shouldn't be
            // surfaced as a permission UI.
            let err = errno
            if err == EPERM || err == EACCES {
                screenshotAccess = .denied
            }
            return
        }
        screenshotAccess = .authorized

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: monitorFD,
            eventMask: .write,
            queue: .main
        )
        source.setEventHandler { [weak self] in
            self?.scanForNewScreenshots(in: dir)
        }
        source.setCancelHandler { [weak self] in
            if let fd = self?.monitorFD, fd >= 0 {
                Darwin.close(fd)
                self?.monitorFD = -1
            }
        }
        source.resume()
        fileMonitor = source
    }

    private static func resolveScreenshotDirectory() -> String {
        if let output = try? Process.run(
            URL(fileURLWithPath: "/usr/bin/defaults"),
            arguments: ["read", "com.apple.screencapture", "location"]
        ) {
            let path = output.trimmingCharacters(in: .whitespacesAndNewlines)
            if !path.isEmpty && FileManager.default.fileExists(atPath: path) {
                return path
            }
        }
        return NSHomeDirectory() + "/Desktop"
    }

    /// Language-agnostic screenshot detection: the OS writes a Spotlight
    /// metadata attribute at save time. Falls back to common filename
    /// prefixes across a handful of locales for cases where the metadata
    /// store hasn't indexed the file yet.
    private func isScreenshotFile(path: String) -> Bool {
        // `kMDItemIsScreenCapture` isn't bridged into Swift as a named
        // symbol on all SDKs — pass the attribute name as a string.
        if let item = MDItemCreate(kCFAllocatorDefault, path as CFString),
           let attr = MDItemCopyAttribute(item, "kMDItemIsScreenCapture" as CFString) as? Bool, attr {
            return true
        }
        let lower = (path as NSString).lastPathComponent.lowercased()
        return lower.contains("screenshot")
            || lower.contains("screen shot")
            || lower.contains("capture")
            || lower.contains("bildschirm")
    }

    private func scanForNewScreenshots(in dir: String) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(atPath: dir) else { return }

        let now = Date()
        for file in files {
            guard file.lowercased().hasSuffix(".png") else { continue }
            let path = (dir as NSString).appendingPathComponent(file)
            guard isScreenshotFile(path: path) else { continue }

            guard let attrs = try? fm.attributesOfItem(atPath: path),
                  let modDate = attrs[.modificationDate] as? Date,
                  now.timeIntervalSince(modDate) < 3
            else { continue }

            let url = URL(fileURLWithPath: path)
            if trayItems.contains(where: {
                if case .screenshot(let u) = $0.kind { return u == url }
                return false
            }) { continue }

            // Decode + resize off-main — screenshots can be 4K/5K PNGs and
            // `lockFocus`/`unlockFocus` on the main thread hitches the notch.
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let thumbnail = NSImage(contentsOfFile: path)?.resized(maxDimension: 200)
                DispatchQueue.main.async {
                    self?.addTrayItem(TrayItem(timestamp: Date(), kind: .screenshot(url), thumbnail: thumbnail, rawData: nil))
                }
            }
        }
    }

    // MARK: - Helpers

    private func addTrayItem(_ item: TrayItem) {
        if let url = item.fileURL,
           trayItems.contains(where: { $0.fileURL == url }) {
            return
        }
        withAnimation(.spring(response: 0.42, dampingFraction: 0.72)) {
            trayItems.insert(item, at: 0)
            evictUnpinned(&trayItems, max: maxTrayItems)
            sortPinnedFirst(&trayItems)
        }
    }

    private func addClipboardItem(_ item: TrayItem) {
        withAnimation(.spring(response: 0.42, dampingFraction: 0.78)) {
            clipboardItems.insert(item, at: 0)
            evictUnpinned(&clipboardItems, max: maxClipboardItems)
            sortPinnedFirst(&clipboardItems)
        }
    }

    /// Drop the oldest unpinned item(s) when over capacity. Pinned items are
    /// never evicted, so the list can exceed `max` if it's all pins.
    private func evictUnpinned(_ items: inout [TrayItem], max: Int) {
        while items.count > max, let idx = items.lastIndex(where: { !$0.isPinned }) {
            items.remove(at: idx)
        }
    }

    /// Pinned items float to the top; within each group newest-first.
    private func sortPinnedFirst(_ items: inout [TrayItem]) {
        items.sort {
            $0.isPinned != $1.isPinned ? $0.isPinned : $0.timestamp > $1.timestamp
        }
    }

    func togglePin(_ item: TrayItem, inClipboard: Bool) {
        item.isPinned.toggle()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
            if inClipboard {
                sortPinnedFirst(&clipboardItems)
            } else {
                sortPinnedFirst(&trayItems)
            }
        }
    }

    func removeTrayItem(_ item: TrayItem) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
            trayItems.removeAll { $0.id == item.id }
        }
    }

    func removeClipboardItem(_ item: TrayItem) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
            clipboardItems.removeAll { $0.id == item.id }
        }
    }

    /// Insert a file URL into the tray, decoding any image thumbnail on a
    /// background queue. Callable from any thread.
    private func ingestFileURL(_ rawURL: URL) {
        // Pasteboard/drop often hands us a file *reference* URL
        // (`file:///.file/id=…`) rather than a path URL. Those compare !=
        // the path URL produced by the screenshot monitor, so dedup misses,
        // and `FileManager.fileExists(atPath:)` fails because `.path` on a
        // reference URL isn't a real filesystem path. Resolve to a path URL
        // once, here, so the rest of the pipeline can assume path form.
        let url = ((rawURL as NSURL).filePathURL ?? rawURL).standardizedFileURL
        let ext = url.pathExtension.lowercased()
        let isImage = Self.imageExtensions.contains(ext)

        if isImage {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let thumb = NSImage(contentsOf: url)?.resized(maxDimension: 200)
                DispatchQueue.main.async {
                    self?.addTrayItem(TrayItem(timestamp: Date(), kind: .fileURL(url), thumbnail: thumb, rawData: nil))
                }
            }
        } else {
            let item = TrayItem(timestamp: Date(), kind: .fileURL(url), thumbnail: nil, rawData: nil)
            if Thread.isMainThread {
                addTrayItem(item)
            } else {
                DispatchQueue.main.async { [weak self] in self?.addTrayItem(item) }
            }
        }
    }

    private func writeCachedImage(data: Data) -> URL? {
        let fm = FileManager.default
        let cacheDir = fm.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("zydock/tray", isDirectory: true)
        guard let dir = cacheDir else { return nil }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(UUID().uuidString).png")

        // Normalize to PNG regardless of input type.
        let pngData: Data
        if let rep = NSBitmapImageRep(data: data),
           let png = rep.representation(using: .png, properties: [:]) {
            pngData = png
        } else {
            pngData = data
        }

        do {
            try pngData.write(to: url)
            return url
        } catch {
            return nil
        }
    }

    /// Drop-out cache grows unbounded otherwise. Delete anything older than
    /// a week on each `start()`. Runs off-main — no rush.
    private func pruneCacheDir() {
        let fm = FileManager.default
        guard let dir = fm.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("zydock/tray", isDirectory: true),
              fm.fileExists(atPath: dir.path)
        else { return }
        DispatchQueue.global(qos: .utility).async {
            let cutoff = Date().addingTimeInterval(-7 * 86400)
            let keys: [URLResourceKey] = [.contentModificationDateKey]
            guard let entries = try? fm.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: keys
            ) else { return }
            for url in entries {
                let values = try? url.resourceValues(forKeys: Set(keys))
                if let mod = values?.contentModificationDate, mod < cutoff {
                    try? fm.removeItem(at: url)
                }
            }
        }
    }
}

// MARK: - NSImage Resize Helper

extension NSImage {
    func resized(maxDimension: CGFloat) -> NSImage {
        let ratio = min(maxDimension / size.width, maxDimension / size.height, 1.0)
        let newSize = NSSize(width: size.width * ratio, height: size.height * ratio)
        let newImage = NSImage(size: newSize)
        newImage.lockFocus()
        draw(in: NSRect(origin: .zero, size: newSize),
             from: NSRect(origin: .zero, size: size),
             operation: .copy,
             fraction: 1.0)
        newImage.unlockFocus()
        return newImage
    }
}

// MARK: - Process Helper

private extension Process {
    static func run(_ url: URL, arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = url
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8) ?? ""
    }
}
