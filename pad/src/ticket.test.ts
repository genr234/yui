import { describe, expect, test } from 'bun:test'
import { KEEP, forgetTicket, rememberTicket, savedTickets, ticketFromPath, ticketFromQuery, walletLinks, type PadTicket } from './ticket'

const store = () => {
  const m = new Map<string, string>()
  return { getItem: (k: string) => m.get(k) ?? null, setItem: (k: string, v: string) => void m.set(k, v) } as unknown as Storage
}
const ticket = (token: string, played_at: string, title = 'Mario Kart Wii'): PadTicket => ({
  id: token,
  token,
  url: `https://y.example/t/${token}`,
  name: 'Sam',
  color: 'purple',
  avatar: null,
  number: 2,
  label: null,
  host: false,
  title,
  app_name: 'Wii Arcade',
  art_url: null,
  kiosk_name: 'Lobby',
  played_at,
  party: [],
})
const tok = (n: number) => `Ticket${String(n).padStart(10, '0')}`

describe('ticket links', () => {
  test('only a whole /t/<16 chars> path is a ticket page', () => {
    expect(ticketFromPath('/t/Ab_-0123456789xy')).toBe('Ab_-0123456789xy')
    expect(ticketFromPath('/t/Ab_-0123456789xy/')).toBe('Ab_-0123456789xy')
    expect(ticketFromPath('/t/Ab_-0123456789xy/info')).toBeNull()
    expect(ticketFromPath('/t/short')).toBeNull()
    expect(ticketFromPath('/play/KQXM')).toBeNull()
    expect(ticketFromQuery('?ticket=Ab_-0123456789xy&sim=1')).toBe('Ab_-0123456789xy')
    expect(ticketFromQuery('?ticket=../../x')).toBeNull()
  })
})

describe('tickets kept on the phone', () => {
  test('newest game first; a re-save replaces its old copy; at most KEEP', () => {
    const s = store()
    rememberTicket(s, ticket(tok(1), '2026-11-01T20:00:00Z'))
    rememberTicket(s, ticket(tok(2), '2026-11-20T20:00:00Z'))
    // An older game arriving later still sorts by when it was played.
    rememberTicket(s, ticket(tok(3), '2026-10-01T20:00:00Z'))
    expect(savedTickets(s).map((t) => t.token)).toEqual([tok(2), tok(1), tok(3)])

    rememberTicket(s, ticket(tok(3), '2026-12-02T20:00:00Z', 'Wii Sports'))
    const list = savedTickets(s)
    expect(list.map((t) => t.token)).toEqual([tok(3), tok(2), tok(1)])
    expect(list[0].title).toBe('Wii Sports')

    for (let i = 10; i < 20; i++) rememberTicket(s, ticket(tok(i), `2026-12-03T0${i - 10}:00:00Z`))
    expect(savedTickets(s)).toHaveLength(KEEP)
    expect(savedTickets(s)[0].token).toBe(tok(19))
    expect(forgetTicket(s, tok(19)).map((t) => t.token)).not.toContain(tok(19))
  })

  test('junk in storage is ignored', () => {
    const s = store()
    s.setItem('yui_pad_tickets', '{nope')
    expect(savedTickets(s)).toEqual([])
    s.setItem('yui_pad_tickets', JSON.stringify([{ token: 'x' }, ticket(tok(1), '2026-11-01T20:00:00Z')]))
    expect(savedTickets(s).map((t) => t.token)).toEqual([tok(1)])
  })
})

describe('wallet buttons', () => {
  const both = { apple: '/a', google: '/g' }
  test('each phone sees its own wallet; a laptop sees both; unset wallets never show', () => {
    expect(walletLinks(both, { apple: true, android: false }).map((l) => l.kind)).toEqual(['apple'])
    expect(walletLinks(both, { apple: false, android: true }).map((l) => l.kind)).toEqual(['google'])
    expect(walletLinks(both, { apple: false, android: false }).map((l) => l.kind)).toEqual(['apple', 'google'])
    expect(walletLinks({ apple: null, google: '/g' }, { apple: true, android: false })).toEqual([])
    expect(walletLinks(null, { apple: false, android: false })).toEqual([])
  })
})
