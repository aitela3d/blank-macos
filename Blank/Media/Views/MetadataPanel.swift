import SwiftUI

struct MetadataPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let media = model.media
        if let item = media.focusedItem {
            ItemMetadataView(item: item)
                .id(item.id)
        } else if media.selection.count > 1 {
            EmptyStateView(
                systemImage: "square.stack.3d.up",
                title: L("media.multi.title", media.selection.count),
                hint: L("media.multi.hint")
            )
        } else {
            EmptyStateView(
                systemImage: "sidebar.right",
                title: L("media.select.title"),
                hint: L("media.select.hint")
            )
        }
    }
}

private struct ItemMetadataView: View {
    @Environment(AppModel.self) private var model
    let item: MediaItem

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                header
                JobBanner(job: item.job) { model.media.revealInFinder([$0]) }
                switch item.loadState {
                case .loading:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(L("media.reading")).foregroundStyle(Theme.textSecondary)
                    }
                case let .failed(message):
                    ErrorBox(title: L("media.error.read"), message: L("media.error.read.hint"), details: message)
                case let .loaded(metadata):
                    content(metadata)
                }
            }
            .padding(Theme.padding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.name)
                .font(.system(size: 16, weight: .semibold))
                .textSelection(.enabled)
                .lineLimit(2)
            Text(item.folder)
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            HStack(spacing: 10) {
                Text(item.format.label(for: item.url))
                Text(Localized.size(item.info.size))
                if let modified = item.info.modified {
                    Text(L("media.modified", Localized.date(modified)))
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(Theme.textSecondary)
        }
    }

    @ViewBuilder
    private func content(_ metadata: FileMetadata) -> some View {
        SummaryLine(metadata: metadata, convertOnly: item.format.isConvertOnly)
        if let gps = metadata.gps {
            GPSCard(gps: gps) { model.media.openInMaps(gps) }
        }
        if !metadata.warnings.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(metadata.warnings.enumerated()), id: \.offset) { _, warning in
                    Text(FieldDictionary.shared.remark(warning))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textTertiary)
                        .help(warning)
                }
            }
        }
        let actions = FieldActions(item: item, media: model.media)
        FieldSection(title: L("media.section.important"), fields: metadata.important, style: .normal, actions: actions)
        FieldSection(title: L("media.section.secondary"), fields: metadata.secondary, style: .normal, actions: actions)
        XAttrSection(entries: metadata.xattrs)
        FieldSection(title: L("media.section.technical"), fields: metadata.technical, style: .technical, actions: nil)
    }
}

/// "N fields with information" or the green "0 fields left".
struct SummaryLine: View {
    let metadata: FileMetadata
    /// The app does not clean this format, so it does not promise that nothing is left.
    var convertOnly = false

    var body: some View {
        if metadata.informativeCount == 0, convertOnly {
            Text(L("convert.only.hint"))
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
        } else if metadata.informativeCount == 0 {
            Label(L("media.zero.fields"), systemImage: "checkmark.seal.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.success)
        } else {
            HStack(spacing: 8) {
                Text(L("media.fields.with.info", metadata.informativeCount))
                    .font(.system(size: 13, weight: .semibold))
                if metadata.hasAITraces { AIBadge() }
            }
        }
    }
}

private struct GPSCard: View {
    let gps: GPSCoordinate
    let openMaps: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "location.fill")
                .foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(L("media.gps.title"))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textSecondary)
                Text(gps.text)
                    .font(.system(size: 13, design: .monospaced))
                    .textSelection(.enabled)
            }
            Spacer()
            Button(L("media.open.maps"), action: openMaps)
                .buttonStyle(SecondaryButtonStyle(compact: true))
        }
        .padding(12)
        .panelBackground()
    }
}

/// Manual edit hooks for the rows of one file.
@MainActor
struct FieldActions {
    let item: MediaItem
    let media: MediaViewModel

    func capability(_ field: MetadataField) -> FieldEditor.Capability {
        guard !media.isProcessing else { return .none }
        return FieldEditor.capability(of: field, format: item.format)
    }

    func perform(_ field: MetadataField, _ action: FieldEditor.Action) {
        guard !InputGuard.isKeyboardEvent || action != .delete else { return }
        media.edit(item, field: field, action: action)
    }
}

struct FieldSection: View {
    enum Style { case normal, technical }

    let title: String
    let fields: [MetadataField]
    let style: Style
    var actions: FieldActions?

    var body: some View {
        if !fields.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    SectionCaption(text: title)
                    Text("\(fields.count)")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.textTertiary)
                }
                if style == .technical {
                    Text(L("media.technical.hint"))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textTertiary)
                }
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(fields.enumerated()), id: \.element.id) { index, field in
                        if index > 0 { ThemeDivider().opacity(0.6) }
                        FieldRow(field: field, dimmed: style == .technical, actions: actions)
                    }
                }
                .panelBackground()
            }
        }
    }
}

struct FieldRow: View {
    let field: MetadataField
    let dimmed: Bool
    var actions: FieldActions?
    @State private var expanded = false
    @State private var hovering = false
    @State private var editing = false
    @State private var draft = ""

