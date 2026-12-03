import { simQuery } from '../api'

/*
 * Put a snapshot or clip online at a shareable link. The phone already holds
 * the file, so it uploads it to the server itself: the kiosk does no extra
 * work. Phones on the kiosk's hotspot still share its Wi-Fi and internet, so
 * the upload goes in small chunks at the pace the server asks for
 * (`pace_kbps`, the kiosk's upload budget split between the phones uploading
 * through it), and it can be cancelled at any time.
 *
 *   POST /play/:code/shares               -> { token, url, chunk_bytes, pace_kbps }
 *   PUT  /play/:code/shares/:token?offset -> { status, received_bytes, pace_kbps }
 */

export type ShareKind = 'photo' | 'clip'

export interface ShareMeta {
  kind: ShareKind
  w?: number
  h?: number
  secs?: number
}

export interface ShareState {
  token: string
  url: string
  status: 'uploading' | 'ready'
  received_bytes: number
  byte_size: number
  chunk_bytes: number
  pace_kbps: number | null
}

export class ShareError extends Error {
  constructor(public code: string) {
    super(code)
  }
}

type Fetch = (input: RequestInfo | URL, init?: RequestInit) => Promise<Response>

export interface ShareDeps {
  fetch: Fetch
  sleep(ms: number, signal?: AbortSignal): Promise<void>
  now(): number
}

const realSleep = (ms: number, signal?: AbortSignal) =>
  new Promise<void>((resolve, reject) => {
    if (signal?.aborted) return reject(new ShareError('cancelled'))
    const t = setTimeout(() => {
      signal?.removeEventListener('abort', onAbort)
      resolve()
    }, ms)
    const onAbort = () => {
      clearTimeout(t)
      reject(new ShareError('cancelled'))
    }
    signal?.addEventListener('abort', onAbort, { once: true })
  })

const realDeps: ShareDeps = { fetch: (...a) => fetch(...a), sleep: realSleep, now: () => performance.now() }

/** Tries per chunk before giving up (network blips, a busy server). */
export const SHARE_RETRIES = 4

const sharePath = (code: string, token?: string) =>
  `/play/${encodeURIComponent(code)}/shares${token ? `/${encodeURIComponent(token)}` : ''}`

async function readJson(res: Response): Promise<any> {
  try {
    return await res.json()
  } catch {
    return null
  }
}

/** How long a chunk of `bytes` should take at `kbps`, in ms. */
export function paceMs(bytes: number, kbps: number | null): number {
  if (!kbps || kbps <= 0) return 0
  return (bytes * 8) / kbps
}

/**
 * Uploads `blob` and resolves with the public link. `progress` gets the
 * fraction sent. Aborting `signal` stops between chunks and rejects with
 * ShareError('cancelled').
 */
export async function uploadShare(
  code: string,
  blob: Blob,
  meta: ShareMeta,
  progress: (fraction: number) => void = () => {},
  signal?: AbortSignal,
  deps: ShareDeps = realDeps,
): Promise<string> {
  const createRes = await deps.fetch(sharePath(code) + simQuery, {
    method: 'POST',
    credentials: 'same-origin',
    headers: { 'Content-Type': 'application/json', Accept: 'application/json' },
    body: JSON.stringify({ kind: meta.kind, byte_size: blob.size, width: meta.w, height: meta.h, secs: meta.secs }),
    signal,
  })
  const created = await readJson(createRes)
  if (!createRes.ok) throw new ShareError(created?.error ?? (createRes.status === 429 ? 'rate_limited' : 'error'))
  let state = created as ShareState
  progress(0)

  let failures = 0
  while (state.status !== 'ready') {
    if (signal?.aborted) throw new ShareError('cancelled')
    const offset = state.received_bytes
    const end = Math.min(offset + state.chunk_bytes, blob.size)
    const started = deps.now()
    let res: Response
    try {
      res = await deps.fetch(`${sharePath(code, state.token)}${simQuery ? `${simQuery}&` : '?'}offset=${offset}`, {
        method: 'PUT',
        credentials: 'same-origin',
        headers: { 'Content-Type': 'application/octet-stream', Accept: 'application/json', 'X-Yui-Pad': '1' },
        body: blob.slice(offset, end),
        signal,
      })
    } catch (e) {
      if (signal?.aborted) throw new ShareError('cancelled')
      if (++failures > SHARE_RETRIES) throw new ShareError('network')
      await deps.sleep(500 * 2 ** failures, signal)
      continue
    }
    const body = await readJson(res)
    if (res.status === 409 && body?.token) {
      // The server has a different offset (a retried chunk that did land): resume from it.
      state = { ...state, ...body }
      continue
    }
    if (!res.ok) {
      if (res.status >= 500 && ++failures <= SHARE_RETRIES) {
        await deps.sleep(500 * 2 ** failures, signal)
        continue
      }
      throw new ShareError(body?.error ?? 'error')
    }
    failures = 0
    state = { ...state, ...body }
    progress(state.byte_size > 0 ? state.received_bytes / state.byte_size : 1)
    if (state.status === 'ready') break
    // Keep to the pace: a chunk that went faster than the budget waits out the rest.
    const wait = paceMs(end - offset, state.pace_kbps) - (deps.now() - started)
    if (wait > 0) await deps.sleep(wait, signal)
  }
  progress(1)
  return state.url
}

/** Takes the player's link down again. */
export async function removeShare(code: string, url: string, deps: Pick<ShareDeps, 'fetch'> = realDeps): Promise<void> {
  const token = url.split('/s/')[1]
  if (!token) return
  await deps.fetch(sharePath(code, token) + simQuery, { method: 'DELETE', credentials: 'same-origin', headers: { 'X-Yui-Pad': '1' } })
}

export function shareErrorText(e: unknown): string {
  const code = e instanceof ShareError ? e.code : 'error'
  switch (code) {
    case 'cancelled':
      return ''
    case 'shares_off':
      return 'Links are turned off on this kiosk'
    case 'too_many':
      return "You've shared a lot this session. Save it to your phone instead."
    case 'rate_limited':
      return 'Wait a moment and try again'
    case 'network':
      return 'Lost the connection. Try again.'
    case 'validation_failed':
    case 'too_large':
      return 'This one is too big to put online'
    case 'not_joined':
    case 'not_found':
      return 'This game has ended'
    default:
      return "Couldn't make a link. Try again."
  }
}
