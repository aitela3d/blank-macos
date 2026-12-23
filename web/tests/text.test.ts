import { afterEach, describe, expect, it, vi } from 'vitest'
import { copyText, countWords, finalText, plainText, token } from '../src/text/document'
import { parseChat, OpenRouter, OpenRouterError } from '../src/text/openrouter'
import { parsePlain, writeMarkdown, writePlain, decodeTextFile } from '../src/text/plain'
import { chunks, postProcess, protect, restore, validate } from '../src/text/placeholders'
import { detectLanguage, estimate, standard, systemPrompt, type Options } from '../src/text/prompt'
import { analyze, compareWords, diffTokens, highlight, isMonotonous, StoplistMatcher, stoplistHits } from '../src/text/signs'
import { linesOf, paragraphsOf } from '../src/text/pdf-text'
import { ParagraphBuilder } from '../src/text/structured'

// The same cases as in the Mac tests (RewriteTests, AnalysisTests, TextFormatTests).
describe('placeholders', () => {
  it('protects numbers, quotes and structure and puts them back', () => {
    const blocks = [{ id: 1, text: 'В 2024 году выручка выросла на 15,5 % и составила $1 200 000.' }, { id: 2, text: `Он сказал: «Мы справимся» и ушёл${token(0)} домой. Цитата "in English" тоже.` }]
    const chunk = protect(blocks)
    for (const hidden of ['2024', '15,5 %', '«Мы справимся»', 'in English', token(0)]) expect(chunk.text).not.toContain(hidden)
    expect(chunk.anchors).toHaveLength(2)
    const checked = validate(chunk.text, chunk)
    if (!checked.ok) throw new Error(checked.error)
    const restored = restore(checked.paragraphs, chunk)
    if (!restored.ok) throw new Error(restored.error)
    expect([...restored.texts.values()]).toEqual(blocks.map((block) => block.text))
  })
  it('finds every mistake of a model', () => {
    const chunk = protect([{ id: 1, text: 'Число 42 здесь.' }, { id: 2, text: 'Второй абзац 7.' }])
    const error = (text: string) => { const result = validate(text, chunk); return result.ok ? '' : result.error }
    expect(error(chunk.text.replace('⟦P2⟧', ''))).toMatch(/missing/)
    expect(error(chunk.text + ' ⟦P2⟧')).toMatch(/duplicated/)
    expect(error(chunk.text + ' ⟦P99⟧')).toMatch(/unknown/)
    expect(error(chunk.text.split('\n\n').reverse().join('\n\n'))).toMatch(/order/)
    expect(error('⟦P1⟧ Число здесь.\n\n⟦P3⟧ Второй абзац ⟦P4⟧ и ⟦P2⟧.')).toMatch(/moved/)
    expect(error(chunk.text.replace('⟦P2⟧', '⟦ P2 ⟧'))).toBe('')
  })
  it('does not accept another order of structure', () => {
    const chunk = protect([{ id: 1, text: `один${token(0)}два${token(1)}три` }])
    const checked = validate(chunk.text.replace('⟦P2⟧', '#').replace('⟦P3⟧', '⟦P2⟧').replace('#', '⟦P3⟧'), chunk)
    expect(checked.ok && restore(checked.paragraphs, chunk).ok).toBe(false)
  })
  it('turns dashes into commas but keeps dialogues and hyphens', () => {
    const cases: [string, string][] = [['Это важно — очень важно.', 'Это важно, очень важно.'], ['Слова – тоже.', 'Слова, тоже.'], ['⟦P1⟧ — Привет, — сказал он.', '⟦P1⟧ — Привет, сказал он.'],
      ['Годы ⟦P2⟧ были  трудными .', 'Годы ⟦P2⟧ были трудными.'], ['красно—белый', 'красно-белый'], ['Москва — это столица.', 'Москва - это столица.']]
    for (const [before, after] of cases) expect(postProcess(before)).toBe(after)
  })
  it('splits long texts between paragraphs', () => {
    const paragraph = Array(300).fill('слово').join(' ')
    const parts = chunks({ source: 'txt', sourceName: '', warnings: [], blocks: parsePlain(Array(15).fill(paragraph).join('\n\n'), false) })
    expect(parts.flat()).toEqual(Array.from({ length: 15 }, (_, i) => i))
    for (const part of parts) expect(part.length * 300).toBeLessThanOrEqual(2500)
    expect(chunks({ source: 'txt', sourceName: '', warnings: [], blocks: parsePlain(Array(4000).fill('w').join(' '), false) })).toEqual([[0]])
  })
})

