import SwiftUI

/// Settings → Rewrite: liveliness, double pass, stop-lists, system prompt.
struct RewriteSettings: View {
    @Environment(AppModel.self) private var model
    @State private var showStoplists = false
    @State private var showPrompt = false

    var body: some View {
        @Bindable var settings = model.settings
        SettingsSection(title: L("settings.section.rewrite")) {
            SettingsRow(title: L("rewrite.liveliness"), hint: L("rewrite.liveliness.hint")) {
                HStack(spacing: 8) {
                    Slider(value: $settings.temperature, in: 0.6...1.3, step: 0.05).frame(width: 160)
                    Text(String(format: "%.2f", settings.temperature))
                        .font(.system(size: 12, design: .monospaced))
                        .frame(width: 36)
                }
            }
            ThemeDivider()
            SettingsRow(title: L("rewrite.double"), hint: L("rewrite.double.hint")) {
                HStack(spacing: 8) {
                    if settings.doublePass {
                        ModelPicker(selection: $settings.secondModel, models: model.openRouter.favoriteModels)
                            .frame(width: 200)
                    }
                    Toggle("", isOn: $settings.doublePass).labelsHidden().toggleStyle(.switch)
                }
            }
            ThemeDivider()
            SettingsRow(title: L("settings.stoplists"),
                        hint: L("settings.stoplists.hint", settings.stoplistRU.count, settings.stoplistEN.count)) {
                Button(L("settings.edit")) { showStoplists = true }
                    .buttonStyle(SecondaryButtonStyle(compact: true))
            }
            ThemeDivider()
            SettingsRow(title: L("settings.prompt"),
                        hint: settings.systemPrompt == DefaultPrompt.system ? L("settings.prompt.default") : L("settings.prompt.custom")) {
                Button(L("settings.edit")) { showPrompt = true }
                    .buttonStyle(SecondaryButtonStyle(compact: true))
            }
        }
        .sheet(isPresented: $showStoplists) {
            StoplistEditor().environment(model).preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showPrompt) {
            PromptEditor().environment(model).preferredColorScheme(.dark)
        }
    }
}

struct StoplistEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var language = AppLanguage.ru
    @State private var newItem = ""

    var body: some View {
        let settings = model.settings
        let items = language == .ru ? settings.stoplistRU : settings.stoplistEN
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("settings.stoplists.title")).font(.system(size: 17, weight: .semibold))
                Spacer()
                Picker("", selection: $language) {
                    Text("RU").tag(AppLanguage.ru)
                    Text("EN").tag(AppLanguage.en)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            Text(L("settings.stoplists.explain")).font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
            HStack(spacing: 8) {
                TextField(L("settings.stoplists.add.placeholder"), text: $newItem)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(add)
                Button(L("settings.stoplists.add"), action: add)
                    .buttonStyle(SecondaryButtonStyle(compact: true))
                    .disabled(newItem.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            List {
                ForEach(items, id: \.self) { item in
                    HStack {
                        Text(item).font(.system(size: 12))
                        Spacer()
                        Button {
                            remove(item)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(PlainIconButtonStyle())
                        .help(L("settings.stoplists.remove"))
                    }
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .frame(minHeight: 320)
            HStack {
                Button(L("settings.stoplists.reset")) {
                    if language == .ru { settings.stoplistRU = DefaultStoplists.russian } else { settings.stoplistEN = DefaultStoplists.english }
                }
                .buttonStyle(SecondaryButtonStyle())
                Text(L("settings.stoplists.count", items.count)).font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                Spacer()
                Button(L("common.close")) {
                    model.text.refreshSigns()
                    model.text.refreshEstimate()
                    dismiss()
                }
                .buttonStyle(SecondaryButtonStyle())
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 520, height: 560)
        .background(Theme.background)
    }

    private func add() {
        let item = newItem.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !item.isEmpty else { return }
        let settings = model.settings
        if language == .ru {
            if !settings.stoplistRU.contains(item) { settings.stoplistRU.insert(item, at: 0) }
        } else if !settings.stoplistEN.contains(item) {
            settings.stoplistEN.insert(item, at: 0)
        }
        newItem = ""
    }

    private func remove(_ item: String) {
        let settings = model.settings
        if language == .ru { settings.stoplistRU.removeAll { $0 == item } } else { settings.stoplistEN.removeAll { $0 == item } }
    }
}

struct PromptEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("settings.prompt.title")).font(.system(size: 17, weight: .semibold))
            Text(L("settings.prompt.explain")).font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $draft)
                .font(.system(size: 12, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: Theme.cornerRadius).fill(Theme.panel))
            if !draft.contains("⟦P") {
                Label(L("settings.prompt.warning"), systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11)).foregroundStyle(Theme.warning)
            }
            HStack {
                Button(L("settings.prompt.reset")) { draft = DefaultPrompt.system }
                    .buttonStyle(SecondaryButtonStyle())
                Spacer()
                Button(L("common.cancel")) { dismiss() }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(L("common.save")) {
                    let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    model.settings.systemPrompt = trimmed.isEmpty ? DefaultPrompt.system : trimmed
                    model.text.refreshEstimate()
                    dismiss()
                }
                .buttonStyle(AccentButtonStyle())
            }
        }
        .padding(20)
        .frame(width: 640, height: 520)
        .background(Theme.background)
        .onAppear { draft = model.settings.systemPrompt }
    }
}
