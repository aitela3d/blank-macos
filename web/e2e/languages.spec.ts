import { expect, test, type Page } from '@playwright/test'
import { join } from 'node:path'
import { folder } from './fixtures.mjs'
import { fakeOpenRouter } from './openrouter'

/** Every screen and every sheet in both languages: no Russian letters in English, no stray English words in Russian. */
const files = ['a.jpg', 'a.heic', 'a.png', 'a.cr2', 'a.mp4', 'a.mkv', 'a.mp3', 'a.pdf', 'a.docx', 'a.svg', 'excel.xlsx', 'powerpoint.pptx', 'c2pa.jpg']
/** Names of programs, formats and settings that are the same in Russian. */
const names = new Set(('Blank Boom GPS PDF RAW EXIF HEIC JPEG JPG PNG WebP TIFF GIF AVIF SVG MP MOV WAV FLAC AAC M4A MP3 MP4 DOCX XLSX PPTX EPUB TXT MD Word Excel PowerPoint '
  + 'OpenRouter API ID iPhone iOS Safari ISO XMP IPTC ICC RGB sRGB USD Markdown RU EN English exiftool ffmpeg Perl Live Photo HDR FPS MIME CRC UUID AI Adobe Apple Photoshop Finder macOS Windows '
  + 'IFD0 YCbCr WB Android iTunes ID3 MPEG RIFF QuickTime Matroska Vorbis Zip ZIP Canon JFIF CFA TV AF AE EV LV VRD C2PA CR2 MKV Pro Mac HEVC FlashPix RGGB SET TTL EBML SharePoint Claude Sonnet Anthropic DeepSeek Flash KB').split(' ').map((name) => name.toLowerCase()))

const visible = (page: Page) => page.evaluate(() => {
  const skip = '.content, .name, h1.long, textarea, .group, .origin'
  const out: string[] = []
  const walk = (node: Node) => {
    if (node instanceof Element && node.matches(skip)) return
    if (node.nodeType === Node.TEXT_NODE && node.textContent!.trim()) out.push(node.textContent!.trim())
    if (node instanceof Element) for (const name of ['aria-label', 'placeholder', 'title']) { const value = node.getAttribute(name); if (value) out.push(value) }
    node.childNodes.forEach(walk)
  }
  walk(document.body)
  return out
})
const problems: string[] = []
async function check(page: Page, language: 'ru' | 'en', where: string) {
  for (const text of await visible(page)) {
    // The second one is a field that the author of the sample invented.
    if (['Русский', 'English', 'Project Code'].includes(text)) continue
    if (language === 'en') { if (/[а-яё]/i.test(text)) problems.push(`${where}: ${text}`); continue }
    const words = text.replace(/«[^»]*»|https?:\S+|\S+\.(jpg|heic|png|cr2|mp4|mkv|mp3|pdf|docx|svg|xlsx|pptx)/g, ' ').match(/[A-Za-z][A-Za-z0-9]{2,}/g) ?? []
    const foreign = words.filter((word) => !names.has(word.toLowerCase()))
    if (foreign.length) problems.push(`${where}: ${foreign.join(' ')} — ${text.slice(0, 120)}`)
  }
}

for (const language of ['ru', 'en'] as const) {
  const T = (ru: string, en: string) => (language === 'ru' ? ru : en)
  test(`no mixed languages: files (${language})`, async ({ page }) => {
    problems.length = 0
    await page.addInitScript((value) => localStorage.setItem('blank.settings', JSON.stringify({ language: value })), language)
    await page.goto('/blank/')
    await check(page, language, 'empty list')
    await page.locator('.empty button').last().click()
    await check(page, language, 'sheet about HEIC')
    await page.keyboard.press('Escape')
    await page.getByTestId('files').setInputFiles(files.map((name) => join(folder, name)))
    await expect(page.getByRole('button', { name: /^Boom/ })).toBeEnabled({ timeout: 40_000 })
    await check(page, language, 'list')
    await page.getByRole('button', { name: T('Другие действия', 'More actions') }).click()
    await check(page, language, 'more actions')
    await page.getByRole('button', { name: T('Изменить', 'Edit') }).first().click()
    await check(page, language, 'edit several files')
    await page.keyboard.press('Escape')
    await page.getByRole('button', { name: T('Конвертировать', 'Convert') }).click()
    await check(page, language, 'convert')
    await page.keyboard.press('Escape')
    for (const [index, name] of files.entries()) {
      await page.evaluate((id) => { location.hash = `#/media/${id}` }, index + 1)
      await expect(page.locator('.meta').first()).toBeVisible()
      const technical = page.locator('button[aria-expanded=false]')
      if (await technical.count()) await technical.first().click()
      await check(page, language, name)
    }
    await page.goto('/blank/#/media/1')
    await page.locator('.meta').first().click()
    await check(page, language, 'one field')
    expect(problems).toEqual([])
  })

  test(`no mixed languages: texts and settings (${language})`, async ({ page }) => {
    problems.length = 0
    await fakeOpenRouter(page, (text) => text)
    await page.addInitScript((value) => { if (!localStorage.getItem('blank.settings')) localStorage.setItem('blank.settings', JSON.stringify({ language: value, favorites: ['a/b'], model: 'a/b' })) }, language)
    for (const path of ['text', 'history', 'settings', 'settings/models', 'settings/prompt', 'settings/stoplists']) {
      await page.goto(`/blank/#/${path}`)
      await expect(page.locator('main')).toBeVisible()
      await page.waitForTimeout(250)
      if (!/prompt|stoplists/.test(path)) await check(page, language, path)
    }
    await page.goto('/blank/#/settings')
    expect(await page.evaluate(() => document.documentElement.lang)).toBe(language)
    expect(problems).toEqual([])
  })
}

test('a message shown before the switch follows the language', async ({ page }) => {
  await page.addInitScript(() => { if (!localStorage.getItem('blank.settings')) localStorage.setItem('blank.settings', '{"language":"ru"}') })
  await page.goto('/blank/#/text')
  await page.locator('input[type=file]').setInputFiles({ name: 'bad.docx', mimeType: 'application/octet-stream', buffer: Buffer.from('no zip') })
  await expect(page.getByText('Не удалось открыть файл.')).toBeVisible()
  await page.evaluate(() => { location.hash = '#/settings' })
  await page.getByRole('radio', { name: 'English' }).click()
  await page.evaluate(() => { location.hash = '#/text' })
  await expect(page.getByText('The file could not be opened.')).toBeVisible()
})
