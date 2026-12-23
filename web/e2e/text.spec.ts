import { expect, test, type Page } from '@playwright/test'
import { unzipSync, strFromU8 } from 'fflate'
import { readFileSync } from 'node:fs'
import { docx, epub, essay } from './samples'
import { fakeOpenRouter, ready } from './openrouter'

const swap = (text: string) => text.replaceAll('город', 'посёлок').replaceAll('Важно отметить, что ', '').replaceAll('Дом', 'Старый дом').replaceAll('приехали', 'добрались')
const start = async (page: Page) => {
  await page.goto('/blank/#/text')
  await expect(page.getByRole('heading', { name: 'Текст' })).toBeVisible()
}
const paste = async (page: Page, text = essay) => {
  await page.getByRole('textbox').fill(text)
  await page.getByRole('button', { name: /Продолжить/ }).click()
}
const choose = (page: Page, name: string, buffer: Buffer) => page.locator('input[type=file]').setInputFiles({ name, mimeType: 'application/octet-stream', buffer })
const rewrite = async (page: Page) => {
  await page.getByRole('button', { name: 'Переписать' }).click()
  await page.getByRole('dialog').getByRole('button', { name: 'Переписать' }).click()
  await expect(page.getByRole('button', { name: 'Заново' })).toBeVisible()
}
/** Saves the file (WebKit on a Mac has no share panel for files here: it is downloaded). */
const save = async (page: Page, format: string) => {
  await page.evaluate(() => { Object.defineProperty(navigator, 'canShare', { value: () => false, configurable: true }) })
  await page.getByRole('button', { name: 'Сохранить', exact: true }).click()
  await page.getByRole('radio', { name: format, exact: true }).click()
  const [download] = await Promise.all([page.waitForEvent('download'), page.getByRole('button', { name: 'Сохранить или отправить' }).click()])
  await page.getByRole('button', { name: 'Закрыть' }).click()
  return { name: download.suggestedFilename().normalize(), data: readFileSync(await download.path()) }
}

test('pasted text: rewrite, comparison, history, saving in every format', async ({ page }) => {
  const errors: string[] = []
  page.on('pageerror', (error) => errors.push(error.message))
  const calls = await fakeOpenRouter(page, swap)
  await ready(page)
  await start(page)
  await paste(page)
  await expect(page.getByText('Важно отметить')).toBeVisible()
  await rewrite(page)
  expect(calls).toHaveLength(1)
  expect(calls[0]!.text).not.toMatch(/2024|12,5|«Это лучший/) // numbers and quotes never leave the phone
  await expect(page.getByText('В 2024 году здесь построили мост за 12,5 млн рублей. Архитектор сказал: «Это лучший мой проект»')).toBeVisible()
  await expect(page.getByText('посёлок просыпается рано, ещё до рассвета')).toBeVisible() // the dash is gone
  await page.getByRole('radio', { name: 'Сравнить' }).click()
  await expect(page.locator('ins', { hasText: 'посёлок' }).first()).toBeVisible()
  await expect(page.locator('del', { hasText: 'город' }).first()).toBeVisible()
  await page.locator('.signs summary').click()
  await expect(page.getByText('Совпадения со стоп-листом')).toBeVisible()

  expect((await save(page, 'TXT')).data.toString()).toContain('посёлок')
  const word = unzipSync((await save(page, 'DOCX')).data)
  expect(strFromU8(word['word/document.xml']!)).toContain('посёлок')
  const pdf = await save(page, 'PDF')
  expect(pdf.name).toBe('Вставленный текст.pdf')
  expect(pdf.data.subarray(0, 5).toString()).toBe('%PDF-')

  await page.getByRole('button', { name: 'История' }).click()
  await page.getByRole('button', { name: /Вставленный текст/ }).click()
  await expect(page.getByText('посёлок просыпается')).toBeVisible()
  await page.reload()
  await expect(page.getByText('посёлок просыпается')).toBeVisible()
  await page.getByRole('button', { name: 'Удалить' }).click()
  await expect(page.getByText('Пока нет рерайтов')).toBeVisible()
  expect(await page.evaluate(() => localStorage.getItem('blank.spend'))).toContain('0.0125')
  expect(errors).toEqual([])
})

