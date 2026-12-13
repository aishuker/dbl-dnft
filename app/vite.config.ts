import react from '@vitejs/plugin-react'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { defineConfig } from 'vite'
import { sink } from './server/sink.ts'

const here = dirname(fileURLToPath(import.meta.url))

export default defineConfig({
  plugins: [react(), sink(join(here, 'sessions'))],
  server: { port: 5173, watch: { ignored: ['**/sessions/**'] } },
})
