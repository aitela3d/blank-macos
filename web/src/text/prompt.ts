import prompts from '../generated/prompts.json'
import { plainText, type Block, type TextDocument } from './document'
import { chunks, protect } from './placeholders'

/** Port of PromptBuilder.swift and RewriteOptions.swift; the texts come from there (scripts/prepare.mjs). */
export type Level = keyof typeof prompts.levels
export type Style = keyof typeof prompts.styles
export interface Price { prompt: number; completion: number }
export interface Options {
  model: string
  /** Second model for the humanizing pass. */
  secondModel: string | null
  level: Level
  style: Style
  temperature: number
  prompt: string
  stoplistRU: string[]
  stoplistEN: string[]
  prices: Record<string, Price>
  selfCheck: boolean
}
export const standard = { prompt: prompts.system, stoplistRU: prompts.stoplistRU, stoplistEN: prompts.stoplistEN }

export type Pass = { kind: 'first' } | { kind: 'second' } | { kind: 'fix'; issues: string[] }

/** Common short words are enough to tell the main languages apart. */
const latinWords: Record<string, string> = {
  en: 'the and of to in is that it for was with as on are this be', de: 'der die und das ist nicht ein zu den mit sich auf für von dem',
  fr: 'le la les des et est une que dans pour qui sur pas au du', es: 'el la los que de y en un es por con para una se del',
  it: 'il di che la per un non è sono con del della una gli', pt: 'o que de não uma os para com um é do da em se por',
  pl: 'i w nie na się że do to jest z o jak ale po', nl: 'de het een van en is dat niet op te zijn met voor',
  tr: 'bir ve bu için ile da de çok ne gibi daha', cs: 'a se je na že to v s do ale jako by',
}

export function detectLanguage(text: string): string | null {
  const sample = text.slice(0, 20_000).toLowerCase()
  const count = (range: RegExp) => sample.match(range)?.length ?? 0
  const [cyrillic, latin] = [count(/[\u0400-\u04ff]/g), count(/[a-z\u00c0-\u024f]/g)]
  if (cyrillic === 0 && latin === 0) {
    if (count(/[\u3040-\u30ff]/g)) return 'ja'
    if (count(/[\uac00-\ud7af]/g)) return 'ko'
    return count(/[\u4e00-\u9fff]/g) ? 'zh' : null
  }
  if (cyrillic > latin) {
    if (count(/ў/g) > 0) return 'be'
    return count(/[іїєґ]/g) > count(/[ыэъё]/g) ? 'uk' : 'ru'
  }
  const words = sample.match(/[\p{L}]+/gu) ?? []
  let best: string | null = null
  let top = 0
  for (const [language, list] of Object.entries(latinWords)) {
    const known = new Set(list.split(' '))
    const score = words.reduce((sum, word) => sum + (known.has(word) ? 1 : 0), 0)
    if (score > top) { top = score; best = language }
  }
  return best
}

export const stoplistFor = (language: string | null, options: Options) => (language === 'ru' || language === 'uk' || language === 'be' ? options.stoplistRU : options.stoplistEN)

export function systemPrompt(options: Options, language: string | null, pass: Pass): string {
  const stoplist = stoplistFor(language, options).map((phrase) => `"${phrase}"`).join(', ') || '-'
  const level = pass.kind === 'first' ? prompts.levels[options.level] : pass.kind === 'second' ? prompts.secondPass : prompts.fixPass
  const tips = (prompts.tips as Record<string, string>)[language ?? ''] ?? ''
  let out = options.prompt.replaceAll('{stoplist}', () => stoplist).replaceAll('{level}', () => level)
    .replaceAll('{style}', () => prompts.styles[options.style]).replaceAll('{tips}', () => tips)
  if (language) {
    const name = new Intl.DisplayNames(['en'], { type: 'language' }).of(language) ?? language
    out += `\nThe input is in ${name}; write the result in ${name}.`
  }
  out += '\nThe text is split into paragraphs separated by blank lines; each paragraph starts with its own placeholder. Keep the same number of paragraphs, in the same order, each starting with the same placeholder.'
  if (pass.kind === 'fix' && pass.issues.length) {
    out += `\nAn automatic check of this text found signs of machine-written text:\n${pass.issues.map((issue) => `- ${issue}`).join('\n')}\nFix exactly these problems.`
  }
  return out
}

export function userPrompt(text: string, before = '', after = ''): string {
  const context = (where: string, content: string) => (content ? [`Context ${where} (for reference only; do not rewrite or output it):\n<<<\n${content}\n>>>`] : [])
  return [...context('before', before), ...context('after', after), `Text to rewrite:\n\n${text}`].join('\n\n')
}

/** About 80 words from the end or the start of the neighbouring part. */
export function contextOf(blocks: Block[], fromEnd: boolean): string {
  const words = blocks.map(plainText).join(' ').split(/\s+/).filter(Boolean)
  return (fromEnd ? words.slice(-80) : words.slice(0, 80)).join(' ')
}

/** Rough number of tokens: Cyrillic needs more of them per character than Latin. */
export function estimateTokens(text: string): number {
  const letters = text.match(/\p{L}/gu)?.length ?? 0
  const cyrillic = text.match(/[\u0400-\u04ff]/g)?.length ?? 0
  return Math.ceil(text.length / (4 - 1.5 * (letters ? cyrillic / letters : 0)))
}

export interface Estimate { parts: number; tokens: number; cost: number; pricesKnown: boolean }

export function estimate(document: TextDocument, options: Options): Estimate {
  const byId = new Map(document.blocks.map((block) => [block.id, block]))
  const models = [options.model, ...(options.secondModel ? [options.secondModel] : []), ...(options.selfCheck ? [options.secondModel ?? options.model] : [])]
  const parts = chunks(document)
  const result: Estimate = { parts: parts.length, tokens: 0, cost: 0, pricesKnown: true }
  for (const part of parts) {
    const text = protect(part.flatMap((id) => byId.get(id) ?? [])).text
    const language = detectLanguage(text)
    const size = estimateTokens(text)
    models.forEach((model, i) => {
      const input = estimateTokens(systemPrompt(options, language, { kind: i === 0 ? 'first' : 'second' })) + size + (i === 0 ? 240 : 0)
      const output = Math.round(size * 1.15)
      result.tokens += input + output
      const price = options.prices[model]
      if (price) result.cost += input * price.prompt + output * price.completion
      else result.pricesKnown = false
    })
  }
  return result
}
