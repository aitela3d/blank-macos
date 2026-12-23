/** Port of AISigns.swift: offline indicators of machine-like text. A rough guide, not a detector. */
export interface Hit { phrase: string; count: number }
export interface SignsReport {
  stoplist: Hit[]
  dashes: number
  sentences: number
  /** Standard deviation / mean of sentence length in words. */
  variation: number
  repeatedStarts: Hit[]
  shortest: number
}

export const stoplistHits = (report: SignsReport) => report.stoplist.reduce((sum, hit) => sum + hit.count, 0)
export const isMonotonous = (report: SignsReport) => report.sentences >= 5 && report.variation < 0.35
const lacksShort = (report: SignsReport) => report.sentences >= 6 && report.shortest > 6

/** Problems worth one more targeted edit, phrased for the model. */
export function issuesForFix(report: SignsReport): string[] {
  const out: string[] = []
  const quoted = (hits: Hit[]) => hits.map((hit) => `"${hit.phrase}"`).join(', ')
  if (report.stoplist.length) out.push(`These stock phrases (or their other forms) are still there: ${quoted(report.stoplist.slice(0, 12))}. Replace them with plain wording.`)
  if (isMonotonous(report)) out.push('Sentence lengths are too even. Make some sentences much shorter and some longer, by splitting and merging.')
  else if (lacksShort(report)) out.push('There are no short sentences. Split a few long sentences so that some have only 2 to 6 words.')
  if (report.repeatedStarts.length) out.push(`Too many sentences start with the same word: ${quoted(report.repeatedStarts.slice(0, 3))}. Vary the openings.`)
  return out
}
/** Lower is better. */
export const issueScore = (report: SignsReport) =>
  stoplistHits(report) + (isMonotonous(report) ? 2 : 0) + (lacksShort(report) ? 1 : 0) + report.repeatedStarts.length

export function analyze(text: string, matcher: StoplistMatcher): SignsReport {
  const counts = new Map<string, number>()
  for (const { phrase } of matcher.matches(text)) counts.set(phrase, (counts.get(phrase) ?? 0) + 1)
  const lengths: number[] = []
  const starts = new Map<string, number>()
  for (const { segment } of new Intl.Segmenter('ru', { granularity: 'sentence' }).segment(text)) {
    const words = segment.match(/[\p{L}\p{N}]+/gu)
    if (!words) continue
    lengths.push(words.length)
    const start = words[0]!.toLowerCase()
    starts.set(start, (starts.get(start) ?? 0) + 1)
  }
  const mean = lengths.length ? lengths.reduce((a, b) => a + b, 0) / lengths.length : 0
  const variance = lengths.length ? lengths.reduce((sum, length) => sum + (length - mean) ** 2, 0) / lengths.length : 0
  const threshold = Math.max(3, Math.ceil(lengths.length * 0.15))
  const hits = (map: Map<string, number>) => [...map].map(([phrase, count]) => ({ phrase, count })).sort((a, b) => b.count - a.count || (a.phrase < b.phrase ? -1 : 1))
  return {
    stoplist: hits(counts), dashes: text.match(/[—–]/g)?.length ?? 0, sentences: lengths.length, variation: mean ? Math.sqrt(variance) / mean : 0,
    repeatedStarts: hits(starts).filter((hit) => hit.count >= threshold).slice(0, 5), shortest: lengths.length ? Math.min(...lengths) : 0,
  }
}

export interface Match { phrase: string; start: number; end: number }

/**
 * Finds stop-list phrases word by word. Earlier words must match exactly; the last one also with other endings
 * ("уникальный" → "уникальным", "delve" → "delves"). Case and "ё"/"е" are ignored, punctuation between words is skipped.
 */
export class StoplistMatcher {
  private readonly buckets = new Map<string, { phrase: string; words: string[]; stem: string | null }[]>()

  constructor(phrases: string[]) {
    const seen = new Set<string>()
    for (const raw of phrases) {
      const phrase = raw.toLowerCase().trim()
      const words = wordsOf(phrase).map((word) => word.text)
      const last = words.at(-1)
      if (!last || seen.has(phrase)) continue
      seen.add(phrase)
      const stem = stemOf(last)
      const key = (words.length === 1 ? stem ?? last : words[0]!).slice(0, 3)
      this.buckets.set(key, [...this.buckets.get(key) ?? [], { phrase, words, stem }])
    }
  }

