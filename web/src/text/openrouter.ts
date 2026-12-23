import { msg, type Message } from '../engine/types'

/** Port of OpenRouterClient.swift. The only network address the app talks to besides its own. */
export interface Model { id: string; name: string; prompt: number; completion: number }
export interface Answer { content: string; promptTokens: number; completionTokens: number; cost: number | null; truncated: boolean }

export class OpenRouterError extends Error {
  constructor(readonly kind: 'nokey' | 'key' | 'credits' | 'rate' | 'server' | 'request' | 'network' | 'empty' | 'decoding', readonly detail = '', readonly code = 0) {
    super(`${kind}${detail ? `: ${detail}` : ''}`)
  }
  get isTransient() { return ['rate', 'network', 'empty'].includes(this.kind) || (this.kind === 'server' && (this.code >= 500 || this.code === 408)) }
  get text(): Message { return this.kind === 'server' ? msg('or.error.server', this.code) : msg(`or.error.${this.kind}`) }
}

const errorOf = (code: number, message: string) =>
  code === 401 ? new OpenRouterError('key') : code === 402 ? new OpenRouterError('credits') : code === 429 ? new OpenRouterError('rate')
    // 403: the key is fine, but its limit is used up or the provider refused the text.
    : [400, 403, 404, 413, 422].includes(code) ? new OpenRouterError('request', message) : new OpenRouterError('server', message, code)

export class OpenRouter {
  constructor(private readonly base = 'https://openrouter.ai/api/v1', private readonly delays = [1000, 2000, 4000, 8000, 16000]) {}

  async models(): Promise<Model[]> {
    const { data } = await this.json('models', {}, 60_000) as { data?: Record<string, unknown>[] }
    if (!Array.isArray(data)) throw new OpenRouterError('decoding', 'models')
    return data.flatMap((item): Model[] => {
      if (typeof item.id !== 'string') return []
      const pricing = (item.pricing ?? {}) as Record<string, unknown>
      const price = (name: string) => Math.max(0, Number(pricing[name]) || 0)
      return [{ id: item.id, name: typeof item.name === 'string' ? item.name : item.id, prompt: price('prompt'), completion: price('completion') }]
    }).sort((a, b) => a.name.localeCompare(b.name))
  }

  async checkKey(key: string): Promise<boolean> {
    try { await this.json('key', { headers: { Authorization: `Bearer ${key}` } }, 30_000); return true } catch (error) {
      if (error instanceof OpenRouterError && error.kind === 'key') return false
      throw error
    }
  }

  /** The answer arrives as a stream: Safari drops a request that stays silent for a minute. */
  chat(model: string, system: string, user: string, temperature: number, key: string, signal: AbortSignal, onText: (length: number) => void = () => {}): Promise<Answer> {
    if (!key) return Promise.reject(new OpenRouterError('nokey'))
    return this.json('chat/completions', {
      method: 'POST', signal,
      headers: { Authorization: `Bearer ${key}`, 'Content-Type': 'application/json', 'X-Title': 'Blank' },
      body: JSON.stringify({ model, temperature, stream: true, usage: { include: true }, messages: [{ role: 'system', content: system }, { role: 'user', content: user }] }),
    }, 600_000, parseChat, onText)
  }

  /** One request, repeated after a pause when the failure is temporary. */
  private async json<T = unknown>(path: string, init: RequestInit, timeout: number, parse: (body: unknown) => T = (body) => body as T, onText?: (length: number) => void): Promise<T> {
    for (let attempt = 0; ; attempt++) {
      init.signal?.throwIfAborted()
      try { return parse(await this.once(path, init, timeout, onText)) } catch (error) {
        const delay = this.delays[attempt]
        if (!(error instanceof OpenRouterError) || !error.isTransient || delay === undefined) throw error
        await sleep(delay, init.signal ?? undefined)
      }
    }
  }

