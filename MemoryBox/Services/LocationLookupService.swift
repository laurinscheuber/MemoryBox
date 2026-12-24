import CoreLocation
import Foundation

enum LocationLookupService {
    /// Reverse-geocodes GPS coordinates into a clean Swiss-German place string (e.g. «Kapstadt, Südafrika»).
    static func lookupPlaceName(latitude: Double, longitude: Double) async -> String? {
        let location = CLLocation(latitude: latitude, longitude: longitude)
        let locale = Locale(identifier: "de_CH")
        return await reverseGeocode(location: location, locale: locale)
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
