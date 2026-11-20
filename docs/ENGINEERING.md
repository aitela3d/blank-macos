# Engineering notes

How Blank is built, why it is built that way, and the non-obvious problems it had to solve.

## Principles

1. **Never lose or corrupt a file.** Every change happens on a copy, is verified, and only then replaces the original.
2. **Work for years without updates.** No dependency on Homebrew, system scripting languages or online services.
   Every external tool is bundled, pinned by SHA-256 and checked at launch.
3. **Stay light.** Native Swift, no Electron, no background processes; heavy work runs off the main thread.

## Architecture

```mermaid
flowchart LR
    UI[SwiftUI views] --> VM["@MainActor @Observable view models"]
    VM --> Q[Queue: up to 4 files in parallel, cancellable]
    Q --> WA[WorkArea: private temp folder on the same volume]
    WA --> T[Transform: clean / edit / mask]
    T --> R[ProcessRunner: exiftool, ffmpeg, ffprobe]
    T --> V[ContentVerifier]
    V -->|identical content| SW[SafeWriter: atomic replace, original to Trash]
    V -->|any difference| X[Discard result, original untouched]
```

- **Swift 6 strict concurrency.** View models are `@MainActor @Observable`; processing code is `Sendable`
  structs and actors. The compiler proves there are no data races; warnings are treated as errors.
- **ProcessRunner** launches bundled executables directly (never through a shell) with a minimal environment,
  a timeout and cooperative cancellation. Output pipes are drained on background threads, so a chatty child
  process can never deadlock on a full pipe.
- **WorkArea** clones the original (APFS clone when possible) into a private folder on the same volume, so the
  final step is an atomic rename.
- **SafeWriter** moves the original to the Trash first, then moves the result into place; if that fails the
  original is put back. In "delete" mode it uses an atomic `replaceItemAt`.

## Verification after every change

| Content | How "unchanged" is proven |
|---|---|
| Photos, RAW | SHA-256 of every decoded frame (ImageIO), including all GIF/HEIC frames |
| Video, audio | SHA-256 of each stream's packets (`ffmpeg -f streamhash`): proves no re-encoding |
| PDF | Same page count and the same extracted text on every page |
| DOCX | Same text runs, and every XML part of the package still parses |
| SVG | Pixel-identical rendering at a fixed size |
| Masked files | Must decode; for photos, an SSIM test keeps "soft" and "medium" masking above 0.97 |

After writing, the metadata is read again and anything still informative is reported, so "cleaned" is never a guess.

## Problems worth telling about

**Perl crashed only on the user's macOS.** Xcode 27 ships the macOS 27 SDK while the target Mac runs macOS 26.
Perl's `Configure` found `pipe2` and `dup3`, which exist only in macOS 27, and `miniperl` segfaulted at runtime.
The fix disables both symbols and adds `-Werror=unguarded-availability-new`, so any future symbol of this kind
fails the build instead of crashing on a user's machine.

**Nikon serial numbers are decryption keys.** NEF files encrypt white balance and lens data with the camera
serial number and shutter count. Zeroing them changes the decoded picture. These fields are kept and
classified as technical. Every RAW clean-up "sweep" is kept only if the decoded pixels are bit-identical.

**Canon CR3 breaks without a GPS version.** Deleting the whole GPS directory makes some readers reject the
file, so the cleaner removes the coordinates but writes back a neutral `GPSVersionID`.

**Maker-note dates cannot be deleted.** Olympus and Panasonic store dates in fixed slots, and ExifTool's printed
form rejects month `00`. Blank writes a zero date in raw form (`-Tag#=0000:00:00 00:00:00`) and then verifies
the pixels.

**PDF metadata survives "deletion".** ExifTool edits PDFs as incremental updates, so the old author stays in
the file. Blank rebuilds the PDF with PDFKit and blanks the Info dictionary and XMP in place with the same byte
length, so cross-reference offsets stay valid. Some PDFs (for example ReportLab output with non-embedded
fonts) do not survive a Quartz rebuild: "€" turned into "¤". The rebuild is now compared with the original
text, and on any difference the original bytes are patched in place instead. If an Info dictionary or a
compressed XMP packet cannot be reached that way, the file is skipped, not half-cleaned.

**SVG without a renderer of its own.** Editors leave home-folder paths, file names and authors in SVG
(`inkscape:export-filename`, `sodipodi:docname`, RDF metadata). A byte-preserving XML tokenizer removes only
those parts; NSImage renders the file before and after, and the pixels must match.

**Rewriting text without breaking documents.** DOCX and EPUB paragraphs are read with the same byte-preserving
tokenizer. Formatting changes, links, images, numbers and quotes become placeholders like `⟦P12⟧`; the model's
answer is accepted only if every placeholder is present exactly once and in the original order, otherwise the
part is retried (up to 3 times) and finally left unchanged. Long books are split into 1500–2500-word parts at
paragraph boundaries, and the job is saved after each part so it resumes after a restart.

**Stop-list matching in linear time.** About 190 Russian and 184 English phrases are matched word by word with
a prefix-bucketed index and a light stemmer for word endings ("уникальный" also finds "уникальным"), so
highlighting a whole book does not freeze the UI.

**Video masking twice as fast.** Profiling the ffmpeg filter graph showed that an RGB-only colour-temperature
filter in the middle of the chain forced every later filter to work on RGB frames. Moving it to the end and
replacing a tiny Gaussian blur with an equivalent negative 3×3 unsharp halved the time on 4K 10-bit HEVC.

**A test that deleted a real secret.** Tests run inside the app, and one of them removed the OpenRouter key
from the user's Keychain. Tests now use their own Keychain service (detected through the XCTest environment),
and a test checks that this is so.

## Testing

- 149 XCTest tests, run by `scripts/test.sh`, which also fails on any compiler warning.
- A format matrix cleans every supported format and checks: nothing informative left, the file opens, content
  bit-identical, Finder dates reset.
- Real RAW samples from 8 cameras by 7 makers (Canon, Nikon, Sony, Leica, Fujifilm, Olympus, Panasonic; CC0 from
  raw.pixls.us, pinned by SHA-256).
- The OpenRouter client is tested against an in-process mock server (`URLProtocol`): retries, invalid answers,
  lost placeholders, pause and resume after a "restart", monthly spending limit.

## Supply chain

`scripts/build_vendor.sh` downloads Perl, Archive::Zip, ExifTool and static FFmpeg, checks each archive against
a pinned SHA-256, builds Perl from source as a relocatable install and copies the licenses. The app runs a
self-check of every tool at launch and shows the result in Settings → About.
