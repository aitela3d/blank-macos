import { msg, type Message } from '../engine/types'
import { stripTokens, type Block } from './document'
import type { OpenRouter } from './openrouter'
import { placeholder, postProcess, protect, restore, validate, type Protected } from './placeholders'
import { detectLanguage, stoplistFor, systemPrompt, userPrompt, type Options } from './prompt'
import { analyze, issueScore, issuesForFix, StoplistMatcher } from './signs'

/** A rewrite in progress; saved after every part, so it can go on after a lost connection or a restart. */
export interface Part { blocks: number[]; status: 'pending' | 'done' | 'failed'; cost: number; error?: string }
export interface Job { id: string; createdAt: number; options: Options; parts: Part[]; status: 'running' | 'paused' | 'completed'; spent: number }
export const doneParts = (job: Job) => job.parts.filter((part) => part.status !== 'pending').length

export interface PartResult { texts: Map<number, string> | null; error: string; notes: Message[] }

const ATTEMPTS = 3

/** Port of RewriteEngine. `onCost` is called for every paid answer, also when the part does not finish. */
export async function rewritePart(client: OpenRouter, blocks: Block[], before: string, after: string, options: Options, key: string,
  signal: AbortSignal, onCost: (cost: number) => void, onText: (length: number) => void): Promise<PartResult> {
  const chunk = protect(blocks)
  const language = detectLanguage(blocks.map((block) => stripTokens(block.text)).join('\n'))
  let error = ''

  /** Up to three requests until the answer keeps every placeholder in its place. */
  const attempt = async (model: string, system: string, user: string) => {
    for (let i = 0; i < ATTEMPTS; i++) {
      const answer = await client.chat(model, system, user, options.temperature, key, signal, onText)
      const price = options.prices[model]
      onCost(answer.cost ?? (price ? answer.promptTokens * price.prompt + answer.completionTokens * price.completion : 0))
      if (answer.truncated) { error = 'truncated'; continue }
      const checked = validate(postProcess(answer.content), chunk)
      if (!checked.ok) { error = checked.error; continue }
      const restored = restore(checked.paragraphs, chunk)
      if (!restored.ok) { error = restored.error; continue }
      return { text: checked.paragraphs.map(({ block, text }) => `${placeholder(anchorOf(chunk, block))} ${text}`).join('\n\n'), texts: restored.texts }
    }
    return null
  }

  const first = await attempt(options.model, systemPrompt(options, language, { kind: 'first' }), userPrompt(chunk.text, before, after))
  if (!first) return { texts: null, error, notes: [] }
  let final = first
  const notes: Message[] = []
  if (options.secondModel) {
    const polished = await attempt(options.secondModel, systemPrompt(options, language, { kind: 'second' }), userPrompt(first.text))
    if (polished) final = polished
    else notes.push(msg('rewrite.note.second.failed'))
  }
  if (options.selfCheck) {
    // One targeted edit when the offline check still finds signs; kept only if it did not make things worse.
    const matcher = new StoplistMatcher(stoplistFor(language, options))
    const report = (texts: Map<number, string>) => analyze([...texts].sort(([a], [b]) => a - b).map(([, text]) => stripTokens(text)).join('\n'), matcher)
    const current = report(final.texts)
    const issues = issuesForFix(current)
    if (issues.length) {
      const fixed = await attempt(options.secondModel ?? options.model, systemPrompt(options, language, { kind: 'fix', issues }), userPrompt(final.text))
      if (fixed && issueScore(report(fixed.texts)) <= issueScore(current)) final = fixed
    }
  }
  return { texts: final.texts, error: '', notes }
}

const anchorOf = (chunk: Protected, block: number) => chunk.anchors.find((anchor) => chunk.owner.get(anchor) === block) ?? 0