  private async once(path: string, init: RequestInit, timeout: number, onText?: (length: number) => void): Promise<unknown> {
    const signals = [AbortSignal.timeout(timeout), ...(init.signal ? [init.signal] : [])]
    let response: Response
    let text: string
    try {
      response = await fetch(`${this.base}/${path}`, { ...init, signal: AbortSignal.any(signals), referrerPolicy: 'no-referrer', credentials: 'omit' })
      if (response.ok && response.body && response.headers.get('content-type')?.includes('event-stream')) return await readStream(response.body, onText)
      text = await response.text()
    } catch (error) {
      if (init.signal?.aborted || error instanceof OpenRouterError) throw error
      throw new OpenRouterError('network', error instanceof Error ? error.message : String(error))
    }
    let body: unknown = null
    try { body = JSON.parse(text) } catch { if (response.ok) throw new OpenRouterError('decoding', path) }
    if (!response.ok) throw errorOf(response.status, messageOf(body))
    return body
  }
}

interface Chunk { error?: unknown; usage?: unknown; choices?: { finish_reason?: string | null; delta?: { content?: unknown } }[] }

/** Puts the pieces of a streamed answer together in the shape of a normal one. */
async function readStream(stream: ReadableStream<Uint8Array>, onText?: (length: number) => void): Promise<unknown> {
  const reader = stream.getReader()
  const decoder = new TextDecoder()
  let buffer = ''
  let content = ''
  let finish: string | null = null
  let usage: unknown
  for (;;) {
    const { done, value } = await reader.read()
    buffer += done ? decoder.decode() + '\n' : decoder.decode(value, { stream: true })
    const lines = buffer.split(/\r?\n/)
    buffer = lines.pop() ?? ''
    for (const line of lines) {
      const data = line.startsWith('data:') ? line.slice(5).trim() : ''
      if (!data || data === '[DONE]') continue
      let chunk: Chunk
      try { chunk = JSON.parse(data) as Chunk } catch { throw new OpenRouterError('decoding', 'stream') }
      if (chunk.error) return { error: chunk.error }
      if (chunk.usage) usage = chunk.usage
      const choice = chunk.choices?.[0]
      if (typeof choice?.delta?.content === 'string') { content += choice.delta.content; onText?.(content.length) }
      if (choice?.finish_reason) finish = choice.finish_reason
    }
    if (done) break
  }
  // The connection broke in the middle: a part of an answer is not an answer.
  if (finish === null) throw new OpenRouterError('network', 'the answer ended too early')
  if (finish === 'error') throw new OpenRouterError('server', '', 502)
  return { choices: [{ finish_reason: finish, message: { content } }], usage }
}

const messageOf = (body: unknown) => {
  const message = (body as { error?: { message?: unknown } } | null)?.error?.message
  return typeof message === 'string' ? message : ''
}

export function parseChat(body: unknown): Answer {
  const root = body as { error?: { code?: unknown }; choices?: { finish_reason?: string; message?: { content?: unknown } }[]
    usage?: { prompt_tokens?: number; completion_tokens?: number; cost?: number } } | null
  if (!root || typeof root !== 'object') throw new OpenRouterError('decoding', 'chat')
  // Errors of a provider arrive with the status 200.
  if (root.error) throw errorOf(Number(root.error.code) || 500, messageOf(root))
  const choice = root.choices?.[0]
  const truncated = choice?.finish_reason === 'length'
  const content = typeof choice?.message?.content === 'string' ? choice.message.content : ''
  // A reasoning model may spend the whole limit before writing anything.
  if (!content && !truncated) throw new OpenRouterError('empty')
  return { content, truncated, promptTokens: root.usage?.prompt_tokens ?? 0, completionTokens: root.usage?.completion_tokens ?? 0, cost: typeof root.usage?.cost === 'number' ? root.usage.cost : null }
}

function sleep(ms: number, signal?: AbortSignal): Promise<void> {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => { signal?.removeEventListener('abort', abort); resolve() }, ms)
    const abort = () => { clearTimeout(timer); reject(signal?.reason instanceof Error ? signal.reason : new DOMException('Aborted', 'AbortError')) }
    signal?.addEventListener('abort', abort, { once: true })
  })
}
