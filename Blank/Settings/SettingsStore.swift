import Foundation
import Observation

/// App preferences persisted in UserDefaults. All reads/writes happen on the main actor.
@MainActor
@Observable
final class SettingsStore {
    private enum Keys {
        static let language = "appLanguage"
        static let systemLanguages = "AppleLanguages"
        static let renameFiles = "renameFiles"
        static let originalHandling = "originalHandling"
        static let maskLevel = "maskLevel"
        static let maskIncludeVideo = "maskIncludeVideo"
        static let rememberKey = "rememberKey"
        static let favoriteModels = "favoriteModels"
        static let primaryModel = "primaryModel"
        static let secondModel = "secondModel"
        static let doublePass = "doublePass"
        static let temperature = "temperature"
        static let rewriteLevel = "rewriteLevel"
        static let rewriteStyle = "rewriteStyle"
        static let monthlyLimit = "monthlyLimit"
        static let systemPrompt = "systemPrompt"
        static let stoplistRU = "stoplistRU"
        static let stoplistEN = "stoplistEN"
        static let selfCheck = "selfCheck"
        static let convertPhoto = "convertPhoto"
        static let convertVideo = "convertVideo"
        static let convertAudio = "convertAudio"
        static let convertCodec = "convertCodec"
        static let convertQuality = "convertQuality"
        static let convertRemoveMetadata = "convertRemoveMetadata"
    }

    @ObservationIgnored private let defaults: UserDefaults

    var language: AppLanguage {
        didSet {
            defaults.set(language.rawValue, forKey: Keys.language)
            Localizer.shared.setLanguage(language)
            useLanguageForSystemWindows()
        }
    }

    /// Rename processed files to a random 8-character name.
    var renameFiles: Bool {
        didSet { defaults.set(renameFiles, forKey: Keys.renameFiles) }
    }

    /// Move originals to the Trash or delete them immediately.
    var originalHandling: OriginalHandling {
        didSet { defaults.set(originalHandling.rawValue, forKey: Keys.originalHandling) }
    }

    var maskLevel: MaskLevel {
        didSet { defaults.set(maskLevel.rawValue, forKey: Keys.maskLevel) }
    }

    var maskIncludeVideo: Bool {
        didSet { defaults.set(maskIncludeVideo, forKey: Keys.maskIncludeVideo) }
    }

    /// The last choices in the "Convert" window (the folder is asked anew after every start).
    var convert: ConvertRequest {
        didSet {
            defaults.set(convert.photo.rawValue, forKey: Keys.convertPhoto)
            defaults.set(convert.video.rawValue, forKey: Keys.convertVideo)
            defaults.set(convert.audio.rawValue, forKey: Keys.convertAudio)
            defaults.set(convert.codec.rawValue, forKey: Keys.convertCodec)
            defaults.set(convert.quality.rawValue, forKey: Keys.convertQuality)
            defaults.set(convert.removeMetadata, forKey: Keys.convertRemoveMetadata)
        }
    }

    private static func storedConvert(_ defaults: UserDefaults) -> ConvertRequest {
        var request = ConvertRequest()
        func stored(_ key: String) -> String { defaults.string(forKey: key) ?? "" }
        // Videos for animated pictures and animations for videos are special cases: not remembered.
        if let photo = ConvertTarget(rawValue: stored(Keys.convertPhoto)), ConvertTarget.photo.contains(photo) { request.photo = photo }
        if let video = ConvertTarget(rawValue: stored(Keys.convertVideo)), ConvertTarget.video.contains(video) { request.video = video }
        if let audio = ConvertTarget(rawValue: stored(Keys.convertAudio)), ConvertTarget.audio.contains(audio) { request.audio = audio }
        request.codec = VideoCodec(rawValue: stored(Keys.convertCodec)) ?? .auto
        request.quality = ConvertQuality(rawValue: stored(Keys.convertQuality)) ?? .high
        request.removeMetadata = defaults.object(forKey: Keys.convertRemoveMetadata) as? Bool ?? true
        return request
    }

    // MARK: Text / OpenRouter

    /// Keep the API key in the Keychain (off = only in memory until quit).
    var rememberKey: Bool {
        didSet { defaults.set(rememberKey, forKey: Keys.rememberKey) }
    }

    var favoriteModels: [String] {
        didSet { defaults.set(favoriteModels, forKey: Keys.favoriteModels) }
    }

    var primaryModel: String {
        didSet { defaults.set(primaryModel, forKey: Keys.primaryModel) }
    }

    var secondModel: String {
        didSet { defaults.set(secondModel, forKey: Keys.secondModel) }
    }

    var doublePass: Bool {
        didSet { defaults.set(doublePass, forKey: Keys.doublePass) }
    }

    /// "Liveliness" (temperature) 0.6…1.3.
    var temperature: Double {
        didSet { defaults.set(temperature, forKey: Keys.temperature) }
    }

