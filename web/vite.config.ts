import { readFileSync } from 'node:fs'
import react from '@vitejs/plugin-react'
import { defineConfig, type Plugin } from 'vite'
import { VitePWA } from 'vite-plugin-pwa'

/** Small changes in two pinned packages; the build stops if a package no longer contains the expected code. */
function patchTools(): Plugin {
  const patches: { file: RegExp; from: string; to: string }[] = [
    // The file system of the Perl runtime copied the whole file on every write (see src/engine/exiftool.ts).
    {
      file: /zeroperl-ts\/dist\/esm\/index\.js/,
      from: 'if(F>k(u.node))h=new Uint8Array(F),h.set(u.node.content,0);else h=u.node.content;',
      to: 'if(F>k(u.node))h=globalThis.__blankGrow(u.node,F);else h=u.node.content;',
    },
    // The .wasm files are served packed from tools/ (scripts/prepare.mjs), a second copy is not needed.
    { file: /ffmpeg-core\.js/, from: 'new URL("ffmpeg-core.wasm",import.meta.url).href', to: '"ffmpeg-core.wasm"' },
  ]
  return {
    name: 'blank-patch-tools',
    enforce: 'pre',
    transform(code, id) {
      for (const { file, from, to } of patches) {
        if (!file.test(id)) continue
        if (code.split(from).length !== 2) this.error(`patch does not apply: ${id}`)
        code = code.replace(from, () => to)
      }
      return { code, map: null }
    },
  }
}

// Engine tests use a page that is not part of the app: BLANK_HARNESS=1 vite build --outDir dist-test
const input = process.env.BLANK_HARNESS ? ['index.html', 'e2e/harness.html'] : 'index.html'

// The app lives in a folder of a shared address: everything it stores or serves stays inside /blank/.
export default defineConfig({
  base: '/blank/',
  define: { __VERSION__: JSON.stringify((JSON.parse(readFileSync('package.json', 'utf8')) as { version: string }).version) },
  plugins: [
    patchTools(),
    react(),
    VitePWA({
      registerType: 'prompt',
      injectRegister: null,
      includeAssets: ['icon.png', 'apple-touch-icon.png'],
      manifest: {
        id: '/blank/', name: 'Blank', short_name: 'Blank', description: 'Metadata and texts, right on the phone', lang: 'en',
        display: 'standalone', orientation: 'portrait', start_url: '/blank/', scope: '/blank/',
        background_color: '#1C1C1E', theme_color: '#1C1C1E',
        icons: [
          { src: 'icon-192.png', sizes: '192x192', type: 'image/png' },
          { src: 'icon-512.png', sizes: '512x512', type: 'image/png' },
          { src: 'icon-512.png', sizes: '512x512', type: 'image/png', purpose: 'maskable' },
        ],
      },
      workbox: {
        cacheId: 'blank', globPatterns: ['**/*.{js,mjs,css,html,png,json,txt,ttf,webmanifest}'], globIgnores: ['tools/**', 'cmaps/**', 'pdf-fonts/**'],
        runtimeCaching: [{ urlPattern: /\/blank\/(?:cmaps|pdf-fonts)\//, handler: 'CacheFirst', options: { cacheName: 'blank-cmaps' } }],
        maximumFileSizeToCacheInBytes: 6_000_000, navigateFallback: '/blank/index.html', cleanupOutdatedCaches: true,
      },
    }),
  ],
  worker: { format: 'es', plugins: () => [patchTools()] },
  optimizeDeps: { exclude: ['@6over3/zeroperl-ts', '@ffmpeg/core', 'pdfjs-dist'] },
  build: { rollupOptions: { input }, target: 'safari17', modulePreload: false, assetsInlineLimit: 0, chunkSizeWarningLimit: 2500 },
  server: { port: 5175 },
  preview: { port: 4175 },
  test: { include: ['tests/**/*.test.{ts,tsx}'] },
} as Parameters<typeof defineConfig>[0])
