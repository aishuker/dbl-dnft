// The neighbourhood in 3D: one extruded shape per building, coloured by what the chain says about it.
import { GeoJsonLayer } from '@deck.gl/layers'
import { MapboxOverlay } from '@deck.gl/mapbox'
import { Map as MapLibre, NavigationControl, setWorkerUrl } from 'maplibre-gl'
import workerUrl from 'maplibre-gl/dist/maplibre-gl-worker.mjs?url'
import { useEffect, useMemo, useRef } from 'react'
import { app, select, useApp, type ColourBy } from '../app/store.ts'
import { STATUS } from '../core/world.ts'
import { hexToRgb, LABEL_COLOUR, STATUS_COLOUR, actorColour } from './bits.tsx'

setWorkerUrl(workerUrl)

const BLANK: any = { version: 8, sources: {}, layers: [{ id: 'bg', type: 'background', paint: { 'background-color': '#0c111b' } }] }
const GREY: [number, number, number] = [72, 80, 96]

/** Most common valid label among a building's units. */
function labelOfBuilding(building: string): string | undefined {
  const counts = new Map<string, number>()
  for (const u of app.world.buildings.get(building)?.units ?? []) {
    const l = app.world.labelOf(u)
    if (l?.valid && l.label) counts.set(l.label.cls, (counts.get(l.label.cls) ?? 0) + 1)
  }
  return [...counts].sort((a, b) => b[1] - a[1])[0]?.[0]
}
function busy(building: string): boolean {
  const w = app.world
  return [building, ...(w.buildings.get(building)?.units ?? [])].some((t) => w.statusOf(t) === 1 || !!w.openSaleOf(t))
}

function colourOf(building: string, by: ColourBy, actor: string): [number, number, number, number] {
  const w = app.world
  const status = w.statusOf(building)
  if (status === 3) return [40, 43, 52, 255]
  if (by === 'status') return [...hexToRgb(STATUS_COLOUR[status === 0 && busy(building) ? 1 : status]), 255]
  if (by === 'owner') {
    const me = app.chain.actor(actor).address.toLowerCase()
    const tokens = [building, ...(w.buildings.get(building)?.units ?? [])]
    const mine = tokens.filter((t) => w.owner.get(t)?.toLowerCase() === me).length
    if (!mine) return [...GREY, 255]
    const [r, g, b] = hexToRgb(actorColour(actor)), k = 0.45 + 0.55 * (mine / tokens.length)
    return [r * k + GREY[0] * (1 - k), g * k + GREY[1] * (1 - k), b * k + GREY[2] * (1 - k), 255]
  }
  const cls = labelOfBuilding(building)
  return cls ? [...hexToRgb(LABEL_COLOUR[cls]), 255] : [...GREY, 255]
}

export function MapView() {
  const el = useRef<HTMLDivElement>(null)
  const overlay = useRef<MapboxOverlay | null>(null)
  const { rev, colourBy, actor, building } = useApp()
  const tokenOf = useMemo(() => new Map<string, string>(app.world.index.map((b) => [b.pand_id, b.token_id])), [])

  useEffect(() => {
    const map = new MapLibre({
      container: el.current!, style: 'https://tiles.openfreemap.org/styles/dark', center: [4.7973, 52.3523], zoom: 15.7,
      pitch: 52, bearing: -18, attributionControl: { compact: true, customAttribution: 'Buildings: 3DBAG (CC BY 4.0), BAG' },
    })
    let loaded = false
    map.on('load', () => {
      loaded = true
      for (const layer of map.getStyle().layers ?? []) {              // the basemap's own buildings would double ours
        if (layer.id.includes('building')) map.setLayoutProperty(layer.id, 'visibility', 'none')
      }
    })
    map.on('error', () => { if (!loaded) { loaded = true; map.setStyle(BLANK) } })      // no internet: plain ground
    map.addControl(new NavigationControl({ visualizePitch: true }), 'bottom-right')
    overlay.current = new MapboxOverlay({ interleaved: false, layers: [] })
    map.addControl(overlay.current as any)
    const centre = new Map<string, [number, number]>()
    for (const f of app.footprints.features) {
      const ring = f.geometry.type === 'Polygon' ? f.geometry.coordinates[0] : f.geometry.coordinates[0][0]
      centre.set(tokenOf.get(f.properties.pand_id)!, [ring.reduce((n: number, c: number[]) => n + c[0], 0) / ring.length, ring.reduce((n: number, c: number[]) => n + c[1], 0) / ring.length])
    }
    app.flyTo = (b) => { const c = centre.get(b); if (c) map.flyTo({ center: c, zoom: 17.3, pitch: 58, speed: 0.9 }) }
    return () => map.remove()
  }, [tokenOf])

  useEffect(() => {
    const token = (f: any) => tokenOf.get(f.properties.pand_id)!
    overlay.current?.setProps({
      layers: [new GeoJsonLayer({
        id: 'buildings', data: app.footprints, extruded: true, pickable: true, autoHighlight: true, highlightColor: [255, 255, 255, 70],
        getElevation: (f: any) => app.world.statusOf(token(f)) === 3 ? 0.4 : (f.properties.height ?? 6) * (token(f) === building ? 1.02 : 1),
        getFillColor: (f: any) => token(f) === building ? [255, 255, 255, 255] : colourOf(token(f), colourBy, actor),
        getLineColor: [10, 14, 22, 255], lineWidthMinPixels: 1, wireframe: true,
        material: { ambient: 0.45, diffuse: 0.6, shininess: 12, specularColor: [40, 44, 52] },
        onClick: (info: any) => { if (info.object) select(token(info.object)) },
        updateTriggers: { getFillColor: [rev, colourBy, actor, building], getElevation: [rev, building] },
        transitions: { getFillColor: 400, getElevation: 600 },
      })],
      getTooltip: (info: any) => {
        if (!info.object) return null
        const t = token(info.object), b = app.world.buildings.get(t)
        if (!b) return null
        return { text: `Building …${b.pand.slice(-6)} · ${b.year ?? ''}\n${b.units.length} unit${b.units.length === 1 ? '' : 's'} · ${labelOfBuilding(t) ?? 'no valid label'} · ${STATUS[app.world.statusOf(t)]}`,
                 style: { background: '#101623', color: '#e8ecf4', fontSize: '12px', borderRadius: '8px', padding: '8px 10px', border: '1px solid #2a3347' } }
      },
    })
  }, [rev, colourBy, actor, building, tokenOf])

  return <div ref={el} className="map" />
}

export function Legend() {
  const { colourBy, actor } = useApp()
  if (colourBy === 'label') return <div className="legend">{['A', 'B', 'C', 'D', 'E', 'F', 'G'].map((c) => <span key={c}><i style={{ background: LABEL_COLOUR[c] }} />{c}</span>)}<span><i style={{ background: '#485060' }} />none valid</span></div>
  if (colourBy === 'status') return <div className="legend">{['Active', 'Sale open', 'Deconstruction', 'Demolished'].map((s, i) => <span key={s}><i style={{ background: STATUS_COLOUR[i] }} />{s}</span>)}</div>
  return <div className="legend"><span><i style={{ background: actorColour(actor) }} />owned by {app.chain.actor(actor).name}</span><span><i style={{ background: '#485060' }} />others</span></div>
}