describe('AI signs', () => {
  const count = (phrase: string, text: string) => new StoplistMatcher([phrase]).matches(text).length
  it('finds other endings of the last word', () => {
    expect(count('delve', 'we delve in. delves too. undelve no.')).toBe(2)
    expect(count('уникальный', 'Уникальным проектом, уникальность. Неуникальный.')).toBe(2)
    expect(count('данный', 'Данные и данный.')).toBe(1)
    expect(count('играет важную роль', 'Это играет важную роль и играл важные роли.')).toBe(1)
    expect(count('не секрет, что', 'Не секрет что всё ясно.')).toBe(1)
    expect(count('всё чаще', 'Мы всё чаще и все чаще.')).toBe(2)
    expect(count("it's worth noting", 'It’s worth noting that…')).toBe(1)
  })
  it('measures rhythm, dashes and repeated openings', () => {
    const text = Array(8).fill('Таким образом, это очень важный аспект всей нашей работы.').join(' ') + ' Да — нет – да.'
    const report = analyze(text, new StoplistMatcher(standard.stoplistRU))
    expect(report.stoplist.find((hit) => hit.phrase === 'таким образом')?.count).toBe(8)
    expect(report.dashes).toBe(2)
    expect(report.repeatedStarts[0]?.phrase).toBe('таким')
    expect(isMonotonous(analyze('Да. Он долго думал о том, что скажет ей утром, когда проснётся. Потом ушёл. Дождь шёл всю ночь и не кончился даже к обеду следующего дня. Тихо.', new StoplistMatcher([])))).toBe(false)
    expect(stoplistHits(analyze('', new StoplistMatcher(['а'])))).toBe(0)
  })
  it('marks the text without losing a character', () => {
    const text = 'Таким образом, всё — готово.'
    const pieces = highlight(text, new StoplistMatcher(['таким образом']))
    expect(pieces.map((piece) => piece.text).join('')).toBe(text)
    expect(pieces.filter((piece) => piece.mark).map((piece) => piece.text)).toEqual(['Таким образом', '—'])
  })
  it('compares word by word', () => {
    expect(diffTokens('Кошка, «сидит» 12.').join('')).toBe('Кошка, «сидит» 12.')
    const [left, right] = compareWords('Кошка сидит на окне.', 'Кошка лежит на подоконнике.')
    expect(left.filter((piece) => piece.mark).map((piece) => piece.text)).toEqual(['сидит', 'окне'])
    expect(right.filter((piece) => piece.mark).map((piece) => piece.text)).toEqual(['лежит', 'подоконнике'])
    const words = (seed: number) => Array.from({ length: 400 }, (_, i) => `с${(i * seed) % 97}`).join(' ')
    const [a, b] = compareWords(words(3), words(7))
    expect([a, b].map((side) => side.map((piece) => piece.text).join(''))).toEqual([words(3), words(7)])
  })
})