    var rewriteLevel: RewriteLevel {
        didSet { defaults.set(rewriteLevel.rawValue, forKey: Keys.rewriteLevel) }
    }

    var rewriteStyle: RewriteStyle {
        didSet { defaults.set(rewriteStyle.rawValue, forKey: Keys.rewriteStyle) }
    }

    /// Monthly spending limit in USD.
    var monthlyLimit: Double {
        didSet { defaults.set(monthlyLimit, forKey: Keys.monthlyLimit) }
    }

    /// Stored only when it differs from the built-in default, so improved defaults reach users
    /// who never edited it.
    var systemPrompt: String {
        didSet { store(systemPrompt, default: DefaultPrompt.system, key: Keys.systemPrompt) }
    }

    var stoplistRU: [String] {
        didSet { store(stoplistRU, default: DefaultStoplists.russian, key: Keys.stoplistRU) }
    }

    var stoplistEN: [String] {
        didSet { store(stoplistEN, default: DefaultStoplists.english, key: Keys.stoplistEN) }
    }

    /// One extra targeted edit when the result still shows machine-like signs.
    var selfCheck: Bool {
        didSet { defaults.set(selfCheck, forKey: Keys.selfCheck) }
    }

    private func store<Value: Equatable>(_ value: Value, default defaultValue: Value, key: String) {
        if value == defaultValue {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(value, forKey: key)
        }
    }

    /// A stored value equal to an earlier built-in default was never edited: use the current default.
    static func migrated<Value: Equatable>(_ stored: Value?, previous: [Value], current: Value) -> Value {
        guard let stored, !previous.contains(stored) else { return current }
        return stored
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        language = AppLanguage(rawValue: defaults.string(forKey: Keys.language) ?? "") ?? .ofSystem
        renameFiles = defaults.object(forKey: Keys.renameFiles) as? Bool ?? true
        originalHandling = OriginalHandling(rawValue: defaults.string(forKey: Keys.originalHandling) ?? "") ?? .trash
        maskLevel = MaskLevel(rawValue: defaults.string(forKey: Keys.maskLevel) ?? "") ?? .medium
        maskIncludeVideo = defaults.object(forKey: Keys.maskIncludeVideo) as? Bool ?? false
        convert = Self.storedConvert(defaults)
        rememberKey = defaults.object(forKey: Keys.rememberKey) as? Bool ?? true
        favoriteModels = defaults.stringArray(forKey: Keys.favoriteModels) ?? []
        primaryModel = defaults.string(forKey: Keys.primaryModel) ?? ""
        secondModel = defaults.string(forKey: Keys.secondModel) ?? ""
        doublePass = defaults.object(forKey: Keys.doublePass) as? Bool ?? false
        temperature = min(1.3, max(0.6, defaults.object(forKey: Keys.temperature) as? Double ?? 1.0))
        rewriteLevel = RewriteLevel(rawValue: defaults.string(forKey: Keys.rewriteLevel) ?? "") ?? .medium
        rewriteStyle = RewriteStyle(rawValue: defaults.string(forKey: Keys.rewriteStyle) ?? "") ?? .neutral
        monthlyLimit = max(0, defaults.object(forKey: Keys.monthlyLimit) as? Double ?? 2.0)
        let prompt = defaults.string(forKey: Keys.systemPrompt).flatMap {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
        }
        systemPrompt = Self.migrated(prompt, previous: DefaultPrompt.previous, current: DefaultPrompt.system)
        stoplistRU = Self.migrated(defaults.stringArray(forKey: Keys.stoplistRU),
                                   previous: DefaultStoplists.previousRussian, current: DefaultStoplists.russian)
        stoplistEN = Self.migrated(defaults.stringArray(forKey: Keys.stoplistEN),
                                   previous: DefaultStoplists.previousEnglish, current: DefaultStoplists.english)
        selfCheck = defaults.object(forKey: Keys.selfCheck) as? Bool ?? true
        Localizer.shared.setLanguage(language)
        useLanguageForSystemWindows()
    }

    /// The menu bar, the open and save panels and messages of macOS take the language of the app from here at the next start.
    private func useLanguageForSystemWindows() {
        guard defaults.stringArray(forKey: Keys.systemLanguages) != [language.rawValue] else { return }
        defaults.set([language.rawValue], forKey: Keys.systemLanguages)
    }

    func toggleFavorite(_ id: String) {
        if let index = favoriteModels.firstIndex(of: id) {
            favoriteModels.remove(at: index)
        } else {
            favoriteModels.append(id)
        }
        if primaryModel.isEmpty || !favoriteModels.contains(primaryModel) { primaryModel = favoriteModels.first ?? "" }
        if !secondModel.isEmpty, !favoriteModels.contains(secondModel) { secondModel = "" }
    }
}
