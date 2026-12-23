import SwiftUI

/// Settings → OpenRouter: key, model catalogue with favorites, spending limit.
struct OpenRouterSettings: View {
    @Environment(AppModel.self) private var model
    @State private var keyDraft = ""
    @State private var showModels = false

    var body: some View {
        @Bindable var settings = model.settings
        let openRouter = model.openRouter
        SettingsSection(title: L("settings.section.openrouter")) {
            VStack(alignment: .leading, spacing: 8) {
                Text(L("settings.key")).font(.system(size: 13))
                HStack(spacing: 8) {
                    SecureField(openRouter.hasKey ? L("settings.key.saved") : L("settings.key.placeholder"), text: $keyDraft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(saveKey)
                    Button(L("common.save"), action: saveKey)
                        .buttonStyle(SecondaryButtonStyle(compact: true))
                        .disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button(L("settings.key.check")) { Task { await openRouter.checkKey() } }
                        .buttonStyle(SecondaryButtonStyle(compact: true))
                        .disabled(!openRouter.hasKey)
                }
                HStack(spacing: 8) {
                    keyStatus(openRouter.keyState)
                    Spacer()
                    if openRouter.hasKey {
                        Button(L("settings.key.remove")) {
                            openRouter.setKey("")
                            keyDraft = ""
                        }
                        .buttonStyle(PlainIconButtonStyle())
                        .font(.system(size: 11))
                    }
                }
                Toggle(L("settings.key.dontremember"), isOn: Binding(get: { !settings.rememberKey },
                                                                     set: { openRouter.setRemember(!$0) }))
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
                Text(L("settings.key.hint")).font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            ThemeDivider()
            SettingsRow(title: L("settings.models"), hint: L("settings.models.hint", settings.favoriteModels.count)) {
                Button(L("settings.models.open")) { showModels = true }
                    .buttonStyle(SecondaryButtonStyle(compact: true))
            }
            ThemeDivider()
            SettingsRow(title: L("settings.limit"), hint: L("settings.limit.hint", Localized.number(openRouter.spend.thisMonth))) {
                TextField("", value: $settings.monthlyLimit, format: .number.precision(.fractionLength(2)))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 80)
                    .multilineTextAlignment(.trailing)
            }
        }
        .sheet(isPresented: $showModels) {
            ModelsBrowser()
                .environment(model)
                .preferredColorScheme(.dark)
        }
    }

    private func saveKey() {
        model.openRouter.setKey(keyDraft)
        keyDraft = ""
        Task { await model.openRouter.checkKey() }
    }

    @ViewBuilder
    private func keyStatus(_ state: OpenRouterModel.KeyState) -> some View {
        switch state {
        case .unknown:
            Text(model.openRouter.hasKey ? L("settings.key.stored") : L("settings.key.none"))
                .font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
        case .checking:
            HStack(spacing: 6) { ProgressView().controlSize(.mini); Text(L("settings.key.checking")).font(.system(size: 11)) }
        case .valid:
            Label(L("settings.key.valid"), systemImage: "checkmark.circle.fill").font(.system(size: 11)).foregroundStyle(Theme.success)
        case .invalid:
            Label(L("settings.key.invalid"), systemImage: "xmark.octagon.fill").font(.system(size: 11)).foregroundStyle(Theme.danger)
        case let .error(phrase):
            Label(phrase.text, systemImage: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(Theme.warning)
                .lineLimit(2)
        }
    }
}

/// Model catalogue from /api/v1/models with prices, search and favorites.
struct ModelsBrowser: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var onlyFavorites = false

    var body: some View {
        let openRouter = model.openRouter
        let settings = model.settings
        let filtered = openRouter.models.filter { item in
            (!onlyFavorites || settings.favoriteModels.contains(item.id))
                && (query.isEmpty || item.name.localizedCaseInsensitiveContains(query) || item.id.localizedCaseInsensitiveContains(query))
        }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("settings.models.title")).font(.system(size: 17, weight: .semibold))
                Spacer()
                if openRouter.isLoadingModels { ProgressView().controlSize(.small) }
                Button(L("settings.models.refresh")) { Task { await openRouter.refreshModels() } }
                    .buttonStyle(SecondaryButtonStyle(compact: true))
            }
            HStack(spacing: 10) {
                TextField(L("settings.models.search"), text: $query)
                    .textFieldStyle(.roundedBorder)
                Toggle(L("settings.models.favorites"), isOn: $onlyFavorites)
                    .toggleStyle(.checkbox)
                    .fixedSize()
            }
            if let error = openRouter.modelsError {
                ErrorBox(title: L("settings.models.error"), message: error.text, details: nil)
            }
            HStack {
                Text(L("settings.models.name")).frame(maxWidth: .infinity, alignment: .leading)
                Text(L("settings.models.price")).frame(width: 190, alignment: .trailing)
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Theme.textTertiary)
            List(filtered) { item in
                HStack(spacing: 10) {
                    Button {
                        settings.toggleFavorite(item.id)
                    } label: {
                        Image(systemName: settings.favoriteModels.contains(item.id) ? "star.fill" : "star")
                            .foregroundStyle(settings.favoriteModels.contains(item.id) ? Theme.warning : Theme.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .help(L("settings.models.star"))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.name).font(.system(size: 12))
                        Text(item.id).font(.system(size: 10)).foregroundStyle(Theme.textTertiary)
                    }
                    Spacer()
                    Text("$\(Localized.number(item.promptPerMillion)) / $\(Localized.number(item.completionPerMillion))")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 190, alignment: .trailing)
                }
                .listRowBackground(Color.clear)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .frame(minHeight: 380)
            HStack {
                Text(L("settings.models.price.hint")).font(.system(size: 10)).foregroundStyle(Theme.textTertiary)
                Spacer()
                Button(L("common.close")) { dismiss() }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 640, height: 600)
        .background(Theme.background)
        .task {
            if openRouter.models.isEmpty { await openRouter.refreshModels() }
        }
    }
}
