# Blank for iPhone

The phone version of Blank: a web app that is added to the Home Screen and works without the internet.
Files are processed on the phone and are never uploaded. Only the Text tab uses the network (OpenRouter).

## What is different from the Mac app

- No masking.
- Converting is limited to what an old iPhone does in seconds (see below).
- A web page cannot replace a photo in Photos: results are copies that you save or share.
- iPhone converts HEIC to JPEG before it gives a photo to a web page, unless "Current" is chosen in the photo
  picker ("…" → Options → Format). The app explains this and says when it happened.
- PDF files are cleaned by our own code (`src/engine/pdf.ts`) instead of PDFKit.
- History, settings and the OpenRouter key stay on the phone; nothing is synchronised with the Mac.

## How it works

| Part | Where |
|---|---|
| exiftool (Perl) and ffmpeg compiled to WebAssembly, in a worker | `src/engine/` |
| Same rules, texts and stop-lists as the Mac app, taken from its sources at build time | `scripts/prepare.mjs` → `src/generated/` |
| UI strings that only the phone has | `strings.txt` (`key ¦ English ¦ Русский`) |
| Names and values of metadata fields | `../Localization/fields.txt` and `values.txt`, the same for the Mac |
| Screens | `src/media`, `src/text`, `src/history`, `src/settings` |

Every cleaned file is checked like on the Mac: the same picture data or stream packets (SHA-256), then the metadata
is read back.

**Converting.** Only light work, so that the phone stays cool:

| From | To | How |
|---|---|---|
| Photos, SVG | JPEG, PNG, GIF, PDF | Safari's own encoder |
| Photos, SVG | WebP | ffmpeg |
| RAW | the same | the JPEG that the camera put into the file; it may be smaller than the RAW picture |
| Video (H.264, HEVC) | MP4, MOV | copied without recompression; other codecs are left for the Mac |
| Video, audio | MP3, M4A, WAV | copied when possible, otherwise encoded |

Safari returns PNG data under the name of HEIC, AVIF or TIFF, so these are not offered and the first bytes of every
result are checked. Measured in the simulator on an M2 Pro: a 12-megapixel photo 0.6–1.4 s, a 4-minute song to MP3
2.2 s, a minute of 1080p video 2.3 s. Peak memory: about 730 MB for thirty 12-megapixel photos, 1.4 GB for one
48-megapixel WebP.

**Excel and PowerPoint.** The table of places with personal data is taken from the Mac app (`OfficeRules.swift`). Documents
up to 120 MB (300 MB unpacked) are cleaned; a bigger one is left for the Mac.

**Memory.** iOS closes a page that uses too much memory. Large files stay on disk (origin private file system) and
are read and written in 1 MB blocks (`src/engine/blocks.ts`). Safari's optimising compiler needed more than 1 GB for
a few dozen huge functions of Perl and ffmpeg; `scripts/pad-wasm.mjs` makes it skip them. Measured with a 600 MB
video: about 850 MB at the peak instead of 3 GB.

**Home Screen.** The status bar style must stay `default`: with `black-translucent` iOS 27 draws the page away from
where it takes taps.

**Updates.** The app looks for a new version at every start, shows a dot on Settings and waits for "Update".

## Commands

The licence texts of Perl come from `Vendor/Tools`: run `scripts/build_vendor.sh all` in the root once before.

```bash
npm ci
npm run dev        # http://localhost:5175/blank/
npm test           # unit tests
npm run e2e        # browser tests in WebKit (needs the bundled ffmpeg and exiftool of the Mac app)
npm run build      # dist/
```

Browser tests can be split: `npx playwright test --shard=1/4 --workers=3`.
Publishing: `scripts/publish_web.sh` in the root of the repository (`--dry-run` shows what would be published).