describe('prompts and price', () => {
  const options: Options = { model: 'a', secondModel: null, level: 'strong', style: 'business', temperature: 1, prompt: standard.prompt, stoplistRU: ['таким образом'], stoplistEN: ['delve'], prices: {}, selfCheck: false }
  it('fills in the language, level, style and stop-list', () => {
    const ru = systemPrompt(options, 'ru', { kind: 'first' })
    for (const part of ['"таким образом"', 'Russian', 'канцелярит', 'rebuild every paragraph', 'experienced professional']) expect(ru).toContain(part)
    expect(ru).not.toMatch(/\{(stoplist|level|style|tips)\}/)
    const en = systemPrompt(options, 'en', { kind: 'fix', issues: ['Too many sentences start with the same word.'] })
    for (const part of ['contractions', 'automatic check', 'Too many sentences start']) expect(en).toContain(part)
    expect(systemPrompt(options, 'de', { kind: 'first' })).not.toContain('9.')
  })
  it('tells languages apart', () => {
    const samples = { ru: 'Это обычный русский текст для проверки языка.', en: 'This is a plain English text to detect the language.', uk: 'Це звичайний український текст, щоб перевірити мову і її літери.',
      de: 'Das ist ein ganz normaler Text, und der ist nicht lang.', fr: 'Le texte est dans la langue que les gens parlent pour vivre.', es: 'El texto es una prueba para los que leen en la casa.', ja: 'これは日本語の文章です。', zh: '这是一个中文句子。' }
    for (const [language, text] of Object.entries(samples)) expect(detectLanguage(text)).toBe(language)
    expect(detectLanguage('123')).toBeNull()
  })
  it('counts every pass', () => {
    const document = { source: 'pasted' as const, sourceName: '', warnings: [], blocks: parsePlain('Первый абзац с текстом.\n\nВторой абзац с текстом.', false) }
    const price = { prompt: 1e-6, completion: 2e-6 }
    const full = { ...options, stoplistRU: standard.stoplistRU, prices: { a: price, b: price } }
    const [one, two, three] = [estimate(document, full), estimate(document, { ...full, secondModel: 'b' }), estimate(document, { ...full, secondModel: 'b', selfCheck: true })]
    expect(one.parts).toBe(1)
    expect(two.cost).toBeGreaterThan(one.cost * 1.7)
    expect(three.cost).toBeGreaterThan(two.cost * 1.3)
    expect(two.pricesKnown).toBe(true)
    expect(estimate(document, options).pricesKnown).toBe(false)
  })
})

describe('OpenRouter', () => {
  afterEach(() => vi.unstubAllGlobals())
  const signal = new AbortController().signal
  const stream = (...events: string[]) => new Response(new ReadableStream({ start(controller) {
    // Pieces are cut in the middle of lines and letters.
    const bytes = new TextEncoder().encode(events.join('\n\n') + '\n\n')
    for (let i = 0; i < bytes.length; i += 7) controller.enqueue(bytes.slice(i, i + 7))
    controller.close()
  } }), { headers: { 'content-type': 'text/event-stream' } })
  const chat = (answers: (() => Response | Promise<Response>)[], delays: number[] = [0, 0]) => {
    vi.stubGlobal('fetch', vi.fn(() => Promise.resolve(answers.shift()!())))
    return new OpenRouter('https://x', delays).chat('m', 's', 'u', 1, 'key', signal)
  }
  const good = () => stream(': OPENROUTER PROCESSING', 'data: {"choices":[{"delta":{"content":"При"}}]}', 'data: {"choices":[{"delta":{"content":"вет 🙂"}}]}',
    'data: {"choices":[{"delta":{},"finish_reason":"stop"}]}', 'data: {"choices":[],"usage":{"prompt_tokens":3,"completion_tokens":4,"cost":0.5}}', 'data: [DONE]')

  it('puts a streamed answer together', async () => {
    expect(await chat([good])).toEqual({ content: 'Привет 🙂', truncated: false, promptTokens: 3, completionTokens: 4, cost: 0.5 })
  })
  it('repeats after a broken connection, an overload and an empty answer', async () => {
    expect((await chat([() => stream('data: {"choices":[{"delta":{"content":"При"}}]}'), () => new Response('{}', { status: 503 }), good])).content).toBe('Привет 🙂')
    expect((await chat([() => Promise.reject(new TypeError('Load failed')), good])).content).toBe('Привет 🙂')
    expect((await chat([() => Response.json({ choices: [{ finish_reason: 'stop', message: { content: '' } }] }), good])).content).toBe('Привет 🙂')
  })
  it('does not repeat what cannot help', async () => {
    for (const [status, kind] of [[401, 'key'], [402, 'credits'], [400, 'request'], [403, 'request']] as const) {
      await expect(chat([() => Response.json({ error: { message: 'why' } }, { status })])).rejects.toMatchObject({ kind })
      expect(fetch).toHaveBeenCalledTimes(1)
    }
    await expect(chat([() => stream('data: {"error":{"code":402,"message":"no money"}}')])).rejects.toBeInstanceOf(OpenRouterError)
  })
  it('knows a cut answer', () => { expect(parseChat({ choices: [{ finish_reason: 'length', message: { content: null } }] }).truncated).toBe(true) })
  it('stops at once', async () => {
    const abort = new AbortController()
    vi.stubGlobal('fetch', vi.fn(() => Promise.reject(new TypeError('Load failed'))))
    const answer = new OpenRouter('https://x', [60_000]).chat('m', 's', 'u', 1, 'key', abort.signal)
    setTimeout(() => abort.abort(), 20)
    await expect(answer).rejects.toMatchObject({ name: 'AbortError' })
  })
})

