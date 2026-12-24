import AVFoundation
import Foundation
import ImageIO

enum DateFormatters {
    private static let lock = NSLock()

    private static let dayFolderFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let keyTimestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter
    }()

    private static let exifDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter
    }()

    private static let exifDateWithOffsetFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ssXXXXX"
        return formatter
    }()

    private static let swissDayHeaderFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "de_CH")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "EEEE, d. MMMM yyyy"
        return formatter
    }()

    private static let swissDateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "de_CH")
        formatter.timeZone = TimeZone.current
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private static let swissTimeOnlyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "de_CH")
        formatter.timeZone = TimeZone.current
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    static func dayKey(from date: Date) -> String {
        lock.withLock {
            dayFolderFormatter.string(from: date)
        }
    }

    static func date(fromDayKey dayKey: String) -> Date? {
        lock.withLock {
            dayFolderFormatter.date(from: dayKey)
        }
    }

    static func keyTimestampString(from date: Date) -> String {
        lock.withLock {
            keyTimestampFormatter.string(from: date)
        }
    }

    static func exifDateString(from date: Date) -> String {
        lock.withLock {
            exifDateFormatter.string(from: date)
        }
    }

    static func iso8601DateString(from date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone.current
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    static func parseExifDate(_ raw: String, offset: String? = nil) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("0000:00:00") else { return nil }
        return lock.withLock {
            if let offset = offset?.trimmingCharacters(in: .whitespacesAndNewlines), !offset.isEmpty {
                if let parsed = exifDateWithOffsetFormatter.date(from: "\(trimmed)\(offset)") {
                    return parsed
                }
            }
            return exifDateFormatter.date(from: trimmed)
        }
    }

    static func swissDayHeader(fromDayKey dayKey: String) -> String {
        guard let date = date(fromDayKey: dayKey) else {
            return dayKey
        }
        return lock.withLock {
            swissDayHeaderFormatter.string(from: date)
        }
    }

    static func swissDateTime(from date: Date) -> String {
        lock.withLock {
            swissDateTimeFormatter.string(from: date)
        }
    }

    static func swissTimeOnly(from date: Date) -> String {
        lock.withLock {
            swissTimeOnlyFormatter.string(from: date)
        }
    }
}

enum MetadataService {
    /// Extracts EXIF/QuickTime metadata asynchronously without decoding full image pixels.
    static func extractMetadata(for url: URL, kind: MediaKind) async -> MediaExifInfo {
        switch kind {
        case .photo:
            return extractPhotoMetadata(for: url)
        case .video:
            return await extractVideoMetadata(for: url)
        }
    }

    static func extractPhotoMetadata(for url: URL) -> MediaExifInfo {
        var info = MediaExifInfo()
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else {
            info.captureDate = fallbackFileDate(for: url)
            return info
        }

        if let width = props[kCGImagePropertyPixelWidth] as? Int {
            info.width = width
        }
        if let height = props[kCGImagePropertyPixelHeight] as? Int {
            info.height = height
        }

        if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            info.cameraMake = cleanString(tiff[kCGImagePropertyTIFFMake] as? String)
            info.cameraModel = cleanString(tiff[kCGImagePropertyTIFFModel] as? String)
            if info.captureDate == nil, let dateStr = tiff[kCGImagePropertyTIFFDateTime] as? String {
                info.captureDate = DateFormatters.parseExifDate(dateStr)
            }
        }

        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            let offsetOriginal = exif[kCGImagePropertyExifOffsetTimeOriginal] as? String
            if let dateStr = exif[kCGImagePropertyExifDateTimeOriginal] as? String,
               let parsed = DateFormatters.parseExifDate(dateStr, offset: offsetOriginal)
            {
                info.captureDate = parsed
            } else if let dateStr = exif[kCGImagePropertyExifDateTimeDigitized] as? String,
                      let parsed = DateFormatters.parseExifDate(dateStr, offset: offsetOriginal)
            {
                info.captureDate = parsed
            }

            info.lensModel = cleanString(exif[kCGImagePropertyExifLensModel] as? String)

