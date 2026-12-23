import type { Page } from '@playwright/test'

export interface Call { model: string; system: string; text: string; key: string }

/** OpenRouter without the internet: "rewrites" by a given rule and answers in small pieces, like the real one. */
export async function fakeOpenRouter(page: Page, rewrite: (text: string, call: number) => string | { status: number; message: string } | 'offline' | 'cut') {
  const calls: Call[] = []
  await page.route('https://openrouter.ai/api/v1/**', async (route) => {
    const request = route.request()
    const headers = { 'access-control-allow-origin': '*', 'access-control-allow-headers': 'authorization,content-type,x-title' }
    if (request.method() === 'OPTIONS') return route.fulfill({ status: 204, headers })
    if (request.url().endsWith('/models')) {
      return route.fulfill({ headers, json: { data: [
        { id: 'deepseek/deepseek-v4-flash', name: 'DeepSeek: V4 Flash', pricing: { prompt: '0.0000001', completion: '0.0000004' } },
        { id: 'anthropic/claude-sonnet-4.5', name: 'Anthropic: Claude Sonnet 4.5', pricing: { prompt: '0.000003', completion: '0.000015' } }] } })
    }
    const key = request.headers().authorization?.replace('Bearer ', '') ?? ''
    if (request.url().endsWith('/key')) return route.fulfill({ status: key === 'sk-or-good' ? 200 : 401, headers, json: key === 'sk-or-good' ? { data: {} } : { error: { message: 'No auth' } } })
    const body = request.postDataJSON() as { model: string; messages: { content: string }[] }
    const text = body.messages[1]!.content.split('Text to rewrite:\n\n')[1]!
    calls.push({ model: body.model, system: body.messages[0]!.content, text, key })
    const answer = rewrite(text, calls.length)
    if (answer === 'offline') return route.abort('internetdisconnected')
    if (typeof answer === 'object') return route.fulfill({ status: answer.status, headers, json: { error: { message: answer.message } } })
    const content = answer === 'cut' ? text.slice(0, 40) : answer
    const pieces = content.match(/[\s\S]{1,17}/g) ?? []
    const events = [': OPENROUTER PROCESSING', ...pieces.map((piece) => `data: ${JSON.stringify({ choices: [{ delta: { content: piece } }] })}`),
      ...(answer === 'cut' ? [] : [`data: ${JSON.stringify({ choices: [{ delta: { content: '' }, finish_reason: 'stop' }] })}`,
        `data: ${JSON.stringify({ choices: [], usage: { prompt_tokens: 100, completion_tokens: 50, cost: 0.0125 } })}`, 'data: [DONE]'])]
    return route.fulfill({ headers: { ...headers, 'content-type': 'text/event-stream' }, body: events.join('\n\n') + '\n\n' })
  })
  return calls
}

/** Settings of a person who has already chosen everything. */
export const ready = (page: Page, change: Record<string, unknown> = {}) => page.addInitScript((values) => {
  if (localStorage.getItem('blank.settings')) return
  localStorage.setItem('blank.openrouter.key', 'sk-or-good')
  localStorage.setItem('blank.settings', JSON.stringify({ language: 'ru', favorites: ['deepseek/deepseek-v4-flash', 'anthropic/claude-sonnet-4.5'], model: 'deepseek/deepseek-v4-flash', selfCheck: false, ...values }))
}, change)