describe('plain formats', () => {
  it('Markdown goes in and comes out unchanged', () => {
    const source = '# Заголовок\n\nАбзац с **жирным**.\n\n- пункт один\n\n2. пункт два\n\n> цитата\n\n```js\nкод — нет\n```\n\n| a | b |\n|---|---|\n\n![x](y.png)\n'
    const blocks = parsePlain(source, true)
    const document = { source: 'md' as const, sourceName: '', warnings: [], blocks }
    expect(writeMarkdown(document)).toBe(source)
    expect(blocks.filter((block) => !block.rewritable).map((block) => block.role)).toEqual(['verbatim', 'verbatim', 'image'])
    expect(writePlain(document)).toContain('Заголовок\n\nАбзац')
  })
  it('text without empty lines is one paragraph per line; old encodings are read', () => {
    expect(parsePlain('один\nдва', false)).toHaveLength(2)
    expect(parsePlain('один\nдва\n\nтри', false).map(plainText)).toEqual(['один два', 'три'])
    expect(decodeTextFile(new Uint8Array([0xcf, 0xf0, 0xe8, 0xe2, 0xe5, 0xf2]))).toBe('Привет')
    expect(decodeTextFile(new Uint8Array([0xff, 0xfe, 0x1f, 0x04]))).toBe('П')
    expect(decodeTextFile(new Uint8Array([0xef, 0xbb, 0xbf, 0x41]))).toBe('A')
  })
  it('counts words like people do', () => {
    expect(countWords("It's a well-known 12,5% rule.")).toBe(6)
    expect(countWords('— … !')).toBe(0)
  })
  it('structure is readable in plain text', () => {
    const block = { id: 0, role: 'paragraph' as const, text: `а${token(0)}б${token(1)}`, rewritable: true, prefix: '', shown: { 0: '\t', 1: 'ссылка' }, rewritten: `в${token(0)}г${token(1)}` }
    expect(plainText(block)).toBe('а\tбссылка')
    expect(finalText(block)).toBe('в\tгссылка')
    expect(copyText({ source: 'docx', sourceName: '', warnings: [], blocks: [block] }, true)).toBe('в\tгссылка')
  })
  it('session numbers do not split a paragraph', () => {
    const builder = new ParagraphBuilder()
    builder.addText('а', '<w:rPr w:rsidR="1"><w:b/></w:rPr>')
    builder.addText('б', '<w:rPr><w:b/></w:rPr>')
    builder.addText('в', '')
    expect(builder.atoms).toEqual([{ kind: 'boundary' }])
  })
})

describe('PDF paragraphs', () => {
  const line = (text: string, top: number, left = 50, right = 500, height = 12) => ({ text, left, right, top, bottom: top - height })
  it('joins lines and split words, separates paragraphs and headings', () => {
    expect(paragraphsOf([line('Большой заголовок', 800, 50, 300, 22), line('Первая строка абзаца про пере-', 760), line('нос слов и конец.', 746, 50, 200), line('Новый абзац после короткой строки', 732), line('продолжается.', 718, 50, 150),
      line('12', 40, 290, 300)])).toEqual([{ text: 'Большой заголовок', heading: true }, { text: 'Первая строка абзаца про перенос слов и конец.', heading: false }, { text: 'Новый абзац после короткой строки продолжается.', heading: false }])
  })
  it('puts pieces of one line together', () => {
    const item = (str: string, x: number, y: number, width: number) => ({ str, transform: [10, 0, 0, 10, x, y], width, height: 10, hasEOL: false }) as never
    expect(linesOf([item('При', 0, 100, 20), item('вет', 20, 100, 20), item('мир', 45, 100.5, 20), item('ниже', 0, 86, 25)]).map(({ text }) => text)).toEqual(['Привет мир', 'ниже'])
  })
})
