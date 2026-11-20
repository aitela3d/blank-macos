import Foundation

/// Randomized masking parameters for one file. Every value (and its sign) is drawn at random
/// within the chosen level; the same parameters drive the preview and the final result.
struct MaskParams: Sendable, Codable, Equatable {
    var level: MaskLevel
    // Geometry (fractions of the size after rotation cropping).
    var cropLeft: Double
    var cropRight: Double
    var cropTop: Double
    var cropBottom: Double
    /// Degrees, signed.
    var rotation: Double
    /// Final scale (0.97…0.995).
    var scale: Double
    // Tone (signed relative changes, e.g. 0.02 = +2 %).
    var brightness: Double
    var contrast: Double
    var saturation: Double
    var gamma: Double
    /// Standard deviation of sensor-like noise, fraction of full scale (0.02 = 2 %).
    var noise: Double
    /// Share of chroma noise relative to luminance noise.
    var colorNoise: Double
    // Medium/hard extras.
    var blurRadius: Double
    var sharpenAmount: Double
    /// Kelvin shift of white balance, signed.
    var temperature: Double
    /// Tint shift, signed.
    var tint: Double
    /// Vignette intensity (0 = none).
    var vignette: Double
    /// JPEG quality 93…97.
    var jpegQuality: Int
    /// Offsets the noise pattern so every file gets its own grain.
    var noiseSeed: UInt32

    struct Ranges {
        var crop: ClosedRange<Double>
        var rotation: ClosedRange<Double>
        var scale: ClosedRange<Double>
        var tone: ClosedRange<Double>
        var noise: ClosedRange<Double>
        var extras: Bool
    }

    static func ranges(for level: MaskLevel) -> Ranges {
        switch level {
        case .soft:
            Ranges(crop: 0.01...0.02, rotation: 0.2...0.5, scale: 0.98...0.995, tone: 0.01...0.02, noise: 0.01...0.02, extras: false)
        case .medium:
            Ranges(crop: 0.02...0.04, rotation: 0.3...0.8, scale: 0.97...0.99, tone: 0.02...0.04, noise: 0.02...0.03, extras: true)
        case .hard:
            Ranges(crop: 0.05...0.10, rotation: 0.3...0.8, scale: 0.97...0.99, tone: 0.03...0.09, noise: 0.03...0.05, extras: true)
        }
    }

    static func random(level: MaskLevel) -> MaskParams {
        var rng = SystemRandomNumberGenerator()
        return random(level: level, using: &rng)
    }

    static func random<R: RandomNumberGenerator>(level: MaskLevel, using rng: inout R) -> MaskParams {
        let r = ranges(for: level)
        func value(_ range: ClosedRange<Double>) -> Double { Double.random(in: range, using: &rng) }
        func signed(_ range: ClosedRange<Double>) -> Double { value(range) * (Bool.random(using: &rng) ? 1 : -1) }
        return MaskParams(
            level: level,
            cropLeft: value(r.crop), cropRight: value(r.crop), cropTop: value(r.crop), cropBottom: value(r.crop),
            rotation: signed(r.rotation),
            scale: value(r.scale),
            brightness: signed(r.tone), contrast: signed(r.tone), saturation: signed(r.tone), gamma: signed(r.tone),
            noise: value(r.noise),
            colorNoise: value(0.2...0.35),
            blurRadius: r.extras ? value(0.25...0.35) : 0,
            sharpenAmount: r.extras ? value(0.2...0.35) : 0,
            temperature: r.extras ? signed(80...250) : 0,
            tint: r.extras ? signed(1...4) : 0,
            vignette: r.extras ? value(0.08...0.18) : 0,
            jpegQuality: Int.random(in: 93...97, using: &rng),
            noiseSeed: UInt32.random(in: 0...UInt32.max, using: &rng)
        )
    }

    /// Same rotation/crop/scale, no tone, noise or filters (for an aligned "before" image).
    var geometryOnly: MaskParams {
        var p = self
        p.brightness = 0; p.contrast = 0; p.saturation = 0; p.gamma = 0; p.noise = 0
        p.blurRadius = 0; p.sharpenAmount = 0; p.temperature = 0; p.tint = 0; p.vignette = 0
        return p
    }

    /// True if every value lies inside the level's ranges (used by tests and as a safety check).
    var isWithinLevel: Bool {
        let r = Self.ranges(for: level)
        let crops = [cropLeft, cropRight, cropTop, cropBottom].allSatisfy { r.crop.contains($0) }
        let tones = [brightness, contrast, saturation, gamma].allSatisfy { r.tone.contains(abs($0)) }
        let extrasOK = r.extras
            ? (0.25...0.35).contains(blurRadius) && (80...250).contains(abs(temperature)) && vignette > 0
            : blurRadius == 0 && temperature == 0 && vignette == 0
        return crops && tones && extrasOK && r.rotation.contains(abs(rotation)) && r.scale.contains(scale)
            && r.noise.contains(noise) && (93...97).contains(jpegQuality)
    }
}
