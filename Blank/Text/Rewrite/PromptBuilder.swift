import Foundation
import NaturalLanguage
import Observation

/// Builds the requests for one part of the text.
enum PromptBuilder {
    /// Dominant language of `text` (BCP-47 code), nil when unknown.
    static func language(of text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(text.prefix(20_000)))
        guard let language = recognizer.dominantLanguage, language != .undetermined else { return nil }
        return language.rawValue
    }

    static func languageName(_ code: String) -> String {
        Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
    }

    static func stoplist(for language: String?, options: RewriteOptions) -> [String] {
        switch language {
        case "ru", "uk", "be": options.stoplistRU
        case "en": options.stoplistEN
        default: options.stoplistEN
        }
    }

    /// Which request of a part the prompt is for.
    enum Pass: Sendable, Equatable {
        /// Main rewrite.
        case first
        /// Humanizing edit by the second model.
        case second
        /// Self-check: a targeted edit of the problems an offline check found.
        case fix([String])
    }

    static let secondPassLevel = "final humanizing edit of a text that was already rewritten: find whatever still sounds machine-written (even rhythm, stock phrases, symmetric constructions, neat summarizing endings, repeated sentence openings) and rewrite those places; leave sentences that already sound natural alone"
    static let fixPassLevel = "targeted fix of a text that was already rewritten: change only what the check below points to and keep everything else as it is"

    static func system(options: RewriteOptions, language: String?, pass: Pass) -> String {
        let list = stoplist(for: language, options: options).map { "\"\($0)\"" }.joined(separator: ", ")
        let level = switch pass {
        case .first: options.level.promptText
        case .second: secondPassLevel
        case .fix: fixPassLevel
        }
        let baseLanguage = language.map { String($0.prefix(2)) }
        var prompt = options.systemPrompt
            .replacingOccurrences(of: "{stoplist}", with: list.isEmpty ? "-" : list)
            .replacingOccurrences(of: "{level}", with: level)
            .replacingOccurrences(of: "{style}", with: options.style.promptText)
            .replacingOccurrences(of: "{tips}", with: DefaultPrompt.tips(for: baseLanguage))
        if let language {
            prompt += "\nThe input is in \(languageName(language)); write the result in \(languageName(language))."
        }
        prompt += "\nThe text is split into paragraphs separated by blank lines; each paragraph starts with its own placeholder. Keep the same number of paragraphs, in the same order, each starting with the same placeholder."
        if case let .fix(issues) = pass, !issues.isEmpty {
            prompt += "\nAn automatic check of this text found signs of machine-written text:\n"
                + issues.map { "- " + $0 }.joined(separator: "\n")
                + "\nFix exactly these problems."
        }
        return prompt
    }

    static func user(text: String, contextBefore: String?, contextAfter: String?) -> String {
        var parts: [String] = []
        if let contextBefore, !contextBefore.isEmpty {
            parts.append("Context before (for reference only; do not rewrite or output it):\n<<<\n\(contextBefore)\n>>>")
        }
        if let contextAfter, !contextAfter.isEmpty {
            parts.append("Context after (for reference only; do not rewrite or output it):\n<<<\n\(contextAfter)\n>>>")
        }
        parts.append("Text to rewrite:\n\n\(text)")
        return parts.joined(separator: "\n\n")
    }

    /// Short neighbouring context: about `words` words from the end/start of the adjacent part.
    static func context(_ blocks: [TextBlock], fromEnd: Bool, words: Int = 80) -> String {
        let text = blocks.map(\.plainText).joined(separator: " ")
        let all = text.split(whereSeparator: \.isWhitespace)
        let slice = fromEnd ? all.suffix(words) : all.prefix(words)
        return slice.joined(separator: " ")
    }
}

/// Pre-run estimate of tokens, parts and price.
struct RewriteEstimate: Sendable, Equatable {
    var parts: Int
    var inputTokens: Int
    var outputTokens: Int
    var cost: Double
    /// False when a model's price is unknown (cost is then a lower bound).
    var pricesKnown: Bool
}

enum CostEstimator {
    /// Rough tokens for `text`: Cyrillic needs more tokens per character than Latin.
    static func tokens(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        let cyrillic = letters.filter { (0x0400...0x04FF).contains($0.value) }.count
        let ratio = letters.isEmpty ? 0 : Double(cyrillic) / Double(letters.count)
        let charsPerToken = 4.0 - 1.5 * ratio // 4 for English, ~2.5 for Russian
        return Int((Double(text.count) / charsPerToken).rounded(.up))
    }

    static func estimate(_ document: TextDocument, options: RewriteOptions) -> RewriteEstimate {
        let parts = Chunker.chunks(document)
        let byID = Dictionary(uniqueKeysWithValues: document.blocks.map { ($0.id, $0) })
        var input = 0, output = 0
        var cost = 0.0
        var models = [options.primaryModel] + (options.secondModel.map { [$0] } ?? [])
        // The self-check edit is sent only when needed; the estimate counts it as an upper bound.
        if options.usesSelfCheck { models.append(options.secondModel ?? options.primaryModel) }
        var known = true
        for part in parts {
            let blocks = part.compactMap { byID[$0] }
            let protected = Placeholders.protect(blocks.map { ($0.id, $0.text) })
            let language = PromptBuilder.language(of: protected.text)
            for (index, model) in models.enumerated() {
                let pass: PromptBuilder.Pass = index == 0 ? .first : .second
                let system = PromptBuilder.system(options: options, language: language, pass: pass)
                let promptTokens = tokens(system) + tokens(protected.text) + (index == 0 ? 2 * 120 : 0)
                let completionTokens = Int(Double(tokens(protected.text)) * 1.15)
                input += promptTokens
                output += completionTokens
                if let price = options.prices[model] {
                    cost += Double(promptTokens) * price.prompt + Double(completionTokens) * price.completion
                } else {
                    known = false
                }
            }
        }
        return RewriteEstimate(parts: parts.count, inputTokens: input, outputTokens: output, cost: cost, pricesKnown: known)
    }
}

/// Spending per calendar month, kept in Application Support.
@MainActor
@Observable
final class SpendTracker {
    struct Store: Codable {
        var months: [String: Double] = [:]
    }

    private(set) var store: Store
    @ObservationIgnored private let url: URL

    init(url: URL = AppPaths.root.appendingPathComponent("spend.json")) {
        self.url = url
        store = AppPaths.readJSON(Store.self, from: url) ?? Store()
    }

    static func monthKey(_ date: Date = Date()) -> String {
        let components = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", components.year ?? 0, components.month ?? 0)
    }

    var thisMonth: Double { store.months[Self.monthKey()] ?? 0 }

    func add(_ amount: Double) {
        guard amount > 0, amount.isFinite else { return }
        store.months[Self.monthKey(), default: 0] += amount
        try? AppPaths.writeJSON(store, to: url)
    }
}