test('DOCX: text changes in place, everything else stays', async ({ page }) => {
  const calls = await fakeOpenRouter(page, swap)
  await ready(page)
  await start(page)
  await choose(page, 'Отчёт.docx', docx())
  await expect(page.getByText('Сайт музея открыт здесь каждый день.')).toBeVisible()
  await expect(page.getByText('Вставленная фраза с автором.')).toBeVisible()
  await expect(page.getByText('Абзацы с записанными исправлениями остаются без изменений.')).toBeVisible()
  await rewrite(page)
  expect(calls[0]!.text).not.toContain('Вставленная фраза')
  expect((await save(page, 'TXT')).data.toString()).toContain('Сайт музея открыт здесь\tкаждый день.')
  const { name, data } = await save(page, 'DOCX')
  expect(name).toBe('Отчёт.docx')
  const files = unzipSync(data)
  const text = strFromU8(files['word/document.xml']!)
  expect(text).toContain('<w:r><w:t xml:space="preserve">Мы добрались в посёлок </w:t></w:r><w:r><w:rPr><w:b/></w:rPr><w:t xml:space="preserve">рано утром</w:t></w:r><w:r><w:t xml:space="preserve"> и сразу пошли в музей &amp; кафе за 1 250 ₽.</w:t></w:r>')
  expect(text).toContain('<w:hyperlink r:id="rId9"><w:r><w:t>открыт здесь</w:t></w:r></w:hyperlink>')
  expect(text).toContain('<w:tab/>')
  expect(text).toContain('<w:tbl><w:tr><w:tc><w:p><w:r><w:t>Билет</w:t></w:r></w:p></w:tc>')
  expect(text).toContain('w:author="Анна"')
  expect(strFromU8(files['docProps/core.xml']!)).not.toContain('Анна')
})

test('EPUB: chapters in reading order, structure kept', async ({ page }) => {
  await fakeOpenRouter(page, swap)
  await ready(page)
  await start(page)
  await choose(page, 'Книга.epub', epub())
  await expect(page.getByRole('heading', { name: 'Глава первая' })).toBeVisible()
  await rewrite(page)
  const { data } = await save(page, 'EPUB')
  expect(data.subarray(30, 38).toString()).toBe('mimetype')
  expect(data.readUInt16LE(8)).toBe(0) // stored without compression
  const files = unzipSync(data)
  expect(strFromU8(files['OEBPS/text/first.xhtml']!)).toBe('<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Не трогать</title></head><body><h1>Глава первая</h1><p>Старый дом стоял <em>у самой реки</em> и молчал.</p><pre>код остаётся</pre></body></html>')
  expect(strFromU8(files['OEBPS/text/second part.xhtml']!)).toContain('почтальон.<br/>Он принёс')
})

test('an unfinished rewrite survives a restart and continues', async ({ page }) => {
  let online = false
  const calls = await fakeOpenRouter(page, (text, call) => (call === 1 || online ? swap(text) : { status: 402, message: 'no credits' }))
  await ready(page)
  await start(page)
  const paragraph = 'Наш город растёт с каждым годом и становится всё больше похож на настоящую столицу края. '.repeat(20)
  await paste(page, Array.from({ length: 10 }, (_, i) => `Абзац ${'абвгдежзик'[i]}. ${paragraph.trim()}`).join('\n\n'))
  await page.getByRole('button', { name: 'Переписать' }).click()
  await page.getByRole('dialog').getByRole('button', { name: 'Переписать' }).click()
  await expect(page.getByText('Недостаточно средств на OpenRouter.')).toBeVisible()
  await expect(page.getByText('Готово частей: 1 из 2')).toBeVisible()
  await page.reload()
  await expect(page.getByText(/Найден незавершённый рерайт/)).toBeVisible()
  await expect(page.getByText('Наш посёлок растёт').first()).toBeVisible()
  online = true
  await page.getByRole('button', { name: 'Продолжить' }).click()
  await expect(page.getByRole('button', { name: 'Заново' })).toBeVisible()
  expect(calls).toHaveLength(3)
  expect(calls[2]!.text).not.toBe(calls[0]!.text)
})

