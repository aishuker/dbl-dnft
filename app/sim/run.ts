// Headless run: every role is played by its script. The same catalogue, runner and record as the web app.
//   npm run sim -- [S1|S1-paid|S2|S3|all] [--keep] [--rpc http://127.0.0.1:8545]
// Without --keep the chain is put back as it was, so runs do not build on each other.
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { outcomeOf } from '../src/core/actions.ts'
import { Chain } from '../src/core/chain.ts'
import { Runner } from '../src/core/runner.ts'
import { SCENARIOS } from '../src/core/scenarios.ts'
import { MemoryBackend } from '../src/core/session.ts'
import { World } from '../src/core/world.ts'

const here = dirname(fileURLToPath(import.meta.url))
const data = (name: string) => JSON.parse(readFileSync(join(here, '..', 'public', 'neighbourhood', name), 'utf8'))
const args = process.argv.slice(2)
const which = args.find((a) => !a.startsWith('--') && !a.startsWith('http')) ?? 'all'
const keep = args.includes('--keep')
const rpc = args.includes('--rpc') ? args[args.indexOf('--rpc') + 1] : 'http://127.0.0.1:8545'

const chain = await new Chain(rpc).init()
let failed = 0
for (const def of SCENARIOS.filter((s) => which === 'all' || s.id === which)) {
  const snapshot = await chain.snapshot()
  const world = new World(data('index.json'), data('passports_v1.json'), data('passports_v2.json'))
  await world.sync(chain)
  const backend = new MemoryBackend()
  const cx = { chain, world, backend }
  await backend.append({ type: 'session', event: 'start', detail: { mode: 'simulation', scenario: def.id } })

  const script = def.build(world, chain)
  console.log(`\n${script.id}  ${script.title}  (${world.nameOf(script.focus)})`)
  const runner = new Runner(cx, script, Object.fromEntries(script.roles.map((r) => [r, 'script' as const])), 0)
  runner.onChange = (s) => { if (s.status === 'stuck') { console.log(`   STUCK: ${s.message}`); runner.stop() } }
  const state = await runner.run()

  for (const step of script.steps) {
    const result = state.results[step.id] ?? '—'
    const entry = backend.entries.find((e) => e.step === step.id && (e.type === 'action' || e.event === 'check'))
    const who = step.check ? 'check' : chain.actor(script.cast[step.role]).name
    const gas = entry?.gas && entry.gas !== '0' ? `  ${Number(entry.gas).toLocaleString('en-GB')} gas` : ''
    console.log(`  ${step.id.padEnd(11)} ${result.padEnd(8)} ${who.padEnd(20)} ${step.check ?? step.action}${gas}`)
    if (entry?.type === 'action' && !entry.ok) console.log(`              ↳ ${outcomeOf(entry)}`)
  }
  if (state.status !== 'finished') failed++
  const dir = join(here, '..', 'sessions')
  mkdirSync(dir, { recursive: true })
  const file = join(dir, `sim-${script.id}-${new Date().toISOString().replace(/[:.]/g, '-')}.jsonl`)
  writeFileSync(file, backend.entries.map((e) => JSON.stringify(e)).join('\n') + '\n')
  console.log(`  ${state.status}; record: ${file}`)
  if (!keep) await chain.revert(snapshot)
}
process.exit(failed ? 1 : 0)
