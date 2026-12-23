import { expect, test as base, type Page } from '@playwright/test'
import { readFileSync } from 'node:fs'
import { execFileSync, spawnSync } from 'node:child_process'
import { mkdtempSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { photoTargets, type ConvertValues, type VideoTarget, type PhotoTarget, type AudioTarget } from '../src/engine/convert-options'
import type { BatchValues, ChangeTask, FieldAction } from '../src/engine/types'
import type { harness as Harness } from './harness'
import { folder } from './fixtures.mjs'

/** Real files of every format through the real tools (exiftool and ffmpeg in WebKit). */
declare global { interface Window { harness: typeof Harness } }
type Result = { status?: string; error?: unknown; notes?: string[]; reason?: { key: string }; before?: Brief; after?: Brief; name?: string; size?: number }
interface Brief { fields: string[]; gps: { latitude: number } | null; all: number; unknown: string[] }

/** One page for all tests of a process: the tools are loaded and prepared once. */
const test = base.extend<object, { engine: Page }>({
  engine: [async ({ browser }, use) => {
    const page = await browser.newPage()
    await page.route('**/samples/**', (route) => route.fulfill({ body: readFileSync(join(folder, decodeURIComponent(new URL(route.request().url()).pathname.split('/samples/')[1]!))), contentType: 'application/octet-stream' }))
    await page.goto('http://localhost:4176/blank/e2e/harness.html')
    await page.waitForFunction(() => 'harness' in window)
    await use(page)
    await page.close()
  }, { scope: 'worker' }],
})
type Task = ChangeTask | { kind: 'convert'; values: ConvertValues }
const run = (page: Page, name: string, task: Task) => page.evaluate(([file, job]) => window.harness.run(`/blank/samples/${file}`, file, job, false), [name, task] as const) as Promise<Result>
const text = (result: Result) => result.after!.fields.join('\n')

const photos = ['a.jpg', 'a.heic', 'a.tiff', 'a.avif', 'a.webp', 'a.png']
const raws = ['a.cr2', 'a.cr3', 'a.dng', 'a.nef', 'a.arw', 'a.raf', 'a.orf', 'a.rw2']
const videos = ['a.mp4', 'a.mov', 'a.m4v', 'a.3gp', 'a.mkv', 'a.webm', 'a.avi']
const sounds = ['a.mp3', 'a.m4a', 'a.wav', 'a.flac', 'a.ogg', 'a.opus', 'a.aiff']
const office = ['excel.xlsx', 'powerpoint.pptx', 'libreoffice.xlsx', 'libreoffice.pptx']

test.describe('Boom removes everything', () => {
  for (const name of [...photos, ...raws, ...videos, ...sounds, 'a.gif', 'a.svg', 'a.pdf', 'note.pdf', 'a.docx', 'c2pa.jpg', 'wide.mov', ...office]) {
    test(name, async ({ engine: page }) => {
      const result = await run(page, name, { kind: 'clean', preset: 'boom' })
      expect(result).toMatchObject({ status: 'done' })
      expect(result.before!.fields.length).toBeGreaterThan(0)
      expect(result.after!.fields).toEqual([])
      expect(result.after!.gps).toBeNull()
      expect([...result.before!.unknown, ...result.after!.unknown]).toEqual([])
    })
  }
  for (const name of ['a.bmp', 'a.mpg']) test(`${name}: nothing to remove`, async ({ engine: page }) => { expect(await run(page, name, { kind: 'clean', preset: 'boom' })).toMatchObject({ status: 'unchanged' }) })
})

test('PDF pages are drawn with fonts that the site really has', async ({ engine: page }) => {
  const fonts: string[] = []
  const listen = (response: { url(): string }) => { if (/\.(ttf|pfb)$/.test(response.url())) fonts.push(new URL(response.url()).pathname) }
  page.context().on('response', listen)
  try { expect(await run(page, 'note.pdf', { kind: 'clean', preset: 'boom' })).toMatchObject({ status: 'done' }) } finally { page.context().off('response', listen) }
  expect(fonts.length).toBeGreaterThan(0)
  expect(fonts.filter((path) => !path.startsWith('/blank/pdf-fonts/'))).toEqual([])
})

test.describe('only the location', () => {
  for (const name of [...photos, 'a.mp4', 'a.mov', 'a.mkv', 'a.mp3', 'a.flac', 'a.ogg', 'a.opus', 'a.docx', 'a.pdf', 'a.svg', ...office]) {
    test(name, async ({ engine: page }) => {
      const result = await run(page, name, { kind: 'clean', preset: 'gpsOnly' })
      expect(result).toMatchObject({ status: 'done' })
      expect(result.after!.gps).toBeNull()
      expect(text(result)).not.toMatch(/55\.75|gps|location/i)
      if (name !== 'a.svg') expect(text(result)).toMatch(/Ivan/)
    })
  }
})

test.describe('the essentials stay', () => {
  for (const name of ['a.jpg', 'a.heic', 'a.cr2', 'a.cr3']) {
    test(name, async ({ engine: page }) => {
      const result = await run(page, name, { kind: 'clean', preset: 'keepEssentials' })
      expect(result).toMatchObject({ status: 'done' })
      expect(text(result)).toMatch(/DateTimeOriginal=\d{4}:/)
      if (!/cr\d$/.test(name)) expect(text(result)).toMatch(/:Model=/) // always stays in RAW and is not counted there
      expect(text(result)).not.toMatch(/GPS|SerialNumber|Ivan/)
    })
  }
})

test.describe('one field', () => {
  const edits: [string, string, string, FieldAction, string?][] = [
    ['a.jpg', 'IFD0', 'Model', { kind: 'set', value: 'Новая модель' }], ['a.jpg', 'IFD0', 'Artist', { kind: 'delete' }],
    ['a.heic', 'IFD0', 'Make', { kind: 'set', value: 'Nikon' }], ['a.webp', 'IFD0', 'Artist', { kind: 'delete' }], ['a.tiff', 'IFD0', 'Artist', { kind: 'set', value: 'Анна' }],
    ['a.png', 'PNG', 'Comment', { kind: 'delete' }], ['a.cr2', 'ExifIFD', 'DateTimeOriginal', { kind: 'set', value: '2020:01:02 03:04:05' }], ['a.nef', 'IFD0', 'Software', { kind: 'delete' }],
    ['a.mp4', 'ItemList', 'Title', { kind: 'set', value: 'Новое название' }], ['a.mov', 'Keys', 'Title', { kind: 'delete' }],
    ['a.mkv', 'Matroska', 'Title', { kind: 'set', value: 'New title' }], ['a.webm', 'Matroska', 'Title', { kind: 'delete' }], ['a.mp3', 'ID3v2_4', 'Title', { kind: 'set', value: 'Песня' }],
    ['a.flac', 'Vorbis', 'Artist', { kind: 'delete' }], ['a.ogg', 'Vorbis', 'Title', { kind: 'set', value: 'New title' }], ['a.opus', 'Vorbis', 'Artist', { kind: 'delete' }],
    ['a.wav', 'RIFF', 'Title', { kind: 'set', value: 'New title' }], ['a.avi', 'RIFF', 'Title', { kind: 'set', value: 'New title' }], ['a.aiff', 'AIFF', 'Name', { kind: 'set', value: 'New title' }],
    ['a.pdf', 'PDF', 'Title', { kind: 'set', value: 'Открытое название' }], ['a.pdf', 'PDF', 'Author', { kind: 'delete' }],
    ['a.docx', 'DOCX-Core', 'Creator', { kind: 'set', value: 'Аноним' }], ['a.docx', 'DOCX-App', 'Company', { kind: 'delete' }],
    ['excel.xlsx', 'XLSX-Core', 'Creator', { kind: 'set', value: 'Аноним' }], ['excel.xlsx', 'XLSX', 'FilePath', { kind: 'delete' }], ['excel.xlsx', 'XLSX-Custom', 'ProjectCode', { kind: 'delete' }],
    ['powerpoint.pptx', 'PPTX', 'ChangeHistory', { kind: 'delete' }], ['powerpoint.pptx', 'PPTX', 'CommentAuthors', { kind: 'delete' }],
  ]
  for (const [name, group, field, action] of edits) {
    test(`${name} ${field} ${action.kind}`, async ({ engine: page }) => {
      const result = await run(page, name, { kind: 'edit', field: { group, name: field } as never, action })
      expect(result, JSON.stringify(result.before?.fields)).toMatchObject({ status: 'done' })
      if (action.kind === 'set') expect(text(result)).toContain(`${group}:${field}=${action.value}`)
      else expect(text(result)).not.toContain(`${group}:${field}=`)
      expect(result.after!.fields.length).toBeGreaterThan(0) // the other fields stay
    })
  }
})

test.describe('several files', () => {
  const values: BatchValues = { dateMode: 'set', date: '2020:01:02 03:04:05', shiftHours: 0, make: 'Leica', model: 'Q3', lens: 'Summilux 28', exposureTime: '1/250', fNumber: '1.7', iso: '400', focalLength: '28', author: 'Анна' }
  for (const name of ['a.jpg', 'a.heic', 'a.png', 'a.cr2', 'a.cr3', 'a.nef', 'a.mp4', 'a.mov']) {
    test(name, async ({ engine: page }) => {
      const result = await run(page, name, { kind: 'batch', values })
      expect(result).toMatchObject({ status: 'done' })
      expect(text(result)).toContain('2020:01:02')
      if (/cr\d$|nef$/.test(name)) expect(result.notes).toEqual(['batch.note.raw.camera'])
      else expect(text(result)).toMatch(/Make=Leica/)
      expect(text(result)).toContain('Анна')
    })
  }
  test('the date is shifted', async ({ engine: page }) => {
    const result = await run(page, 'a.jpg', { kind: 'batch', values: { dateMode: 'shift', date: '', shiftHours: -3 } })
    expect(text(result)).toContain('DateTimeOriginal=2026:05:01 07:00:00')
  })
})

test.describe('Excel and PowerPoint', () => {
  test('everything personal is shown', async ({ engine: page }) => {
    const excel = (await run(page, 'excel.xlsx', { kind: 'clean', preset: 'boom' }))
    const seen = excel.before!.fields.join('\n')
    for (const line of ['FilePath=C:\\Users\\ivan.testov\\Documents\\Клиенты\\', 'Printer=\\\\TESTOV-SRV\\HP LaserJet', 'CommentAuthors=Anna Reviewer; Boris Commenter', 'LastEditor=Ivan Testov']) expect(seen).toContain(line)
    expect(excel.notes).toEqual(['clean.note.links'])
    const show = (await run(page, 'powerpoint.pptx', { kind: 'clean', preset: 'boom' })).before!.fields.join('\n')
    for (const line of ['ChangeHistory=Petr Editor; revisionInfo.xml', 'Printer=TESTOV-SRV Canon', 'PPTX-Media:Title=Secret clip', 'PPTX-Media:GPSPosition=']) expect(show).toContain(line)
  })
  test('a protected or damaged file is refused', async ({ engine: page }) => {
    for (const name of ['locked.xlsx', 'damaged.pptx']) {
      const result = await run(page, name, { kind: 'clean', preset: 'boom' })
      expect(result).toMatchObject({ status: 'failed', reason: { key: 'clean.error.docx.open' } })
    }
  })
})

test.describe('special PDF files stay as they are', () => {
  for (const [name, reason] of [['signed.pdf', 'clean.skip.pdf.signed'], ['owner.pdf', 'clean.skip.pdf.encrypted'], ['locked.pdf', 'clean.skip.pdf.encrypted']] as const) {
    test(name, async ({ engine: page }) => {
      const result = await run(page, name, { kind: 'clean', preset: 'boom' })
      expect(JSON.stringify(result)).toContain(reason)
    })
  }
})

/** The results are opened by other programs: ffmpeg of the Mac app and the system (PDF). */
test.describe('converting', () => {
  const ffmpeg = join(folder, '../../../Vendor/Tools/ffmpeg/ffmpeg')
  type Choice = { photo?: PhotoTarget; video?: VideoTarget; audio?: AudioTarget; quality?: ConvertValues['quality']; removeMetadata?: boolean }
  type Converted = Result & { path: string; details?: string }
  const place = mkdtempSync(join(tmpdir(), 'blank-convert-'))
  let counter = 0
  async function convert(page: Page, name: string, choice: Choice): Promise<Converted> {
    const values: ConvertValues = { photo: 'jpeg', video: 'mp4', audio: 'mp3', quality: 'high', removeMetadata: true, ...choice }
    const result = await page.evaluate(([file, job]) => window.harness.run(`/blank/samples/${file}`, file, job), [name, { kind: 'convert', values }] as const) as Converted & { data?: string }
    if (!result.data) return result
    const path = join(place, `${++counter}-${result.name}`)
    writeFileSync(path, Buffer.from(result.data, 'base64'))
    delete result.data
    return { ...result, path }
  }
  const probe = (path: string) => (JSON.parse(execFileSync(join(folder, '../../../Vendor/Tools/ffmpeg/ffprobe'), ['-v', 'error', '-of', 'json', '-show_streams', '-show_format', path]).toString()) as
    { streams: { codec_name: string; codec_type: string; width?: number; height?: number; tags?: Record<string, string> }[]; format: { duration?: string } })
  /** How much a picture is like another one, in decibels; the size must be the same. */
  function likeness(path: string, original: string): number {
    if (path.endsWith('.pdf')) {
      execFileSync('/usr/bin/sips', ['-s', 'format', 'png', path, '--matchTo', '/System/Library/ColorSync/Profiles/sRGB Profile.icc', '--out', `${path}.png`], { stdio: 'ignore' })
      path = `${path}.png`
    }
    const log = spawnSync(ffmpeg, ['-i', path, '-i', join(folder, original), '-lavfi', '[0]format=rgb24[a];[1]format=rgb24[b];[a][b]psnr', '-frames:v', '1', '-f', 'null', '-']).stderr.toString()
    const value = /average:(\S+)/.exec(log)?.[1]
    if (!value) throw new Error(log)
    return value === 'inf' ? 99 : Number(value)
  }
  const extension = (target: string) => (target === 'jpeg' ? 'jpg' : target)

  for (const name of ['a.jpg', 'a.heic', 'a.avif', 'a.webp', 'a.png', 'a.tiff', 'a.bmp', 'a.gif', 'turned.jpg']) {
    test(`${name} into every picture format`, async ({ engine: page }) => {
      for (const target of photoTargets) {
        const result = await convert(page, name, { photo: target })
        if (extension(target) === name.split('.')[1]) { expect(result).toMatchObject({ status: 'skipped', reason: { key: 'convert.skip.same' } }); continue }
        expect(result, target).toMatchObject({ status: 'done', name: `${name.split('.')[0]}.${extension(target)}`, notes: [] })
        expect(result.after!.fields, target).toEqual([])
        expect(likeness(result.path, 'a.png'), target).toBeGreaterThan(target === 'gif' || name === 'a.gif' ? 17 : 24)
      }
    })
  }
  test('smaller files with lower quality', async ({ engine: page }) => {
    for (const photo of ['jpeg', 'webp', 'pdf'] as const) {
      const sizes: number[] = []
      for (const quality of ['high', 'medium', 'compact'] as const) {
        const result = await convert(page, 'a.heic', { photo, quality })
        expect(likeness(result.path, 'a.png')).toBeGreaterThan(20)
        sizes.push(result.size!)
      }
      expect(sizes[0]).toBeGreaterThan(sizes[1]!)
      expect(sizes[1]).toBeGreaterThan(sizes[2]!)
    }
    expect(await convert(page, 'a.jpg', { photo: 'jpeg', quality: 'compact' })).toMatchObject({ status: 'done', name: 'a.jpg' })
    expect(await convert(page, 'tiny.jpg', { photo: 'jpeg', quality: 'medium' })).toMatchObject({ status: 'skipped', reason: { key: 'convert.skip.small' } })
  })
  test('metadata stay when asked, the rotation mark does not', async ({ engine: page }) => {
    for (const photo of ['png', 'webp'] as const) {
      const result = await convert(page, 'turned.jpg', { photo, removeMetadata: false })
      expect(result).toMatchObject({ status: 'done', notes: [] })
      expect(text(result)).toContain('Ivan Testov')
      expect(likeness(result.path, 'a.png')).toBeGreaterThan(24)
    }
    const photo = await convert(page, 'a.heic', { removeMetadata: false })
    expect(text(photo)).toMatch(/Canon/)
    expect(photo.after!.gps).not.toBeNull()
    expect((await convert(page, 'a.heic', { photo: 'pdf', removeMetadata: false })).notes).toEqual(['convert.note.metadata'])
    expect(text(await convert(page, 'a.mov', { video: 'mp4', removeMetadata: false }))).toMatch(/Secret/)
    expect(text(await convert(page, 'a.flac', { audio: 'mp3', removeMetadata: false }))).toMatch(/Secret/)
  })
  test('transparency, animation, drawings', async ({ engine: page }) => {
    const pixel = (path: string, x: number) => [...execFileSync(ffmpeg, ['-v', 'error', '-i', path, '-vf', `format=rgba,crop=1:1:${x}:50`, '-frames:v', '1', '-f', 'rawvideo', '-'])]
    for (const photo of ['webp', 'gif'] as const) expect(pixel((await convert(page, 'clear.png', { photo })).path, 150)[3]).toBe(0)
    const flat = await convert(page, 'clear.png', { photo: 'jpeg' })
    expect(Math.min(...pixel(flat.path, 150))).toBeGreaterThan(250) // white, not black
    expect(pixel(flat.path, 50)[2]).toBeGreaterThan(200)
    expect(await convert(page, 'moving.gif', { photo: 'png' })).toMatchObject({ status: 'done', notes: ['convert.note.first.frame'] })
    for (const photo of photoTargets) {
      const drawing = await convert(page, 'a.svg', { photo })
      expect(drawing, JSON.stringify(drawing)).toMatchObject({ status: 'done' })
      expect(drawing.after!.fields).toEqual([])
      if (photo !== 'pdf') expect(probe(drawing.path).streams[0]).toMatchObject({ width: 2048, height: 2048 })
    }
  })
  test('RAW: the picture of the camera', async ({ engine: page }) => {
    const size = async (name: string) => { const { path } = await convert(page, name, {}); const { width, height } = probe(path).streams[0]!; return [width, height] }
    expect(await size('a.cr2')).toEqual([3456, 2304])
    expect(await size('turned.cr2')).toEqual([2304, 3456])
    expect(await size('a.cr3')).toEqual([6000, 4000])
    for (const name of ['a.nef', 'a.raf', 'a.orf', 'a.rw2']) expect(await convert(page, name, { photo: 'webp' })).toMatchObject({ status: 'done', notes: ['web.convert.raw'], after: { fields: [] } })
    for (const name of ['a.dng', 'a.arw']) expect(await convert(page, name, {})).toMatchObject({ status: 'skipped', reason: { key: 'web.convert.raw.small' } })
  })

  for (const name of videos.concat('a.mpg')) {
    test(`${name} into video and sound`, async ({ engine: page }) => {
      for (const video of ['mp4', 'mov', 'm4a', 'mp3', 'wav'] as const) {
        const result = await convert(page, name, { video })
        const wantsVideo = video === 'mp4' || video === 'mov'
        if (name.endsWith(`.${video}`)) expect(result).toMatchObject({ status: 'skipped' })
        else if (wantsVideo && /webm|avi|mpg/.test(name)) expect(result).toMatchObject({ status: 'skipped', reason: { key: 'web.convert.heavy' } })
        else {
          expect(result, `${video} ${JSON.stringify(result)}`).toMatchObject({ status: 'done' })
          expect(result.after!.fields, video).toEqual([])
          const { streams, format } = probe(result.path)
          expect(streams.map((stream) => stream.codec_name)).toEqual(wantsVideo ? ['h264', 'aac'] : [{ m4a: 'aac', mp3: 'mp3', wav: 'pcm_s16le' }[video]])
          expect(Number(format.duration)).toBeCloseTo(2, 0)
          expect(spawnSync(ffmpeg, ['-v', 'error', '-i', result.path, '-f', 'null', '-']).stderr.toString()).toBe('')
        }
      }
    })
  }
  for (const name of sounds) {
    test(`${name} into every sound format`, async ({ engine: page }) => {
      for (const audio of ['mp3', 'm4a', 'wav'] as const) {
        for (const quality of ['high', 'compact'] as const) {
          const result = await convert(page, name, { audio, quality })
          if (name.endsWith(`.${audio}`) && (quality === 'high' || audio === 'wav' || result.status === 'skipped')) { expect(result).toMatchObject({ status: 'skipped' }); continue }
          expect(result, `${audio} ${JSON.stringify(result)}`).toMatchObject({ status: 'done' })
          expect(result.after!.fields, audio).toEqual([])
          expect(Number(probe(result.path).format.duration)).toBeCloseTo(3, 0)
        }
      }
    })
  }
  test('several tracks, subtitles and no sound', async ({ engine: page }) => {
    const result = await convert(page, 'tracks.mkv', { video: 'mp4' })
    expect(result).toMatchObject({ status: 'done', notes: ['convert.note.copied'] })
    expect(probe(result.path).streams.map((stream) => [stream.codec_name, stream.tags?.language])).toEqual([['h264', 'und'], ['aac', 'rus'], ['ac3', 'eng'], ['mov_text', 'und']])
    expect(await convert(page, 'tracks.mkv', { video: 'mp3' })).toMatchObject({ status: 'done', notes: ['convert.note.first.track'] })
    expect(await convert(page, 'silent.mp4', { video: 'mov' })).toMatchObject({ status: 'done' })
    expect(await convert(page, 'silent.mp4', { video: 'mp3' })).toMatchObject({ status: 'failed', reason: { key: 'convert.error.noaudio' } })
    expect(await convert(page, 'a.pdf', {})).toMatchObject({ status: 'skipped', reason: { key: 'convert.skip.document' } })
  })
})
