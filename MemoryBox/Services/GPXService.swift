import CoreLocation
import Foundation

enum GPXService {
    /// Parses a standard `.gpx` file (Komoot, Strava, Apple Watch, Garmin, Outdooractive) into a compact `GPXTrackRecord`.
    nonisolated static func parseGPX(at url: URL) throws -> GPXTrackRecord {
        let data = try Data(contentsOf: url)
        let delegate = GPXParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            throw parser.parserError ?? NSError(
                domain: "MemoryBox.GPX",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "GPX-Datei konnte nicht gelesen werden."]
            )
        }

        let rawPoints = delegate.points
        guard !rawPoints.isEmpty else {
            throw NSError(
                domain: "MemoryBox.GPX",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Die GPX-Datei enthält keine gültigen Track-Punkte."]
            )
        }

        var distanceMeters: Double = 0
        var elevationGain: Double = 0
        var prevElevation: Double?

        for idx in rawPoints.indices {
            if idx > 0 {
                let a = CLLocation(latitude: rawPoints[idx - 1].latitude, longitude: rawPoints[idx - 1].longitude)
                let b = CLLocation(latitude: rawPoints[idx].latitude, longitude: rawPoints[idx].longitude)
                distanceMeters += a.distance(from: b)
            }
            if let ele = rawPoints[idx].elevation {
                if let prev = prevElevation {
                    let delta = ele - prev
                    if delta > 0.8 {
                        elevationGain += delta
                    }
                }
                prevElevation = ele
            }
        }

        let timestamps = rawPoints.compactMap(\.timestamp).sorted()
        let compactPoints = decimatePoints(rawPoints, maxPoints: 650)

        let fallbackName = url.deletingPathExtension().lastPathComponent
        let trackName = delegate.trackName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = (trackName?.isEmpty == false) ? trackName! : fallbackName

        return GPXTrackRecord(
            name: finalName,
            sourceFilename: url.lastPathComponent,
            distanceMeters: distanceMeters,
            elevationGainMeters: elevationGain,
            startDate: timestamps.first,
            endDate: timestamps.last,
            points: compactPoints
        )
    }

    /// Matches a media capture timestamp against all imported GPX tracks using linear interpolation.
    nonisolated static func matchCoordinate(
        for captureDate: Date,
        in tracks: [GPXTrackRecord],
        maxDeltaSeconds: TimeInterval = 900
    ) -> (latitude: Double, longitude: Double, elevation: Double?)? {
        var bestMatch: (delta: TimeInterval, lat: Double, lon: Double, ele: Double?)?

        for track in tracks {
            let timed = track.points.filter { $0.timestamp != nil }
                .sorted { ($0.timestamp ?? .distantPast) < ($1.timestamp ?? .distantPast) }
            guard !timed.isEmpty else { continue }

            // Check bracketing points for smooth linear interpolation
            if let firstTime = timed.first?.timestamp,
               let lastTime = timed.last?.timestamp,
               captureDate >= firstTime,
               captureDate <= lastTime
            {
                var low = 0
                var high = timed.count - 1
                while low + 1 < high {
                    let mid = (low + high) / 2
                    if (timed[mid].timestamp ?? .distantPast) <= captureDate {
                        low = mid
                    } else {
                        high = mid
                    }
                }
                let p1 = timed[low]
                let p2 = timed[high]
                if let t1 = p1.timestamp, let t2 = p2.timestamp {
                    let span = t2.timeIntervalSince(t1)
                    if span <= maxDeltaSeconds * 2 {
                        let ratio = span > 0.01 ? min(1, max(0, captureDate.timeIntervalSince(t1) / span)) : 0
                        let lat = p1.latitude + (p2.latitude - p1.latitude) * ratio
                        let lon = p1.longitude + (p2.longitude - p1.longitude) * ratio
                        let ele: Double? = if let e1 = p1.elevation, let e2 = p2.elevation {
                            e1 + (e2 - e1) * ratio
                        } else {
                            p1.elevation ?? p2.elevation
                        }
                        let delta = min(abs(captureDate.timeIntervalSince(t1)), abs(t2.timeIntervalSince(captureDate)))
                        if bestMatch == nil || delta < bestMatch!.delta {
                            bestMatch = (delta, lat, lon, ele)
                        }
                        continue
                    }
                }
            }

            // Nearest boundary snap within tolerance
            for point in [timed.first, timed.last].compactMap({ $0 }) {
                guard let t = point.timestamp else { continue }
                let delta = abs(captureDate.timeIntervalSince(t))
                if delta <= maxDeltaSeconds, bestMatch == nil || delta < bestMatch!.delta {
                    bestMatch = (delta, point.latitude, point.longitude, point.elevation)
                }
            }
        }

        guard let bestMatch else { return nil }
        return (bestMatch.lat, bestMatch.lon, bestMatch.ele)
    }

    private nonisolated static func decimatePoints(_ points: [GPXTrackPoint], maxPoints: Int) -> [GPXTrackPoint] {
        guard points.count > maxPoints, maxPoints > 2 else { return points }
        var result: [GPXTrackPoint] = []
        result.reserveCapacity(maxPoints)
        let step = Double(points.count - 1) / Double(maxPoints - 1)
        for i in 0..<maxPoints {
            let idx = min(points.count - 1, Int((Double(i) * step).rounded()))
            result.append(points[idx])
        }
        return result
    }
}

private final class GPXParserDelegate: NSObject, XMLParserDelegate {
    var trackName: String?
    var points: [GPXTrackPoint] = []

    private var insideTrack = false
    private var currentLat: Double?
    private var currentLon: Double?
    private var currentEle: Double?
    private var currentTime: Date?
    private var currentElement = ""
    private var textBuffer = ""

    private let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private let isoStandard: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String]
    ) {
        let lower = elementName.lowercased()
        currentElement = lower
        textBuffer = ""

        if lower == "trk" || lower == "rte" {
            insideTrack = true
        } else if lower == "trkpt" || lower == "rtept" {
            if let latStr = attributeDict["lat"], let lonStr = attributeDict["lon"],
               let lat = Double(latStr), let lon = Double(lonStr),
               abs(lat) > 0.0001 || abs(lon) > 0.0001
            {
                currentLat = lat
                currentLon = lon
                currentEle = nil
                currentTime = nil
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        textBuffer += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let lower = elementName.lowercased()
        let trimmed = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)

        if lower == "name", insideTrack, trackName == nil, !trimmed.isEmpty {
            trackName = trimmed
        } else if lower == "ele", currentLat != nil {
            currentEle = Double(trimmed)
        } else if lower == "time", currentLat != nil {
            currentTime = isoFractional.date(from: trimmed) ?? isoStandard.date(from: trimmed)
        } else if lower == "trkpt" || lower == "rtept" {
            if let lat = currentLat, let lon = currentLon {
                points.append(GPXTrackPoint(latitude: lat, longitude: lon, elevation: currentEle, timestamp: currentTime))
            }
            currentLat = nil
            currentLon = nil
            currentEle = nil
            currentTime = nil
        } else if lower == "trk" || lower == "rte" {
            insideTrack = false
        }

        textBuffer = ""
        currentElement = ""
    }
}