            if let focalLength = numberValue(exif[kCGImagePropertyExifFocalLength]) {
                info.focalLength = formatFocalLength(focalLength)
            }
            if let fNumber = numberValue(exif[kCGImagePropertyExifFNumber]) {
                info.aperture = formatAperture(fNumber)
            }
            if let exposure = numberValue(exif[kCGImagePropertyExifExposureTime]) {
                info.shutterSpeed = formatShutterSpeed(exposure)
            }
            if let isoList = exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber], let first = isoList.first {
                info.iso = first.intValue
            }
            if info.width == nil, let w = exif[kCGImagePropertyExifPixelXDimension] as? Int {
                info.width = w
            }
            if info.height == nil, let h = exif[kCGImagePropertyExifPixelYDimension] as? Int {
                info.height = h
            }
        }

        if let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any] {
            if let lat = numberValue(gps[kCGImagePropertyGPSLatitude]),
               let lon = numberValue(gps[kCGImagePropertyGPSLongitude])
            {
                let latRef = (gps[kCGImagePropertyGPSLatitudeRef] as? String)?.uppercased() ?? "N"
                let lonRef = (gps[kCGImagePropertyGPSLongitudeRef] as? String)?.uppercased() ?? "E"
                let signedLat = latRef == "S" ? -abs(lat) : abs(lat)
                let signedLon = lonRef == "W" ? -abs(lon) : abs(lon)
                if abs(signedLat) > 0.0001 || abs(signedLon) > 0.0001 {
                    info.latitude = signedLat
                    info.longitude = signedLon
                }
            }
        }

        if info.captureDate == nil {
            info.captureDate = parseDJIFilenameDate(url.lastPathComponent) ?? fallbackFileDate(for: url)
        }

        info.displayCameraName = normalizeCameraName(
            make: info.cameraMake,
            model: info.cameraModel,
            filename: url.lastPathComponent
        )
        return info
    }

    static func extractVideoMetadata(for url: URL) async -> MediaExifInfo {
        var info = MediaExifInfo()
        let asset = AVURLAsset(url: url)

        if let duration = try? await asset.load(.duration) {
            let seconds = CMTimeGetSeconds(duration)
            if seconds.isFinite, seconds > 0 {
                info.duration = seconds
            }
        }

        if let creationItem = try? await asset.load(.creationDate),
           let dateValue = try? await creationItem.load(.dateValue)
        {
            info.captureDate = dateValue
        }

        if let tracks = try? await asset.loadTracks(withMediaType: .video), let videoTrack = tracks.first {
            if let naturalSize = try? await videoTrack.load(.naturalSize),
               let transform = try? await videoTrack.load(.preferredTransform)
            {
                let transformed = naturalSize.applying(transform)
                info.width = Int(abs(transformed.width).rounded())
                info.height = Int(abs(transformed.height).rounded())
            }
        }

        var metadataItems: [AVMetadataItem] = []
        if let common = try? await asset.load(.commonMetadata) {
            metadataItems.append(contentsOf: common)
        }
        if let formats = try? await asset.load(.availableMetadataFormats) {
            for format in formats {
                if let items = try? await asset.loadMetadata(for: format) {
                    metadataItems.append(contentsOf: items)
                }
            }
        }

        for item in metadataItems {
            let keyString = (item.identifier?.rawValue ?? item.commonKey?.rawValue ?? "").lowercased()
            if keyString.contains("make") && info.cameraMake == nil {
                if let str = try? await item.load(.stringValue) {
                    info.cameraMake = cleanString(str)
                }
            } else if keyString.contains("model") && info.cameraModel == nil {
                if let str = try? await item.load(.stringValue) {
                    info.cameraModel = cleanString(str)
                }
            } else if (keyString.contains("encoder") || keyString.contains("software")) && info.cameraModel == nil {
                if let str = try? await item.load(.stringValue) {
                    let cleaned = cleanString(str)
                    if let cleaned, cleaned.lowercased().contains("dji") || cleaned.lowercased().contains("osmo") || cleaned.lowercased().contains("nikon") {
                        info.cameraModel = cleaned
                    }
                }
            } else if (keyString.contains("location") || keyString.contains("xyz") || item.identifier == .quickTimeMetadataLocationISO6709 || item.identifier == .quickTimeUserDataLocationISO6709) && info.latitude == nil {
                if let iso6709 = try? await item.load(.stringValue),
                   let coords = parseISO6709Location(iso6709),
                   abs(coords.lat) > 0.0001 || abs(coords.lon) > 0.0001
                {
                    info.latitude = coords.lat
                    info.longitude = coords.lon
                }
            }
        }

        if info.captureDate == nil {
            info.captureDate = parseDJIFilenameDate(url.lastPathComponent) ?? fallbackFileDate(for: url)
        }

        info.displayCameraName = normalizeCameraName(
            make: info.cameraMake,
            model: info.cameraModel,
            filename: url.lastPathComponent
        )
        return info
    }

    /// Normalizes common Nikon / DJI camera strings into clean display badges.
    static func normalizeCameraName(make: String?, model: String?, filename: String? = nil) -> String? {
        let rawModel = cleanString(model)
        let rawMake = cleanString(make)

        if let rawModel {
            let lower = rawModel.lowercased()
            if lower == "nikon z fc" || lower == "z fc" {
                return "Nikon Z fc"
            }
            if lower.hasPrefix("nikon ") {
                let suffix = rawModel.dropFirst(6).trimmingCharacters(in: .whitespaces)
                return "Nikon \(suffix)"
            }
            if lower.contains("osmo action 5 pro") || lower == "ac004" {
                return "Osmo Action 5 Pro"
            }
            if lower.contains("osmo action") {
                return rawModel.replacingOccurrences(of: "DJI ", with: "", options: .caseInsensitive)
            }
            if let rawMake, !rawModel.lowercased().contains(rawMake.lowercased()) {
                let shortMake = rawMake
                    .replacingOccurrences(of: " CORPORATION", with: "", options: .caseInsensitive)
                    .replacingOccurrences(of: " Inc.", with: "", options: .caseInsensitive)
                    .trimmingCharacters(in: .whitespaces)
                if shortMake.lowercased() == "nikon" {
                    return "Nikon \(rawModel)"
                }
                if shortMake.lowercased() == "dji" {
                    return rawModel
                }
                return "\(shortMake) \(rawModel)"
            }
            return rawModel
        }

        if let rawMake {
            let lower = rawMake.lowercased()
            if lower.contains("dji") {
                return "DJI Kamera"
            }
            if lower.contains("nikon") {
                return "Nikon Kamera"
            }
            return rawMake
        }

        if let filename {
            let upper = filename.uppercased()
            if upper.hasPrefix("DJI_") {
                return "DJI Osmo Action"
            }
        }

        return nil
    }

    static func fallbackFileDate(for url: URL) -> Date? {
        let keys: Set<URLResourceKey> = [.creationDateKey, .contentModificationDateKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
        return values.creationDate ?? values.contentModificationDate
    }

    /// Parses timestamps embedded in DJI filenames such as `DJI_20261223143512_0001_D.MP4`.
    static func parseDJIFilenameDate(_ filename: String) -> Date? {
        let pattern = #"DJI_(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: filename, range: NSRange(filename.startIndex..., in: filename)),
              match.numberOfRanges == 7
        else {
            return nil
        }

        func component(_ idx: Int) -> Int? {
            guard let range = Range(match.range(at: idx), in: filename) else { return nil }
            return Int(filename[range])
        }

        guard let year = component(1), let month = component(2), let day = component(3),
              let hour = component(4), let minute = component(5), let second = component(6)
        else { return nil }

        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = TimeZone.current
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = second
        return comps.date
    }

    /// Parses day keys from folder names formatted as `YYYY-MM-DD`.
    static func parseDayKeyFromPath(relativePath: String) -> String? {
        let components = relativePath.split(separator: "/")
        for comp in components {
            let text = String(comp)
            if text.count == 10, DateFormatters.date(fromDayKey: text) != nil {
                return text
            }
        }
        return nil
    }

    private static func cleanString(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func numberValue(_ value: Any?) -> Double? {
        if let num = value as? NSNumber {
            return num.doubleValue
        }
        if let dbl = value as? Double {
            return dbl
        }
        return nil
    }

    private static func formatFocalLength(_ mm: Double) -> String {
        if abs(mm.rounded() - mm) < 0.05 {
            return "\(Int(mm.rounded())) mm"
        }
        return String(format: "%.1f mm", mm)
    }

    private static func formatAperture(_ fNumber: Double) -> String {
        if abs(fNumber.rounded() - fNumber) < 0.05 {
            return "f/\(Int(fNumber.rounded()))"
        }
        return String(format: "f/%.1f", fNumber)
    }

    private static func formatShutterSpeed(_ seconds: Double) -> String {
        guard seconds > 0 else { return "" }
        if seconds >= 1.0 {
            if abs(seconds.rounded() - seconds) < 0.05 {
                return "\(Int(seconds.rounded())) s"
            }
            return String(format: "%.1f s", seconds)
        }
        let denominator = Int((1.0 / seconds).rounded())
        return "1/\(max(1, denominator)) s"
    }

    private static func parseISO6709Location(_ text: String) -> (lat: Double, lon: Double)? {
        let pattern = #"([+-]\d+(?:\.\d+)?)([+-]\d+(?:\.\d+)?)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let latRange = Range(match.range(at: 1), in: text),
              let lonRange = Range(match.range(at: 2), in: text),
              let lat = Double(text[latRange]),
              let lon = Double(text[lonRange])
        else { return nil }
        return (lat, lon)
    }
}
