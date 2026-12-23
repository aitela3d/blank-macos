import Foundation

/// How much a metadata field matters to the user.
enum FieldCategory: Int, Sendable, Comparable, Codable, CaseIterable {
    /// GPS, dates, device, serial numbers, author/owner, software, AI traces.
    case important = 0
    /// Everything else that carries information (camera settings, titles, history…).
    case secondary = 1
    /// Needed to decode/display the file (dimensions, codecs, color profile…). Never counted.
    case technical = 2

    static func < (lhs: FieldCategory, rhs: FieldCategory) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Where a field was read from.
enum FieldSource: String, Sendable, Codable {
    case exiftool
    case ffprobe
    case office
    /// Metadata of pictures stored inside a PDF or SVG.
    case embedded
}

struct MetadataField: Sendable, Identifiable, Hashable {
    let source: FieldSource
    /// exiftool family-1 group (e.g. "IFD0", "GPS", "XMP-dc") or a synthetic group for other sources.
    let group: String
    /// Tag name as exiftool reports it (e.g. "DateTimeOriginal").
    let name: String
    let value: String
    let category: FieldCategory
    /// Sort order inside its category (lower first).
    let priority: Int
    let isAI: Bool
    /// Disambiguates duplicate group:name pairs.
    let index: Int

    var id: String { "\(source.rawValue):\(group):\(name):\(index)" }

    /// "Group:Name" as used on the exiftool command line.
    var tagKey: String { "\(group):\(name)" }

    var isInformative: Bool { category != .technical }

    /// "DateTimeOriginal" → "Date Time Original", "GPSLatitudeRef" → "GPS Latitude Ref".
    static func prettify(_ name: String) -> String {
        let chars = Array(name)
        var out = ""
        for (i, char) in chars.enumerated() {
            if i > 0, char.isUppercase {
                let afterWord = chars[i - 1].isLowercase || chars[i - 1].isNumber
                let startsWordAfterAcronym = chars[i - 1].isUppercase && i + 1 < chars.count && chars[i + 1].isLowercase
                if afterWord || startsWordAfterAcronym { out.append(" ") }
            }
            out.append(char)
        }
        return out.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
    }
}

struct GPSCoordinate: Sendable, Hashable {
    let latitude: Double
    let longitude: Double

    var text: String { String(format: "%.6f, %.6f", latitude, longitude) }

    /// Apple Maps URL (opens the Maps app).
    var mapsURL: URL? {
        URL(string: String(format: "maps://?ll=%.6f,%.6f&q=%.6f,%.6f", latitude, longitude, latitude, longitude))
    }

    init?(latitude: Double, longitude: Double) {
        guard latitude.isFinite, longitude.isFinite,
              (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
        self.latitude = latitude
        self.longitude = longitude
    }
}

/// Everything known about one file's metadata.
struct FileMetadata: Sendable {
    var fields: [MetadataField]
    var xattrs: [XAttrEntry]
    var gps: GPSCoordinate?
    var warnings: [String]

    var important: [MetadataField] { fields.filter { $0.category == .important } }
    var secondary: [MetadataField] { fields.filter { $0.category == .secondary } }
    var technical: [MetadataField] { fields.filter { $0.category == .technical } }

    var removableXattrs: [XAttrEntry] { xattrs.filter { !$0.isSystemProtected } }

    /// Fields that carry information (what "0 fields left" refers to).
    var informativeFields: [MetadataField] { fields.filter(\.isInformative) }

    /// Informative fields + removable informative xattrs.
    var informativeCount: Int {
        informativeFields.count + xattrs.filter { $0.isInformative && !$0.isSystemProtected }.count
    }

    var hasAITraces: Bool { fields.contains(where: \.isAI) }

    static let empty = FileMetadata(fields: [], xattrs: [], gps: nil, warnings: [])
}
