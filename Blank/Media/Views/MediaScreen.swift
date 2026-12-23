import SwiftUI

struct MediaScreen: View {
    @Environment(AppModel.self) private var model
    @State private var isDropTargeted = false

    var body: some View {
        let media = model.media
        VStack(spacing: 0) {
            ScreenHeader(title: L("tab.media")) {
                if media.isScanning {
                    ProgressView().controlSize(.small)
                }
                if !media.items.isEmpty {
                    Button(L("media.clear.list")) { media.clearList() }
                        .disabled(media.isProcessing)
                        .buttonStyle(SecondaryButtonStyle(compact: true))
                        .help(L("media.clear.list.help"))
                }
                Button(L("common.choose")) { media.chooseFiles() }
                    .buttonStyle(SecondaryButtonStyle(compact: true))
            }
            ThemeDivider()
            if let report = model.tools.report, !report.allOK {
                ToolsFailureBanner(report: report)
                    .padding(Theme.padding)
            }
            if let notice = media.notices.joined {
                NoticeBar(text: notice) { media.notices = [] }
            }
            if media.items.isEmpty {
                EmptyStateView(
                    systemImage: "square.and.arrow.down.on.square",
                    title: L("media.empty.title"),
                    hint: L("media.empty.hint")
                ) {
                    Button(L("common.choose")) { media.chooseFiles() }
                        .buttonStyle(SecondaryButtonStyle())
                }
            } else {
                HStack(spacing: 0) {
                    FileListView()
                        .frame(minWidth: 280, idealWidth: 340, maxWidth: 420)
                    Rectangle().fill(Theme.divider).frame(width: 1)
                    MetadataPanel()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                ActionBar()
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            media.add(urls: urls.filter(\.isFileURL))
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

/// Dismissible one-line notice under the header.
struct NoticeBar: View {
    let text: String
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundStyle(Theme.textSecondary)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(PlainIconButtonStyle())
            .accessibilityLabel(L("common.close"))
        }
        .padding(.horizontal, Theme.padding)
        .padding(.vertical, 8)
        .background(Theme.panel)
    }
}
