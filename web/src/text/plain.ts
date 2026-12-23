import { countWords, finalText, type Block, type Role, type TextDocument } from './document'

/** Port of PlainTextFormat.swift: TXT, Markdown and pasted text. */
export function decodeTextFile(data: Uint8Array): string {
  if ((data[0] === 0xff && data[1] === 0xfe) || (data[0] === 0xfe && data[1] === 0xff)) return new TextDecoder(data[0] === 0xff ? 'utf-16le' : 'utf-16be').decode(data)
  try { return new TextDecoder('utf-8', { fatal: true }).decode(data) } catch { return new TextDecoder('windows-1251').decode(data) }
}

export function parsePlain(raw: string, markdown: boolean): Block[] {
  const lines = raw.replace(/\r\n?/g, '\n').split('\n')
  const blocks: Block[] = []
  let paragraph: string[] = []
  const add = (role: Role, body: string, extra: { prefix?: string; level?: number; verbatim?: boolean } = {}) => {
    const text = body.trim()
    if (!text && !extra.verbatim) return
    blocks.push({ id: blocks.length, role, text: extra.verbatim ? body : text, rewritable: !extra.verbatim && countWords(text) > 0, prefix: extra.prefix ?? '',
      ...(extra.level ? { level: extra.level } : {}) })
  }
  const flush = () => { if (paragraph.length) add('paragraph', paragraph.join(' ')); paragraph = [] }
  // Plain text with no blank lines at all: one paragraph per line.
  const hasBlankLines = lines.some((line) => line.trim() === '')
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i]!
    const text = line.trim()
    if (!text) { flush(); continue }
    if (markdown) {
      const fence = /^(```|~~~)/.exec(text)?.[1]
      if (fence) {
        flush()
        const code = [line]
        while (++i < lines.length) { code.push(lines[i]!); if (lines[i]!.trim().startsWith(fence)) break }
        add('verbatim', code.join('\n'), { verbatim: true })
        continue
      }
      if (text.startsWith('|')) {
        flush()
        const table = [line]
        while (lines[i + 1]?.trim().startsWith('|')) table.push(lines[++i]!)
        add('verbatim', table.join('\n'), { verbatim: true })
        continue
      }
      const heading = /^(#{1,6})\s+/.exec(text)
      if (heading) { flush(); add('heading', text.slice(heading[0].length), { prefix: `${heading[1]} `, level: heading[1]!.length }); continue }
      const bullet = /^(?:[-*+]|\d{1,3}[.)])\s+/.exec(text)
      if (bullet) { flush(); add('listItem', text.slice(bullet[0].length), { prefix: bullet[0] }); continue }
      if (text.startsWith('>')) { flush(); add('quote', text.replace(/^[> ]+/, ''), { prefix: '> ' }); continue }
      if (/^!\[[^\]]*\]\([^)]*\)$/.test(text)) { flush(); add('image', text, { verbatim: true }); continue }
    }
    if (hasBlankLines) paragraph.push(text)
    else add('paragraph', text)
  }
  flush()
  return blocks
}

export const writePlain = (document: TextDocument) =>
  document.blocks.filter((block) => block.picture === undefined).map((block) => finalText(block).trim()).join('\n\n') + '\n'

export function writeMarkdown(document: TextDocument): string {
  return document.blocks.map((block) => {
    // Two spaces at the end of a line keep the line break.
    const body = block.role === 'verbatim' ? finalText(block) : finalText(block).trim().replaceAll('\n', block.role === 'heading' ? ' ' : '  \n')
    if (block.picture !== undefined) return ''
    if (block.role === 'heading') return (block.prefix || '#'.repeat(Math.min(Math.max(block.level ?? 2, 1), 6)) + ' ') + body
    if (block.role === 'listItem') return (block.prefix || '- ') + body
    if (block.role === 'quote') return `> ${body}`
    return block.prefix + body
  }).filter(Boolean).join('\n\n') + '\n'
}
