import type { ConvertValues } from './convert-options'

/** A text of the interface: string key and its arguments (the worker does not know the language). */
export type Message = { key: string; args?: (string | number)[] }
export const msg = (key: string, ...args: (string | number)[]): Message => (args.length ? { key, args } : { key })
/** A text that came from outside and has no translation. */
export const plain = (text: string): Message => ({ key: '', args: [text] })

export type Preset = 'boom' | 'gpsOnly' | 'keepEssentials'
export type Stage = 'preparing' | 'processing' | 'verifying' | 'saving'

/** 0 important, 1 secondary, 2 technical (needed to show the file, never counted). */
export type Category = 0 | 1 | 2
export type FieldSource = 'exiftool' | 'ffprobe' | 'office' | 'embedded'

export interface Field {
  source: FieldSource
  /** exiftool family-1 group ("IFD0", "GPS", "XMP-dc") or a synthetic one. */
  group: string
  name: string
  value: string
  category: Category
  priority: number
  isAI: boolean
  /** Tells duplicate group:name pairs apart. */
  index: number
}

export interface RawField { source: FieldSource; group: string; name: string; value: string }
export interface GPS { latitude: number; longitude: number }
export interface Metadata { fields: Field[]; gps: GPS | null; warnings: string[] }

export const isInformative = (field: Field) => field.category !== 2
export const informativeFields = (metadata: Metadata) => metadata.fields.filter(isInformative)

/** Error with a plain message for the person and technical details. */
export class CleanError extends Error {
  readonly text: Message
  readonly details: string
  constructor(text: Message, details = '') {
    super(text.key + (details ? `: ${details}` : ''))
    this.text = text
    this.details = details
  }
  static from(error: unknown): CleanError {
    if (error instanceof CleanError) return error
    return new CleanError(msg('clean.error.generic'), error instanceof Error ? `${error.name}: ${error.message}` : String(error))
  }
}

export type ReadResult = { ok: true; metadata: Metadata } | { ok: false; error: string }

export type JobResult =
  /** `file` is null when there was nothing to change in it. */
  | { status: 'done'; file: File | null; diskId: string | null; notes: Message[]; remaining: Metadata | null }
  | { status: 'skipped'; reason: Message }
  | { status: 'failed'; reason: Message; details: string }

export type FieldAction = { kind: 'delete' } | { kind: 'set'; value: string }

export interface BatchValues {
  dateMode: 'none' | 'set' | 'shift'
  /** "yyyy:MM:dd HH:mm:ss" */
  date: string
  shiftHours: number
  make?: string
  model?: string
  lens?: string
  exposureTime?: string
  fNumber?: string
  iso?: string
  focalLength?: string
  author?: string
}

/** Changes the metadata, never the picture or the sound. */
export type ChangeTask =
  | { kind: 'clean'; preset: Preset }
  | { kind: 'edit'; field: Field; action: FieldAction }
  | { kind: 'batch'; values: BatchValues }
/** Makes a copy in another format. `drawing`: an SVG drawn by the page, because a worker cannot do that. */
export type ConvertTask = { kind: 'convert'; values: ConvertValues; drawing?: Blob }
export type Task = ChangeTask | ConvertTask
