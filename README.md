<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="Blank app icon">
</p>

<h1 align="center">Blank</h1>

<p align="center">
  <b>Strips hidden metadata from your files, converts them and rewrites texts without breaking their structure.</b><br>
  A native macOS app and a web app for the iPhone. Offline by default, no telemetry, no accounts, no subscriptions.<br>
  In English and Russian.<br>
  <sub>Designed by me, built with Claude Code · <a href="#how-it-was-made">how it was made</a> ·
  <a href="docs/blank-facts.pdf">facts about the first version (PDF)</a></sub>
</p>

<p align="center">
  <img alt="macOS 26+" src="https://img.shields.io/badge/macOS-26%2B-111827?logo=apple&logoColor=white">
  <img alt="Apple silicon" src="https://img.shields.io/badge/Apple%20silicon-arm64-111827">
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white">
  <img alt="SwiftUI" src="https://img.shields.io/badge/UI-SwiftUI-5A9BE0">
  <img alt="Works offline" src="https://img.shields.io/badge/works-offline-2EA043">
  <img alt="Phone version: React and TypeScript" src="https://img.shields.io/badge/phone-React%20%2B%20TypeScript-3178C6?logo=typescript&logoColor=white">
  <img alt="Tests" src="https://img.shields.io/badge/tests-420%2B%20passing-2EA043">
  <a href="LICENSE"><img alt="MIT license" src="https://img.shields.io/badge/code-MIT-blue"></a>
</p>

<p align="center">
  <a href="https://github.com/aitela3d/blank-macos/releases/latest/download/Blank.dmg"><img alt="Download Blank for Mac" src="https://img.shields.io/badge/Download-Blank%20for%20Mac-2EA043?style=for-the-badge&logo=apple&logoColor=white"></a><br>
  <sub>Free · 70 MB · macOS 26+ on Apple silicon · <a href="#install">first launch steps</a></sub><br><br>
  <a href="https://aitela3d.github.io/blank/"><img alt="Open Blank on a phone" src="https://img.shields.io/badge/Open-Blank%20on%20a%20phone-C2453D?style=for-the-badge&logo=safari&logoColor=white"></a><br>
  <sub>Opens in Safari · works offline · <a href="#on-the-iphone">how to add it to the Home Screen</a></sub>
</p>

> Every photo carries GPS coordinates, the camera serial number and the exact second it was taken.
> Every PDF, Word, Excel and PowerPoint file remembers its author, editors and software. Blank shows you all of it and removes it
> safely, without touching a single pixel, audio sample or line of text.

![A photo with GPS coordinates, camera, author and software shown before cleaning](docs/screenshots/mac-fields.png)

| After Boom: nothing informative left | Convert: almost any format into another |
|---|---|
| ![Six files cleaned, 0 fields with information left](docs/screenshots/mac-boom.png) | ![Choosing formats and quality for photos, video and audio](docs/screenshots/mac-convert.png) |

| Masking preview: before / after | Text: stock AI phrases, rhythm and dashes |
|---|---|
| ![Before/after slider with the exact masking parameters](docs/screenshots/mac-masking.webp) | ![Text tab: stock AI phrases highlighted, sentence rhythm and dashes counted](docs/screenshots/mac-text.png) |

The same on the iPhone: files, what is inside a photo, after Boom, the converter, and the same photo in Russian.

<p align="center">
  <img src="docs/screenshots/iphone-files.png" width="19%" alt="Six files on the iPhone with the number of fields in each">
  <img src="docs/screenshots/iphone-fields.png" width="19%" alt="GPS coordinates and other fields of a photo">
  <img src="docs/screenshots/iphone-boom.png" width="19%" alt="After Boom: 0 fields with information left in every file">
  <img src="docs/screenshots/iphone-convert.png" width="19%" alt="Converter with formats for photos, video and audio">
  <img src="docs/screenshots/iphone-russian.png" width="19%" alt="The same fields of the photo in Russian">
</p>

<sub>Screenshots use made-up demo data; the iPhone ones are from the iOS simulator. Sample photo: Leica M8 RAW from raw.pixls.us (CC0).</sub>

