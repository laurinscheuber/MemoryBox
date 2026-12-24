import AppKit
import Foundation
import Observation

struct AppReleaseInfo: Identifiable, Sendable, Equatable {
    var id: String { tagName }
    let tagName: String
    let version: String
    let title: String
    let notes: String
    let htmlURL: URL
    let zipDownloadURL: URL?
    let assetSize: Int64?
    let publishedAt: Date?
}

enum UpdateState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(currentVersion: String)
    case updateAvailable(AppReleaseInfo)
    case downloading(release: AppReleaseInfo)
    case installing(release: AppReleaseInfo)
    case error(String)
}

struct SemanticVersion: Comparable, Sendable {
    let major: Int
    let minor: Int
    let patch: Int

    init?(_ raw: String) {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^v", with: "", options: .regularExpression)
            .split(separator: "-", maxSplits: 1)
            .first
            .map(String.init) ?? ""

        let parts = cleaned.split(separator: ".").compactMap { Int($0) }
        guard !parts.isEmpty else { return nil }
        self.major = parts[0]
        self.minor = parts.count > 1 ? parts[1] : 0
        self.patch = parts.count > 2 ? parts[2] : 0
    }

    static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

private struct GitHubReleasePayload: Decodable {
    struct Asset: Decodable {
        let name: String
        let size: Int64
        let browserDownloadURL: String

        enum CodingKeys: String, CodingKey {
            case name
            case size
            case browserDownloadURL = "browser_download_url"
        }
    }

    let tagName: String
    let name: String?
    let body: String?
    let htmlURL: String
    let publishedAt: String?
    let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case publishedAt = "published_at"
        case assets
    }
}

@MainActor
@Observable
final class UpdateService {
    nonisolated static let repoOwner = "laurinscheuber"
    nonisolated static let repoName = "MemoryBox"

    private(set) var state: UpdateState = .idle
    private(set) var availableUpdate: AppReleaseInfo?
    var showingUpdateSheet: Bool = false

    private var hasCheckedOnLaunch = false
    private var checkTask: Task<Void, Never>?

