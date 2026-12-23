// Makes one file of every format with realistic metadata in e2e/.fixtures (once; needs a Mac and the bundled tools).
import { execFileSync } from 'node:child_process'
import { copyFileSync, existsSync, mkdirSync, readFileSync, readdirSync, renameSync, rmSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { PDFDocument, PDFHexString, PDFName, PDFString } from '@cantoo/pdf-lib'
import { strToU8, unzipSync, zipSync } from 'fflate'

const here = dirname(fileURLToPath(import.meta.url))
const tools = join(here, '../../Vendor/Tools')
const raw = join(here, '../../TestFixtures/raw')
export const folder = join(here, '.fixtures')

export default async function fixtures() {
  if (existsSync(join(folder, 'wide.mov'))) return // the newest group of samples
  const out = `${folder}.new`
  rmSync(out, { recursive: true, force: true })
  mkdirSync(out)
  const run = (tool, ...args) => execFileSync(tool, args, { cwd: out, stdio: ['ignore', 'pipe', 'pipe'] })
  const ffmpeg = (...args) => run(join(tools, 'ffmpeg/ffmpeg'), '-v', 'error', '-y', ...args)
  const exiftool = (...args) => run(join(tools, 'perl/bin/perl'), join(tools, 'exiftool/exiftool'), '-config', '', '-overwrite_original', '-q', '-m', ...args)

  ffmpeg('-f', 'lavfi', '-i', 'testsrc2=s=640x480:d=1', '-frames:v', '1', 'base.png')
  for (const format of ['jpeg', 'heic', 'tiff', 'bmp', 'gif', 'avif']) run('/usr/bin/sips', '-s', 'format', format, 'base.png', '--out', `a.${format === 'jpeg' ? 'jpg' : format}`)
  ffmpeg('-i', 'base.png', 'a.webp')
  renameSync(join(out, 'base.png'), join(out, 'a.png'))
  exiftool('-Artist=Ivan Testov', '-Make=Canon', '-Model=EOS R5', '-LensModel=RF 50mm', '-SerialNumber=SN123456', '-DateTimeOriginal=2026:05:01 10:00:00', '-Orientation#=1', '-GPSLatitude=55.75', '-GPSLatitudeRef=N',
    '-GPSLongitude=37.61', '-GPSLongitudeRef=E', '-XMP:Creator=Ivan Testov', 'a.jpg', 'a.heic', 'a.tiff', 'a.avif', 'a.webp', 'a.png')
  exiftool('-PNG:Comment={"prompt":"a cat","workflow":{}}', 'a.png')
  exiftool('-Comment=made by Ivan', '-XMP:Creator=Ivan Testov', 'a.gif')
  for (const name of readdirSync(raw)) if (name !== 'SHA256SUMS') copyFileSync(join(raw, name), join(out, `a.${name.split('.').at(-1).toLowerCase()}`))

  const tags = ['-metadata', 'title=Secret', '-metadata', 'artist=Ivan Testov', '-metadata', 'comment=workflow {"prompt":1}', '-metadata', 'location=+55.7500+037.6100/']
  const video = ['-f', 'lavfi', '-i', 'testsrc2=s=320x240:d=2:r=25', '-f', 'lavfi', '-i', 'sine=d=2']
  const sound = ['-f', 'lavfi', '-i', 'sine=d=3']
  ffmpeg(...video, '-c:v', 'h264_videotoolbox', '-c:a', 'aac', ...tags, 'a.mp4')
  ffmpeg('-i', 'a.mp4', '-c', 'copy', ...tags, '-movflags', 'use_metadata_tags', 'a.mov')
  ffmpeg('-i', 'a.mp4', '-vf', 'setsar=16/11', '-c:a', 'copy', ...tags, 'wide.mov') // QuickTime repeats the frame size here
  ffmpeg('-i', 'a.mp4', '-c', 'copy', ...tags, 'a.m4v')
  ffmpeg('-i', 'a.mp4', '-c', 'copy', ...tags, 'a.mkv')
  ffmpeg('-i', 'a.mp4', '-c', 'copy', ...tags, '-f', '3gp', 'a.3gp')
  ffmpeg(...video, '-c:v', 'libvpx-vp9', '-c:a', 'libopus', ...tags, 'a.webm')
  ffmpeg(...video, '-c:v', 'mpeg4', '-c:a', 'aac', ...tags, 'a.avi')
  ffmpeg(...video, '-c:v', 'mpeg2video', '-c:a', 'mp2', 'a.mpg')
  ffmpeg(...sound, ...tags, 'a.mp3')
  ffmpeg(...sound, '-c:a', 'aac', ...tags, 'a.m4a')
  ffmpeg(...sound, ...tags, 'a.wav')
  ffmpeg(...sound, ...tags, 'a.flac')
  ffmpeg(...sound, '-c:a', 'vorbis', '-strict', '-2', '-ac', '2', ...tags, 'a.ogg')
  ffmpeg(...sound, '-c:a', 'libopus', ...tags, 'a.opus')
  ffmpeg(...sound, ...tags, '-write_id3v2', '1', 'a.aiff')

  const photo = readFileSync(join(out, 'a.jpg'))
  writeFileSync(join(out, 'a.svg'), `<svg xmlns="http://www.w3.org/2000/svg" xmlns:inkscape="http://www.inkscape.org/namespaces/inkscape" inkscape:export-filename="/Users/ivan/secret.png" width="100" height="100"><title>Ivan</title><!-- made by Ivan --><image width="100" height="75" href="data:image/jpeg;base64,${photo.toString('base64')}"/></svg>`)
  await documents(out, photo)

  // For converting: turned pictures, transparency, animation, foreign tracks.
  ffmpeg('-i', 'a.png', '-vf', 'transpose=2', '-map_metadata', '-1', '-update', '1', 'side.png')
  for (const [format, name] of [['jpeg', 'turned.jpg'], ['heic', 'turned.heic']]) run('/usr/bin/sips', '-s', 'format', format, 'side.png', '--out', name)
  exiftool('-Orientation#=6', '-Artist=Ivan Testov', 'turned.jpg')
  rmSync(join(out, 'side.png'))
  copyFileSync(join(out, 'a.cr2'), join(out, 'turned.cr2'))
  exiftool('-Orientation#=8', 'turned.cr2')
  ffmpeg('-f', 'lavfi', '-i', 'color=red@0.0:s=200x100,format=rgba,drawbox=x=0:y=0:w=100:h=100:color=blue@1:t=fill:replace=1', '-frames:v', '1', 'clear.png')
  ffmpeg('-f', 'lavfi', '-i', 'testsrc2=s=64x48:d=1:r=5', 'moving.gif')
  ffmpeg('-i', 'a.jpg', '-q:v', '31', 'tiny.jpg')
  writeFileSync(join(out, 'x.srt'), '1\n00:00:00,200 --> 00:00:01,500\nHello\n')
  ffmpeg('-i', 'a.mp4', '-f', 'lavfi', '-i', 'sine=f=880:d=2', '-i', 'x.srt', '-map', '0:v', '-map', '0:a', '-map', '1:a', '-map', '2:s', '-c:v', 'copy', '-c:a:0', 'libopus', '-c:a:1', 'ac3', '-c:s', 'srt',
    '-metadata:s:a:0', 'language=rus', '-metadata:s:a:1', 'language=eng', ...tags, 'tracks.mkv')
  rmSync(join(out, 'x.srt'))
  ffmpeg('-i', 'a.mp4', '-an', '-c', 'copy', 'silent.mp4')
  rmSync(folder, { recursive: true, force: true })
  renameSync(out, folder)
}

async function documents(out, photo) {
  const make = async (change = () => {}, options = {}) => {
    const pdf = await PDFDocument.create()
    pdf.setTitle('Secret title'); pdf.setAuthor('Ivan Testov'); pdf.setSubject('Private'); pdf.setCreator('Word'); pdf.setProducer('Test')
    const page = pdf.addPage([400, 400])
    page.drawText('Hello page', { x: 40, y: 340, size: 20 })
    page.drawImage(await pdf.embedJpg(photo), { x: 40, y: 40, width: 200, height: 150 })
    await change(pdf, page)
    return pdf.save(options)
  }
  const write = (name, data) => writeFileSync(join(out, name), data)
  write('a.pdf', await make())
  write('note.pdf', await make((pdf, page) => {
    page.node.addAnnot(pdf.context.register(pdf.context.obj({ Type: 'Annot', Subtype: 'Text', Rect: [300, 300, 320, 320], Contents: PDFString.of('Look here'), T: PDFHexString.fromText('Пётр Рецензент'), M: PDFString.of('D:20240501120000Z') })))
  }))
  write('locked.pdf', await make((pdf) => { pdf.encrypt({ userPassword: 'secret', ownerPassword: 'owner' }) }))
  write('owner.pdf', await make((pdf) => { pdf.encrypt({ ownerPassword: 'owner', permissions: { printing: 'highResolution' } }) }))
  write('signed.pdf', await make((pdf, page) => {
    const { context } = pdf
    const signature = context.register(context.obj({ Type: 'Sig', Filter: 'Adobe.PPKLite', SubFilter: 'adbe.pkcs7.detached', ByteRange: [0, 100, 200, 300], Contents: PDFHexString.of('00'.repeat(64)), Name: PDFString.of('Ivan') }))
    const field = context.register(context.obj({ Type: 'Annot', Subtype: 'Widget', FT: 'Sig', Rect: [0, 0, 0, 0], T: PDFString.of('Signature1'), V: signature }))
    page.node.addAnnot(field)
    pdf.catalog.set(PDFName.of('AcroForm'), context.obj({ SigFlags: 3, Fields: [field] }))
  }, { useObjectStreams: false }))

  write('c2pa.jpg', readFileSync(join(here, '../../TestFixtures/ai/c2pa.jpg')))
  const office = join(here, '../../TestFixtures/office')
  for (const name of readdirSync(office).filter((file) => /\.(xlsx|pptx)$/.test(file))) write(name, readFileSync(join(office, name)))
  write('locked.xlsx', Uint8Array.from([0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1, ...new Array(4096).fill(0)]))
  const broken = unzipSync(new Uint8Array(readFileSync(join(office, 'powerpoint.pptx'))))
  broken['ppt/slides/slide1.xml'] = broken['ppt/slides/slide1.xml'].slice(0, -30)
  write('damaged.pptx', zipSync(broken))

  const word = 'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"'
  write('a.docx', zipSync({
    '[Content_Types].xml': strToU8('<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Default Extension="jpg" ContentType="image/jpeg"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/><Override PartName="/word/comments.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.comments+xml"/></Types>'),
    '_rels/.rels': strToU8('<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/><Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties" Target="docProps/app.xml"/></Relationships>'),
    'word/document.xml': strToU8(`<w:document ${word}><w:body><w:p w:rsidR="00A1B2C3"><w:r><w:t>Hello document</w:t></w:r><w:ins w:id="1" w:author="Petr Editor" w:date="2024-05-02T10:00:00Z"><w:r><w:t> added</w:t></w:r></w:ins></w:p><w:p><w:commentRangeStart w:id="0"/><w:r><w:t>Commented</w:t></w:r><w:commentRangeEnd w:id="0"/><w:r><w:commentReference w:id="0"/></w:r></w:p></w:body></w:document>`),
    'word/comments.xml': strToU8(`<w:comments ${word}><w:comment w:id="0" w:author="Anna Reviewer" w:date="2024-05-03T11:00:00Z" w:initials="AR"><w:p><w:r><w:t>Nice</w:t></w:r></w:p></w:comment></w:comments>`),
    'word/media/image1.jpg': new Uint8Array(photo),
    'docProps/core.xml': strToU8('<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"><dc:creator>Ivan Testov</dc:creator><cp:lastModifiedBy>Petr Editor</cp:lastModifiedBy><dcterms:created xsi:type="dcterms:W3CDTF">2024-05-01T10:00:00Z</dcterms:created></cp:coreProperties>'),
    'docProps/app.xml': strToU8('<Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/extended-properties"><Application>Microsoft Office Word</Application><Company>Acme</Company></Properties>'),
  }))
}

if (process.argv[1] === fileURLToPath(import.meta.url)) await fixtures()
