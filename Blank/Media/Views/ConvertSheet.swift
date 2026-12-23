import AppKit
import SwiftUI

/// Choice of the new format for every kind of file in the list, quality and folder.
struct ConvertSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var request = ConvertRequest()

    var body: some View {
        let targets = model.media.targetItems
        let photos = targets.filter { $0.format.kind == .photo || $0.format.kind == .raw }
        let videos = targets.count { $0.format.kind == .video }
        let audio = targets.count { $0.format.kind == .audio }
        let documents = targets.count { $0.format.kind == .document }
        let codecs = VideoConverter.container(request.video)?.codecs ?? []
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("convert.title")).font(.system(size: 17, weight: .semibold))
                Text(L("convert.subtitle", targets.count - documents))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
            }

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                if !photos.isEmpty {
                    row(L("convert.photo", photos.count)) {
                        FormatMenu(selection: $request.photo, main: ConvertTarget.mainPhoto, groups: photoGroups(photos))
                    }
                }
                if videos > 0 {
                    row(L("convert.video", videos)) {
                        FormatMenu(selection: $request.video, main: ConvertTarget.mainVideo, groups: [
                            ("convert.group.more", ConvertTarget.moreVideo),
                            ("convert.group.sound", ConvertTarget.audio),
                            ("convert.group.animation", ConvertTarget.animations),
                        ])
                    }
                    if codecs.count > 1 {
                        row(L("convert.codec"), hint: L("convert.codec.\(codecBinding(codecs).wrappedValue.rawValue).hint")) {
                            Picker("", selection: codecBinding(codecs)) {
                                ForEach([.auto] + codecs) { Text($0.label).tag($0) }
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                    }
                }
                if audio > 0 {
                    row(L("convert.audio", audio)) {
                        FormatMenu(selection: $request.audio, main: ConvertTarget.mainAudio,
                                   groups: [("convert.group.more", ConvertTarget.moreAudio)])
                    }
                }
                let lossless = allLossless(photos: !photos.isEmpty, videos: videos > 0, audio: audio > 0)
                row(L("convert.quality"), hint: L(lossless ? "convert.quality.lossless" : request.quality.hintKey)) {
                    Picker("", selection: $request.quality) {
                        ForEach(ConvertQuality.allCases) { Text(L($0.titleKey)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .tint(Theme.accent)
                    .labelsHidden()
                    .fixedSize()
                    .disabled(lossless)
                }
                row(L("convert.folder")) {
                    Menu(request.folder?.lastPathComponent ?? L("convert.folder.beside")) {
                        Button(L("convert.folder.beside")) { request.folder = nil }
                        Button(L("convert.folder.choose")) { chooseFolder() }
                    }
                    .fixedSize()
                    .help(request.folder?.path ?? L("convert.folder.beside"))
                }
            }

            Toggle(L("convert.metadata"), isOn: $request.removeMetadata)
                .toggleStyle(.checkbox)
                .font(.system(size: 13))

            let same = alreadyThere(targets)
            if same > 0 || documents > 0 {
                VStack(alignment: .leading, spacing: 4) {
                    if same > 0 { hint(L("convert.same", same)) }
                    if documents > 0 { hint(L("convert.documents", documents)) }
                }
            }

            HStack {
                Spacer()
                Button(L("common.cancel")) { dismiss() }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(L("convert.start")) { start() }
                    .buttonStyle(AccentButtonStyle())
                    .mouseOnlyAction()
                    .disabled(targets.count == documents)
            }
        }
        .padding(24)
        .frame(width: 520)
        .background(Theme.background)
        .onAppear { request = model.settings.convert }
    }

    private func row(_ title: String, hint text: String? = nil, @ViewBuilder content: () -> some View) -> some View {
        GridRow(alignment: .top) {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
                .frame(minWidth: 90, alignment: .leading)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 5) {
                content()
                    // Lists take the colour of the app's accent otherwise: dark red text is hard to read.
                    .tint(Theme.textPrimary)
                if let text { hint(text) }
            }
            .frame(width: 364, alignment: .leading)
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(Theme.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Files that already have the chosen format and will be skipped.
    private func alreadyThere(_ targets: [MediaItem]) -> Int {
        targets.count { item in
            guard let target = request.target(for: item.format.kind), request.quality == .high || target.isLossless,
                  item.format.kind != .video || request.codec == .auto else { return false }
            return target.sameFormatExtensions.contains(item.url.pathExtension.lowercased())
        }
    }

    /// Videos are offered only when there are formats that can be animated.
    private func photoGroups(_ photos: [MediaItem]) -> [(String, [ConvertTarget])] {
        let canMove = photos.contains { [.gif, .webp].contains($0.format) || ["apng", "heics", "avifs"].contains($0.url.pathExtension.lowercased()) }
        let more = [("convert.group.more", ConvertTarget.morePhoto)]
        return canMove ? more + [("convert.group.video", [.mp4, .mov, .webm])] : more
    }

    private func codecBinding(_ codecs: [VideoCodec]) -> Binding<VideoCodec> {
        Binding(get: { codecs.contains(request.codec) ? request.codec : .auto }, set: { request.codec = $0 })
    }

    private func allLossless(photos: Bool, videos: Bool, audio: Bool) -> Bool {
        (!photos || request.photo.isLossless) && (!videos || request.video.isLossless) && (!audio || request.audio.isLossless)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = L("convert.folder.prompt")
        if panel.runModal() == .OK { request.folder = panel.url }
    }

    private func start() {
        guard !InputGuard.isKeyboardEvent else { return }
        // A video format remembered from animated pictures must not surprise ordinary photos.
        if ConvertTarget.video.contains(request.photo), photoGroups(model.media.targetItems).count < 2 { request.photo = .jpeg }
        model.settings.convert = request
        model.media.convert(request)
        dismiss()
    }
}

/// Pop-up list of formats: the usual ones first, the rest in groups.
private struct FormatMenu: View {
    @Binding var selection: ConvertTarget
    let main: [ConvertTarget]
    let groups: [(titleKey: String, targets: [ConvertTarget])]

    var body: some View {
        Picker("", selection: $selection) {
            ForEach(main) { Text($0.label).tag($0) }
            ForEach(groups, id: \.titleKey) { group in
                Section(L(group.titleKey)) {
                    ForEach(group.targets) { Text($0.label).tag($0) }
                }
            }
        }
        .labelsHidden()
        .fixedSize()
    }
}
