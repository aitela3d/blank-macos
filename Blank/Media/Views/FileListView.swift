import SwiftUI

struct FileListView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var media = model.media
        VStack(spacing: 0) {
            List(selection: $media.selection) {
                ForEach(media.items) { item in
                    FileRow(item: item)
                        .tag(item.id)
                        .listRowBackground(Color.clear)
                        .contextMenu {
                            Button(L("media.reveal")) { media.revealInFinder(item) }
                            Button(L("media.remove.from.list")) { media.removeFromList([item.id]) }
                        }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .onDeleteCommand { media.removeFromList(media.selection) }
            ThemeDivider()
            HStack {
                Text(L("media.count", media.items.count))
                if !media.selection.isEmpty {
                    Text(L("media.selected", media.selection.count))
                }
                Spacer()
            }
            .font(.system(size: 11))
            .foregroundStyle(Theme.textTertiary)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
        }
    }
}

private struct FileRow: View {
    let item: MediaItem

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: item.format.kind.systemImage)
                .font(.system(size: 14))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("\(item.format.label(for: item.url)) · \(Localized.size(item.info.size))")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textTertiary)
            }
            Spacer(minLength: 6)
            status
        }
        .padding(.vertical, 3)
        .help(item.url.path)
    }

    @ViewBuilder
    private var status: some View {
        switch item.job {
        case .queued:
            Image(systemName: "clock")
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
                .help(L("media.job.queued"))
        case .working:
            if let progress = item.progress {
                Text(Localized.percent(progress))
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(Theme.textSecondary)
            } else {
                ProgressView().controlSize(.mini)
            }
        case .failed:
            Image(systemName: "xmark.octagon.fill")
                .foregroundStyle(Theme.danger)
                .help(L("media.job.failed"))
        case .skipped:
            Image(systemName: "arrow.uturn.right.circle")
                .foregroundStyle(Theme.warning)
                .help(L("media.job.skipped"))
        case let .converted(url, _):
            Image(systemName: "checkmark.circle")
                .foregroundStyle(Theme.success)
                .help(url.lastPathComponent)
        case .idle, .done, .cancelled:
            metadataStatus
        }
    }

    @ViewBuilder
    private var metadataStatus: some View {
        switch item.loadState {
        case .loading:
            ProgressView().controlSize(.mini)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.warning)
                .help(L("media.error.read"))
        case let .loaded(metadata):
            HStack(spacing: 6) {
                if metadata.hasAITraces {
                    AIBadge()
                }
                if metadata.gps != nil {
                    Image(systemName: "location.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.accent)
                        .help(L("media.has.gps"))
                }
                if metadata.informativeCount == 0, item.format.isConvertOnly {
                    EmptyView()
                } else if metadata.informativeCount == 0 {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Theme.success)
                        .help(L("media.clean"))
                } else {
                    Text("\(metadata.informativeCount)")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Theme.panelRaised))
                        .help(L("media.fields.count.help"))
                }
            }
        }
    }
}

/// Small "AI" marker.
struct AIBadge: View {
    var body: some View {
        Text(L("media.ai.badge"))
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(Theme.accent))
            .help(L("media.ai.help"))
    }
}
