import { expect, test, type Page } from '@playwright/test'
import { readFileSync } from 'node:fs'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { join } from 'node:path'
import { folder } from './fixtures.mjs'

const start = async (page: Page, ...names: string[]) => {
  await page.addInitScript(() => {
    if (!localStorage.getItem('blank.settings')) localStorage.setItem('blank.settings', '{"language":"ru"}')
    // The share panel of iOS: remembers what it was given.
    const shared: string[][] = []
    Object.assign(window, { shared })
    Object.defineProperty(navigator, 'canShare', { value: () => true })
    Object.defineProperty(navigator, 'share', { value: async ({ files }: { files: File[] }) => { shared.push(files.map((file) => `${file.name}|${file.type}|${file.size > 0}`)) } })
  })
  await page.goto('/blank/')
  await page.getByTestId('files').setInputFiles(names.map((name) => join(folder, name)))
}
const boom = (page: Page) => page.getByRole('button', { name: /^Boom/ })

test('a mixed list: Boom, sharing, random names', async ({ page }) => {
  await start(page, 'a.jpg', 'a.heic', 'a.png', 'a.cr2', 'a.mp4', 'a.mp3', 'a.pdf', 'a.docx', 'a.svg')
  await expect(boom(page)).toBeEnabled({ timeout: 40_000 })
  await expect(page.getByLabel('Есть GPS-координаты')).not.toHaveCount(0)
  await boom(page).click()
  await expect(page.getByText('Осталось 0 полей с информацией')).toHaveCount(9, { timeout: 60_000 })
  await page.getByRole('button', { name: 'Сохранить или отправить: 9' }).click()
  const [shared] = await page.evaluate(() => (window as unknown as { shared: string[][] }).shared)
  expect(shared).toHaveLength(9)
  for (const file of shared!) expect(file).toMatch(/^[a-z0-9]{8}\.(jpg|heic|png|cr2|mp4|mp3|pdf|docx|svg)\|[\w.+/-]+\|true$/)
})

test('one file: change a field, delete it, return the original', async ({ page }) => {
  await start(page, 'a.jpg')
  await page.getByRole('button', { name: /a\.jpg/ }).click()
  await page.getByRole('button', { name: /^Автор IFD0/ }).click()
  await page.getByRole('button', { name: 'Изменить' }).click()
  await page.getByRole('dialog').getByRole('textbox').fill('Анна')
  await page.getByRole('button', { name: 'Сохранить', exact: true }).click()
  await expect(page.getByRole('button', { name: /^Автор IFD0.*Анна/ })).toBeVisible()
  await page.getByRole('button', { name: /^Автор IFD0/ }).click()
  await page.getByRole('button', { name: 'Удалить это поле' }).click()
  await expect(page.getByRole('button', { name: /^Автор IFD0/ })).toHaveCount(0)
  await expect(page.getByRole('button', { name: /Canon/ })).toBeVisible()
  await page.getByRole('button', { name: 'Только GPS' }).click()
  await expect(page.getByText('GPS-координаты')).toHaveCount(0)
  await page.getByRole('button', { name: /Вернуть исходный файл/ }).click()
  await expect(page.getByRole('button', { name: /^Автор IFD0.*Ivan Testov/ })).toBeVisible()
})

test('several files at once and cancelling', async ({ page }) => {
  await start(page, 'a.jpg', 'a.tiff', 'a.pdf')
  await expect(boom(page)).toBeEnabled({ timeout: 40_000 })
  await page.getByRole('button', { name: 'Другие действия' }).click()
  await page.getByRole('button', { name: /^Изменить/ }).click()
  await page.getByLabel('Диафрагма').fill('много')
  await page.getByRole('button', { name: 'Применить' }).click()
  await expect(page.getByText('Диафрагма: укажите число')).toBeVisible()
  await page.getByLabel('Диафрагма').fill('2,8')
  await page.getByLabel('Автор').fill('Анна')
  await page.getByRole('button', { name: 'Применить' }).click()
  await expect(page.getByText('Готово: 2')).toBeVisible({ timeout: 30_000 })
  await boom(page).click()
  await page.getByRole('button', { name: 'Отмена' }).click()
  await expect(boom(page)).toBeEnabled()
  await boom(page).click()
  await expect(page.getByText('Осталось 0 полей с информацией')).toHaveCount(3, { timeout: 40_000 })
})

