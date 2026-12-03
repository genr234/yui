import qrcode from 'qrcode-generator'

/*
 * Session tickets on the phone. When a kiosk saves a game, each player's
 * phone gets their ticket (cable `{type: "ticket"}`): who they were, which
 * game, and a link (/t/<token>). Opening that link while the kiosk brings the
 * game back joins as that player. The phone keeps recent tickets so the Yui
 * Pad home can show them again, and Wallet passes carry the same link.
 */

export interface TicketPartyMember {
  name: string
  color: string
  avatar: string | null
  number: number
  label: string | null
  you: boolean
}

/** SessionTicket#as_pad_json. */
export interface PadTicket {
  /** Matches Player.ticket_id once a player holds this ticket. */
  id: string
  token: string
  url: string
  name: string
  color: string
  avatar: string | null
  number: number
  label: string | null
  host: boolean
  title: string
  app_name: string | null
  art_url: string | null
  kiosk_name: string | null
  played_at: string
  party: TicketPartyMember[]
}

/** GET /t/:token/info. */
export interface TicketInfo {
  ticket: PadTicket
  /** Set while a kiosk brings this game back: join it there. */
  play_code: string | null
  /** "Add to Wallet" links; null when that wallet is not set up on this server. */
  wallet: { apple: string | null; google: string | null }
}

const TOKEN = /^[A-Za-z0-9_-]{16}$/
const KEY = 'yui_pad_tickets'
/** Enough for the last few game nights; older ones are still in Wallet or on the account page. */
export const KEEP = 6

/** `/t/<token>` -> token, or null. */
export function ticketFromPath(pathname: string): string | null {
  const m = pathname.match(/^\/t\/([^/]+)\/?$/)
  return m && TOKEN.test(m[1]) ? m[1] : null
}

/** `?ticket=<token>` on a join link -> token, or null. */
export function ticketFromQuery(search: string): string | null {
  const t = new URLSearchParams(search).get('ticket')
  return t && TOKEN.test(t) ? t : null
}

export function isTicket(v: unknown): v is PadTicket {
  const t = v as PadTicket
  return !!t && typeof t === 'object' && typeof t.token === 'string' && TOKEN.test(t.token) && typeof t.name === 'string' && typeof t.title === 'string' && Array.isArray(t.party)
}

/** Tickets on this phone, newest game first. */
export function savedTickets(storage: Storage | null): PadTicket[] {
  try {
    const list = JSON.parse(storage?.getItem(KEY) ?? '[]')
    return Array.isArray(list) ? list.filter(isTicket) : []
  } catch {
    return []
  }
}

/** Keeps (or refreshes) a ticket; a newer save of the same game replaces the old copy. */
export function rememberTicket(storage: Storage | null, ticket: PadTicket): PadTicket[] {
  const list = [ticket, ...savedTickets(storage).filter((t) => t.token !== ticket.token)]
    .sort((a, b) => Date.parse(b.played_at) - Date.parse(a.played_at))
    .slice(0, KEEP)
  try {
    storage?.setItem(KEY, JSON.stringify(list))
  } catch {
    /* storage full or unavailable: the ticket still shows now */
  }
  return list
}

export function forgetTicket(storage: Storage | null, token: string): PadTicket[] {
  const list = savedTickets(storage).filter((t) => t.token !== token)
  try {
    storage?.setItem(KEY, JSON.stringify(list))
  } catch {
    /* storage unavailable */
  }
  return list
}

/** "Wii Remote 2", else "Player 2". */
export const seatLabel = (t: Pick<PadTicket, 'label' | 'number'>) => t.label || `Player ${t.number}`

/** "Ann, Bo and 2 more" (the platform's partyNames). */
export function partyNames(names: string[], max = 3): string {
  if (names.length <= 1) return names[0] ?? ''
  if (names.length <= max) return `${names.slice(0, -1).join(', ')} and ${names[names.length - 1]}`
  return `${names.slice(0, max - 1).join(', ')} and ${names.length - (max - 1)} more`
}

/** "Tue 2 Dec" in the phone's language. */
export function playedOn(iso: string, locale?: string): string {
  const d = new Date(iso)
  if (Number.isNaN(d.getTime())) return ''
  return d.toLocaleDateString(locale, { weekday: 'short', day: 'numeric', month: 'short' })
}

/** The ticket link as QR modules (a kiosk camera reads it from the phone screen). */
export function ticketQr(url: string): { n: number; dark: (r: number, c: number) => boolean } {
  const qr = qrcode(0, 'M')
  qr.addData(url, 'Byte')
  qr.make()
  return { n: qr.getModuleCount(), dark: (r, c) => qr.isDark(r, c) }
}

/** One SVG path for the dark modules, with a 4-module quiet zone. */
export function qrPath(url: string): { size: number; d: string } {
  const { n, dark } = ticketQr(url)
  let d = ''
  for (let r = 0; r < n; r++) for (let c = 0; c < n; c++) if (dark(r, c)) d += `M${c + 4} ${r + 4}h1v1h-1z`
  return { size: n + 8, d }
}

export type WalletLink = { kind: 'apple' | 'google'; url: string }

/**
 * The "Add to Wallet" buttons this phone can use: Apple Wallet on iPhone and
 * iPad, Google Wallet on Android, both elsewhere (a laptop opening the link).
 */
export function walletLinks(wallet: TicketInfo['wallet'] | null | undefined, ua: { apple: boolean; android: boolean }): WalletLink[] {
  const out: WalletLink[] = []
  if (wallet?.apple && !ua.android) out.push({ kind: 'apple', url: wallet.apple })
  if (wallet?.google && !ua.apple) out.push({ kind: 'google', url: wallet.google })
  return out
}
