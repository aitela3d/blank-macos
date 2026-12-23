export type Kind = 'photo' | 'raw' | 'video' | 'audio' | 'document'

const kinds = {
  jpeg: 'photo', png: 'photo', heic: 'photo', webp: 'photo', tiff: 'photo', gif: 'photo', avif: 'photo', bmp: 'photo', svg: 'photo',
  dng: 'raw', cr2: 'raw', cr3: 'raw', nef: 'raw', arw: 'raw', raf: 'raw', orf: 'raw', rw2: 'raw',
  mp4: 'video', mov: 'video', m4v: 'video', mkv: 'video', webm: 'video', avi: 'video', mpeg: 'video', '3gp': 'video',
  mp3: 'audio', m4a: 'audio', wav: 'audio', flac: 'audio', ogg: 'audio', opus: 'audio', aiff: 'audio',
  pdf: 'document', docx: 'document', xlsx: 'document', pptx: 'document',
} as const satisfies Record<string, Kind>

export type Format = keyof typeof kinds
export const allFormats = Object.keys(kinds) as Format[]

const extensions: Record<string, Format> = {
  jpg: 'jpeg', jpeg: 'jpeg', jpe: 'jpeg', png: 'png', heic: 'heic', heif: 'heic', hif: 'heic', webp: 'webp', tif: 'tiff', tiff: 'tiff',
  gif: 'gif', avif: 'avif', bmp: 'bmp', svg: 'svg', dng: 'dng', cr2: 'cr2', cr3: 'cr3', nef: 'nef', arw: 'arw', raf: 'raf', orf: 'orf',
  rw2: 'rw2', mp4: 'mp4', mov: 'mov', m4v: 'm4v', mkv: 'mkv', webm: 'webm', avi: 'avi', mpg: 'mpeg', mpeg: 'mpeg', '3gp': '3gp',
  mp3: 'mp3', m4a: 'm4a', wav: 'wav', wave: 'wav', flac: 'flac', ogg: 'ogg', oga: 'ogg', opus: 'opus', aif: 'aiff', aiff: 'aiff',
  pdf: 'pdf', docx: 'docx', xlsx: 'xlsx', pptx: 'pptx',
}

export const extensionOf = (name: string) => /\.([^./\\]+)$/.exec(name)?.[1]?.toLowerCase() ?? ''
export const formatOf = (name: string): Format | null => extensions[extensionOf(name)] ?? null
export const kindOf = (format: Format): Kind => kinds[format]
export const labelOf = (format: Format) => format.toUpperCase()

const oneOf = (...list: Format[]) => { const set = new Set(list); return (format: Format) => set.has(format) }
/** ZIP packages with XML parts inside. */
export const isOffice = oneOf('docx', 'xlsx', 'pptx')
/** QuickTime/ISO-BMFF family (exiftool can write these). */
export const isQuickTime = oneOf('mp4', 'mov', 'm4v', 'm4a', '3gp')
/** ffprobe adds useful container and stream tags; the same formats are edited by an ffmpeg remux. */
export const usesFFprobe = oneOf('mkv', 'webm', 'avi', 'mp3', 'wav', 'flac', 'ogg', 'opus', 'aiff')

const mimeTypes: Partial<Record<Format, string>> = {
  jpeg: 'image/jpeg', png: 'image/png', heic: 'image/heic', webp: 'image/webp', tiff: 'image/tiff', gif: 'image/gif', avif: 'image/avif',
  bmp: 'image/bmp', svg: 'image/svg+xml', dng: 'image/x-adobe-dng', cr2: 'image/x-canon-cr2', cr3: 'image/x-canon-cr3',
  nef: 'image/x-nikon-nef', arw: 'image/x-sony-arw', raf: 'image/x-fuji-raf', orf: 'image/x-olympus-orf', rw2: 'image/x-panasonic-rw2',
  mp4: 'video/mp4', mov: 'video/quicktime', m4v: 'video/x-m4v', mkv: 'video/x-matroska', webm: 'video/webm', avi: 'video/x-msvideo',
  mpeg: 'video/mpeg', '3gp': 'video/3gpp', mp3: 'audio/mpeg', m4a: 'audio/mp4', wav: 'audio/wav', flac: 'audio/flac', ogg: 'audio/ogg',
  opus: 'audio/ogg', aiff: 'audio/aiff', pdf: 'application/pdf',
  docx: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  xlsx: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  pptx: 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
}
export const mimeOf = (format: Format) => mimeTypes[format] ?? 'application/octet-stream'

// iOS offers these by "image/*" and "video/*".
const common = new Set(['jpg', 'jpeg', 'jpe', 'png', 'gif', 'bmp', 'mp4', 'mov', 'm4v'])
/** What the file dialog may offer. iOS takes "audio/*" for video and knows no RAW, so every such extension is listed. */
export const acceptedFiles = ['image/*', 'video/*', 'audio/*', ...Object.keys(extensions).filter((name) => !common.has(name)).map((name) => `.${name}`),
  'application/pdf', ...(['docx', 'xlsx', 'pptx'] as const).map((format) => mimeTypes[format])].join(',')
