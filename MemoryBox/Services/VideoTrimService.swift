import AVFoundation
import Foundation

enum VideoTrimError: LocalizedError {
    case invalidRange
    case exportSessionUnavailable
    case exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidRange:
            return "Ungültiger Schnittbereich gewählt."
        case .exportSessionUnavailable:
            return "Export-Sitzung für dieses Videoformat konnte nicht erstellt werden."
        case .exportFailed(let reason):
            return "Video-Export fehlgeschlagen: \(reason)"
        }
    }
}

enum VideoTrimService {
    /// Losslessly trims a video clip into a sibling copy (`<stem>_clip.<ext>`), preserving capture date.
    static func exportTrimmedCopy(
        sourceURL: URL,
        startSeconds: Double,
        endSeconds: Double,
        captureDate: Date
    ) async throws -> URL {
        guard endSeconds > startSeconds + 0.25 else {
            throw VideoTrimError.invalidRange
        }

        let asset = AVURLAsset(url: sourceURL)
        let preset = AVAssetExportPresetPassthrough
        let session = AVAssetExportSession(asset: asset, presetName: preset)
            ?? AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality)

        guard let exportSession = session else {
            throw VideoTrimError.exportSessionUnavailable
        }

        let ext = sourceURL.pathExtension.lowercased()
        let outputFileType: AVFileType = (ext == "mov") ? .mov : .mp4
        let outputURL = uniqueTrimDestination(for: sourceURL, preferredExtension: ext == "mov" ? "mov" : "mp4")

        let startTime = CMTime(seconds: startSeconds, preferredTimescale: 600)
        let durationTime = CMTime(seconds: endSeconds - startSeconds, preferredTimescale: 600)
        let timeRange = CMTimeRange(start: startTime, duration: durationTime)

        exportSession.outputURL = outputURL
        exportSession.outputFileType = outputFileType
        exportSession.timeRange = timeRange
        exportSession.shouldOptimizeForNetworkUse = true

        try await runExport(session: exportSession)

        try? FileManager.default.setAttributes(
            [.creationDate: captureDate, .modificationDate: captureDate],
            ofItemAtPath: outputURL.path
        )
        return outputURL
    }

    @available(macOS, deprecated: 15.0, message: "Maintains macOS 14.0 deployment compatibility")
    private static func runExport(session: AVAssetExportSession) async throws {
        nonisolated(unsafe) let box = session
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            box.exportAsynchronously {
                switch box.status {
                case .completed:
                    continuation.resume(returning: ())
                case .cancelled:
                    continuation.resume(throwing: CancellationError())
                case .failed:
                    let msg = box.error?.localizedDescription ?? "Unbekannter Export-Fehler"
                    continuation.resume(throwing: VideoTrimError.exportFailed(msg))
                default:
                    continuation.resume(throwing: VideoTrimError.exportFailed("Unerwarteter Status \(box.status.rawValue)"))
                }
            }
        }
    }

    private static func uniqueTrimDestination(for sourceURL: URL, preferredExtension: String) -> URL {
        let dir = sourceURL.deletingLastPathComponent()
        let stem = sourceURL.deletingPathExtension().lastPathComponent
        let fm = FileManager.default

        let first = dir.appendingPathComponent("\(stem)_clip.\(preferredExtension)", isDirectory: false)
        if !fm.fileExists(atPath: first.path) {
            return first
        }

        var idx = 2
        while true {
            let candidate = dir.appendingPathComponent("\(stem)_clip_\(idx).\(preferredExtension)", isDirectory: false)
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
            idx += 1
        }
    }
}