test('two models, self-check, wrong answers', async ({ page }) => {
  const calls = await fakeOpenRouter(page, (text, call) => (call === 1 ? text.replace('⟦P2⟧', '') : call === 2 ? text : text.replaceAll('Важно отметить, что ', '')))
  await ready(page, { doublePass: true, secondModel: 'anthropic/claude-sonnet-4.5', selfCheck: true, stoplistRU: ['важно отметить', 'просыпается рано'] })
  await start(page)
  await paste(page)
  await rewrite(page)
  // 1: a placeholder is missing, 2: accepted, 3: the second model, 4: the check found a stock phrase that is still there
  expect(calls.map((call) => call.model)).toEqual(['deepseek/deepseek-v4-flash', 'deepseek/deepseek-v4-flash', 'anthropic/claude-sonnet-4.5', 'anthropic/claude-sonnet-4.5'])
  expect(calls[3]!.system).toContain('"просыпается рано"')
  await expect(page.getByText('Важно отметить')).toHaveCount(0)
})

test('pause, stop and the monthly limit', async ({ page }) => {
  await fakeOpenRouter(page, () => 'offline')
  await ready(page, { monthlyLimit: 0 })
  await start(page)
  await paste(page)
  await page.getByRole('button', { name: 'Переписать' }).click()
  await expect(page.getByText('≈ $0,0')).toBeVisible()
  await page.getByRole('dialog').getByRole('button', { name: 'Переписать' }).click()
  await expect(page.getByRole('dialog', { name: 'Будет превышен месячный лимит' })).toBeVisible()
  await page.getByRole('button', { name: 'Всё равно продолжить' }).click()
  await page.getByRole('button', { name: 'Пауза' }).click()
  await page.getByRole('button', { name: 'Остановить' }).click()
  await expect(page.getByRole('button', { name: 'Переписать' })).toBeVisible()
  await expect(page.getByText('Важно отметить')).toBeVisible()
})

test('settings: key, models, stop-lists, language', async ({ page }) => {
  await fakeOpenRouter(page, swap)
  await page.addInitScript(() => { if (!localStorage.getItem('blank.settings')) localStorage.setItem('blank.settings', '{"language":"ru"}') })
  await page.goto('/blank/#/settings')
  await page.getByLabel('Ключ API').fill(' sk-or-bad ')
  await page.getByRole('button', { name: 'Сохранить' }).click()
  await expect(page.getByText('Ключ не принят')).toBeVisible()
  await page.getByLabel('Ключ API').fill('sk-or-good\n')
  await page.getByRole('button', { name: 'Сохранить' }).click()
  await expect(page.getByText('Ключ работает')).toBeVisible()
  await page.getByRole('button', { name: /^Модели/ }).click()
  await page.getByPlaceholder('Поиск').fill('sonnet')
  await page.getByRole('button', { name: /Claude Sonnet/ }).click()
  await page.getByRole('button', { name: 'Назад' }).click()
  await expect(page.getByText('В избранном: 1.')).toBeVisible()
  await page.getByRole('button', { name: /^Стоп-листы/ }).click()
  await page.getByPlaceholder('Новое слово или оборот').fill('Моё слово')
  await page.getByRole('button', { name: 'Добавить' }).click()
  await expect(page.getByText('моё слово', { exact: true })).toBeVisible()
  await page.getByRole('button', { name: 'Назад' }).click()
  await page.getByRole('button', { name: /^Лицензии/ }).click()
  await expect(page.getByText('GNU GPL version 2 or later')).toBeVisible()
  await page.getByRole('button', { name: 'Назад' }).click()
  await page.getByRole('radio', { name: 'English' }).click()
  await expect(page.getByRole('heading', { name: 'Settings' })).toBeVisible()
  await page.reload()
  await expect(page.getByText('Key is set')).toBeVisible()
  await expect(page.getByText('Favorites: 1.')).toBeVisible()
  await page.getByRole('switch', { name: 'Do not remember the key' }).click()
  expect(await page.evaluate(() => localStorage.getItem('blank.openrouter.key'))).toBeNull()
})
