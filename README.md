# Blank

**A native macOS app that strips hidden metadata from your files and rewrites texts without breaking their structure.**
Offline by default, no telemetry, no accounts, no subscriptions.

> Every photo carries GPS coordinates, the camera serial number and the exact second it was taken.
> Every PDF and DOCX remembers its author, editors and software. Blank shows you all of it and removes it
> safely, without touching a single pixel, audio sample or line of text.

**[Engineering notes](docs/ENGINEERING.md)**: architecture, how every change is verified, and the tricky
problems along the way (Perl vs. a newer SDK, Nikon serial numbers as decryption keys, PDFs that change
their text when rebuilt, a 2× faster video pipeline).

**[Interesting facts (PDF)](docs/blank-facts.pdf)**: how Blank was built in one day, with the time, cost, stages
and code size in numbers and charts.

![A photo with GPS coordinates, camera, author and software shown before cleaning](docs/screenshots/media.jpg)

| After Boom: nothing informative left | Masking preview: before / after |
|---|---|
| ![Five files cleaned, 0 fields with information left](docs/screenshots/boom.jpg) | ![Before/after slider with the exact masking parameters](docs/screenshots/masking.jpg) |

![Text tab: stock AI phrases highlighted, sentence rhythm and dashes counted](docs/screenshots/text.jpg)

<sub>Screenshots use made-up demo data. Sample photo: Leica M8 RAW from raw.pixls.us (CC0).</sub>

## Media

- **Boom**: removes everything informative and keeps only what a file needs to open correctly.
- **Presets**: "GPS only" or "Keep essentials" (capture date and camera stay, everything else goes).
- **See before you delete**: every field, grouped into important / secondary / technical; GPS on a map; AI-generation traces (C2PA, ComfyUI/Stable Diffusion prompts) flagged.
- **Manual and batch editing**: edit or delete single fields, shift dates across hundreds of files.
- **Masking**: subtle randomized crop, rotation, tone and noise changes, so a photo or video is no longer a byte- or perceptual-hash match of the original, with a before/after preview.
- **Safe by design**: work on a copy, verify, then replace atomically; the original goes to the Trash. If anything fails, the original is untouched.

| Category | Formats |
|---|---|
| Photo | JPEG, PNG, HEIC/HEIF, WebP, TIFF, GIF, AVIF, BMP, SVG |
| RAW | DNG, CR2, CR3 (Canon), NEF (Nikon), ARW (Sony), RAF (Fujifilm), ORF (Olympus/OM), RW2 (Panasonic) |
| Video | MP4, MOV, M4V, MKV, WebM, AVI, MPEG, 3GP |
| Audio | MP3, M4A, WAV, FLAC, OGG, Opus, AIFF |
| Documents | PDF, DOCX |

### How "safe" is verified

| Format | Check after cleaning |
|---|---|
| Photo, RAW | SHA-256 of every decoded frame must be identical |
| Video, audio | SHA-256 of every stream's packets must be identical (no re-encoding) |
| PDF | Same pages and the same text on every page |
| DOCX | Same text, every XML part still well-formed |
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
- About 14,500 lines of Swift, 149 XCTest tests, including real RAW files from 8 cameras by 7 makers, 333 UI strings in English and Russian.

## Build

```bash
scripts/build_vendor.sh all   # builds Perl, fetches ExifTool and FFmpeg (pinned checksums)
scripts/fetch_raw_fixtures.sh # CC0 RAW samples from raw.pixls.us, tests only
scripts/test.sh               # build + all tests, fails on any warning
```

Requires macOS 26, Xcode 27, Apple Silicon. Ad-hoc signed, not sandboxed, for personal use.

## How it was made

I wrote the product spec: priorities, formats, safety rules, UI. Claude Code (Claude Opus 5.5) implemented it
stage by stage, with tests at every step, in about three hours of agent time.
The numbers behind this (time, cost, the 15 stages, code and app size) are in the
[interesting facts PDF](docs/blank-facts.pdf).

## Licenses

Bundled tools keep their own licenses (see `Vendor/Tools/licenses`): FFmpeg is GPL v3, Perl and ExifTool use
the Artistic License / GPL. Test RAW samples are CC0 (raw.pixls.us).
