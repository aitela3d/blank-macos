import ImageIO
import SwiftUI

/// Masking controls next to Boom: button, level, "including video".
struct MaskControls: View {
    @Environment(AppModel.self) private var model
    @State private var showPreview = false

    var body: some View {
        @Bindable var settings = model.settings
        let media = model.media
        HStack(spacing: 8) {
            Button {
                guard !InputGuard.isKeyboardEvent else { return }
                media.mask()
            } label: {
                Label(L("mask.button"), systemImage: "wand.and.rays")
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(!media.canProcess)
            .mouseOnlyAction()
            .fixedSize()
            .help(L("mask.help"))
            Picker("", selection: $settings.maskLevel) {
                ForEach(MaskLevel.allCases) { level in
                    Text(L(level.titleKey)).tag(level)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            Button(L("mask.preview")) { showPreview = true }
                .buttonStyle(SecondaryButtonStyle(compact: true))
                .disabled(!(media.focusedItem?.format.isMaskablePhoto ?? false) || media.isProcessing)
                .fixedSize()
                .help(L("mask.preview.help"))
        }
        .sheet(isPresented: $showPreview) {
            if let item = media.focusedItem {
                MaskPreviewSheet(item: item)
                    .environment(model)
                    .preferredColorScheme(.dark)
            }
        }
    }
}

/// "Including video" checkbox with its caption, and the warning for the strong level.
struct MaskVideoToggle: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        HStack(spacing: 8) {
            Toggle(isOn: $settings.maskIncludeVideo) {
                Text(L("mask.video.short"))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
            }
            .toggleStyle(.checkbox)
            .controlSize(.small)
            .fixedSize()
            .help(L("mask.video.help"))
            Text(L("mask.video.caption"))
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
                .fixedSize()
            if settings.maskLevel == .hard {
                Text(L("mask.hard.warning"))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.warning)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
    }
}

/// Before/after preview with a split slider, using exactly the parameters that will be applied.
struct MaskPreviewSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let item: MediaItem

    @State private var preview: ImageMasker.Preview?
    @State private var split = 0.5
    @State private var loading = true
    @State private var failed = false
    @State private var orientation: Image.Orientation = .up
    @State private var showFullFrame = false

    var body: some View {
        let level = model.settings.maskLevel
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L("mask.preview.title")).font(.system(size: 17, weight: .semibold))
                Spacer()
                Text(L(level.titleKey))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
            }
            ZStack {
                Theme.panel
                if let preview {
                    SplitImageView(before: showFullFrame ? preview.before : preview.beforeAligned, after: preview.after,
                                   orientation: orientation, split: $split)
                } else if failed {
                    Text(L("mask.error.preview")).foregroundStyle(Theme.textSecondary)
                } else if loading {
                    ProgressView()
                }
            }
            .frame(width: 820, height: 560)
            .clipShape(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))

            HStack(spacing: 10) {
                Text(L("mask.preview.before")).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                Slider(value: $split, in: 0...1)
                Text(L("mask.preview.after")).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            }
            if let params = model.media.maskParams[item.id] {
                Text(summary(params))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.textTertiary)
            }
            Toggle(L("mask.preview.fullframe"), isOn: $showFullFrame)
                .toggleStyle(.checkbox)
                .font(.system(size: 12))
                .help(L("mask.preview.fullframe.help"))
            HStack {
                Text(L("mask.preview.hint"))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textTertiary)
                Spacer()
                Button(L("mask.preview.another")) {
                    model.media.regenerateParams(for: item, level: level)
                    load()
                }
                .buttonStyle(SecondaryButtonStyle())
                Button(L("common.close")) { dismiss() }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .background(Theme.background)
        .onAppear(perform: load)
    }

    private func load() {
        loading = true
        failed = false
        let params = model.media.params(for: item, level: model.settings.maskLevel)
        let url = item.url
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> (ImageMasker.Preview?, Int) in
                let orientation = (CGImageSourceCreateWithURL(url as CFURL, nil)
                    .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
                return (ImageMasker.preview(url: url, params: params), orientation)
            }.value
            preview = result.0
            orientation = Self.imageOrientation(result.1)
            failed = result.0 == nil
            loading = false
        }
    }

    private func summary(_ p: MaskParams) -> String {
        String(format: "crop L%.1f R%.1f T%.1f B%.1f %% · rot %+.2f° · scale %.1f %% · tone %+.1f/%+.1f/%+.1f/%+.1f %% · noise %.1f %%",
               p.cropLeft * 100, p.cropRight * 100, p.cropTop * 100, p.cropBottom * 100, p.rotation, p.scale * 100,
               p.brightness * 100, p.contrast * 100, p.saturation * 100, p.gamma * 100, p.noise * 100)
    }

    static func imageOrientation(_ exif: Int) -> Image.Orientation {
        switch exif {
        case 2: .upMirrored
        case 3: .down
        case 4: .downMirrored
        case 5: .leftMirrored
        case 6: .right
        case 7: .rightMirrored
        case 8: .left
        default: .up
        }
    }
}

/// "Before" on the left of the divider, "after" on the right; drag to move the divider.
struct SplitImageView: View {
    let before: CGImage
    let after: CGImage
    let orientation: Image.Orientation
    @Binding var split: Double

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Image(decorative: after, scale: 1, orientation: orientation)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                Image(decorative: before, scale: 1, orientation: orientation)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .mask(alignment: .leading) {
                        Rectangle().frame(width: geo.size.width * split)
                    }
                Rectangle()
                    .fill(Color.white.opacity(0.85))
                    .frame(width: 1.5)
                    .position(x: geo.size.width * split, y: geo.size.height / 2)
                    .frame(height: geo.size.height)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                split = min(1, max(0, value.location.x / max(geo.size.width, 1)))
            })
        }
    }
}