**More to read:** [engineering notes](docs/ENGINEERING.md) (architecture, how every change is verified, the tricky problems along the
way), [the phone version](web/README.md), and [facts about the first version (PDF)](docs/blank-facts.pdf): built in one day,
with the time, cost and code size in charts.

## Install

### On the Mac

You need a Mac with Apple silicon and macOS 26 or later. Everything Blank uses is inside the app, there is nothing else to install.

1. Download **[Blank.dmg](https://github.com/aitela3d/blank-macos/releases/latest/download/Blank.dmg)** from the
   [latest release](https://github.com/aitela3d/blank-macos/releases/latest).
2. Open it and drag **Blank** into **Applications**.
3. Open Blank. The first time, macOS says it could not verify the app, because Blank is a free app that is not notarized by
   Apple. Click **Done**, then go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to the
   message about Blank. Confirm with your password or Touch ID.

You only need to do this once. Blank never updates itself: to update, download the new version and replace the app. Settings and
history stay.

Rewriting texts needs your own [OpenRouter](https://openrouter.ai) key; everything else works without one. Blank uses the internet
only for rewriting texts and when you click **Open in Maps**.

### On the iPhone

Open **[aitela3d.github.io/blank](https://aitela3d.github.io/blank/)** in Safari, tap **Share**, then **Add to Home Screen**
(on iOS 27 it is under the last button, the one with an arrow down). It opens like an app and works without the internet. Files are processed on the phone itself and are never uploaded.

## Mac and iPhone

| | Mac | iPhone |
|---|---|---|
| See and remove metadata: photos, RAW, video, audio, PDF, DOCX, XLSX, PPTX | ✓ | ✓ |
| Presets, editing single fields, batches | ✓ | ✓ |
| Convert | almost anything into anything | only light work, so that the phone stays cool |
| Rewrite texts (OpenRouter), AI signs, compare, history | ✓ | ✓ |
| Masking | ✓ | – |
| The original | goes to the Trash, or is deleted if you choose so | stays as it was, you save a copy |

Both use the same rules, word lists and translations, and the same tools: ExifTool and FFmpeg, on the phone compiled to WebAssembly.

## Media

- **Boom**: removes everything informative and keeps only what a file needs to open correctly.
- **Presets**: "GPS only" or "Keep essentials" (capture date and camera stay, everything else goes).
- **See before you delete**: every field, grouped into important / secondary / technical; GPS on a map; AI-generation traces (C2PA, ComfyUI/Stable Diffusion prompts) flagged.
- **Manual and batch editing**: edit or delete single fields, shift dates across hundreds of files.
- **Masking**: subtle randomized crop, rotation, tone and noise changes, so a photo or video is no longer a byte- or perceptual-hash match of the original, with a before/after preview.
- **Convert**: almost any picture, video or audio file into another format, with a choice of quality. New files are saved separately, the originals are never touched.
- **Safe by design**: work on a copy, verify, then replace atomically; the original goes to the Trash. If anything fails, the original is untouched.

| Category | Formats |
|---|---|
| Photo | JPEG, PNG, HEIC/HEIF, WebP, TIFF, GIF, AVIF, BMP, SVG |
| RAW | DNG, CR2, CR3 (Canon), NEF (Nikon), ARW (Sony), RAF (Fujifilm), ORF (Olympus/OM), RW2 (Panasonic) |
| Video | MP4, MOV, M4V, MKV, WebM, AVI, MPEG, 3GP |
| Audio | MP3, M4A, WAV, FLAC, OGG, Opus, AIFF |
| Documents | PDF, DOCX, XLSX, PPTX |

In Excel and PowerPoint files that means more than the author: the folder where the file was saved, the name of the
printer, authors of notes and comments, who refreshed a pivot table, the history of changes of a presentation, full paths
of linked files, and the metadata of photos, videos and workbooks inserted into the document.

### What it converts to

| From | To |
|---|---|
| Photos, RAW and dozens of rarer picture formats | JPEG, PNG, HEIC, WebP, AVIF, TIFF, GIF, PDF; also APNG, BMP, JPEG 2000, PSD, TGA, EXR, ICO, ICNS, PPM, PCX, SGI, QOI |
| Video | MP4, MOV, MKV, WebM, AVI; also M4V, WMV, FLV, MPEG, TS, OGV, MXF, 3GP; only the sound; or an animation (GIF, WebP, APNG) |
| Audio | MP3, M4A, WAV, FLAC, OGG, Opus, AAC; also ALAC, AIFF, WMA, AC3, CAF, MP2, AU, TTA |

Video is copied without recompression when the new format allows it. HDR photos stay HDR in JPEG and HEIC.
Every new file is opened again and compared with the source before it is saved.

### How "safe" is verified

| Format | Check after cleaning |
|---|---|
| Photo, RAW | SHA-256 of every decoded frame must be identical |
| Video, audio | SHA-256 of every stream's packets must be identical (no re-encoding) |
| PDF | Same pages, the same text and the same look of every page |
| DOCX | Same text, every XML part still well-formed |
| XLSX, PPTX | The same bytes in every cell, sheet and style; the same elements and words on every slide |
| All three | No link inside the document may lead nowhere (Office would call the file damaged) |
| SVG | Pixel-identical rendering |

## Text

- Import TXT, Markdown, DOCX, EPUB, PDF; export back to the same format (PDF → DOCX).
- Rewrite through OpenRouter with any model. Formatting, links, numbers and quotes are hidden behind placeholders,
  so DOCX/EPUB come back with styles, tables and images intact.
- Long books are split into parts with pause and resume, even after a restart. Optional second model for a
  humanizing pass and an automatic self-check.
- Offline "AI signs" counter (stock phrases, dashes, sentence rhythm, repeated openings) and a word-level diff.
- Cost estimate before every run and a monthly spending limit. The API key lives in the macOS Keychain.

## Under the hood

- Swift 6 with strict concurrency, SwiftUI, MVVM. Zero compiler warnings.
- Bundled, pinned tools (SHA-256 checked): Perl 5.44 built from source, ExifTool 13.64, static FFmpeg 9.0.2.
  Nothing depends on Homebrew or system scripts; processes are launched directly, never through a shell.
- The only third-party Swift code is ZIPFoundation.
- Network is used only by the Text tab (OpenRouter) and "Open in Maps".
- About 19,500 lines of Swift and 224 XCTest tests, including real RAW files from 8 cameras by 7 makers.
- Phone version: React and TypeScript, about 7,700 lines, 46 unit tests and 156 browser tests in WebKit. See [web/README.md](web/README.md).
- Everything is in English and Russian and switches at once: about 500 UI strings and a dictionary with 9,600+ names of metadata fields
  and 2,000+ of their values (`Localization/`).

## Build from source

```bash
scripts/build_vendor.sh all   # builds Perl, fetches ExifTool and FFmpeg (pinned checksums)
scripts/fetch_raw_fixtures.sh # CC0 RAW samples from raw.pixls.us, tests only
scripts/test.sh               # build + all tests, fails on any warning
scripts/release.sh            # builds build/release/Blank.dmg
```

Requires macOS 26, Xcode 27, Apple Silicon. The app is ad-hoc signed and not sandboxed.

## How it was made

I wrote the product spec: priorities, formats, safety rules, UI. Claude Code implemented it stage by stage, with tests at every step.

- **November 2026, first version** (Claude Opus 5.5): the Mac app in about three hours of agent time. The time, cost, 15 stages and code
  size are in the [facts PDF](docs/blank-facts.pdf).
- **December 2026** (Claude Opus 5.6): a full review, the converter, Excel and PowerPoint, the phone version, metadata fields in two
  languages.

## Licenses

The code of Blank is under the [MIT license](LICENSE). Bundled tools keep their own licenses (on the Mac: Settings → Licenses of
built-in tools, on the phone: Settings → Licenses): FFmpeg is GPL v3, Perl and ExifTool use the Artistic License / GPL. Blank starts them as separate programs. The source of FFmpeg in the Mac app:
[ffmpeg-9.0.2.tar.xz](https://ffmpeg.org/releases/ffmpeg-9.0.2.tar.xz) and the
[build script with all its libraries](https://git.martin-riedl.de/ffmpeg/build-script). Test RAW samples are CC0 (raw.pixls.us).
