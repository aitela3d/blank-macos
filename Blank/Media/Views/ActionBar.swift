import SwiftUI

/// Bottom bar of the Media screen: Boom, presets, original handling, progress and cancel.
struct ActionBar: View {
    @Environment(AppModel.self) private var model
    @State private var pendingPreset: CleanPreset?

    var body: some View {
        let media = model.media
        @Bindable var settings = model.settings
        VStack(spacing: 0) {
            ThemeDivider()
            if media.isProcessing {
                ProgressRow()
            } else if let summary = media.summary {
                SummaryRow(summary: summary) { media.summary = nil }
            } else {
                HStack(spacing: 6) {
                    Text(targetText)
                    if settings.renameFiles {
                        Text("·")
                        Text(L("media.rename.on"))
                    }
                    Spacer()
                }
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
                .padding(.horizontal, Theme.padding)
                .padding(.top, 10)
            }
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                GridRow {
                    Button {
                        request(.boom)
                    } label: {
                        Label(L("media.boom"), systemImage: "sparkles")
                    }
                    .buttonStyle(AccentButtonStyle(large: true))
                    .disabled(!media.canProcess)
                    .mouseOnlyAction()
                    .fixedSize()
                    .help(L("media.boom.help"))
                    MaskControls()
                    PresetButtons(request: request)
                }
                GridRow {
                    OriginalHandlingToggle(handling: $settings.originalHandling)
                    MaskVideoToggle()
                    BatchEditButton()
                }
            }
            .padding(.horizontal, Theme.padding)
            .padding(.vertical, 12)
        }
        .background(Theme.panel)
        .confirmationDialog(L("media.delete.confirm.title"), isPresented: deleteConfirmBinding, titleVisibility: .visible) {
            Button(L("media.delete.confirm.action"), role: .destructive) {
                if let preset = pendingPreset { media.clean(preset) }
                pendingPreset = nil
            }
            Button(L("common.cancel"), role: .cancel) { pendingPreset = nil }
        } message: {
            Text(L("media.delete.confirm.message"))
        }
    }

    private var targetText: String {
        let media = model.media
        let count = media.targetItems.count
        return media.selection.isEmpty ? L("media.target.all", count) : L("media.target.selected", count)
    }

    private var deleteConfirmBinding: Binding<Bool> {
        Binding(get: { pendingPreset != nil }, set: { if !$0 { pendingPreset = nil } })
    }

    /// Runs a preset; asks first when originals would be deleted permanently.
    /// Ignored when triggered by a keystroke (only a deliberate click starts processing).
    private func request(_ preset: CleanPreset) {
        guard !InputGuard.isKeyboardEvent else { return }
        if model.settings.originalHandling == .delete {
            pendingPreset = preset
        } else {
            model.media.clean(preset)
        }
    }
}

/// Compact "Original: to Trash / delete now" switch under Boom.
struct OriginalHandlingToggle: View {
    @Binding var handling: OriginalHandling
    var showCaption = true

    var body: some View {
        HStack(spacing: 6) {
            if showCaption {
                Text(L("media.original"))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textTertiary)
            }
            Picker("", selection: $handling) {
                Text(L("media.original.trash")).tag(OriginalHandling.trash)
                Text(L("media.original.delete")).tag(OriginalHandling.delete)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
        }
    }
}

private struct PresetButtons: View {
    @Environment(AppModel.self) private var model
    let request: (CleanPreset) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(L("media.preset.gps")) { request(.gpsOnly) }
                .help(L("media.preset.gps.help"))
            Button(L("media.preset.essentials")) { request(.keepEssentials) }
                .help(L("media.preset.essentials.help"))
        }
        .buttonStyle(SecondaryButtonStyle())
        .disabled(!model.media.canProcess)
        .mouseOnlyAction()
        .fixedSize()
    }
}

private struct BatchEditButton: View {
    @Environment(AppModel.self) private var model
    @State private var showBatch = false

    var body: some View {
        Button(L("media.batch.edit")) { showBatch = true }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(!model.media.canProcess)
            .mouseOnlyAction()
            .fixedSize()
            .help(L("media.batch.edit.help"))
            .sheet(isPresented: $showBatch) {
                BatchEditSheet()
                    .environment(model)
                    .preferredColorScheme(.dark)
            }
    }
}

private struct ProgressRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let media = model.media
        HStack(spacing: 12) {
            ProgressView(value: Double(media.progressDone), total: Double(max(media.progressTotal, 1)))
                .progressViewStyle(.linear)
                .tint(Theme.accent)
            Text(L("media.progress", media.progressDone, media.progressTotal))
                .font(.system(size: 12, design: .rounded))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize()
            Button(L("common.cancel")) { media.cancel() }
                .buttonStyle(SecondaryButtonStyle(compact: true))
        }
        .padding(.horizontal, Theme.padding)
        .padding(.top, 10)
    }
}

private struct SummaryRow: View {
    let summary: MediaViewModel.RunSummary
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Label(L("media.summary.done", summary.done), systemImage: "checkmark.circle.fill")
                .foregroundStyle(Theme.success)
            if summary.failed > 0 {
                Label(L("media.summary.failed", summary.failed), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.danger)
            }
            if summary.skipped > 0 {
                Label(L("media.summary.skipped", summary.skipped), systemImage: "arrow.uturn.right")
                    .foregroundStyle(Theme.warning)
            }
            if summary.cancelled > 0 {
                Label(L("media.summary.cancelled", summary.cancelled), systemImage: "stop.circle")
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(PlainIconButtonStyle())
            .accessibilityLabel(L("common.close"))
        }
        .font(.system(size: 12))
        .padding(.horizontal, Theme.padding)
        .padding(.top, 10)
    }
}
