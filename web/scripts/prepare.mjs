// Prepares what the phone version shares with the Mac app or takes from packages:
// - public/tools/*.bin   exiftool (Perl) and ffmpeg for the browser, gzip-compressed, name = content hash
// - public/cmaps        tables of pdf.js for Asian fonts
// - public/pdf-fonts    fonts of pdf.js for files that do not carry their own
// - src/generated/*      UI strings, field rules, prompts and stop-lists taken from the Mac sources
import { createHash } from 'node:crypto'
import { cpSync, existsSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { gzipSync } from 'node:zlib'
import { licenses } from './licenses.mjs'
import { padLargeFunctions } from './pad-wasm.mjs'

const web = join(dirname(fileURLToPath(import.meta.url)), '..')
const repo = join(web, '..')
const generated = join(web, 'src/generated')
const tools = join(web, 'public/tools')
mkdirSync(generated, { recursive: true })
mkdirSync(tools, { recursive: true })

const read = (path) => readFileSync(join(repo, path), 'utf8')
const fail = (message) => { console.error('prepare: ' + message); process.exit(1) }

function writeIfChanged(path, content) {
  if (!existsSync(path) || readFileSync(path, 'utf8') !== content) writeFileSync(path, content)
}

// MARK: Tools

/** The exiftool script is embedded in the package as a template literal. */
function exiftoolScript() {
  const source = readFileSync(join(web, 'node_modules/@uswriting/exiftool/dist/esm/index.js'), 'utf8')
  const start = source.indexOf('`use strict;')
  if (start < 0) fail('exiftool script not found in the package')
  let end = start + 1
  while (source[end] !== '`') end += source[end] === '\\' ? 2 : 1
  const literal = source.slice(start, end + 1)
  if (/(^|[^\\])\$\{/.test(literal)) fail('unexpected substitution in the exiftool script')
  // eslint-disable-next-line no-new-func -- a string constant from a pinned package
  return new Function('return ' + literal)()
}

const sources = {
  perl: () => padLargeFunctions(readFileSync(join(web, 'node_modules/@6over3/zeroperl-ts/dist/esm/zeroperl.wasm')), 10_000),
  exiftool: () => Buffer.from(exiftoolScript(), 'utf8'),
  ffmpeg: () => padLargeFunctions(readFileSync(join(web, 'node_modules/@ffmpeg/core/dist/esm/ffmpeg-core.wasm')), 30_000),
}
const manifest = {}
for (const [name, load] of Object.entries(sources)) {
  const data = load()
  const hash = createHash('sha256').update(data).digest('hex')
  const file = `${name}-${hash.slice(0, 10)}.bin`
  const path = join(tools, file)
  if (!existsSync(path)) {
    for (const old of readdirSync(tools)) if (old.startsWith(name + '-')) rmSync(join(tools, old))
    writeFileSync(path, gzipSync(data, { level: 9 }))
  }
  manifest[name] = { file, size: data.length, packed: readFileSync(path).length, sha256: hash }
}
writeIfChanged(join(generated, 'tools.json'), JSON.stringify(manifest, null, 2) + '\n')

// MARK: UI strings

const strings = {}
for (const path of ['Localization/strings.txt', 'web/strings.txt']) {
  for (const [index, line] of read(path).split('\n').entries()) {
    if (!line.trim() || line.startsWith('#')) continue
    const parts = line.split('¦').map((part) => part.trim())
    if (parts.length !== 3) fail(`${path}:${index + 1}: expected "key ¦ English ¦ Russian"`)
    strings[parts[0]] = [parts[1], parts[2]]
  }
}
writeIfChanged(join(generated, 'strings.json'), JSON.stringify(strings))

// MARK: Names and values of metadata fields (scripts/gen_strings.swift does the same for the Mac app)

const dataLines = (path) => read(path).split('\n').map((text, index) => ({ text: text.trim(), at: `${path}:${index + 1}` })).filter(({ text }) => text && !text.startsWith('#'))
const columns = (text) => text.split('¦').map((part) => part.trim())
/** Case, spaces and - _ . do not matter in names of fields (the same rule is in src/app/fields.ts). */
const fieldKey = (name) => name.toLowerCase().replace(/[-_. ]/g, '')
const names = {}
for (const { text, at } of dataLines('Localization/fields.txt')) {
  const [name, ...rest] = columns(text)
  if (rest.length < 2 || rest.length > 3 || rest.some((part) => !part) || (rest[2] ?? '*') !== '*') fail(`${at}: expected "name ¦ English ¦ Russian"`)
  if (names[fieldKey(name)]) fail(`${at}: ${name} is there twice`)
  names[fieldKey(name)] = rest
}
const rule = (parts, at) => {
  if (parts.length !== 3 || parts.some((part) => !part)) fail(`${at}: expected 3 columns`)
  const pattern = /^\/.*\/$/.test(parts[0]) ? parts[0].slice(1, -1) : `^${parts[0].replace(/[\\^$.*+?()[\]{}|/]/g, '\\$&')}$`
  new RegExp(pattern, 'u') // a pattern that JavaScript does not understand stops here
  return [pattern, parts[1], parts[2]]
}
const values = { names, common: {}, single: {}, patterns: [], remarks: [], free: [] }
for (const { text, at } of dataLines('Localization/values.txt')) {
  if (text.startsWith('free: ')) { values.free = text.slice(6).split(' ').map(fieldKey); continue }
  if (text.startsWith('! ')) { values.remarks.push(rule(columns(text.slice(2)), at)); continue }
  if (text.startsWith('/')) { values.patterns.push(rule(columns(text), at)); continue }
  const [value, russian] = columns(text)
  if (!value || !russian) fail(`${at}: expected "value ¦ Russian"`)
  const colon = value.indexOf(': ')
  if (colon > 0 && names[fieldKey(value.slice(0, colon))]?.length === 3) values.single[`${fieldKey(value.slice(0, colon))}:${value.slice(colon + 2)}`] = russian
  else values.common[value] = russian
}
writeIfChanged(join(generated, 'fields.json'), JSON.stringify(values))

// MARK: Lists from the Swift sources

/** All string literals of `name: Type = [ … ]` in a Swift file. */
function swiftList(source, name) {
  const start = source.search(new RegExp(`static let ${name}\\b[^=]*=\\s*\\[`))
  if (start < 0) fail(`list ${name} not found`)
  const open = source.indexOf('[', source.indexOf('=', start))
  const body = source.slice(open, source.indexOf('\n    ]', open) + 1 || undefined)
  const oneLine = source.slice(open, source.indexOf('\n', open))
  const text = /\]\s*$/.test(oneLine) ? oneLine : body
  const list = [...text.replace(/^\s*\/\/.*$/gm, '').matchAll(/"((?:[^"\\]|\\.)*)"/g)].map((m) => m[1].replace(/\\(.)/g, '$1'))
  if (list.length === 0) fail(`list ${name} is empty`)
  return list
}
const classifier = read('Blank/Media/Metadata/FieldClassifier.swift')
const rules = {}
for (const name of ['technicalGroupPrefixes', 'technicalNames', 'technicalPrefixes', 'gpsWords', 'deviceNames', 'identifierNames',
  'authorNames', 'softwareNames', 'aiNames', 'aiGroupPrefixes']) rules[name] = swiftList(classifier, name)