    var currentVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.1.0"
    }

    var releasesPageURL: URL {
        URL(string: "https://github.com/\(Self.repoOwner)/\(Self.repoName)/releases")!
    }

    func checkOnLaunchIfNeeded() {
        guard !hasCheckedOnLaunch else { return }
        hasCheckedOnLaunch = true
        checkForUpdates(silent: true)
    }

    func checkForUpdatesInteractively() {
        showingUpdateSheet = true
        checkForUpdates(silent: false)
    }

    func checkForUpdates(silent: Bool) {
        checkTask?.cancel()
        if !silent {
            state = .checking
        }

        let currentVer = currentVersion
        checkTask = Task { [weak self] in
            guard let self else { return }
            do {
                let latest = try await Self.fetchLatestRelease(currentVersion: currentVer)
                guard !Task.isCancelled else { return }

                let isNewer: Bool
                if let latestSemVer = SemanticVersion(latest.version),
                   let currentSemVer = SemanticVersion(currentVer)
                {
                    isNewer = latestSemVer > currentSemVer
                } else {
                    isNewer = latest.version != currentVer
                }

                if isNewer {
                    self.availableUpdate = latest
                    self.state = .updateAvailable(latest)
                } else {
                    self.availableUpdate = nil
                    if !silent {
                        self.state = .upToDate(currentVersion: currentVer)
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                if !silent {
                    self.state = .error("Update-Prüfung fehlgeschlagen: \(error.localizedDescription)")
                }
            }
        }
    }

    func installUpdate(_ release: AppReleaseInfo) {
        guard let zipURL = release.zipDownloadURL else {
            NSWorkspace.shared.open(release.htmlURL)
            return
        }

        state = .downloading(release: release)

        Task { [weak self] in
            guard let self else { return }
            do {
                let (tempZipURL, response) = try await URLSession.shared.download(from: zipURL)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    throw NSError(
                        domain: "MemoryBox.Update",
                        code: http.statusCode,
                        userInfo: [NSLocalizedDescriptionKey: "Download fehlgeschlagen (HTTP \(http.statusCode))."]
                    )
                }

                self.state = .installing(release: release)

                let stagingDir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("MemoryBoxUpdate-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)

                let stagedZip = stagingDir.appendingPathComponent("MemoryBox.zip")
                try FileManager.default.moveItem(at: tempZipURL, to: stagedZip)

                try await Self.extractZip(zipURL: stagedZip, to: stagingDir)

                let extractedAppURL = stagingDir.appendingPathComponent("MemoryBox.app", isDirectory: true)
                let binaryURL = extractedAppURL.appendingPathComponent("Contents/MacOS/MemoryBox")
                guard FileManager.default.fileExists(atPath: binaryURL.path) else {
                    throw NSError(
                        domain: "MemoryBox.Update",
                        code: 2,
                        userInfo: [NSLocalizedDescriptionKey: "Entpacktes Archiv enthält keine gültige MemoryBox.app."]
                    )
                }

                let destinationAppURL = Self.resolveInstallDestination()
                let parentDir = destinationAppURL.deletingLastPathComponent()

                guard FileManager.default.isWritableFile(atPath: parentDir.path) else {
                    // Fallback: reveal extracted app in Finder so the user can drag it into /Applications
                    NSWorkspace.shared.activateFileViewerSelecting([extractedAppURL])
                    self.state = .error("Kein Schreibzugriff auf «\(parentDir.path)». Die neue MemoryBox.app wurde im Finder geöffnet — ziehe sie bitte manuell in «Programme».")
                    return
                }

                try Self.launchSelfReplaceAndRelaunch(
                    extractedAppURL: extractedAppURL,
                    destinationAppURL: destinationAppURL,
                    stagingDir: stagingDir
                )

                // Dismiss modal sheets first — AppKit blocks NSApplication.terminate(nil) while a sheet is open
                self.showingUpdateSheet = false
                for window in NSApplication.shared.windows {
                    for sheet in window.sheets {
                        window.endSheet(sheet)
                    }
                }
                NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: NSApplication.shared)
                UserDefaults.standard.synchronize()

                NSApplication.shared.terminate(nil)
                // Guaranteed exit fallback in case AppKit still defers termination during sheet dismissal
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(450))
                    exit(0)
                }
            } catch {
                self.state = .error("Update konnte nicht installiert werden: \(error.localizedDescription)")
            }
        }
    }

    func openReleaseInBrowser(_ release: AppReleaseInfo? = nil) {
        NSWorkspace.shared.open(release?.htmlURL ?? releasesPageURL)
    }

    // MARK: - Helpers

    private nonisolated static func fetchLatestRelease(currentVersion: String) async throws -> AppReleaseInfo {
        let url = URL(string: "https://api.github.com/repos/\(repoOwner)/\(repoName)/releases/latest")!
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("MemoryBox/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(
                domain: "MemoryBox.Update",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "GitHub API antwortete mit Status \(http.statusCode)."]
            )
        }

        let payload = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
        let htmlURL = URL(string: payload.htmlURL)
            ?? URL(string: "https://github.com/\(repoOwner)/\(repoName)/releases")!

        let zipAsset = payload.assets.first {
            $0.name.hasPrefix("MemoryBox-") && $0.name.lowercased().hasSuffix(".zip")
        } ?? payload.assets.first {
            $0.name.lowercased().hasSuffix(".zip")
        }

        let isoFormatter = ISO8601DateFormatter()
        let publishedDate = payload.publishedAt.flatMap { isoFormatter.date(from: $0) }
        let version = payload.tagName.hasPrefix("v") ? String(payload.tagName.dropFirst()) : payload.tagName

        return AppReleaseInfo(
            tagName: payload.tagName,
            version: version,
            title: payload.name ?? "MemoryBox \(payload.tagName)",
            notes: payload.body ?? "",
            htmlURL: htmlURL,
            zipDownloadURL: zipAsset.flatMap { URL(string: $0.browserDownloadURL) },
            assetSize: zipAsset?.size,
            publishedAt: publishedDate
        )
    }

    private nonisolated static func extractZip(zipURL: URL, to destinationDir: URL) async throws {
        try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = ["-x", "-k", zipURL.path, destinationDir.path]
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw NSError(
                    domain: "MemoryBox.Update",
                    code: Int(process.terminationStatus),
                    userInfo: [NSLocalizedDescriptionKey: "Entpacken mit ditto fehlgeschlagen (Exit-Code \(process.terminationStatus))."]
                )
            }
        }.value
    }

    private nonisolated static func resolveInstallDestination() -> URL {
        let currentBundle = Bundle.main.bundleURL.standardizedFileURL
        let path = currentBundle.path
        let isTranslocatedOrReadOnlyMount = path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/")
        if currentBundle.pathExtension == "app" && !isTranslocatedOrReadOnlyMount {
            let parent = currentBundle.deletingLastPathComponent()
            if FileManager.default.isWritableFile(atPath: parent.path) {
                return currentBundle
            }
        }
        return URL(fileURLWithPath: "/Applications/MemoryBox.app", isDirectory: true)
    }

    private nonisolated static func launchSelfReplaceAndRelaunch(
        extractedAppURL: URL,
        destinationAppURL: URL,
        stagingDir: URL
    ) throws {
        let pid = ProcessInfo.processInfo.processIdentifier
        let backupPath = destinationAppURL.path + ".backup-\(UUID().uuidString)"

        // Detached shell script ensures old instance exits cleanly (with SIGTERM/SIGKILL fallback),
        // atomically swaps the bundle, clears quarantine, and opens a single fresh instance.
        let script = """
        PID="$1"
        SRC="$2"
        DST="$3"
        BAK="$4"
        STAGE="$5"

        # 1. Wait up to 4s for graceful shutdown
        i=0
        while kill -0 "$PID" 2>/dev/null && [ $i -lt 40 ]; do
          sleep 0.1
          i=$((i + 1))
        done

        # 2. If still running (e.g. sheet deferred quit), terminate cleanly
        if kill -0 "$PID" 2>/dev/null; then
          kill -TERM "$PID" 2>/dev/null || true
          j=0
          while kill -0 "$PID" 2>/dev/null && [ $j -lt 20 ]; do
            sleep 0.1
            j=$((j + 1))
          done
        fi

        # 3. Last resort so no ghost old version remains in the Dock
        if kill -0 "$PID" 2>/dev/null; then
          kill -KILL "$PID" 2>/dev/null || true
          sleep 0.2
        fi

        if [ -d "$DST" ]; then
          mv "$DST" "$BAK" || exit 1
        fi

        if mv "$SRC" "$DST"; then
          rm -rf "$BAK"
          xattr -dr com.apple.quarantine "$DST" 2>/dev/null || true
          open "$DST"
        else
          if [ -d "$BAK" ]; then
            mv "$BAK" "$DST"
          fi
        fi

        rm -rf "$STAGE"
        """

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "memorybox-updater", "\(pid)", extractedAppURL.path, destinationAppURL.path, backupPath, stagingDir.path]
        try process.run()
    }
}