    private static let previewLimit = 400

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(field.displayName)
                        .font(.system(size: 12, weight: dimmed ? .regular : .medium))
                        .foregroundStyle(dimmed ? Theme.textTertiary : Theme.textPrimary)
                    if field.isAI { AIBadge() }
                }
                Text(field.displayGroup)
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.textTertiary)
            }
            .frame(width: 190, alignment: .leading)
            .contentShape(Rectangle())
            .help(field.tagKey)
            VStack(alignment: .leading, spacing: 4) {
                if editing {
                    HStack(spacing: 6) {
                        TextField("", text: $draft)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12))
                            .onSubmit(save)
                        Button(L("common.save"), action: save)
                            .buttonStyle(SecondaryButtonStyle(compact: true))
                            .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                        Button(L("common.cancel")) { editing = false }
                            .buttonStyle(SecondaryButtonStyle(compact: true))
                    }
                } else {
                    Text(shownValue)
                        .font(.system(size: 12))
                        .foregroundStyle(dimmed ? Theme.textTertiary : Theme.textSecondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !editing, field.value.count > Self.previewLimit {
                    Button(expanded ? L("media.value.collapse") : L("media.value.expand", field.value.count)) {
                        expanded.toggle()
                    }
                    .buttonStyle(PlainIconButtonStyle())
                    .font(.system(size: 11))
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .overlay(alignment: .topTrailing) {
            if hovering, !editing, let actions {
                let capability = actions.capability(field)
                HStack(spacing: 10) {
                    if capability.canEdit {
                        Button {
                            draft = field.value
                            editing = true
                        } label: { Image(systemName: "pencil") }
                            .help(L("edit.field.edit"))
                    }
                    if capability.canDelete {
                        Button { actions.perform(field, .delete) } label: { Image(systemName: "trash") }
                            .help(L("edit.field.delete"))
                            .mouseOnlyAction()
                    }
                }
                .buttonStyle(PlainIconButtonStyle())
                .font(.system(size: 12))
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 5).fill(Theme.panelRaised))
                .padding(4)
            }
        }
        .onHover { hovering = $0 }
    }

    private func save() {
        let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value != field.value else {
            editing = false
            return
        }
        actions?.perform(field, .set(value))
        editing = false
    }

    private var shownValue: String {
        if expanded || field.value.count <= Self.previewLimit { return field.displayValue }
        return String(field.value.prefix(Self.previewLimit)) + "…"
    }
}

private struct XAttrSection: View {
    let entries: [XAttrEntry]

    var body: some View {
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                SectionCaption(text: L("media.section.xattr"))
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 { ThemeDivider().opacity(0.6) }
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(entry.displayName)
                                    .font(.system(size: 12, weight: entry.isSystemProtected ? .regular : .medium))
                                    .foregroundStyle(entry.isSystemProtected ? Theme.textTertiary : Theme.textPrimary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .help(entry.name)
                                if entry.isSystemProtected {
                                    Text(L("media.xattr.protected"))
                                        .font(.system(size: 10))
                                        .foregroundStyle(Theme.textTertiary)
                                }
                            }
                            .frame(width: 190, alignment: .leading)
                            Text(entry.display)
                                .font(.system(size: 12))
                                .foregroundStyle(entry.isSystemProtected ? Theme.textTertiary : Theme.textSecondary)
                                .textSelection(.enabled)
                                .lineLimit(4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                    }
                }
                .panelBackground()
            }
        }
    }
}

/// Result of the last operation on the file.
private struct JobBanner: View {
    let job: MediaItem.JobState
    let reveal: (URL) -> Void

    var body: some View {
        switch job {
        case let .converted(url, notes):
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Label(L("convert.done", url.lastPathComponent, Self.size(url)), systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.success)
                        .textSelection(.enabled)
                    Button(L("media.reveal")) { reveal(url) }
                        .buttonStyle(SecondaryButtonStyle(compact: true))
                }
                ForEach(Array(notes.enumerated()), id: \.offset) { _, note in
                    Text(note.text)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
        case let .failed(phrase, details):
            ErrorBox(title: L("media.job.failed"), message: phrase.text, details: details)
        case let .skipped(phrase):
            ErrorBox(title: L("media.job.skipped"), message: phrase.text, details: nil)
        case let .done(notes):
            VStack(alignment: .leading, spacing: 4) {
                Label(L("media.job.done"), systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.success)
                ForEach(Array(notes.enumerated()), id: \.offset) { _, note in
                    Text(note.text)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
        case .cancelled:
            Text(L("media.job.cancelled"))
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
        case let .working(stage):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L("media.stage.\(stageKey(stage))"))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
            }
        case .idle, .queued:
            EmptyView()
        }
    }

    private static func size(_ url: URL) -> String {
        Localized.size(SafeWriter.fileSize(url))
    }

    private func stageKey(_ stage: MediaCleaner.Stage) -> String {
        switch stage {
        case .preparing: "preparing"
        case .processing: "processing"
        case .verifying: "verifying"
        case .saving: "saving"
        }
    }
}