const aiValue = classifier.match(/aiValueRegex[\s\S]*?pattern: #"([\s\S]*?)"#/)
if (!aiValue) fail('aiValueRegex not found')
rules.aiValue = aiValue[1]
writeIfChanged(join(generated, 'rules.json'), JSON.stringify(rules))

/** Rows of a table in OfficeRules.swift: .init("Name", in: #"…"#, find: #"…"#, put: #"…"#, hidden: true), one per line. */
const office = read('Blank/Media/Cleaning/OfficeRules.swift')
function officeRows(name) {
  const block = office.slice(office.indexOf(`static let ${name}: [OfficeRule] = [`)).split('\n    ]')[0]
  const lines = block.split('\n').filter((line) => line.trim().startsWith('.init('))
  const rows = lines.map((line) => {
    const match = line.match(/\.init\("(\w+)", in: #"(.*)"#, find: #"(.*)"#, put: #"(.*)"#(, hidden: true)?\),$/)
    if (!match) fail(`OfficeRules.swift, ${name}: cannot read the row ${line.trim().slice(0, 80)}`)
    const [, field, part, find, put, hidden] = match
    for (const pattern of [part, find]) new RegExp(pattern, 'gi') // a pattern that JavaScript does not understand stops here
    return { field, part, find, put, hidden: hidden !== undefined }
  })
  return rows.length ? rows : fail(`OfficeRules.swift: table ${name} is empty`)
}
writeIfChanged(join(generated, 'office.json'), JSON.stringify({ rows: officeRows('rows'), removedParts: officeRows('removedParts') }))

// MARK: Prompts and stop-lists

const options = read('Blank/Text/Rewrite/RewriteOptions.swift')
function multiline(source, name) {
  const match = source.match(new RegExp(`static let ${name}(?:: String)? = """\\n([\\s\\S]*?)\\n( *)"""`))
  if (!match) fail(`text ${name} not found`)
  return match[1].split('\n').map((line) => line.startsWith(match[2]) ? line.slice(match[2].length) : line.trimStart())
    .join('\n').replace(/\\\n/g, '').replace(/\\(["\\])/g, '$1')
}
const cases = (block) => Object.fromEntries([...block.matchAll(/case \.(\w+): "((?:[^"\\]|\\.)*)"/g)].map((m) => [m[1], m[2]]))
const levels = cases(options.slice(options.indexOf('enum RewriteLevel'), options.indexOf('enum RewriteStyle')))
const styles = cases(options.slice(options.indexOf('enum RewriteStyle'), options.indexOf('/// Price of a model')))
const builder = read('Blank/Text/Rewrite/PromptBuilder.swift')
const line = (name) => builder.match(new RegExp(`static let ${name} = "((?:[^"\\\\]|\\\\.)*)"`))?.[1] ?? fail(`text ${name} not found`)
const tip = (language) => {
  const match = options.match(new RegExp(`case "${language}":\\n\\s*"""\\n([\\s\\S]*?)\\n\\s*"""`))
  return match ? match[1].trim().replace(/\\(["\\])/g, '$1') : fail(`tips for ${language} not found`)
}
writeIfChanged(join(generated, 'prompts.json'), JSON.stringify({
  system: multiline(options, 'system'), levels, styles, tips: { ru: tip('ru'), en: tip('en') },
  secondPass: line('secondPassLevel'), fixPass: line('fixPassLevel'),
  stoplistRU: swiftList(options, 'russian'), stoplistEN: swiftList(options, 'english'),
}))
if (!existsSync(join(web, 'public/pdf-fonts'))) cpSync(join(web, 'node_modules/pdfjs-dist/standard_fonts'), join(web, 'public/pdf-fonts'), { recursive: true })
if (!existsSync(join(web, 'public/cmaps'))) cpSync(join(web, 'node_modules/pdfjs-dist/cmaps'), join(web, 'public/cmaps'), { recursive: true })
writeIfChanged(join(web, 'public/licenses.txt'), licenses(web))
console.log(`prepared: ${Object.keys(strings).length} strings, ${Object.keys(names).length} names of fields, tools ${(Object.values(manifest).reduce((sum, t) => sum + t.packed, 0) / 1e6).toFixed(1)} MB packed`)
