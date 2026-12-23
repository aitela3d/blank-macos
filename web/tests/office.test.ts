import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { expect, test } from 'vitest'
import { decodeText, encodeText } from '../src/engine/bytes'
import { cleanOffice, damage, editOffice, isReadable } from '../src/engine/office'
import { brokenLinks } from '../src/engine/office-links'
import { officeFields } from '../src/engine/office-rules'
import { readZip, writeZip, type Part } from '../src/engine/zip'

/** The samples are made by the Mac tests (FixtureFactory.makeXlsx, makePptx) and by LibreOffice. */
const load = (name: string) => readZip(new Uint8Array(readFileSync(join(__dirname, '../../TestFixtures/office', name))))
const text = (parts: Part[], path: string) => { const part = parts.find((p) => p.path === path); return part ? decodeText(part.data) : null }
const change = (parts: Part[], path: string, from: string, to: string) => parts.map((part) => {
  if (part.path !== path) return part
  expect(decodeText(part.data)).toContain(from)
  return { path, data: encodeText(decodeText(part.data).replaceAll(from, to)) }
})
const samples = [['excel.xlsx', 'xlsx'], ['libreoffice.xlsx', 'xlsx'], ['powerpoint.pptx', 'pptx'], ['libreoffice.pptx', 'pptx']] as const

test.each(samples)('%s: nothing personal is left and nothing is lost', (name, format) => {
  const parts = load(name)
  expect(isReadable(parts, format)).toBe(true)
  expect(brokenLinks(parts)).toEqual(new Set())
  const cleaned = readZip(writeZip(cleanOffice(parts, false)))
  expect(damage(parts, cleaned, format)).toBeNull()
  expect(brokenLinks(cleaned)).toEqual(new Set())
  expect(officeFields(cleaned)).toEqual([])
  for (const part of cleaned) {
    if (/media|embeddings|sharedStrings|slides\/slide1/.test(part.path)) continue
    expect(decodeText(part.data), part.path).not.toMatch(/ivan\.testov|Petr|Anna|Boris|Olga|testov\.com|TESTOV-SRV|TENANT|ALPHA-7|2024-05-0|13_ncr|Personal View/)
  }
})
test('a discussion stays tied to its cell, printer and links are gone', () => {
  const cleaned = cleanOffice(load('excel.xlsx'), false)
  expect(text(cleaned, 'xl/comments1.xml')).toContain('<author>tc={7D1B0E8A-0001-4C5C-9D3E-1234567890AB}</author>')
  expect(text(cleaned, 'xl/comments1.xml')).toContain('<t>Author:</t>')
  expect(text(cleaned, 'xl/worksheets/sheet1.xml')).toContain('<pageSetup paperSize="9" orientation="landscape"/>')
  expect(text(cleaned, 'xl/worksheets/sheet1.xml')).toContain('<f>[1]Prices!$A$1+A2</f><v>50</v>')
  expect(text(cleaned, 'xl/externalLinks/_rels/externalLink1.xml.rels')).toContain('Target="prices.xlsx" TargetMode="External"')
  expect(text(cleaned, 'xl/connections.xml')).toContain('Data Source=base.accdb;Mode=Read')
  expect(cleaned.some((part) => part.path.includes('printerSettings'))).toBe(false)
})
test('the check notices damage', () => {
  const parts = load('excel.xlsx')
  const cleaned = cleanOffice(parts, false)
  const after = (path: string, from: string, to: string) => damage(parts, change(cleaned, path, from, to), 'xlsx')
  expect(after('xl/worksheets/sheet1.xml', '<v>42</v>', '<v>43</v>')).toContain('cells differ')
  expect(after('xl/workbook.xml', 'Бюджет"', 'Бюджет2"')).toContain('xl/workbook.xml')
  expect(after('xl/threadedComments/threadedComment1.xml', 'Is it final?', '')).toContain('differs')
  expect(after('xl/sharedStrings.xml', 'Итого', 'Итог')).toContain('differs')
  expect(after('xl/drawings/drawing1.xml', '</xdr:wsDr>', '')).toContain('well-formed')
  expect(after('xl/worksheets/_rels/sheet1.xml.rels', 'drawing1.xml', 'drawing2.xml')).toContain('drawing2.xml')
  expect(after('xl/worksheets/_rels/sheet1.xml.rels', 'rId2', 'rId22')).toContain('rId2')
  expect(damage(parts, cleaned.slice(0, -1), 'xlsx')).not.toBeNull()
})
test('one field is deleted, the others stay', () => {
  for (const [name, format, field] of [['excel.xlsx', 'xlsx', 'Printer'], ['excel.xlsx', 'xlsx', 'LinkedFiles'], ['powerpoint.pptx', 'pptx', 'ChangeHistory'], ['powerpoint.pptx', 'pptx', 'People']] as const) {
    const parts = load(name)
    const edited = editOffice(parts, { group: format.toUpperCase(), name: field })!
    const names = officeFields(edited).map((f) => f.name)
    expect(names).not.toContain(field)
    expect(names.length).toBe(officeFields(parts).length - 1)
    expect(damage(parts, edited, format)).toBeNull()
  }
})
test('a big sheet is quick: its cells are not decoded', () => {
  const row = '<row r="3"><c r="A3"><v>123456.789</v></c><c r="B3" t="inlineStr"><is><t>sheetData строка</t></is></c></row>'
  const parts = change(load('excel.xlsx'), 'xl/worksheets/sheet1.xml', '</sheetData>', row.repeat(300_000) + '</sheetData>')
  const started = performance.now()
  const cleaned = cleanOffice(parts, false)
  expect(damage(parts, cleaned, 'xlsx')).toBeNull()
  expect(performance.now() - started).toBeLessThan(3000)
})
