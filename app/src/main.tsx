import { createRoot } from 'react-dom/client'
import 'maplibre-gl/dist/maplibre-gl.css'
import './styles.css'
import { boot } from './app/store.ts'
import { App } from './ui/App.tsx'

createRoot(document.getElementById('root')!).render(<App />)
void boot()
