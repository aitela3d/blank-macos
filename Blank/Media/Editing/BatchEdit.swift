import Foundation

/// Values for batch editing many files at once. Only fields that are switched on are written.
struct BatchEdit: Sendable, Equatable {
    enum DateMode: String, Sendable, CaseIterable {
        case none
        case set
        case shift
    }

    var dateMode: DateMode = .none
    var date = Date()
    var shiftHours = 0

    var make: String?
    var model: String?
    var lens: String?
    var exposureTime: String?
    var fNumber: String?
    var iso: String?
    var focalLength: String?
    var author: String?

    var isEmpty: Bool {
        dateMode == .none && [make, model, lens, exposureTime, fNumber, iso, focalLength, author].allSatisfy { $0 == nil }
    }

    enum ValidationError: Error, Equatable {
        case exposure, fNumber, iso, focalLength, shift
    }

    /// Checks number formats before anything is written.
    func validate() -> ValidationError? {
        if let exposureTime, !Self.isExposure(exposureTime) { return .exposure }
        if let fNumber, !Self.isPositiveNumber(fNumber) { return .fNumber }
        if let iso, Int(iso.trimmingCharacters(in: .whitespaces)).map({ $0 > 0 && $0 <= 1_000_000 }) != true { return .iso }
        if let focalLength, !Self.isPositiveNumber(focalLength) { return .focalLength }
        if dateMode == .shift, shiftHours == 0 || abs(shiftHours) > 24 * 365 { return .shift }
        return nil
    }

    static func isPositiveNumber(_ s: String) -> Bool {
        Double(s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")).map { $0 > 0 } ?? false
    }

    /// "1/250", "0.5", "2"
    static func isExposure(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        let parts = t.split(separator: "/")
        if parts.count == 2 { return Int(parts[0]).map { $0 > 0 } == true && Int(parts[1]).map { $0 > 0 } == true }
        return isPositiveNumber(t)
    }

    static func exifDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter.string(from: date)
    }

    /// exiftool arguments for a format; nil when the format cannot take these fields.
    func exiftoolArgs(for format: MediaFormat) -> [String]? {
        let isVideo = format.isQuickTimeFamily
        guard format.kind == .photo || format.kind == .raw || isVideo, format != .bmp, format != .svg else { return nil }
        var args: [String] = []
        func clean(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
        func number(_ s: String) -> String { clean(s).replacingOccurrences(of: ",", with: ".") }

        let shift = "0:0:0 \(abs(shiftHours)):0:0"
        let op = shiftHours >= 0 ? "+=" : "-="
        if isVideo {
            args += ["-api", "QuickTimeUTC=1"]
            let tags = ["QuickTime:CreateDate", "QuickTime:ModifyDate", "QuickTime:TrackCreateDate", "QuickTime:TrackModifyDate",
                        "QuickTime:MediaCreateDate", "QuickTime:MediaModifyDate", "Keys:CreationDate"]
            switch dateMode {
            case .none: break
            case .set: args += tags.map { "-\($0)=\(Self.exifDate(date))" }
            case .shift: args += tags.map { "-\($0)\(op)\(shift)" }
            }
            if let make { args.append("-Keys:Make=\(clean(make))") }
            if let model { args.append("-Keys:Model=\(clean(model))") }
            if let author { args += ["-Keys:Author=\(clean(author))", "-ItemList:Artist=\(clean(author))"] }
            if lens != nil || exposureTime != nil || fNumber != nil || iso != nil || focalLength != nil {
                if let lens { args.append("-XMP-exifEX:LensModel=\(clean(lens))") }
            }
        } else {
            switch dateMode {
            case .none: break
            case .set: args.append("-AllDates=\(Self.exifDate(date))")
            case .shift: args.append("-AllDates\(op)\(shift)")
            }
            // A RAW file is decoded by its camera model: with another one it no longer opens.
            if format.kind != .raw {
                if let make { args.append("-Make=\(clean(make))") }
                if let model { args.append("-Model=\(clean(model))") }
            }
            if let lens { args.append("-LensModel=\(clean(lens))") }
            if let exposureTime { args.append("-ExposureTime=\(clean(exposureTime))") }
            if let fNumber { args.append("-FNumber=\(number(fNumber))") }
            if let iso { args.append("-ISO=\(clean(iso))") }
            if let focalLength { args.append("-FocalLength=\(number(focalLength))") }
            if let author { args += ["-Artist=\(clean(author))", "-XMP-dc:Creator=\(clean(author))"] }
        }
        return args.isEmpty ? nil : args
    }

    func transform(tools: Tools) -> MediaCleaner.Transform {
        let edit = self
        return { file, format, _ in
            let keepsCamera = format.kind == .raw && (edit.make != nil || edit.model != nil)
            guard let args = edit.exiftoolArgs(for: format) else {
                throw CleanError(Phrase(keepsCamera ? "batch.note.raw.camera" : "edit.error.format"))
            }
            let result = try await tools.exiftool(["-overwrite_original", "-m"] + args + [file.path])
            if !result.succeeded || result.stderrString.contains("Error:") {
                throw CleanError(Phrase("edit.error.failed"), details: result.stderrString)
            }
            return MediaCleaner.TransformResult(contentChanged: false, notes: keepsCamera ? [Phrase("batch.note.raw.camera")] : [])
        }
    }
}
