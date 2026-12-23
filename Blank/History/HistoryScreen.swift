import AppKit
import SwiftUI

struct HistoryScreen: View {
    @Environment(AppModel.self) private var model
    @State private var selection: HistoryEntry.ID?
    @State private var confirmClear = false

    var body: some View {
        let history = model.history
        VStack(spacing: 0) {
            ScreenHeader(title: L("tab.history")) {
                if !history.entries.isEmpty {
                    Button(L("history.clear")) { confirmClear = true }
                        .buttonStyle(SecondaryButtonStyle(compact: true))
                }
            }
            ThemeDivider()
            if history.entries.isEmpty {
                EmptyStateView(systemImage: "clock", title: L("history.empty.title"), hint: L("history.empty.hint"))
            } else {
                HStack(spacing: 0) {
                    List(selection: $selection) {
                        ForEach(history.entries) { entry in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(TextDocument.displayName(entry.sourceName)).font(.system(size: 13)).lineLimit(1)
                                Text(Localized.date(entry.date))
                                    .font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                                Text(L("history.meta", entry.words, Localized.number(entry.cost, digits: 3)))
                                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                            }
                            .padding(.vertical, 3)
                            .tag(entry.id)
                            .listRowBackground(Color.clear)
                            .contextMenu {
                                Button(L("history.delete")) { history.remove(entry) }
                            }
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .frame(width: 300)
                    Rectangle().fill(Theme.divider).frame(width: 1)
                    if let entry = history.entries.first(where: { $0.id == selection }) {
                        HistoryDetail(entry: entry)
                    } else {
                        EmptyStateView(systemImage: "doc.text", title: L("history.select"), hint: L("history.select.hint"))
                    }
                }
            }
        }
        .confirmationDialog(L("history.clear.confirm"), isPresented: $confirmClear, titleVisibility: .visible) {
            Button(L("history.clear"), role: .destructive) { history.clear() }
            Button(L("common.cancel"), role: .cancel) {}
        }
    }
}

private struct HistoryDetail: View {
    @Environment(AppModel.self) private var model
    let entry: HistoryEntry

    var body: some View {
        let text = model.history.text(of: entry)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(TextDocument.displayName(entry.sourceName)).font(.system(size: 15, weight: .semibold))
                Text(entry.models.joined(separator: " → "))
                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                Text(L("history.meta", entry.words, Localized.number(entry.cost, digits: 3)))
                    .font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
            }
            .padding(Theme.padding)
            ThemeDivider()
            SelectableTextView(plain: text)
            ThemeDivider()
            HStack {
                Spacer()
                CopyTextButton(title: L("history.copy"), compact: false) { text }
            }
            .padding(.horizontal, Theme.padding)
            .padding(.vertical, 10)
        }
    }
}
