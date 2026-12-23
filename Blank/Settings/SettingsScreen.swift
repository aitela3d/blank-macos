import AppKit
import SwiftUI

struct SettingsScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        VStack(spacing: 0) {
            ScreenHeader(title: L("tab.settings"))
            ThemeDivider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    SettingsSection(title: L("settings.section.general")) {
                        SettingsRow(title: L("settings.language"), hint: L("settings.language.hint")) {
                            Picker("", selection: $settings.language) {
                                ForEach(AppLanguage.allCases) { lang in
                                    Text(lang.nativeName).tag(lang)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 220)
                        }
                    }
                    MediaSettings()
                    OpenRouterSettings()
                    RewriteSettings()
                    AboutSection()
                }
                .padding(Theme.padding)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// Titled group of settings rows on a panel.
struct SettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionCaption(text: title)
            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .padding(.vertical, 4)
            .panelBackground()
        }
    }
}

/// One settings line: label on the left, control on the right, optional hint below.
struct SettingsRow<Control: View>: View {
    let title: String
    var hint: String?
    @ViewBuilder var control: () -> Control

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textPrimary)
                if let hint {
                    Text(hint)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            control()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

/// "About": version, self-check results, licenses.
struct AboutSection: View {
    @Environment(AppModel.self) private var model

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    var body: some View {
        SettingsSection(title: L("settings.section.about")) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: "Blank").font(.system(size: 15, weight: .semibold))
                Text(L("about.version", appVersion))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                Text(L("about.description"))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            ThemeDivider()
            ToolsStatusList()
            ThemeDivider()
            SettingsRow(title: L("about.licenses")) {
                Button(L("about.licenses.show")) {
                    if let url = model.tools.tools?.paths.licenses {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
                .buttonStyle(SecondaryButtonStyle(compact: true))
            }
        }
    }
}

/// Settings → Media: rename, originals, default masking level.
struct MediaSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        SettingsSection(title: L("settings.section.media")) {
            SettingsRow(title: L("settings.rename"), hint: L("settings.rename.hint")) {
                Toggle("", isOn: $settings.renameFiles).labelsHidden().toggleStyle(.switch)
            }
            ThemeDivider()
            SettingsRow(title: L("settings.original"), hint: L("settings.original.hint")) {
                OriginalHandlingToggle(handling: $settings.originalHandling, showCaption: false)
            }
            ThemeDivider()
            SettingsRow(title: L("settings.mask.level")) {
                Picker("", selection: $settings.maskLevel) {
                    ForEach(MaskLevel.allCases) { Text(L($0.titleKey)).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
        }
    }
}
