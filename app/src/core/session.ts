// The session record. Everything that happens in a session is one line in one stream: actions with their outcome,
// refusals with the contract's reason, what people looked at, script steps, and the off-chain documents behind
// the hashes. The stream is shared by all browsers of a session and is the export for analysis.
import type { Rejection } from './chain.ts'

export type Source = 'human' | 'script'
export type Entry = {
  seq?: number                 // set by the backend
  at?: string                  // wall-clock time, set by the backend
  client?: string              // which browser (or 'sim')
  chainTime?: number
  type: 'session' | 'action' | 'ui' | 'script' | 'store' | 'time'
  actor?: string               // actor key
  // action
  action?: string
  params?: Record<string, string>
  source?: Source
  scenario?: string
  step?: string
  ok?: boolean
  rejection?: Rejection        // refused by a contract
  error?: string               // could not be attempted at all
  txs?: { hash: string; gas: string; fn: string }[]
  gas?: string
  outputs?: Record<string, string>
  ms?: number                  // time from click to result
  // ui / script / session / time
  event?: string
  detail?: Record<string, unknown>
  // store
  kind?: 'doc' | 'note' | 'label'
  key?: string
  value?: unknown
}

export interface Backend {
  append(entry: Entry): Promise<void>
  /** Entries with seq > after. */
  pull(after: number): Promise<Entry[]>
}

/** Keeps the record in memory (headless runs write it to a file afterwards). */
export class MemoryBackend implements Backend {
  entries: Entry[] = []
  constructor(private client = 'sim') {}
  async append(entry: Entry) {
    this.entries.push({ ...entry, seq: this.entries.length + 1, at: new Date().toISOString(), client: this.client })
  }
  async pull(after: number) { return this.entries.filter((e) => e.seq! > after) }
}
