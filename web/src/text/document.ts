import type { Message } from '../engine/types'

/** Port of TextDocument.swift. */
export type Source = 'pasted' | 'txt' | 'md' | 'docx' | 'epub' | 'pdf'
export type ExportFormat = 'txt' | 'md' | 'docx' | 'pdf' | 'epub'
export type Role = 'paragraph' | 'heading' | 'listItem' | 'quote' | 'verbatim' | 'image'

/**
 * One block of a document. Inline structure that must survive a rewrite (format changes, images, links…) is kept as
 * private-use characters inside `text`.
 */
export interface Block {
  id: number
  role: Role
  level?: number
  text: string
  rewritable: boolean
  /** Markdown prefix kept outside the rewritten text ("## ", "- ", "1. "). */
  prefix: string
  /** What the structure characters look like in plain text: link text, tabs, line breaks. */
  shown?: Record<number, string>
  rewritten?: string
  failed?: boolean
  /** Image blocks of a PDF: index in the pictures that were imported with the document. */
  picture?: number
  /** DOCX/EPUB: package part and paragraph number inside it, to write the text back in place. */
  part?: string
  ordinal?: number
}

export interface TextDocument { source: Source; sourceName: string; blocks: Block[]; warnings: Message[] }
/** What an import gives: the text, the original package (to export with the same structure) and pictures of a PDF. */
export interface Imported { document: TextDocument; original: Blob | null; pictures: Blob[] }

export const sourceOf = (name: string): Source | null => {
  const extension = /\.([^.]+)$/.exec(name)?.[1]?.toLowerCase() ?? ''
  return ({ txt: 'txt', text: 'txt', md: 'md', markdown: 'md', docx: 'docx', epub: 'epub', pdf: 'pdf' } as Record<string, Source>)[extension] ?? null
}
export const defaultExport = (source: Source): ExportFormat => (source === 'pasted' ? 'txt' : source === 'pdf' ? 'docx' : source)
export const exportFormats = (source: Source): ExportFormat[] => (source === 'epub' ? ['epub', 'docx', 'txt', 'md', 'pdf'] : ['txt', 'md', 'docx', 'pdf'])

// MARK: Structure tokens

const BASE = 0xe000
export const TOKEN_LIMIT = 6000
const tokens = /[\uE000-\uF8FF]/g
export const token = (index: number) => String.fromCharCode(BASE + index)
export const isToken = (character: string) => /^[\uE000-\uF8FF]$/.test(character)
export const stripTokens = (text: string) => text.replace(tokens, '')
export const tokenSequence = (text: string) => Array.from(text.matchAll(tokens), (match) => match[0].charCodeAt(0) - BASE)

const reveal = (text: string, shown?: Record<number, string>) => (shown ? text.replace(tokens, (character) => shown[character.charCodeAt(0) - BASE] ?? '') : stripTokens(text))
export const plainText = (block: Block) => reveal(block.text, block.shown)
export const finalText = (block: Block) => reveal(block.rewritten ?? block.text, block.shown)

/** Text for "Copy": every text block, paragraphs separated by a blank line. */
export function copyText(document: TextDocument, rewritten: boolean): string {
  return document.blocks.filter((block) => block.role !== 'image').map((block) => block.prefix + (rewritten ? finalText(block) : plainText(block)).trim())
    .filter((text) => text.trim() !== '').join('\n\n')
}

const spaced = /[\p{L}\p{N}][\p{L}\p{N}\p{M}]*(?:['’.,:][\p{L}\p{N}]+)*/gu
const unspaced = /[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Thai}]/u
export function countWords(text: string): number {
  if (!unspaced.test(text)) return text.match(spaced)?.length ?? 0
  let count = 0
  for (const segment of new Intl.Segmenter(undefined, { granularity: 'word' }).segment(text)) if (segment.isWordLike) count++
  return count
}
export const documentWords = (document: TextDocument) => document.blocks.reduce((sum, block) => sum + (block.rewritable ? countWords(plainText(block)) : 0), 0)

export class ImportError extends Error {
  constructor(readonly text: Message, readonly details = '') { super(details || text.key) }
}
