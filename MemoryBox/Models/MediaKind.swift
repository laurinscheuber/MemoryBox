import Foundation
import UniformTypeIdentifiers

enum MediaKind: String, Codable, Sendable, Hashable {
    case photo
    case video

    static let photoExtensions: Set<String> = [
        "jpg", "jpeg", "heic", "heif", "png", "tif", "tiff",
        "nef", "nrw", "dng", "cr2", "cr3", "arw", "raf", "orf", "rw2"
    ]

    static let rawPhotoExtensions: Set<String> = [
        "nef", "nrw", "dng", "cr2", "cr3", "arw", "raf", "orf", "rw2"
    ]

    static let videoExtensions: Set<String> = [
        "mp4", "mov", "m4v", "mts", "avi"
    ]

    /// Extensions explicitly ignored during camera/volume scans (DJI proxies, subtitles, sidecars).
    static let ignoredExtensions: Set<String> = [
        "lrf", "srt", "thm", "xmp", "aae", "json", "txt", "ini", "db", "ds_store"
    ]

    static func detect(from filename: String, uti: String? = nil) -> MediaKind? {
        guard !filename.isEmpty, !filename.hasPrefix(".") else { return nil }
        let ext = (filename as NSString).pathExtension.lowercased()
        if ignoredExtensions.contains(ext) {
            return nil
        }
        if photoExtensions.contains(ext) {
            return .photo
        }
        if videoExtensions.contains(ext) {
            return .video
        }
        if let uti, let type = UTType(uti) {
            if type.conforms(to: .movie) || type.conforms(to: .video) {
                return .video
            }
            if type.conforms(to: .image) {
                return .photo
            }
        }
        return nil
    }

    static func isRawPhoto(filename: String) -> Bool {
        let ext = (filename as NSString).pathExtension.lowercased()
        return rawPhotoExtensions.contains(ext)
    }

    static func rawFormatBadge(filename: String) -> String? {
        let ext = (filename as NSString).pathExtension.lowercased()
        guard rawPhotoExtensions.contains(ext) else { return nil }
        return ext.uppercased()
    }

    static func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let totalSeconds = Int(seconds.rounded())
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let secs = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    static func formatFileSize(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        return formatter.string(fromByteCount: bytes)
    }
}
