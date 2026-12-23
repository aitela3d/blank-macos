import AppKit
import SwiftUI

struct TextScreen: View {
    @Environment(AppModel.self) private var model
    @State private var isDropTargeted = false

    var body: some View {
        let text = model.text
        VStack(spacing: 0) {
            ScreenHeader(title: L("tab.text")) {
                if text.isLoading { ProgressView().controlSize(.small) }
                if text.document != nil {
                    Button(L("text.new")) { text.reset() }
                        .buttonStyle(SecondaryButtonStyle(compact: true))
                }
                Button(L("text.choose.file")) { text.chooseFile() }
                    .buttonStyle(SecondaryButtonStyle(compact: true))
            }
            ThemeDivider()
            if let error = text.error {
                ErrorBox(title: error.message, message: L("text.error.hint"), details: error.details)
                    .padding(.horizontal, Theme.padding)
                    .padding(.top, 12)
            }
            if let document = text.document {
                DocumentWorkspace(document: document)
            } else {
                PasteInput()
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: \.isFileURL) else { return false }
            text.load(url: url)
            return true
        } isTargeted: { isDropTargeted = $0 }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
                    .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// Empty state: paste area + file drop hint.
private struct PasteInput: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var text = model.text
        VStack(alignment: .leading, spacing: 12) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $text.pasteText)
                    .font(.system(size: 14))
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous).fill(Theme.panel))
                if text.pasteText.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("text.empty.title"))
                            .font(.system(size: 15, weight: .semibold))
                        Text(L("text.empty.hint"))
                            .font(.system(size: 12))
                    }
                    .foregroundStyle(Theme.textTertiary)
                    .padding(18)
                    .allowsHitTesting(false)
                }
            }
            HStack(spacing: 10) {
                Button(L("text.paste.clipboard")) { text.pasteFromClipboard() }
                    .buttonStyle(SecondaryButtonStyle())
                Text(L("text.words", TextStats.words(in: text.pasteText)))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textTertiary)
                Spacer()
                Button(L("text.continue")) { text.usePastedText() }
                    .buttonStyle(AccentButtonStyle())
                    .disabled(text.pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(Theme.padding)
    }
}

/// Loaded document: source text, (later) rewrite controls and results, export.
struct DocumentWorkspace: View {
    @Environment(AppModel.self) private var model
    let document: TextDocument

    var body: some View {
        @Bindable var text = model.text
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                DocumentInfoBar(document: document)
                HStack {
                    Picker("", selection: $text.viewMode) {
                        Text(L("text.view.original")).tag(TextViewModel.ViewMode.original)
                        Text(L("text.view.result")).tag(TextViewModel.ViewMode.result)
                        Text(L("text.view.compare")).tag(TextViewModel.ViewMode.compare)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    Spacer()
                    switch text.viewMode {
                    case .original:
                        CopyTextButton(title: L("text.copy")) { document.copyText(rewritten: false) }
                    case .result:
                        CopyTextButton(title: L("text.copy")) { document.copyText(rewritten: true) }
                    case .compare:
                        EmptyView()
                    }
                }
                .padding(.horizontal, Theme.padding)
                .padding(.bottom, 8)
                ThemeDivider()
                AISignsCard(document: document, highlight: $text.highlightSigns)
                    .padding(.horizontal, Theme.padding)
                    .padding(.vertical, 10)
                ThemeDivider()
                switch text.viewMode {
                case .original:
                    DocumentTextView(document: document, showRewritten: false, highlight: text.highlightSigns)
                case .result:
                    DocumentTextView(document: document, showRewritten: true, highlight: text.highlightSigns)
                case .compare:
                    CompareView(document: document)
                }
                ExportBar()
            }
            Rectangle().fill(Theme.divider).frame(width: 1)
            RewritePanel()
                .frame(width: 300)
        }
    }
}

struct DocumentInfoBar: View {
    let document: TextDocument

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(document.displayName)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(document.source.label)
                    .font(.system(size: 10, weight: .bold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Theme.panelRaised))
                Text(L("text.words", document.wordCount))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
            }
            ForEach(Array(document.warnings.enumerated()), id: \.offset) { _, warning in
                Label(warning.text, systemImage: "info.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.warning)
            }
        }
        .padding(.horizontal, Theme.padding)
        .padding(.vertical, 10)
    }
}

