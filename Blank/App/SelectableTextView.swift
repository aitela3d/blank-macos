import AppKit
import SwiftUI

/// Read-only native text view: the whole text can be selected (⌘A or dragging across
/// paragraphs), copied and searched (⌘F). SwiftUI `Text` only selects inside one view.
///
/// The attributed string is rebuilt only when `key` changes, so large documents are not
/// re-laid out on every SwiftUI update.
struct SelectableTextView: NSViewRepresentable {
    let key: Int
    let make: () -> NSAttributedString

    final class Coordinator {
        var key: Int?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.isSelectable = true
            view.isRichText = true
            view.drawsBackground = false
            view.usesFindBar = true
            view.isIncrementalSearchingEnabled = true
            view.textContainerInset = NSSize(width: Theme.padding - 5, height: Theme.padding)
            view.linkTextAttributes = [:]
        }
        apply(to: scroll, context: context)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        apply(to: scroll, context: context)
    }

    private func apply(to scroll: NSScrollView, context: Context) {
        guard context.coordinator.key != key,
              let view = scroll.documentView as? NSTextView,
              let storage = view.textStorage else { return }
        context.coordinator.key = key
        let selection = view.selectedRanges
        storage.setAttributedString(make())
        let length = storage.length
        let valid = selection.compactMap { value -> NSValue? in
            let range = value.rangeValue
            return NSMaxRange(range) <= length ? value : nil
        }
        if !valid.isEmpty { view.selectedRanges = valid }
    }
}

extension SelectableTextView {
    /// Plain text in the app's body style.
    init(plain text: String) {
        var hasher = Hasher()
        hasher.combine(text)
        self.init(key: hasher.finalize()) {
            NSAttributedString(string: text, attributes: TextStyle.body())
        }
    }
}

/// Attributes for native text views, matching the SwiftUI typography of the app.
enum TextStyle {
    static func paragraph(spacing: CGFloat = 10) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = spacing
        style.lineSpacing = 2
        return style
    }

    static func body(size: CGFloat = 13, color: Color = Theme.textPrimary) -> [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor(color), .paragraphStyle: paragraph()]
    }
}

/// "Copy" button that confirms with a checkmark for a moment.
struct CopyTextButton: View {
    let title: String
    var compact = true
    let text: () -> String
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text(), forType: .string)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        } label: {
            Label(copied ? L("common.copied") : title, systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(SecondaryButtonStyle(compact: compact))
        .help(L("common.copy.all.help"))
    }
}