  matches(text: string): Match[] {
    if (this.buckets.size === 0) return []
    const words = wordsOf(text)
    const out: Match[] = []
    words.forEach((word, i) => {
      for (const { phrase, words: expected, stem } of this.buckets.get(word.text.slice(0, 3)) ?? []) {
        if (i + expected.length > words.length) continue
        const fits = expected.every((part, offset) => {
          const { text: found } = words[i + offset]!
          return offset === expected.length - 1 && stem !== null ? found.startsWith(stem) && found.length - stem.length <= 4 : found === part
        })
        if (fits) out.push({ phrase, start: word.start, end: words[i + expected.length - 1]!.end })
      }
    })
    return out
  }
}

const wordsOf = (text: string) => Array.from(text.matchAll(/[\p{L}\p{N}\p{M}]+/gu), (match) =>
  ({ text: match[0].toLowerCase().replaceAll('ё', 'е'), start: match.index, end: match.index + match[0].length }))

/** The part of a word that may take other endings; null when the word must match exactly (short words). */
export function stemOf(word: string): string | null {
  if (/[\u0400-\u04ff]/.test(word)) {
    const stem = word.replace(/(?:ся|сь)$/, '').replace(/[аеиоуыэюяйь]+$/, '')
    return stem.length >= 5 ? stem : null
  }
  if (!/^[\x00-\x7f]+$/.test(word)) return null
  const stem = word.replace(/[ey]$/, '')
  return stem.length >= 4 ? stem : null
}

export interface Piece { text: string; mark: 'phrase' | 'dash' | 'removed' | 'inserted' | null }

/** Text cut into pieces: stop-list phrases and dashes are marked. */
export function highlight(text: string, matcher: StoplistMatcher): Piece[] {
  const marks = [...matcher.matches(text).map(({ start, end }) => ({ start, end, mark: 'phrase' as const })),
    ...Array.from(text.matchAll(/[—–]/g), (match) => ({ start: match.index, end: match.index + 1, mark: 'dash' as const }))].sort((a, b) => a.start - b.start || b.end - a.end)
  const out: Piece[] = []
  let position = 0
  for (const { start, end, mark } of marks) {
    if (start < position) continue
    if (start > position) out.push({ text: text.slice(position, start), mark: null })
    out.push({ text: text.slice(start, end), mark })
    position = end
  }
  if (position < text.length) out.push({ text: text.slice(position), mark: null })
  return out
}

// MARK: Comparison word by word

export const diffTokens = (text: string) => text.match(/[\p{L}\p{N}]+|[^\p{L}\p{N}]+/gu) ?? []

/** Original with removed words marked and the new text with inserted words marked. */
export function compareWords(before: string, after: string): [Piece[], Piece[]] {
  const [a, b] = [diffTokens(before), diffTokens(after)]
  const { removed, inserted } = difference(a, b)
  const build = (list: string[], marked: Set<number>, mark: 'removed' | 'inserted') =>
    list.map((text, i): Piece => ({ text, mark: marked.has(i) && /[\p{L}\p{N}]/u.test(text) ? mark : null }))
  return [build(a, removed, 'removed'), build(b, inserted, 'inserted')]
}

/** Shortest edit script (Myers); very different long paragraphs are marked as a whole. */
function difference(a: string[], b: string[]): { removed: Set<number>; inserted: Set<number> } {
  let start = 0
  while (start < a.length && start < b.length && a[start] === b[start]) start++
  let [endA, endB] = [a.length, b.length]
  while (endA > start && endB > start && a[endA - 1] === b[endB - 1]) { endA--; endB-- }
  const [n, m] = [endA - start, endB - start]
  const range = (from: number, to: number) => new Set(Array.from({ length: to - from }, (_, i) => from + i))
  const limit = Math.min(n + m, 1500)
  const trace: Int32Array[] = []
  const v = new Int32Array(2 * limit + 3)
  const middle = limit + 1
  for (let d = 0; d <= limit; d++) {
    trace.push(v.slice())
    for (let k = -d; k <= d; k += 2) {
      let x = k === -d || (k !== d && v[middle + k - 1]! < v[middle + k + 1]!) ? v[middle + k + 1]! : v[middle + k - 1]! + 1
      let y = x - k
      while (x < n && y < m && a[start + x] === b[start + y]) { x++; y++ }
      v[middle + k] = x
      if (x < n || y < m) continue
      const [removed, inserted] = [new Set<number>(), new Set<number>()]
      for (let step = d; step > 0; step--) {
        const old = trace[step]!
        const diagonal = x - y
        const down = diagonal === -step || (diagonal !== step && old[middle + diagonal - 1]! < old[middle + diagonal + 1]!)
        const previous = down ? diagonal + 1 : diagonal - 1
        x = old[middle + previous]!
        y = x - previous
        if (down) inserted.add(start + y)
        else removed.add(start + x)
      }
      return { removed, inserted }
    }
  }
  return { removed: range(start, endA), inserted: range(start, endB) }
}
