import SwiftUI

/// Right-hand panel of the Text tab: rewrite settings, estimate, start/pause/continue.
struct RewritePanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        let text = model.text
        let openRouter = model.openRouter
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SectionCaption(text: L("rewrite.title"))

                if !openRouter.hasKey {
                    NoticeCard(text: L("rewrite.need.key"), action: L("rewrite.open.settings")) { model.tab = .settings }
                } else if openRouter.favoriteModels.isEmpty {
                    NoticeCard(text: L("rewrite.need.models"), action: L("rewrite.open.settings")) { model.tab = .settings }
                }

                LabeledRow(L("rewrite.model")) {
                    ModelPicker(selection: $settings.primaryModel, models: openRouter.favoriteModels)
                }
                LabeledRow(L("rewrite.level")) {
                    Picker("", selection: $settings.rewriteLevel) {
                        ForEach(RewriteLevel.allCases) { Text(L($0.titleKey)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                LabeledRow(L("rewrite.style")) {
                    Picker("", selection: $settings.rewriteStyle) {
                        ForEach(RewriteStyle.allCases) { Text(L($0.titleKey)).tag($0) }
                    }
                    .tint(Theme.textPrimary)
                    .labelsHidden()
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(L("rewrite.liveliness")).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                        Spacer()
                        Text(Localized.number(settings.temperature))
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Slider(value: $settings.temperature, in: 0.6...1.3, step: 0.05)
                    Text(L("rewrite.liveliness.hint")).font(.system(size: 10)).foregroundStyle(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(L("rewrite.selfcheck"), isOn: $settings.selfCheck)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 12))
                    Text(L("rewrite.selfcheck.hint")).font(.system(size: 10)).foregroundStyle(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(L("rewrite.double"), isOn: $settings.doublePass)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 12))
                    if settings.doublePass {
                        ModelPicker(selection: $settings.secondModel, models: openRouter.favoriteModels)
                        Text(L("rewrite.double.hint")).font(.system(size: 10)).foregroundStyle(Theme.textTertiary)
                    }
                }

                ThemeDivider()
                EstimateView()
                ActionArea()

                if let message = text.rewriteError {
                    ErrorBox(title: L("rewrite.error.title"), message: message.text, details: nil)
                }
                if let notice = text.rewriteNotice?.joined {
                    Label(notice, systemImage: "info.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(16)
        }
        .background(Theme.panel)
        .disabled(false)
        .onChange(of: settings.primaryModel) { text.refreshEstimate() }
        .onChange(of: settings.secondModel) { text.refreshEstimate() }
        .onChange(of: settings.doublePass) { text.refreshEstimate() }
        .onChange(of: settings.rewriteLevel) { text.refreshEstimate() }
        .onChange(of: settings.selfCheck) { text.refreshEstimate() }
        .onAppear { text.refreshEstimate() }
        .confirmationDialog(L("rewrite.limit.title"), isPresented: limitBinding, titleVisibility: .visible) {
            Button(L("rewrite.limit.continue")) { text.confirmOverLimit() }
            Button(L("common.cancel"), role: .cancel) { text.pendingConfirmation = nil }
        } message: {
            Text(L("rewrite.limit.message", Localized.number(openRouter.spend.thisMonth),
                   Localized.number(text.pendingConfirmation?.cost ?? 0), Localized.number(settings.monthlyLimit)))
        }
    }

    private var limitBinding: Binding<Bool> {
        Binding(get: { model.text.pendingConfirmation != nil }, set: { if !$0 { model.text.pendingConfirmation = nil } })
    }
}

private struct LabeledRow<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            content()
        }
    }
}

struct ModelPicker: View {
    @Binding var selection: String
    let models: [ORModel]

    var body: some View {
        Picker("", selection: $selection) {
            if models.isEmpty || !models.contains(where: { $0.id == selection }) {
                Text(L("rewrite.model.none")).tag(selection)
            }
            ForEach(models) { model in
                Text(model.name).tag(model.id)
            }
        }
        .tint(Theme.textPrimary)
        .labelsHidden()
    }
}

private struct NoticeCard: View {
    let text: String
    let action: String
    let perform: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text).font(.system(size: 12)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            Button(action, action: perform).buttonStyle(SecondaryButtonStyle(compact: true))
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panelBackground(Theme.panelRaised)
    }
}

private struct EstimateView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let text = model.text
        let spend = model.openRouter.spend
        VStack(alignment: .leading, spacing: 4) {
            if let estimate = text.estimate {
                Text(L("rewrite.estimate", estimate.inputTokens + estimate.outputTokens, estimate.parts))
                    .font(.system(size: 12))
                Text(estimate.pricesKnown ? L("rewrite.estimate.cost", Localized.number(estimate.cost, digits: 3))
                                          : L("rewrite.estimate.cost.unknown"))
                    .font(.system(size: 13, weight: .semibold))
            }
            Text(L("rewrite.spent", Localized.number(spend.thisMonth), Localized.number(model.settings.monthlyLimit)))
                .font(.system(size: 11))
                .foregroundStyle(spend.thisMonth > model.settings.monthlyLimit ? Theme.warning : Theme.textTertiary)
        }
    }
}

private struct ActionArea: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let text = model.text
        VStack(alignment: .leading, spacing: 8) {
            if let job = text.job, job.status != .completed {
                ProgressView(value: Double(job.doneParts), total: Double(max(job.parts.count, 1)))
                    .tint(Theme.accent)
                Text(L("rewrite.progress", job.doneParts, job.parts.count))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textSecondary)
            }
            HStack(spacing: 8) {
                if text.isRunning {
                    Button(L("rewrite.pause")) { text.pause() }
                        .buttonStyle(SecondaryButtonStyle())
                } else if let job = text.job, job.status != .completed {
                    Button(L("rewrite.continue")) { text.resume() }
                        .buttonStyle(AccentButtonStyle())
                    Button(L("rewrite.discard")) { text.discardJob() }
                        .buttonStyle(SecondaryButtonStyle())
                } else {
                    Button(L(text.hasResult ? "rewrite.again" : "rewrite.start")) { text.requestRewrite() }
                        .buttonStyle(AccentButtonStyle())
                        .disabled(!model.openRouter.hasKey || model.settings.primaryModel.isEmpty)
                }
            }
        }
    }
}
