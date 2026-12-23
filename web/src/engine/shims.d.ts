declare module '@ffmpeg/core' {
  const create: (options: Record<string, unknown>) => Promise<unknown>
  export default create
}
declare module 'pdfjs-dist/legacy/build/pdf.min.mjs' {
  export * from 'pdfjs-dist'
}
declare module 'pdfjs-dist/legacy/build/pdf.worker.min.mjs'

declare const __VERSION__: string
