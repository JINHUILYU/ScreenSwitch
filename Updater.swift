import AppKit
import CryptoKit
import Foundation

@MainActor
final class Updater: NSObject, ObservableObject, URLSessionDownloadDelegate {
    struct Release: Equatable {
        let tag: String
        let version: String
        let notes: String
        let pageURL: URL
        let zipURL: URL?
        let zipName: String?
        let shaURL: URL?
    }

    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available(Release)
        case downloading(Release, Double?)
        case installing(Release)
        case failed(String, URL)
    }

    static let repo = "JINHUILYU/ScreenSwitch"
    static let releasesURL = URL(string: "https://github.com/JINHUILYU/ScreenSwitch/releases")!
    private static let skipKey = "ScreenSwitch.skippedVersion"
    private static var autoCheckInterval: TimeInterval { 6 * 3600 }

    @Published private(set) var phase: Phase = .idle
    @Published var expandNotes = false

    var onBeforeTerminate: (() -> Void)?

    private var lastAutoCheck: Date?
    private var latestRelease: Release?
    private var activeRelease: Release?
    private var expectedHash: String?
    private var downloadSession: URLSession?
    private var downloadTask: URLSessionDownloadTask?

    var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
    }

    var hasBadge: Bool {
        if case .available = phase { return true }
        return false
    }

    override init() {
        super.init()
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            self?.checkIfNeeded()
        }
    }

    func checkIfNeeded() {
        switch phase {
        case .checking, .downloading, .installing:
            return
        default:
            break
        }
        if let last = lastAutoCheck, Date().timeIntervalSince(last) < Self.autoCheckInterval {
            return
        }
        check(manual: false)
    }

    static func isNewer(remote: String, than local: String) -> Bool {
        func segments(_ raw: String) -> [Int] {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "^[vV]", with: "", options: .regularExpression)
            let core = trimmed.split(separator: "-", maxSplits: 1).first.map(String.init) ?? trimmed
            return core.split(separator: ".").map { Int($0) ?? 0 }
        }
        let r = segments(remote)
        let l = segments(local)
        for i in 0..<max(r.count, l.count) {
            let rv = i < r.count ? r[i] : 0
            let lv = i < l.count ? l[i] : 0
            if rv != lv { return rv > lv }
        }
        return false
    }

    static func parseSHA256(from content: String, fileName: String) -> String? {
        for line in content.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            let parts = trimmed.split(whereSeparator: { $0.isWhitespace || $0 == "*" })
            if parts.count >= 2, String(parts.last!) == fileName {
                let candidate = String(parts.first!).lowercased()
                if candidate.count == 64, candidate.allSatisfy({ $0.isHexDigit }) {
                    return candidate
                }
            }
        }
        return nil
    }

    func check(manual: Bool) {
        switch phase {
        case .downloading, .installing:
            return
        default:
            break
        }

        if !manual {
            lastAutoCheck = Date()
        } else {
            expandNotes = false
            phase = .checking
        }

        guard let apiURL = URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest") else { return }
        var req = URLRequest(url: apiURL)
        req.timeoutInterval = 12
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("ScreenSwitch-macOS/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let curVer = currentVersion
        Task { [weak self] in
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                guard let self = self else { return }
                guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                      let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let tag = json["tag_name"] as? String else {
                    if manual {
                        self.phase = .failed("无法获取 GitHub 最新版本信息。", Self.releasesURL)
                    }
                    return
                }

                let cleanVer = tag.replacingOccurrences(of: "^[vV]", with: "", options: .regularExpression)
                let htmlURL = (json["html_url"] as? String).flatMap(URL.init(string:)) ?? Self.releasesURL
                let rawNotes = ((json["body"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

                var zipURL: URL?
                var zipName: String?
                var shaURL: URL?

                if let assets = json["assets"] as? [[String: Any]] {
                    for asset in assets {
                        guard let name = asset["name"] as? String,
                              let dlStr = asset["browser_download_url"] as? String,
                              let dlURL = URL(string: dlStr) else { continue }
                        if name.hasSuffix("-macOS-universal.zip") || (zipURL == nil && name.hasSuffix(".zip")) {
                            zipURL = dlURL
                            zipName = name
                        } else if name == "SHA256SUMS.txt" {
                            shaURL = dlURL
                        }
                    }
                }

                let release = Release(
                    tag: tag,
                    version: cleanVer,
                    notes: rawNotes,
                    pageURL: htmlURL,
                    zipURL: zipURL,
                    zipName: zipName,
                    shaURL: shaURL
                )
                self.latestRelease = release

                if Self.isNewer(remote: release.version, than: curVer) {
                    let skipped = UserDefaults.standard.string(forKey: Self.skipKey)
                    if manual || skipped != release.version {
                        self.phase = .available(release)
                    }
                } else if manual {
                    self.phase = .upToDate
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        if self?.phase == .upToDate {
                            self?.phase = .idle
                        }
                    }
                }
            } catch {
                if manual {
                    self?.phase = .failed("无法连接 GitHub：\(error.localizedDescription)", Self.releasesURL)
                }
            }
        }
    }

    func dismiss(skipVersion: Bool = false) {
        if skipVersion, case let .available(rel) = phase {
            UserDefaults.standard.set(rel.version, forKey: Self.skipKey)
        }
        expandNotes = false
        phase = .idle
    }

    func cancelDownload() {
        downloadTask?.cancel()
        downloadSession?.invalidateAndCancel()
        downloadTask = nil
        downloadSession = nil
        if let rel = activeRelease {
            phase = .available(rel)
        } else {
            phase = .idle
        }
    }

    func startUpdate(_ release: Release) {
        guard let zipURL = release.zipURL else {
            NSWorkspace.shared.open(release.pageURL)
            return
        }

        let appPath = Bundle.main.bundleURL.path
        let parentDir = (appPath as NSString).deletingLastPathComponent
        if !appPath.hasSuffix(".app") || appPath.hasPrefix("/Volumes/") || !FileManager.default.isWritableFile(atPath: parentDir) {
            phase = .failed("当前目录只读，请先将「屏幕切换」移入「应用程序」文件夹，或前往发布页手动下载。", release.pageURL)
            return
        }

        activeRelease = release
        expectedHash = nil
        phase = .downloading(release, nil)

        Task {
            if let shaURL = release.shaURL, let zipName = release.zipName {
                var req = URLRequest(url: shaURL)
                req.timeoutInterval = 10
                req.cachePolicy = .reloadIgnoringLocalCacheData
                if let (data, resp) = try? await URLSession.shared.data(for: req),
                   let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                   let text = String(data: data, encoding: .utf8) {
                    self.expectedHash = Self.parseSHA256(from: text, fileName: zipName)
                }
            }
            self.beginZipDownload(url: zipURL)
        }
    }

    private func beginZipDownload(url: URL) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForResource = 180
        let session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        downloadSession = session
        let task = session.downloadTask(with: url)
        downloadTask = task
        task.resume()
    }

    // MARK: - URLSessionDownloadDelegate
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let progress: Double? = totalBytesExpectedToWrite > 0
            ? min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
            : nil
        Task { @MainActor [weak self] in
            guard let self = self, let rel = self.activeRelease else { return }
            if case .downloading = self.phase {
                self.phase = .downloading(rel, progress)
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("ScreenSwitchUpdate-\(UUID().uuidString)", isDirectory: true)
        let savedZip = tempRoot.appendingPathComponent("update.zip")
        let extractDir = tempRoot.appendingPathComponent("extracted", isDirectory: true)

        do {
            try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: location, to: savedZip)
        } catch {
            let msg = error.localizedDescription
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.phase = .failed("保存更新包失败：\(msg)", self.activeRelease?.pageURL ?? Self.releasesURL)
            }
            return
        }

        Task { @MainActor [weak self] in
            guard let self = self, let rel = self.activeRelease else { return }
            self.phase = .installing(rel)
            let expected = self.expectedHash
            let pageURL = rel.pageURL

            let result = await Task.detached(priority: .userInitiated) { () -> Result<URL, NSError> in
                // 1. Verify SHA-256 checksum when SHA256SUMS.txt was present
                if let expected = expected, !expected.isEmpty {
                    guard let zipData = try? Data(contentsOf: savedZip) else {
                        return .failure(NSError(domain: "Updater", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法读取下载的更新包。"]))
                    }
                    let actual = SHA256.hash(data: zipData).map { String(format: "%02x", $0) }.joined().lowercased()
                    if actual != expected {
                        return .failure(NSError(domain: "Updater", code: 2, userInfo: [NSLocalizedDescriptionKey: "SHA-256 校验未通过，已取消安装。"]))
                    }
                }

                // 2. Extract archive with /usr/bin/ditto
                let ditto = Process()
                ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                ditto.arguments = ["-x", "-k", savedZip.path, extractDir.path]
                do {
                    try ditto.run()
                    ditto.waitUntilExit()
                } catch {
                    return .failure(NSError(domain: "Updater", code: 3, userInfo: [NSLocalizedDescriptionKey: "调用解压工具失败。"]))
                }
                guard ditto.terminationStatus == 0 else {
                    return .failure(NSError(domain: "Updater", code: 4, userInfo: [NSLocalizedDescriptionKey: "更新压缩包解压失败。"]))
                }

                // 3. Locate extracted .app bundle & verify executable + code signature
                let items = (try? FileManager.default.contentsOfDirectory(at: extractDir, includingPropertiesForKeys: nil)) ?? []
                guard let appBundle = items.first(where: { $0.pathExtension == "app" }),
                      FileManager.default.isExecutableFile(atPath: appBundle.appendingPathComponent("Contents/MacOS/ScreenSwitch").path) else {
                    return .failure(NSError(domain: "Updater", code: 5, userInfo: [NSLocalizedDescriptionKey: "更新包中未找到有效的应用程序。"]))
                }

                let xattr = Process()
                xattr.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
                xattr.arguments = ["-cr", appBundle.path]
                try? xattr.run()
                xattr.waitUntilExit()

                let verify = Process()
                verify.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
                verify.arguments = ["--verify", "--strict", appBundle.path]
                try? verify.run()
                verify.waitUntilExit()
                guard verify.terminationStatus == 0 else {
                    return .failure(NSError(domain: "Updater", code: 6, userInfo: [NSLocalizedDescriptionKey: "更新包签名校验失败。"]))
                }

                return .success(appBundle)
            }.value

            switch result {
            case let .success(newAppURL):
                self.applyAtomicSwapAndRestart(newAppURL: newAppURL, tempRoot: tempRoot, fallbackURL: pageURL)
            case let .failure(err):
                try? FileManager.default.removeItem(at: tempRoot)
                self.phase = .failed(err.localizedDescription, pageURL)
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let nsErr = error as NSError? else { return }
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled { return }
        let desc = nsErr.localizedDescription
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            self.phase = .failed("下载失败：\(desc)", self.activeRelease?.pageURL ?? Self.releasesURL)
        }
    }

    private func applyAtomicSwapAndRestart(newAppURL: URL, tempRoot: URL, fallbackURL: URL) {
        let targetAppPath = Bundle.main.bundleURL.path
        let pid = ProcessInfo.processInfo.processIdentifier
        let scriptURL = tempRoot.appendingPathComponent("swap_and_relaunch.sh")

        let script = """
        #!/bin/zsh
        OLD_PID=\(pid)
        TARGET_APP="\(targetAppPath)"
        NEW_APP="\(newAppURL.path)"
        TEMP_ROOT="\(tempRoot.path)"
        BAK_APP="${TARGET_APP}.updating_bak"

        for i in {1..50}; do
          if ! kill -0 "$OLD_PID" 2>/dev/null; then
            break
          fi
          sleep 0.15
        done

        rm -rf "$BAK_APP"
        if mv "$TARGET_APP" "$BAK_APP" 2>/dev/null; then
          if mv "$NEW_APP" "$TARGET_APP" 2>/dev/null; then
            rm -rf "$BAK_APP"
          else
            mv "$BAK_APP" "$TARGET_APP" 2>/dev/null
          fi
        fi
        /usr/bin/open "$TARGET_APP"
        rm -rf "$TEMP_ROOT"
        """

        do {
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
            proc.arguments = [scriptURL.path]
            try proc.run()
            onBeforeTerminate?()
            NSApp.terminate(nil)
        } catch {
            try? FileManager.default.removeItem(at: tempRoot)
            phase = .failed("启动替换脚本失败：\(error.localizedDescription)", fallbackURL)
        }
    }
}
