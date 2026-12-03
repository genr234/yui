import type { Node } from '@yui/protocol'
import type { PadTicket } from '../ticket'

/** Dev-only preview tree (`?demo=layout`, `?demo=gamepad`, `?demo=remote`): every control type once. */
export const demoTree: Node = {
  type: 'column',
  props: { gap: 14 },
  children: [
    { type: 'text', props: { text: 'Layout demo', size: 'large' } },
    {
      type: 'row',
      children: [
        { type: 'button', props: { id: 'minus', label: '−', variant: 'secondary' } },
        { type: 'button', props: { id: 'plus', label: '+', variant: 'secondary' } },
        { type: 'button', props: { id: 'jump', label: 'Jump', bit: 0 } },
      ],
    },
    {
      type: 'choice',
      props: {
        id: 'team',
        options: [
          { id: 'red', label: 'Red', color: '#d84a4a' },
          { id: 'blue', label: 'Blue', color: '#2f76dc' },
        ],
      },
    },
    { type: 'keyboard', props: { id: 'kb', mode: 'field', placeholder: 'Say something', submit_label: 'Send' } },
    { type: 'keyboard', props: { id: 'live' } },
    { type: 'trackpad', props: { id: 'tp' } },
    {
      type: 'row',
      props: { flex: 1 },
      children: [
        { type: 'stick', props: { id: 'ls', side: 'left', click_bit: 11 } },
        { type: 'dpad', props: { id: 'dp' } },
      ],
    },
    {
      type: 'list',
      props: {
        id: 'games',
        columns: 3,
        items: [
          { id: 'g1', title: 'First game', subtitle: '2 players' },
          { id: 'g2', title: 'Second game' },
          { id: 'g3', title: 'Third game' },
        ],
      },
    },
  ],
}

export const demoGamepad: Node = { type: 'preset', props: { name: 'gamepad' } }

/** The kiosk's shell remote (controller/internal/pad/shell Remote(true)). */
export const demoShell: Node = {
  type: 'column',
  props: { gap: 12 },
  children: [
    { type: 'trackpad', props: { id: 'trackpad', mode: 'relative', label: 'Drag to move, tap to click, two fingers to scroll' } },
    { type: 'keyboard', props: { id: 'keyboard', mode: 'live', placeholder: 'Type on the screen' } },
    {
      type: 'row',
      props: { gap: 12 },
      children: [
        { type: 'button', props: { id: 'back', label: 'Back', variant: 'secondary' } },
        { type: 'button', props: { id: 'home', label: 'Home', variant: 'secondary' } },
        { type: 'button', props: { id: 'open_yui', label: 'Open Yui', variant: 'primary' } },
      ],
    },
    { type: 'button', props: { id: 'keyboard_toggle', label: 'Hide keyboard', variant: 'ghost' } },
  ],
}

export const demoRemote: Node = {
  type: 'preset',
  props: { name: 'motion-remote', labels: { South: 'A', R2: 'B', West: '1', North: '2', Select: '−', Start: '+', R1: 'HOME' } },
}

/** A landscape sample for the pad simulator (`?demo=surface`): a surface between two stick columns. */
export const demoSurface: Node = {
  type: 'row',
  props: { gap: 10 },
  children: [
    {
      type: 'column',
      props: { gap: 10, flex: 1 },
      children: [
        { type: 'button', props: { id: 'l1', label: 'L', bit: 4 } },
        { type: 'stick', props: { id: 'ls', side: 'left', click_bit: 11 } },
        { type: 'dpad', props: { id: 'dp' } },
      ],
    },
    { type: 'surface', props: { id: 'screen', surface: 'second-screen', touch: true, flex: 3 } },
    {
      type: 'column',
      props: { gap: 10, flex: 1 },
      children: [
        { type: 'button', props: { id: 'r1', label: 'R', bit: 5 } },
        { type: 'stick', props: { id: 'rs', side: 'right', click_bit: 12 } },
        { type: 'motion', props: { id: 'motion', frame: 'screen' } },
      ],
    },
  ],
}

/** Dev preview of a session ticket (`?demo=layout&ticket=1`, `/t/demo`, `/play/DEMO?ticket=demo`): the kiosk demo's party. */
export function demoTicket(origin: string): PadTicket {
  const party = [
    { name: 'Riccardo', color: 'blue', avatar: 'yui:c1:0.2.1.0.1.3.1.1:33-40-14,67-40-14:50-72:50-56', number: 1, label: 'Wii Remote 1', you: false },
    { name: 'Sam', color: 'purple', avatar: 'yui:c1:1.1.3.0.2.1.2.4:33-38-13,67-38-13:50-70:50-55', number: 2, label: 'Wii Remote 2', you: true },
    { name: 'Jo', color: 'teal', avatar: '🐸', number: 3, label: 'Wii Remote 3', you: false },
    { name: 'Ada', color: 'orange', avatar: 'yui:c1:3.4.6.1.0.5.3.2:30-42-12,70-42-12:50-74:50-58', number: 4, label: 'Wii Remote 4', you: false },
  ]
  return {
    id: 't2',
    token: 'DemoTicketSam002',
    url: `${origin}/t/DemoTicketSam002`,
    ...party[1],
    host: false,
    title: 'Mario Kart Wii',
    app_name: 'Wii Arcade',
    art_url: null,
    kiosk_name: 'Hack Club HQ',
    played_at: new Date(Date.now() - 26 * 3600 * 1000).toISOString(),
    party,
  }
}

export const demoWallet = { apple: '#apple-wallet', google: '#google-wallet' }
