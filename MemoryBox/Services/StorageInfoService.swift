import Foundation

struct VolumeStorageInfo: Sendable, Equatable {
    let volumeName: String
    let availableBytes: Int64
    let totalBytes: Int64

    var usedBytes: Int64 {
        max(0, totalBytes - availableBytes)
    }

    var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(usedBytes) / Double(totalBytes)))
    }

    var isLowSpace: Bool {
        availableBytes < 5_000_000_000 || usedFraction > 0.92
    }

    var freeText: String {
        "\(MediaKind.formatFileSize(availableBytes)) frei"
    }

    var summaryText: String {
        "\(MediaKind.formatFileSize(availableBytes)) frei von \(MediaKind.formatFileSize(totalBytes))"
    }
}

enum StorageInfoService {
    static func info(for url: URL?) -> VolumeStorageInfo? {
        guard let url else { return nil }
        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
            .volumeTotalCapacityKey,
        ]
        guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
        let total = Int64(values.volumeTotalCapacity ?? 0)
        let available: Int64 = values.volumeAvailableCapacityForImportantUsage
            ?? Int64(values.volumeAvailableCapacity ?? 0)
        guard total > 0 else { return nil }
        return VolumeStorageInfo(
            volumeName: values.volumeName ?? url.lastPathComponent,
            availableBytes: max(0, available),
            totalBytes: total
        )
    }
}