/// Read-only rendering of the blocks (original or rewritten) in one native text view, so the
/// whole text can be selected and copied at once.
struct DocumentTextView: View {
    @Environment(AppModel.self) private var model
    let document: TextDocument
    let showRewritten: Bool
    var highlight = false

    var body: some View {
        let stoplist = highlight ? model.settings.stoplistRU + model.settings.stoplistEN : []
        var hasher = Hasher()
        hasher.combine(showRewritten)
        hasher.combine(stoplist)
        for block in document.blocks {
            hasher.combine(block.id)
            hasher.combine(block.text)
            hasher.combine(block.rewritten)
            hasher.combine(block.failed)
        }
        let document = document
        let showRewritten = showRewritten
        return SelectableTextView(key: hasher.finalize()) {
            DocumentAttributedText.make(document, showRewritten: showRewritten, stoplist: stoplist)
        }
    }
}

/// Builds the styled text of a document for `DocumentTextView`.
enum DocumentAttributedText {
    static func make(_ document: TextDocument, showRewritten: Bool, stoplist: [String]) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let matcher = stoplist.isEmpty ? nil : StoplistMatcher(stoplist)
        for (index, block) in document.blocks.enumerated() {
            if index > 0 { out.append(NSAttributedString(string: "\n", attributes: TextStyle.body())) }
            out.append(attributed(block, showRewritten: showRewritten, matcher: matcher))
        }
        return out
    }

    private static func attributed(_ block: TextBlock, showRewritten: Bool, matcher: StoplistMatcher?) -> NSAttributedString {
        let content = showRewritten ? (block.plainRewritten ?? block.plainText) : block.plainText
        var attributes = TextStyle.body()
        var text = content
        switch block.role {
        case let .heading(level):
            attributes[.font] = NSFont.systemFont(ofSize: level <= 1 ? 18 : level == 2 ? 16 : 14, weight: .semibold)
        case .verbatim:
            attributes[.font] = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
            attributes[.foregroundColor] = NSColor(Theme.textTertiary)
        case .image:
            text = "[" + L("text.image.placeholder") + "]"
            attributes[.font] = NSFont.systemFont(ofSize: 11)
            attributes[.foregroundColor] = NSColor(Theme.textTertiary)
        case .listItem:
            text = "• " + content
        case .quote:
            attributes[.font] = NSFontManager.shared.convert(NSFont.systemFont(ofSize: 13), toHaveTrait: .italicFontMask)
            attributes[.foregroundColor] = NSColor(Theme.textSecondary)
        case .paragraph:
            if !block.rewritable { attributes[.foregroundColor] = NSColor(Theme.textTertiary) }
        }
        if showRewritten, block.failed {
            attributes[.backgroundColor] = NSColor(Theme.warning).withAlphaComponent(0.15)
            attributes[.toolTip] = L("rewrite.block.failed")
        }
        let result = NSMutableAttributedString(string: text, attributes: attributes)
        if block.role == .paragraph, let matcher {
            for item in AISigns.highlightRanges(text, matcher: matcher) where NSMaxRange(item.range) <= result.length {
                result.addAttribute(.backgroundColor, value: item.kind.color, range: item.range)
            }
        }
        return result
    }
}

struct ExportBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var text = model.text
        VStack(spacing: 0) {
            ThemeDivider()
            HStack(spacing: 10) {
                if let message = text.exportMessage {
                    Label(message.text, systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.success)
                }
                Spacer()
                Picker(L("text.export.format"), selection: $text.exportFormat) {
                    ForEach(text.availableExportFormats) { format in
                        Text(format.label).tag(format)
                    }
                }
                .pickerStyle(.menu)
                .tint(Theme.textPrimary)
                .fixedSize()
                Button(L("text.export")) { text.export() }
                    .buttonStyle(SecondaryButtonStyle())
            }
            .padding(.horizontal, Theme.padding)
            .padding(.vertical, 10)
        }
        .background(Theme.panel)
    }
}
