// Collects the licences of everything that ends up in the built app → public/licenses.txt (called by prepare.mjs).
import { existsSync, readFileSync, readdirSync } from 'node:fs'
import { join } from 'node:path'

const PACKAGES = ['react', 'react-dom', 'scheduler', 'pdfjs-dist', '@cantoo/pdf-lib', '@pdf-lib/fontkit', 'pako', 'fflate', 'culori', 'html-entities', 'node-html-better-parser', 'tslib',
  '@6over3/zeroperl-ts', '@uswriting/exiftool', '@ffmpeg/core', '@expo-google-fonts/pt-sans', 'workbox-window', 'workbox-core', 'workbox-precaching', 'workbox-routing', 'workbox-strategies']
const line = '='.repeat(72)

/** What the packages carry inside. */
const NOTES = {
  '@6over3/zeroperl-ts': 'Contains Perl 5 compiled to WebAssembly.\nPerl: GNU GPL version 1 or later, or the Artistic License. Source: https://www.perl.org/get.html\nBuild scripts: https://github.com/6over3/zeroperl\nChanged only by filler bytes that are never executed (web/scripts/pad-wasm.mjs).',
  '@uswriting/exiftool': 'Contains ExifTool by Phil Harvey.\nExifTool: the same terms as Perl. Source: https://exiftool.org and https://github.com/exiftool/exiftool',
  '@ffmpeg/core': 'FFmpeg 9.0.2 with its libraries compiled to WebAssembly, run as a separate program.\nChanged only by filler bytes that are never executed (web/scripts/pad-wasm.mjs, it saves memory in Safari).\nLicence: GNU GPL version 2 or later. The full source code, build scripts included:\nhttps://github.com/ffmpegwasm/ffmpeg.wasm (package @ffmpeg/core 0.13.0)\nhttps://ffmpeg.org/releases/ffmpeg-9.0.2.tar.xz',
  '@expo-google-fonts/pt-sans': 'PT Sans by ParaType, used in saved PDF files. SIL Open Font License 1.1.',
}

export function licenses(web) {
  const out = ['The app Blank uses the following programs, libraries and fonts. The code of Blank itself is under the MIT licence:\nhttps://github.com/aitela3d/blank-macos\n']
  for (const name of PACKAGES) {
    const folder = join(web, 'node_modules', name)
    if (!existsSync(join(folder, 'package.json'))) throw new Error(`licences: ${name} is not installed`)
    const info = JSON.parse(readFileSync(join(folder, 'package.json'), 'utf8'))
    out.push(`${line}\n${info.name} ${info.version}\nLicence: ${info.license ?? 'see the source'}\nSource: https://www.npmjs.com/package/${info.name}`)
    if (NOTES[name]) out.push(NOTES[name])
    for (const file of readdirSync(folder).filter((entry) => /^(licen[cs]e|copying)/i.test(entry)).sort()) out.push('', readFileSync(join(folder, file), 'utf8').replace(/^\uFEFF/, '').trim())
    out.push('')
  }
  const perl = (file) => readFileSync(join(web, '../Vendor/Tools/licenses', file), 'latin1').trim()
  out.push(`${line}\nCMap files by Adobe (part of pdfjs-dist)\n`, readFileSync(join(web, 'node_modules/pdfjs-dist/cmaps/LICENSE'), 'utf8').trim(), '')
  for (const [name, file] of [['Liberation Sans', 'LICENSE_LIBERATION'], ['Foxit fonts', 'LICENSE_FOXIT']]) {
    out.push(`${line}\n${name} (part of pdfjs-dist)\n`, readFileSync(join(web, 'node_modules/pdfjs-dist/standard_fonts', file), 'utf8').trim(), '')
  }
  out.push(`${line}\nPerl and ExifTool: the Artistic License\n`, perl('perl-Artistic.txt'), '')
  return out.join('\n') + '\n'
}