test('Excel and PowerPoint: nothing to convert, nothing left', async ({ page }) => {
  await start(page, 'excel.xlsx', 'powerpoint.pptx')
  await expect(page.getByRole('button', { name: 'Boom · 2' })).toBeEnabled()
  await expect(page.getByRole('button', { name: 'Конвертировать' })).toHaveCount(0)
  await page.getByRole('button', { name: 'Boom · 2' }).click()
  await page.getByText(/\.xlsx$/).first().click()
  await expect(page.getByText('Осталось 0 полей с информацией')).toBeVisible()
  await expect(page.getByText('осталось только имя файла')).toBeVisible()
  await expect(page.getByText('Archive::Zip')).toHaveCount(0)
})
test('converting: choice, result, another format from the original, back', async ({ page }) => {
  await start(page, 'a.heic', 'a.png', 'a.mov', 'a.pdf')
  await expect(boom(page)).toBeEnabled({ timeout: 40_000 })
  const button = page.getByRole('button', { name: 'Конвертировать' })
  await button.click()
  const sheet = page.getByRole('dialog')
  await expect(sheet.getByText('Документы не конвертируются и будут пропущены: 1.')).toBeVisible()
  await expect(sheet.getByRole('radio', { name: 'JPEG' })).toHaveAttribute('aria-checked', 'true')
  await sheet.getByRole('button', { name: 'Конвертировать' }).click()
  await expect(page.getByText('Готово: 3')).toBeVisible({ timeout: 40_000 })
  await expect(page.getByText(/Пропущено: 1/)).toBeVisible()
  await page.getByRole('button', { name: 'Сохранить или отправить: 3' }).click()
  const shared = () => page.evaluate(() => (window as unknown as { shared: string[][] }).shared.at(-1))
  // Two photos with the same name get different new names.
  expect(await shared()).toEqual(['a.jpg|image/jpeg|true', 'a 2.jpg|image/jpeg|true', 'a.mp4|video/mp4|true'])

  // PNG now: the first photo is made from HEIC again, the second one already was a PNG.
  await button.click()
  await sheet.getByRole('radio', { name: 'PNG' }).click()
  await expect(sheet.getByText('Уже в этом формате и будут пропущены: 1.')).toBeVisible()
  await sheet.getByRole('button', { name: 'Конвертировать' }).click()
  await expect(page.getByText('Готово: 2')).toBeVisible({ timeout: 40_000 })
  await page.getByRole('button', { name: 'Сохранить или отправить: 2' }).click()
  expect(await shared()).toEqual(['a.png|image/png|true', 'a.mp4|video/mp4|true'])

  // One file, and back to the original.
  await page.getByRole('button', { name: /a\.png/ }).first().click()
  await expect(page.getByText('Осталось 0 полей с информацией')).toBeVisible()
  await page.getByRole('button', { name: 'Конвертировать' }).click()
  await sheet.getByRole('radio', { name: 'WebP' }).click()
  await sheet.getByRole('radio', { name: 'Компактное' }).click()
  await sheet.getByRole('button', { name: 'Конвертировать' }).click()
  await expect(page.getByRole('heading', { name: 'a.webp' })).toBeVisible({ timeout: 40_000 })
  await page.getByRole('button', { name: /Вернуть исходный файл/ }).click()
  await expect(page.getByRole('heading', { name: 'a.heic' })).toBeVisible()
  await expect(page.getByText('GPS-координаты')).toBeVisible()
  // The choice is remembered.
  await page.reload()
  expect(await page.evaluate(() => (JSON.parse(localStorage.getItem('blank.settings')!) as { convert: unknown }).convert)).toEqual({ photo: 'webp', video: 'mp4', audio: 'mp3', quality: 'compact', removeMetadata: true })
})

test.describe('without the internet', () => {
  test.use({ serviceWorkers: 'allow' })
  test('the installed app starts and cleans a photo and a video', async ({ page }) => {
    // Its own server, which is then switched off.
    const types: Record<string, string> = { html: 'text/html', js: 'text/javascript', css: 'text/css', json: 'application/json', png: 'image/png', webmanifest: 'application/manifest+json' }
    const server = createServer((request, response) => {
      const path = new URL(request.url!, 'http://x').pathname.replace(/^\/blank\//, '') || 'index.html'
      try { response.setHeader('content-type', types[path.split('.').at(-1)!] ?? 'application/octet-stream').end(readFileSync(join('dist-test', path))) } catch { response.writeHead(404).end() }
    })
    await new Promise<void>((resolve) => { server.listen(0, () => resolve()) })
    const address = `http://localhost:${(server.address() as AddressInfo).port}/blank/`
    await page.goto(`${address}#/settings`)
    // The tools are not on the phone yet, and the app says so.
    await expect(page.getByText('Работа без интернета')).toBeVisible()
    await page.getByRole('button', { name: 'Скачать' }).click()
    await expect(page.getByText('Работает без интернета')).toBeVisible({ timeout: 30_000 })
    await page.reload()
    server.close()
    server.closeAllConnections()
    await page.goto(`${address}#/media`)
    await page.reload()
    await page.getByTestId('files').setInputFiles([join(folder, 'a.png'), join(folder, 'a.mp4')])
    await expect(boom(page)).toBeEnabled({ timeout: 40_000 })
    await boom(page).click()
    await expect(page.getByText('Осталось 0 полей с информацией')).toHaveCount(2, { timeout: 30_000 })
  })
})

test('fields are named in the language of the interface', async ({ page }) => {
  await start(page, 'a.jpg')
  await page.getByRole('button', { name: /a\.jpg/ }).click()
  await expect(page.getByRole('button', { name: /^Дата съёмки ExifIFD/ })).toBeVisible({ timeout: 40_000 })
  await expect(page.getByRole('button', { name: /^Точка отсчёта широты.*Северная широта|^Широта.*Северная широта/ }).first()).toBeVisible()
  await page.getByRole('button', { name: /^Дата съёмки ExifIFD/ }).click()
  await expect(page.getByRole('dialog', { name: 'Дата съёмки' }).getByText('ExifIFD: DateTimeOriginal')).toBeVisible()
  await page.keyboard.press('Escape')
  await page.evaluate(() => { location.hash = '#/settings' })
  await page.getByRole('radio', { name: 'English' }).click()
  await page.evaluate(() => { location.hash = '#/media/1' })
  await expect(page.getByRole('button', { name: /^Date Taken ExifIFD/ })).toBeVisible()
  await expect(page.getByRole('button', { name: /^Serial Number/ }).first()).toBeVisible()
})
