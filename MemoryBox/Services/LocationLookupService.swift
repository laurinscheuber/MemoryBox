import CoreLocation
import Foundation
import MapKit

struct PlaceSearchResult: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let latitude: Double
    let longitude: Double

    var displayName: String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let s = subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return t }
        if s.localizedCaseInsensitiveContains(t) { return s }
        return "\(t), \(s)"
    }
}

enum LocationLookupService {
    /// Reverse-geocodes GPS coordinates into a clean Swiss-German place string (e.g. «Kapstadt, Südafrika»).
    static func lookupPlaceName(latitude: Double, longitude: Double) async -> String? {
        let location = CLLocation(latitude: latitude, longitude: longitude)
        let locale = Locale(identifier: "de_CH")
        return await reverseGeocode(location: location, locale: locale)
    }

    /// Forward-searches places, landmarks, or cities using MapKit's native local search.
    @MainActor
    static func searchPlaces(_ query: String, limit: Int = 6) async -> [PlaceSearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = trimmed
        request.resultTypes = [.address, .pointOfInterest]

        do {
            let response = try await MKLocalSearch(request: request).start()
            var seen = Set<String>()
            var results: [PlaceSearchResult] = []

            for mapItem in response.mapItems {
                let coord = mapItem.placemark.coordinate
                guard abs(coord.latitude) > 0.0001 || abs(coord.longitude) > 0.0001 else { continue }

                let title = mapItem.name?.trimmingCharacters(in: .whitespacesAndNewlines)
                    ?? mapItem.placemark.locality
                    ?? trimmed

                var subtitleParts: [String] = []
                if let locality = mapItem.placemark.locality,
                   !locality.isEmpty,
                   locality.caseInsensitiveCompare(title) != .orderedSame
                {
                    subtitleParts.append(locality)
                }
                if let area = mapItem.placemark.administrativeArea,
                   !area.isEmpty,
                   area.caseInsensitiveCompare(title) != .orderedSame,
                   !subtitleParts.contains(where: { $0.caseInsensitiveCompare(area) == .orderedSame })
                {
                    subtitleParts.append(area)
                }
                if let country = mapItem.placemark.country,
                   !country.isEmpty,
                   country.caseInsensitiveCompare(title) != .orderedSame,
                   !subtitleParts.contains(where: { $0.caseInsensitiveCompare(country) == .orderedSame })
                {
                    subtitleParts.append(country)
                }

                let subtitle = subtitleParts.joined(separator: ", ")
                let dedupeKey = String(format: "%@|%.3f|%.3f", title.lowercased(), coord.latitude, coord.longitude)
                guard seen.insert(dedupeKey).inserted else { continue }

                results.append(
                    PlaceSearchResult(
                        id: dedupeKey,
                        title: title,
                        subtitle: subtitle,
                        latitude: coord.latitude,
                        longitude: coord.longitude
                    )
                )
                if results.count >= limit { break }
            }

            if !results.isEmpty {
                return results
            }
        } catch {
            // Fall through to address geocoder fallback below
        }

        if let fallback = await fallbackForwardGeocode(query: trimmed) {
            return [fallback]
        }
        return []
    }

    /// Resolves a single best coordinate match for a day's written location text (e.g. «Kapstadt, Kirstenbosch»).
    @MainActor
    static func geocodePlaceName(_ query: String) async -> PlaceSearchResult? {
        let results = await searchPlaces(query, limit: 1)
        return results.first
    }

    @available(macOS, deprecated: 26.0, message: "Fallback for macOS 14/15 SDK compatibility")
    private static func fallbackForwardGeocode(query: String) async -> PlaceSearchResult? {
        let geocoder = CLGeocoder()
        guard let placemarks = try? await geocoder.geocodeAddressString(query, in: nil, preferredLocale: Locale(identifier: "de_CH")),
              let first = placemarks.first,
              let loc = first.location
        else {
            return nil
        }
        let coord = loc.coordinate
        guard abs(coord.latitude) > 0.0001 || abs(coord.longitude) > 0.0001 else { return nil }

        let title = first.locality ?? first.name ?? query
        var subtitleParts: [String] = []
        if let area = first.administrativeArea, !area.isEmpty, area != title {
            subtitleParts.append(area)
        }
        if let country = first.country, !country.isEmpty, country != title {
            subtitleParts.append(country)
        }
        return PlaceSearchResult(
            id: String(format: "%@|%.3f|%.3f", title.lowercased(), coord.latitude, coord.longitude),
            title: title,
            subtitle: subtitleParts.joined(separator: ", "),
            latitude: coord.latitude,
            longitude: coord.longitude
        )
    }

    @available(macOS, deprecated: 26.0, message: "Uses CLGeocoder for macOS 14/15 SDK compatibility")
    private static func reverseGeocode(location: CLLocation, locale: Locale) async -> String? {
        let geocoder = CLGeocoder()
        guard let placemarks = try? await geocoder.reverseGeocodeLocation(location, preferredLocale: locale),
              let first = placemarks.first
        else {
            return nil
        }

        var parts: [String] = []
        if let locality = first.locality, !locality.isEmpty {
            parts.append(locality)
        } else if let subAdmin = first.subAdministrativeArea, !subAdmin.isEmpty {
            parts.append(subAdmin)
        } else if let name = first.name, !name.isEmpty {
            parts.append(name)
        }

        if let area = first.administrativeArea, !area.isEmpty, !parts.contains(area) {
            parts.append(area)
        } else if let country = first.country, !country.isEmpty, !parts.contains(country) {
            parts.append(country)
        }

        if let country = first.country, !country.isEmpty, parts.count < 2, !parts.contains(country) {
            parts.append(country)
        }

        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}
