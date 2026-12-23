import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { expect, test } from 'vitest'
import { FieldDictionary, type Packed } from '../src/engine/field-names'
import type { FieldSource } from '../src/engine/types'

const generated = (name: string) => JSON.parse(readFileSync(join(__dirname, '../src/generated', name), 'utf8')) as unknown
const packed = generated('fields.json') as Packed
const dictionary = new FieldDictionary(packed)
const value = (name: string, text: string, language: 'ru' | 'en', source: FieldSource = 'exiftool') => dictionary.value({ name, group: '', value: text, source }, language)

test('names of fields (the same cases as in LocalizationTests.swift)', () => {
  expect(Object.keys(packed.names).length).toBeGreaterThan(5000)
  for (const [name, group, english, russian] of [
    ['DateTimeOriginal', 'ExifIFD', 'Date Taken', 'Дата съёмки'], ['Artist', 'IFD0', 'Author', 'Автор'],
    ['Artist', 'ID3v2_3', 'Artist', 'Автор или исполнитель'], ['creation_time', 'Container', 'Creation Time', 'Время создания'],
    ['LastModifiedBy', 'DOCX-Core', 'Last Modified by', 'Кто последним изменил'], ['CuePoint27Name', 'Flash', 'Cue Point 27 Name', 'Метка 27: имя'],
    ['ProfileDescriptionML-de-DE', 'ICC_Profile', 'Profile Description (de-DE)', 'Цветовой профиль (de-DE)'],
    ['RegionAreaY', 'XMP-mwg-rs', 'Region Area Y', 'Область: центр по вертикали'],
    ['RegionName', 'XMP-mwg-rs', 'Region Name', 'Область: имя'],
    ['LicensorURL', 'XMP-plus', 'Licensor URL', 'Кто выдал лицензию: сайт'],
    ['AFDetectedSubject', 'Canon', 'AF Detected Subject', 'Автофокус: найденный объект'],
    ['CameraProfilesLens', 'XMP-photoshop', 'Camera Profiles Lens', 'Профиль объектива: объектив'],
    ['My Own Field', 'DOCX-Custom', 'My Own Field', 'My Own Field'], ['constructor', '', 'constructor', 'constructor'],
  ] as const) {
    expect(dictionary.name({ name, group }, 'en')).toBe(english)
    expect(dictionary.name({ name, group }, 'ru')).toBe(russian)
  }
})

test('values of fields; texts of people stay as they are', () => {
  for (const [name, text, russian, english] of [
    ['Orientation', 'Rotate 90 CW', 'Повёрнуто на 90° по часовой стрелке'], ['Flash', 'Auto, Fired', 'Авто, сработала'],
    ['GPSLatitudeRef', 'North', 'Северная широта'], ['FocalLength', '26.0 mm', '26.0 мм'],
    ['GPSAltitude', '120.5 m Above Sea Level', '120.5 м над уровнем моря', '120.5 m above sea level'],
    ['ThumbnailImage', '(Binary data 6153 bytes, use -b option to extract)', '(двоичные данные, байт: 6153)', '(binary data, 6153 bytes)'],
    ['Created_AssertionsHash', '(Binary data 32 bytes, use -b option to extract), (Binary data 8 bytes, use -b option to extract)', '(двоичные данные, байт: 32), (двоичные данные, байт: 8)', '(binary data, 32 bytes), (binary data, 8 bytes)'],
    ['ActionsAction', 'c2pa.created, c2pa.converted', 'Создан, сохранён в другом формате', 'Created, saved in another format'], ['Relationship', 'parentOf', 'Исходный файл', 'Source file'], ['Marked', 'True', 'Да'], ['Quality', 'high', 'Высокое'],
    ['UserDef2PictureStyle', 'Standard', 'Стандартное'], ['RegionType', 'Face', 'Лицо'], ['RegionAreaUnit', 'normalized', 'В долях снимка'],
    ['Func1Button', 'Rating 5', 'Оценка 5'], ['BayerPattern', 'Unknown (0)', 'Неизвестно (0)'], ['Title', 'Yes', 'Yes'], ['Title', '5 m', '5 m'], ['Description', 'Auto', 'Auto'],
    ['Comment', 'Normal', 'Normal'], ['Artist', 'None', 'None'], ['Model', 'Unknown', 'Unknown'], ['SomethingNew', 'Auto', 'Auto'],
  ]) {
    expect(value(name!, text!, 'ru')).toBe(russian)
    expect(value(name!, text!, 'en')).toBe(english ?? text)
  }
  expect(value('title', 'Yes', 'ru', 'ffprobe')).toBe('Yes')
  expect(dictionary.remark('[minor] Unrecognized MakerNotes [x2]', 'ru')).toContain('Служебные данные')
  expect(dictionary.remark('Something new', 'ru')).toBeNull()
})

test('every text of the interface exists in both languages', () => {
  const strings = Object.entries(generated('strings.json') as Record<string, [string, string]>)
  for (const [key, [english, russian]] of strings) {
    expect(english, key).not.toMatch(/[а-яё]/i)
    if (english !== russian && /\p{L}/u.test(russian)) expect(russian, key).toMatch(/[а-яё]/i)
  }
  expect(strings.filter(([, [english, russian]]) => english === russian).map(([key]) => key).length).toBeLessThan(45)
})
