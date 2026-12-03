import { describe, expect, test } from 'bun:test'
import { SHARE_RETRIES, ShareError, paceMs, shareErrorText, uploadShare, type ShareDeps } from './share'

type Call = { url: string; method: string; headers: Record<string, string>; size: number }

function json(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
}

/** A fake server holding one upload; `chunk` and `pace` as the server would answer. */
function rig(opts: { size: number; chunk: number; pace?: number | null; failPuts?: number; conflictAt?: number } = { size: 10, chunk: 4 }) {
  const calls: Call[] = []
  const sleeps: number[] = []
  let received = 0
  let failPuts = opts.failPuts ?? 0
  let clock = 0
  const state = () => ({
    token: 'tok',
    url: 'https://yui.example/s/tok',
    status: received >= opts.size ? 'ready' : 'uploading',
    received_bytes: received,
    byte_size: opts.size,
    chunk_bytes: opts.chunk,
    pace_kbps: opts.pace === undefined ? 8 : opts.pace,
  })
  const deps: ShareDeps = {
    fetch: (async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const body = init?.body as Blob | string | undefined
      const size = body instanceof Blob ? body.size : 0
      calls.push({ url, method: init?.method ?? 'GET', headers: (init?.headers ?? {}) as Record<string, string>, size })
      if (init?.method === 'POST') return json(201, state())
      if (failPuts > 0) {
        failPuts--
        throw new TypeError('network down')
      }
      const offset = Number(new URL(url, 'https://x').searchParams.get('offset'))
      if (opts.conflictAt !== undefined && offset === opts.conflictAt) {
        opts.conflictAt = undefined
        received = offset + size // the "lost" chunk had landed after all
        return json(409, { error: 'offset_mismatch', ...state() })
      }
      if (offset !== received) return json(409, { error: 'offset_mismatch', ...state() })
      received += size
      return json(200, state())
    }),
    sleep: async (ms) => {
      sleeps.push(ms)
      clock += ms
    },
    now: () => clock,
  }
  return { calls, sleeps, deps }
}

describe('uploadShare', () => {
  test('creates the share, then sends every chunk in order with the pad header', async () => {
    const { calls, deps } = rig({ size: 10, chunk: 4 })
    const progress: number[] = []
    const url = await uploadShare('ABCD', new Blob([new Uint8Array(10)]), { kind: 'photo', w: 3, h: 2 }, (f) => progress.push(f), undefined, deps)
    expect(url).toBe('https://yui.example/s/tok')
    expect(calls[0].method).toBe('POST')
    expect(calls[0].url).toBe('/play/ABCD/shares')
    const puts = calls.slice(1)
    expect(puts.map((c) => c.url)).toEqual(['/play/ABCD/shares/tok?offset=0', '/play/ABCD/shares/tok?offset=4', '/play/ABCD/shares/tok?offset=8'])
    expect(puts.map((c) => c.size)).toEqual([4, 4, 2])
    expect(puts.every((c) => c.headers['X-Yui-Pad'] === '1')).toBe(true)
    expect(progress.at(-1)).toBe(1)
  })

  test('keeps to the pace the server asks for', async () => {
    // 4 bytes = 32 bits at 8 kbit/s = 4 ms per chunk.
    const { sleeps, deps } = rig({ size: 12, chunk: 4, pace: 8 })
    await uploadShare('ABCD', new Blob([new Uint8Array(12)]), { kind: 'photo' }, undefined, undefined, deps)
    expect(sleeps).toEqual([4, 4]) // none after the last chunk
  })

  test('does not wait when pacing is off', async () => {
    const { sleeps, deps } = rig({ size: 12, chunk: 4, pace: null })
    await uploadShare('ABCD', new Blob([new Uint8Array(12)]), { kind: 'photo' }, undefined, undefined, deps)
    expect(sleeps).toEqual([])
  })

  test('retries a chunk after a network error', async () => {
    const { calls, deps } = rig({ size: 8, chunk: 4, pace: null, failPuts: 2 })
    const url = await uploadShare('ABCD', new Blob([new Uint8Array(8)]), { kind: 'clip' }, undefined, undefined, deps)
    expect(url).toContain('/s/tok')
    expect(calls.filter((c) => c.method === 'PUT').length).toBe(4)
  })

  test('gives up after too many network errors', async () => {
    const { deps } = rig({ size: 8, chunk: 4, pace: null, failPuts: SHARE_RETRIES + 1 })
    await expect(uploadShare('ABCD', new Blob([new Uint8Array(8)]), { kind: 'clip' }, undefined, undefined, deps)).rejects.toThrow('network')
  })

  test('resumes from where the server is after a conflict', async () => {
    const { calls, deps } = rig({ size: 12, chunk: 4, pace: null, conflictAt: 4 })
    await uploadShare('ABCD', new Blob([new Uint8Array(12)]), { kind: 'photo' }, undefined, undefined, deps)
    const offsets = calls.filter((c) => c.method === 'PUT').map((c) => new URL(c.url, 'https://x').searchParams.get('offset'))
    expect(offsets).toEqual(['0', '4', '8'])
  })

  test('stops when cancelled', async () => {
    const { calls, deps } = rig({ size: 12, chunk: 4, pace: null })
    const ctl = new AbortController()
    const p = uploadShare('ABCD', new Blob([new Uint8Array(12)]), { kind: 'photo' }, (f) => f > 0 && ctl.abort(), ctl.signal, deps)
    await expect(p).rejects.toBeInstanceOf(ShareError)
    expect(calls.filter((c) => c.method === 'PUT').length).toBe(1)
  })

  test('reports the server refusing', async () => {
    const deps: ShareDeps = { fetch: async () => json(403, { error: 'shares_off' }), sleep: async () => {}, now: () => 0 }
    const err = await uploadShare('ABCD', new Blob(['x']), { kind: 'photo' }, undefined, undefined, deps).catch((e) => e)
    expect(shareErrorText(err)).toBe('Links are turned off on this kiosk')
  })
})

describe('paceMs', () => {
  test('is the time a chunk takes at the pace', () => {
    expect(paceMs(256 * 1024, 3000)).toBeCloseTo(699, 0)
    expect(paceMs(1000, null)).toBe(0)
  })
})
