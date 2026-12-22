import Foundation
import AppKit

@MainActor
final class UpdateManager: ObservableObject {
    static let shared = UpdateManager()

    struct ReleaseInfo: Equatable {
        let version: String
        let tagName: String
        let notes: String
        let htmlURL: URL
        let dmgURL: URL?
    }

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(ReleaseInfo)
        case downloading(progress: Double)
        case installing
        case error(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var lastChecked: Date?

    private let repo = "zyrephus/zydock"
    private let lastCheckedKey = "lastUpdateCheckDate"
    private var downloadTask: Task<Void, Never>?

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }

    var buildNumber: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    }

    private init() {
        if let ts = UserDefaults.standard.object(forKey: lastCheckedKey) as? Double {
            lastChecked = Date(timeIntervalSince1970: ts)
        }
    }

    func checkForUpdates() {
        guard state != .checking, state != .installing else { return }
        if case .downloading = state { return }

        state = .checking
        Task {
            do {
                let release = try await fetchLatestRelease()
                let now = Date()
                lastChecked = now
                UserDefaults.standard.set(now.timeIntervalSince1970, forKey: lastCheckedKey)

                if Self.isVersion(release.version, newerThan: currentVersion) {
                    state = .available(release)
                } else {
                    state = .upToDate
                }
            } catch {
                state = .error("Could not check for updates: \(error.localizedDescription)")
            }
        }
    }

    func installAvailableUpdate() {
        guard case .available(let release) = state else { return }
        guard let dmgURL = release.dmgURL else {
            NSWorkspace.shared.open(release.htmlURL)
            return
        }

        downloadTask?.cancel()
        downloadTask = Task {
            await performDMGUpdate(from: dmgURL, fallbackURL: release.htmlURL)
        }
    }

    // MARK: - GitHub Releases API

    private func fetchLatestRelease() async throws -> ReleaseInfo {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("zydock/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw NSError(domain: "zydock.Update", code: http.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "GitHub returned HTTP \(http.statusCode)"])
        }

        let decoded = try JSONDecoder().decode(GitHubRelease.self, from: data)
        let cleanVersion = decoded.tag_name.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
        let dmgAsset = decoded.assets.first(where: { $0.name.lowercased() == "zydock.dmg" })
            ?? decoded.assets.first(where: { $0.name.lowercased().hasSuffix(".dmg") })

        return ReleaseInfo(
            version: cleanVersion,
            tagName: decoded.tag_name,
            notes: decoded.body ?? "",
            htmlURL: URL(string: decoded.html_url) ?? URL(string: "https://github.com/\(repo)/releases")!,
            dmgURL: dmgAsset.flatMap { URL(string: $0.browser_download_url) }
        )
    }

    // MARK: - Download, mount, swap & relaunch (works for ad-hoc signed builds)

    private func performDMGUpdate(from dmgURL: URL, fallbackURL: URL) async {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("zydock-update-\(UUID().uuidString)", isDirectory: true)
        let dmgPath = workDir.appendingPathComponent("zydock.dmg")
        let mountDir = workDir.appendingPathComponent("mount", isDirectory: true)
        let stagedApp = workDir.appendingPathComponent("zydock.app", isDirectory: true)

        do {
            try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: mountDir, withIntermediateDirectories: true)

            state = .downloading(progress: 0)
            try await downloadFile(from: dmgURL, to: dmgPath)

            state = .installing

            let attachOK = await runProcess("/usr/bin/hdiutil", args: [
                "attach", dmgPath.path, "-nobrowse", "-quiet", "-mountpoint", mountDir.path
            ])
            guard attachOK else {
                throw NSError(domain: "zydock.Update", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "Failed to mount update disk image."])
            }
            defer {
                _ = Self.runProcessSync("/usr/bin/hdiutil", args: ["detach", mountDir.path, "-quiet", "-force"])
            }

            let contents = try fm.contentsOfDirectory(at: mountDir, includingPropertiesForKeys: nil)
            guard let sourceApp = contents.first(where: { $0.pathExtension == "app" }) else {
                throw NSError(domain: "zydock.Update", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "No .app bundle found inside update DMG."])
            }

            try fm.copyItem(at: sourceApp, to: stagedApp)
            // Strip quarantine so ad-hoc signed builds launch without Gatekeeper friction.
            _ = await runProcess("/usr/bin/xattr", args: ["-cr", stagedApp.path])

            let currentAppURL = Bundle.main.bundleURL
            let parentDir = currentAppURL.deletingLastPathComponent()

            if !fm.isWritableFile(atPath: parentDir.path) || currentAppURL.path.hasPrefix("/Volumes/") {
                NSWorkspace.shared.open(dmgPath)
                state = .error("Opened update DMG — drag zydock to Applications to finish updating.")
                return
            }

            let pid = Foundation.ProcessInfo.processInfo.processIdentifier
            let script = """
            #!/bin/sh
            while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done
            BACKUP="\(currentAppURL.path).bak"
            rm -rf "$BACKUP"
            if mv "\(currentAppURL.path)" "$BACKUP"; then
                if mv "\(stagedApp.path)" "\(currentAppURL.path)"; then
                    rm -rf "$BACKUP"
                    /usr/bin/xattr -cr "\(currentAppURL.path)" 2>/dev/null || true
                    /usr/bin/open "\(currentAppURL.path)"
                else
                    mv "$BACKUP" "\(currentAppURL.path)"
                fi
            fi
            rm -rf "\(workDir.path)"
            """

            let scriptURL = workDir.appendingPathComponent("apply-update.sh")
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)

            let helper = Process()
            helper.executableURL = URL(fileURLWithPath: "/bin/sh")
            helper.arguments = [scriptURL.path]
            helper.standardOutput = nil
            helper.standardError = nil
            try helper.run()

            NSApp.terminate(nil)
        } catch {
            try? fm.removeItem(at: workDir)
            state = .error(error.localizedDescription)
        }
    }

    private func downloadFile(from url: URL, to destination: URL) async throws {
        var request = URLRequest(url: url)
        request.setValue("zydock/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw NSError(domain: "zydock.Update", code: http.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "Download failed (HTTP \(http.statusCode))."])
        }

        let expected = response.expectedContentLength
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }

        var received: Int64 = 0
        var buffer = Data()
        buffer.reserveCapacity(65536)

        for try await byte in bytes {
            buffer.append(byte)
            received += 1
            if buffer.count >= 65536 {
                try handle.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
                if expected > 0 {
                    state = .downloading(progress: min(1.0, Double(received) / Double(expected)))
                }
            }
        }
        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
        }
        state = .downloading(progress: 1.0)
    }

    private func runProcess(_ path: String, args: [String]) async -> Bool {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(returning: Self.runProcessSync(path, args: args))
            }
        }
    }

    private nonisolated static func runProcessSync(_ path: String, args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = Pipe()
        p.standardError = Pipe()
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus == 0
        } catch {
            return false
        }
    }

    // MARK: - Semver comparison

    static func isVersion(_ lhs: String, newerThan rhs: String) -> Bool {
        let a = lhs.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        let b = rhs.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        let count = max(a.count, b.count)
        for i in 0..<count {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av != bv { return av > bv }
        }
        return false
    }
}

private struct GitHubRelease: Decodable {
    struct Asset: Decodable {
        let name: String
        let browser_download_url: String
    }
    let tag_name: String
    let body: String?
    let html_url: String
    let assets: [Asset]
}
