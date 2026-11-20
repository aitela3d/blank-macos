import Foundation
import Observation

/// OpenRouter state shared by the Text tab and Settings: key, model catalogue (cached), spending.
@MainActor
@Observable
final class OpenRouterModel {
    enum KeyState: Equatable {
        case unknown, checking, valid, invalid, error(String)
    }

    var models: [ORModel] = []
    var isLoadingModels = false
    var modelsError: String?
    var keyState: KeyState = .unknown
    let spend: SpendTracker

    @ObservationIgnored let client: OpenRouterClient
    @ObservationIgnored let settings: SettingsStore
    @ObservationIgnored private var memoryKey: String?
    @ObservationIgnored private var keyLoaded = false
    @ObservationIgnored private let cacheURL: URL

    init(settings: SettingsStore, client: OpenRouterClient = OpenRouterClient(),
         spend: SpendTracker = SpendTracker(), cacheURL: URL = AppPaths.root.appendingPathComponent("models.json")) {
        self.settings = settings
        self.client = client
        self.spend = spend
        self.cacheURL = cacheURL
        models = AppPaths.readJSON([ORModel].self, from: cacheURL) ?? []
    }

    // MARK: - Key

    /// The key, read from the Keychain lazily (avoids a Keychain prompt at launch).
    var apiKey: String {
        if !keyLoaded {
            keyLoaded = true
            if memoryKey == nil, settings.rememberKey { memoryKey = KeychainStore.read() }
        }
        return memoryKey ?? ""
    }

    var hasKey: Bool { !apiKey.isEmpty }

    func setKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        memoryKey = trimmed.isEmpty ? nil : trimmed
        keyLoaded = true
        keyState = .unknown
        if settings.rememberKey, !trimmed.isEmpty {
            KeychainStore.save(trimmed)
        } else {
            KeychainStore.delete()
        }
    }

    /// "Don't remember the key": remove it from the Keychain, keep it in memory until quit.
    func setRemember(_ remember: Bool) {
        settings.rememberKey = remember
        if remember, let key = memoryKey, !key.isEmpty {
            KeychainStore.save(key)
        } else if !remember {
            KeychainStore.delete()
        }
    }

    func checkKey() async {
        let key = apiKey
        guard !key.isEmpty else {
            keyState = .invalid
            return
        }
        keyState = .checking
        do {
            keyState = try await client.checkKey(key) ? .valid : .invalid
        } catch {
            keyState = .error(error.localizedDescription)
        }
    }

    // MARK: - Models

    func refreshModels() async {
        isLoadingModels = true
        modelsError = nil
        do {
            let fresh = try await client.fetchModels()
            if !fresh.isEmpty {
                models = fresh
                try? AppPaths.writeJSON(fresh, to: cacheURL)
            }
        } catch {
            modelsError = error.localizedDescription
        }
        isLoadingModels = false
    }

    func model(_ id: String) -> ORModel? {
        models.first { $0.id == id }
    }

    var favoriteModels: [ORModel] {
        settings.favoriteModels.map { id in model(id) ?? ORModel(id: id, name: id, price: ModelPrice(prompt: 0, completion: 0), contextLength: 0) }
    }

    /// Options snapshot for a new job from the current settings.
    func options() -> RewriteOptions? {
        let primary = settings.primaryModel
        guard !primary.isEmpty else { return nil }
        let second = settings.doublePass && !settings.secondModel.isEmpty ? settings.secondModel : nil
        var prices: [String: ModelPrice] = [:]
        for id in [primary] + (second.map { [$0] } ?? []) {
            if let model = model(id) { prices[id] = model.price }
        }
        return RewriteOptions(primaryModel: primary, secondModel: second, level: settings.rewriteLevel,
                              style: settings.rewriteStyle, temperature: settings.temperature,
                              systemPrompt: settings.systemPrompt, stoplistRU: settings.stoplistRU,
                              stoplistEN: settings.stoplistEN, prices: prices, selfCheck: settings.selfCheck)
    }
}
