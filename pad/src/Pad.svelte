<script lang="ts">
  import { onDestroy, onMount } from 'svelte'
  import type { ControlMessage, EmoteId, Hello, Node, Peer, Player } from '@yui/protocol'
  import { sketchState } from './controls/sketch'
  import LayoutView from './layout/LayoutView.svelte'
  import HomeSheet from './HomeSheet.svelte'
  import GuideSheet from './GuideSheet.svelte'
  import ReactSheet from './ReactSheet.svelte'
  import { TOAST_MS, loadPokes, pokedText, savePokes } from './social'
  import ConnSteps from './ConnSteps.svelte'
  import WifiHelp from './WifiHelp.svelte'
  import Icon from './Icon.svelte'
  import { guideEntries, hasButtons } from './layout/guide'
  import ProfileSheet from './ProfileSheet.svelte'
  import SnapOverlay from './SnapOverlay.svelte'
  import { SnapReceiver, blobToDataUrl } from './platform/snap'
  import ClipSheet from './ClipSheet.svelte'
  import { ClipReceiver, type ClipReadyInfo, type ClipVideo } from './platform/clip'
  import SeatOfferCard from './SeatOfferCard.svelte'
  import { emptySeat, seatExpire, seatReduce, secondsLeft, spectatorsOf, type SeatState } from './seatPass'
  import { enqueueAsk, type ProfileAsk } from './account'
  import Avatar from './Avatar.svelte'
  import TicketSheet from './TicketSheet.svelte'
  import { demoTicket, demoWallet } from './layout/demo'
  import { isTicket, rememberTicket, type PadTicket } from './ticket'
  import SimGyro from './SimGyro.svelte'
  import MotionCalibration from './MotionCalibration.svelte'
  import { colorHex } from './colors'
  import { rememberAvatar } from './avatar'
  import { cableUrl, forgetAccount, getIce, grantProfile, linkAccount, simSlotFromQuery, updateAvatar, useAccount } from './api'
  import { InputModel } from './input/model'
  import { InputLoop } from './input/loop'
  import { MotionController } from './input/motion'
  import { TouchSender } from './input/touch'
  import { BIT, type ControlSink } from './controls/sink'
  import { providePad } from './controls/context'
  import { expandTree, scanTree, wantsMotion } from './layout/presets'
  import { CableClient } from './net/cable'
  import { PadSession, type ConnState, type PeerLike } from './net/session'
  import {
    CALIBRATION_VERSION,
    DEFAULT_GYRO_MAP,
    DeviceMotionSource,
    POINTER_PITCH_RANGE,
    POINTER_YAW_RANGE,
    SimMotionSource,
    loadCalibration,
    motionNeedsPermission,
    motionSupported,
    remoteFlip,
    requestMotionPermission,
    saveCalibration,
  } from './platform/motion'
  import { hapticsSupported, playHaptic, pressTick, setVibrationEnabled, vibrationEnabled } from './platform/haptics'
  import { playSound, setMasterVolume, unlockAudio } from './platform/sound'
  import { keepAwake, wakeLockSupported } from './platform/wakelock'
  import { lockPage } from './platform/lockdown'
  import { attachSpeakerStream, playSpeaker, speakerBlocked } from './platform/speaker'
  import { applySurface, attachSurfaceTrack, resetSurface, videoSupported } from './platform/surface'

  export let code: string
  export let player: Player
  export let kioskName = ''
  /** The kiosk hotspot from `welcome`; named when the link falls back. */
  let wifiSsid = ''
  /** Clock time the session ends for inactivity, or 0 (from `idle`). */
  let idleEndsAt = 0
  let idleLeft = 0
  /** The Yui account linked to this phone, if any (plan 10). */
  export let accountName: string | null = null
  /** Players may put snapshots and clips online at a link (the account's choice). */
  export let shares = false
  /** Local layout preview (dev `?demo=layout`): no session, events go to `onDemoEvent`. */
  export let demoTree: Node | null = null
  export let onDemoEvent: (line: string) => void = () => {}
  export let onEnd: (state: 'kicked' | 'ended' | 'closed') => void = () => {}

  const sim = simSlotFromQuery() !== null
  const model = new InputModel()

  // ------------------------------------------------------------ orientation
  let landscape = false
  let angle = 0
  function readOrientation() {
    landscape = window.innerWidth > window.innerHeight
    const a = screen.orientation?.angle ?? Number((window as unknown as { orientation?: number }).orientation ?? 0)
    angle = Number.isFinite(a) ? a : 0
    if (sim && landscape) angle = 90
  }

  // ---------------------------------------------------------------- session
  // Dev preview of the Wi-Fi help: `?demo=layout&wifi=Yui-Kiosk` (or `&wifi=` for no hotspot).
  const demoWifi = import.meta.env.DEV && demoTree ? new URLSearchParams(location.search).get('wifi') : null
  let conn: ConnState = demoTree ? (demoWifi !== null ? 'fallback' : 'online') : 'connecting'
  if (demoWifi) wifiSsid = demoWifi
  let wifiOpen = true
  function retryDirect() {
    if (demoTree) return void setTimeout(() => setConn('online'), 1500)
    session?.retryDirect()
  }
  /** Track the link; cheer when a fallback turns into a direct link. */
  function setConn(s: ConnState) {
    if (conn === 'fallback' && s === 'online') {
      showToast("Direct link is back. You're good to go!")
      playHaptic({ name: 'success' })
    }
    if (s === 'fallback' && conn !== 'fallback') wifiOpen = true
    conn = s
  }
  let session: PadSession | null = null
  let tree: Node | null = demoTree
  let layoutVersion = -Infinity
  let sensitive = false
  // True while an app or native game owns the phones (kiosk `system` `playing`).
  let playing = false
  let homeOpen = false
  let showStats = false
  // This player's ticket once the kiosk saved the game (cable `ticket`), and its sheet.
  let ticket: PadTicket | null = null
  let ticketOpen = false
  const demoTicketOn = import.meta.env.DEV && !!demoTree && new URLSearchParams(location.search).has('ticket')
  if (demoTicketOn) {
    ticket = demoTicket(location.origin)
    ticketOpen = true
  }
  let guideOpen = false
  let reactOpen = false
  // Everyone else in the session (kiosk `players`), for the poke list.
  let peers: Peer[] = demoTree
    ? [
        { id: 'd1', name: 'Bo', color: 'red', slot: 2, pokes: true },
        { id: 'd2', name: 'Cy', color: 'green', slot: 3, avatar: '🦊', pokes: true },
        { id: 'd3', name: 'Di', color: 'teal', slot: null, pokes: false },
      ]
    : []
  // Whether other players may poke this phone (kept on this phone, told to the kiosk).
  let allowPokes = loadPokes()
  let toast = ''
  let toastTimer: ReturnType<typeof setTimeout> | null = null
  function showToast(text: string) {
    toast = text
    if (toastTimer) clearTimeout(toastTimer)
    toastTimer = setTimeout(() => {
      toast = ''
      toastTimer = null
    }, TOAST_MS)
  }
  function sendPokes() {
    send({ t: 'system', action: 'pokes', value: allowPokes })
  }
  function changePokes(on: boolean) {
    allowPokes = on
    savePokes(on)
    sendPokes()
  }
  let volume = loadVolume()
  setMasterVolume(volume)
  let vibration = vibrationEnabled()
  function changeVibration(on: boolean) {
    vibration = on
    setVibrationEnabled(on)
    if (on) pressTick() // a small buzz to show it works
  }

  function hello(): Hello {
    return {
      t: 'hello',
      v: 1,
      caps: { motion: motionSupported() || sim, haptics: hapticsSupported(), wakeLock: wakeLockSupported(), video: videoSupported() },
      screen: { w: Math.round(screen.width), h: Math.round(screen.height), orientation: landscape ? 'landscape' : 'portrait' },
    }
  }

  function send(msg: ControlMessage | Record<string, unknown>) {
    if (demoTree) {
      onDemoEvent(JSON.stringify(msg))
      return
    }
    session?.send(msg)
  }

  const sink: ControlSink = {
    input: model,
    event: (control, kind, value) => send(value === undefined ? { t: 'event', control, kind } : { t: 'event', control, kind, value }),
    text: (op, text) => send(text === undefined ? { t: 'text', op } : { t: 'text', op, text }),
    feedback: pressTick,
    now: () => performance.now(),
    setTimeout: (fn, ms) => setTimeout(fn, ms),
    clearTimeout: (h) => clearTimeout(h as ReturnType<typeof setTimeout>),
  }

  const loop = new InputLoop(model, (frame) => {
    session?.sendInput(frame)
  })
  // Enabled once the `input` channel opens (always in the local demo).
  loop.setEnabled(!!demoTree)

  // Touch frames for a `surface` node share the input channel.
  const touchSender = new TouchSender((frame) => {
    session?.sendInput(frame)
  })
  touchSender.setEnabled(!!demoTree)

  let idleTimer: ReturnType<typeof setTimeout> | null = null
  // Counts the idle warning down once a second until it ends or is lifted.
  function tickIdle() {
    if (idleTimer) clearTimeout(idleTimer)
    idleTimer = null
    if (!idleEndsAt) return
    idleLeft = Math.max(0, Math.ceil((idleEndsAt - Date.now()) / 1000))
    if (idleLeft > 0) idleTimer = setTimeout(tickIdle, 1000)
  }

  // ------------------------------------------------------------ pass your seat
  let seat: SeatState = emptySeat
  let seatNow = Date.now()
  let seatTimer: ReturnType<typeof setInterval> | undefined
  /** Every change goes through here so the countdown ticks only while an offer is open. */
  function setSeat(next: SeatState) {
    seat = next
    const active = !!(next.incoming || next.outgoing)
    if (active && !seatTimer) {
      seatTimer = setInterval(() => {
        seatNow = Date.now()
        setSeat(seatExpire(seat, seatNow))
      }, 500)
    } else if (!active && seatTimer) {
      clearInterval(seatTimer)
      seatTimer = undefined
    }
  }
  onDestroy(() => seatTimer && clearInterval(seatTimer))
  function offerSeat(to: string) {
    send({ t: 'seat_offer', to })
  }
  function answerSeat(accept: boolean) {
    if (!seat.incoming) return
    send({ t: 'seat_answer', from: seat.incoming.from.id, accept })
    setSeat({ ...seat, incoming: null }) // the kiosk's seat_result confirms
  }

  function onControl(msg: ControlMessage) {
    if (snapRx.handle(msg)) return
    if (clipRx.handle(msg)) return
    switch (msg.t) {
      case 'seat_offered':
      case 'seat_result':
        seatNow = Date.now()
        setSeat(seatReduce(seat, msg, seatNow))
        return
      case 'welcome':
        player = msg.player
        kioskName = msg.kiosk_name
        wifiSsid = msg.wifi_ssid ?? ''
        layoutVersion = -Infinity // a new peer starts its own layout versions
        return
      case 'idle':
        idleEndsAt = msg.ends_in > 0 ? Date.now() + msg.ends_in * 1000 : 0
        tickIdle()
        return
      case 'layout':
        if (msg.version <= layoutVersion) return
        layoutVersion = msg.version
        model.releaseAll()
        sketchState.newLayout()
        tree = msg.tree
        return
      case 'player':
        player = msg.player
        return
      case 'players':
        peers = msg.players
        return
      case 'poked':
        if (!allowPokes) return
        showToast(pokedText(peers, msg.from))
        playHaptic({ name: 'hit' })
        return
      case 'haptic':
        playHaptic(msg)
        return
      case 'sound':
        playSound(msg.url, msg.volume ?? 1)
        return
      case 'profile_request':
        // Only a player who plays as an account can be asked; others say no at once.
        if (!player.account_linked) send({ t: 'profile_reply', app_id: msg.app_id, granted: false })
        else asks = enqueueAsk(asks, { app_id: msg.app_id, app_name: msg.app_name })
        return
      case 'surface':
        applySurface(msg)
        if (msg.state === 'off') touchSender.cancel()
        return
      case 'system':
        if (msg.action === 'sensitive') sensitive = msg.value === true
        else if (msg.action === 'playing') playing = msg.value === true
        else if (msg.action === 'stats') showStats = msg.value === true
        else if (msg.action === 'resume') homeOpen = false
        else if (msg.action === 'home') homeOpen = true
        else if (msg.action === 'volume' && typeof msg.value === 'number') {
          // The kiosk echoes the speaker volume (it applies the gain itself).
          volume = Math.max(0, Math.min(1, msg.value))
          setMasterVolume(volume)
        }
        return
    }
  }

  // ---------------------------------------------------- snap the screen
  let snapBusy = false
  let snapCard: { url: string; blob: Blob; w?: number; h?: number } | null = null
  let snapToast = ''
  let snapFlash = 0
  let snapToastTimer: ReturnType<typeof setTimeout> | null = null
  function showSnapToast(text: string) {
    snapToast = text
    if (snapToastTimer) clearTimeout(snapToastTimer)
    snapToastTimer = setTimeout(() => (snapToast = ''), 3000)
  }
  const snapRx = new SnapReceiver({
    done: async (shot) => {
      try {
        snapCard = { url: await blobToDataUrl(shot.blob), blob: shot.blob, w: shot.w, h: shot.h }
      } catch {
        showSnapToast("Couldn't show the snapshot")
      }
      snapBusy = false
    },
    fail: (text) => {
      snapBusy = false
      // No photo card to offer the clip from: let the pinned moment go.
      if (clipRx.stage === 'marking' || clipRx.stage === 'ready') {
        clipRx.cancel()
        clipPinning = false
        clipInfo = null
      }
      showSnapToast(text)
    },
  })

  /** Local demo: pretend the kiosk answered with a picture. */
  function demoSnap() {
    const c = document.createElement('canvas')
    c.width = 360
    c.height = 640
    const g = c.getContext('2d')!
    const grad = g.createLinearGradient(0, 0, 360, 640)
    grad.addColorStop(0, '#4fb0ee')
    grad.addColorStop(1, '#ffc627')
    g.fillStyle = grad
    g.fillRect(0, 0, 360, 640)
    g.fillStyle = '#fff'
    g.font = 'bold 40px sans-serif'
    g.fillText('Demo snap', 70, 330)
    c.toBlob(
      (blob) => {
        if (!blob) return snapRx.cancel(), (snapBusy = false)
        snapBusy = false
        snapRx.cancel()
        void blobToDataUrl(blob).then((url) => (snapCard = { url, blob, w: 360, h: 640 }))
      },
      'image/jpeg',
      0.8,
    )
  }

  function takeSnap() {
    if (snapBusy) return
    if (sensitive) return showSnapToast('Snapshots are off while someone is typing a password')
    if (!snapRx.begin()) return
    snapBusy = true
    snapFlash++
    pressTick()
    pinClip()
    if (demoTree) {
      send({ t: 'snap' })
      setTimeout(demoSnap, 500)
      return
    }
    if (!session?.send({ t: 'snap' })) {
      snapRx.cancel()
      snapBusy = false
      showSnapToast('Not connected to the screen')
    }
  }

  // ------------------------------------------------- clip the last moments
  // The snapshot button also pins the moment for a clip: the photo card then
  // offers "Make a clip" of the seconds before it. A kiosk that cannot clip
  // just never offers it (no toast: the player asked for a photo).
  type ClipView = { stage: 'options'; info: ClipReadyInfo } | { stage: 'making' } | { stage: 'receiving'; progress: number } | { stage: 'done'; clip: ClipVideo }
  let clipView: ClipView | null = null
  let clipInfo: ClipReadyInfo | null = null
  let clipPinning = false
  const clipRx = new ClipReceiver({
    ready: (info) => {
      clipPinning = false
      clipInfo = info
    },
    progress: (fraction) => (clipView = { stage: 'receiving', progress: fraction }),
    done: (clip) => {
      clipView = { stage: 'done', clip }
    },
    fail: (text) => {
      const silent = clipPinning
      clipPinning = false
      clipInfo = null
      clipView = null
      if (!silent) showSnapToast(text)
    },
  })

  /** Pins "now" for a clip, alongside a snapshot. */
  function pinClip() {
    if (clipView) return // a clip is being made or shown
    if (clipRx.stage === 'ready') clipRx.cancel() // an older, unused moment
    clipInfo = null
    if (!clipRx.begin()) return
    clipPinning = true
    if (demoTree) {
      send({ t: 'clip' })
      // Local demo: pretend the kiosk pinned the moment.
      setTimeout(() => clipRx.handle({ t: 'clip_ready', id: 'demo', secs: 30, camera: true }), 300)
      return
    }
    if (!session?.send({ t: 'clip' })) {
      clipRx.cancel()
      clipPinning = false
    }
  }

  /** From the photo card: choose how to clip the pinned moment. */
  function openClip() {
    if (!clipInfo || clipRx.stage !== 'ready') return
    snapCard = null
    clipView = { stage: 'options', info: clipInfo }
  }

  function makeClip(opts: Parameters<ClipReceiver['make']>[0]) {
    const msg = clipRx.make(opts)
    clipInfo = null
    if (!msg) return
    if (demoTree) {
      send(msg)
      clipRx.cancel()
      clipView = null
      showSnapToast('Clips need the kiosk')
      return
    }
    clipView = { stage: 'making' }
    if (!session?.send(msg)) {
      clipRx.cancel()
      clipView = null
      showSnapToast('Not connected to the screen')
    }
  }

  function closeClip() {
    // Closing while the video is on its way drops it; the kiosk just stops being heard.
    clipRx.cancel()
    clipInfo = null
    clipView = null
  }

  // ------------------------------------------------------ profile requests
  let asks: ProfileAsk[] = []
  let askBusy = false

  function reply(app_id: string, granted: boolean) {
    send({ t: 'profile_reply', app_id, granted })
  }

  /** Answers every waiting ask with no (the player left the account, or the session ended). */
  function declineAll() {
    for (const a of asks) reply(a.app_id, false)
    asks = []
  }

  async function answerAsk(allow: boolean) {
    const ask = asks[0]
    if (!ask || askBusy) return
    askBusy = true
    let granted = false
    if (allow) {
      try {
        if (!demoTree) await grantProfile(code, ask.app_id)
        granted = true
      } catch {
        granted = false
      }
    }
    // The queue may have been cleared while the request was in flight.
    if (asks[0]?.app_id === ask.app_id) {
      asks = asks.slice(1)
      reply(ask.app_id, granted)
    }
    askBusy = false
  }

  // ---------------------------------------------------------------- account
  function applyAccount(a: { account_name: string | null; account_linked: boolean }) {
    accountName = a.account_name ?? (a.account_linked ? accountName : null)
    player = { ...player, account_linked: a.account_linked }
  }
  // Leaving the account (here or from the kiosk) answers every waiting game with no.
  $: if (!player.account_linked && asks.length > 0) declineAll()
  async function accountUse(use: boolean) {
    if (demoTree) return applyAccount({ account_name: accountName, account_linked: use })
    applyAccount(await useAccount(code, use))
  }
  async function accountForget() {
    if (demoTree) return applyAccount({ account_name: null, account_linked: false })
    const a = await forgetAccount(code)
    accountName = null
    applyAccount(a)
  }
  async function accountLink(link_code: string) {
    applyAccount(await linkAccount(code, link_code))
  }

  /** Home sheet: rejoin with a new avatar (Rails broadcasts it to the kiosk). */
  async function changeAvatar(avatar: string | null) {
    if (demoTree) {
      player = { ...player, avatar }
      return
    }
    player = (await updateAvatar(code, avatar)).player
    if (!sim) rememberAvatar(localStorage, avatar)
  }

  function startSession() {
    session = new PadSession(
      {
        cable: (handlers) => new CableClient(cableUrl(), { channel: 'PlaySessionChannel' }, handlers),
        peer: (config) => {
          const pc = new RTCPeerConnection(config)
          // The kiosk's audio track (silent unless this phone is the speaker)
          // and its video track (only carries packets while a surface is shown here).
          pc.addEventListener('track', (ev) => {
            if (ev.track.kind === 'video') attachSurfaceTrack(ev)
            else if (ev.track.kind === 'audio') attachSpeakerStream(ev.streams[0] ?? new MediaStream([ev.track]))
          })
          return pc as unknown as PeerLike
        },
        ice: async () => (await getIce(code)).ice_servers,
        hello,
      },
      {
        state: (s) => {
          setConn(s)
          // Tell the kiosk our poke setting each time the link comes up.
          if (s === 'online' || s === 'fallback') sendPokes()
          if (s === 'kicked' || s === 'ended' || s === 'closed') {
            model.releaseAll()
            loop.setEnabled(false)
            touchSender.setEnabled(false)
            resetSurface()
            motion.stop()
            asks = []
            reactOpen = false
            peers = []
            onEnd(s)
          }
        },
        control: onControl,
        player: (p) => (player = p),
        ticket: (t, show) => {
          if (!isTicket(t)) return
          ticket = t
          if (!sim) rememberTicket(localStorage, t)
          if (show) {
            homeOpen = false
            ticketOpen = true
            playHaptic({ name: 'success' })
          }
        },
        input: (ready) => {
          if (!ready) model.releaseAll()
          loop.setEnabled(ready)
          touchSender.setEnabled(ready)
        },
      },
    )
    session.start()
  }

  // ----------------------------------------------------------------- motion
  const simSource = sim ? new SimMotionSource() : null
  const motion = new MotionController(model, simSource ?? new DeviceMotionSource(), {
    needsPermission: !sim && motionNeedsPermission(),
    supported: sim || motionSupported(),
    flip: () => remoteFlip(angle),
    angle: () => angle,
    // The simulator's mouse is exact: it starts out calibrated.
    calibration: sim
      ? {
          version: CALIBRATION_VERSION,
          accelSign: 1,
          accelScale: 1,
          gyroBias: [0, 0, 0],
          gyroMap: DEFAULT_GYRO_MAP,
          gyroScale: 1,
          pointer: { yaw: POINTER_YAW_RANGE, pitch: POINTER_PITCH_RANGE },
        }
      : loadCalibration(),
    saveCalibration,
    // Scan the kiosk from where the player stands; the simulator's mouse has no angle to find.
    camera: !sim && typeof navigator !== 'undefined' && !!navigator.mediaDevices?.getUserMedia,
  })
  const motionView = motion.view

  providePad({
    sink,
    motion: motionView,
    recenter: (down) => {
      if (down) {
        motion.recenter()
        model.hold('recenter', 1 << BIT.Recenter)
      } else model.release('recenter')
    },
    touch: (points) => touchSender.update(points),
  })

  // Motion only counts once calibrated: until then a layout uses its touch fallback.
  $: motionReady = $motionView.status === 'on' && $motionView.gyro && $motionView.calibrated
  $: shown = tree ? expandTree(tree, { landscape, motionReady }) : null
  $: info = scanTree(shown)
  $: guide = guideEntries(shown)
  // Nothing to explain without buttons: no "?", and a stale sheet closes.
  $: if (!hasButtons(guide)) guideOpen = false
  $: needsGate = wantsMotion(tree) && $motionView.status === 'needs-permission'
  // Calibration is required before motion reaches the game, and runs full screen.
  $: needsCalib = !needsGate && ($motionView.calib !== null || (info.motion && $motionView.status === 'on' && !$motionView.calibrated))
  // A buzz on each step reached, so the player knows without looking.
  let calibStep = -1
  $: {
    const step = $motionView.calib?.index ?? -1
    if (step > calibStep && calibStep >= 0) pressTick()
    calibStep = step
  }
  // The kiosk draws what to point at: the scan markers on its game, a ring
  // in the middle, the game's right and top edges. Tell it which, or "".
  let aimSent = ''
  $: {
    const step = $motionView.calib?.step ?? ''
    const aim = step === 'scan' || step === 'aim-center' || step === 'aim-right' || step === 'aim-top' ? step : ''
    if (aim !== aimSent) {
      aimSent = aim
      send({ t: 'system', action: 'calibrate', value: aim })
    }
  }
  onDestroy(() => {
    if (aimSent) send({ t: 'system', action: 'calibrate', value: '' })
  })
  // Outside the reactive flush: setWanted updates motionView, which the
  // statements above read, and a store change mid-flush would not re-run them.
  $: wantMotion(info.motion, info.pointer, info.frame ?? 'remote')
  function wantMotion(on: boolean, pointer: boolean, frame: 'remote' | 'screen') {
    queueMicrotask(() => motion.setWanted(on, pointer, frame))
  }
  $: loop.setStreaming(info.motion)

  async function allowMotion() {
    unlockAudio()
    motion.setPermission((await requestMotionPermission()) === 'granted')
  }

  // ------------------------------------------------------------ home sheet
  function openHome() {
    pressTick()
    unlockAudio()
    void playSpeaker()
    model.releaseAll()
    guideOpen = false
    reactOpen = false
    homeOpen = true
    send({ t: 'system', action: 'home' })
  }
  function openReact() {
    pressTick()
    model.releaseAll()
    guideOpen = false
    reactOpen = true
  }
  function reactWith(emote: EmoteId) {
    pressTick()
    send({ t: 'react', emote })
  }
  function pokePlayer(to: string) {
    pressTick()
    send({ t: 'poke', to })
  }
  function openGuide() {
    pressTick()
    model.releaseAll()
    guideOpen = true
  }
  function resume() {
    homeOpen = false
    send({ t: 'system', action: 'resume' })
  }
  /** Menu's "Recenter aim": back to the game, pointer re-zeroed, and the game's recenter (bit 17) tapped. */
  function recenterFromMenu() {
    resume()
    motion.recenter()
    model.hold('recenter', 1 << BIT.Recenter)
    setTimeout(() => model.release('recenter'), 120)
  }
  function quit() {
    homeOpen = false
    send({ t: 'system', action: 'quit' })
  }
  let volTimer: ReturnType<typeof setTimeout> | null = null
  function changeVolume(v: number) {
    volume = v
    setMasterVolume(v)
    try {
      localStorage.setItem('yui_pad_volume', String(v))
    } catch {
      /* storage unavailable */
    }
    if (volTimer) return
    volTimer = setTimeout(() => {
      volTimer = null
      send({ t: 'system', action: 'volume', value: volume })
    }, 150)
  }
  function loadVolume() {
    try {
      const v = Number(localStorage.getItem('yui_pad_volume'))
      if (localStorage.getItem('yui_pad_volume') !== null && v >= 0 && v <= 1) return v
    } catch {
      /* storage unavailable */
    }
    return 1
  }

  // -------------------------------------------------------------- lifecycle
  function onVisibility() {
    if (document.visibilityState === 'hidden') model.releaseAll()
    else session?.wake()
  }
  const wake = () => session?.wake()

  let unlockPage = () => {}

  onMount(() => {
    unlockPage = lockPage()
    readOrientation()
    window.addEventListener('resize', readOrientation)
    window.addEventListener('orientationchange', readOrientation)
    document.addEventListener('visibilitychange', onVisibility)
    window.addEventListener('online', wake)
    if (!demoTree) {
      void keepAwake()
      startSession()
    } else sendPokes()
  })

  onDestroy(() => {
    unlockPage()
    window.removeEventListener('resize', readOrientation)
    window.removeEventListener('orientationchange', readOrientation)
    document.removeEventListener('visibilitychange', onVisibility)
    window.removeEventListener('online', wake)
    if (idleTimer) clearTimeout(idleTimer)
    if (toastTimer) clearTimeout(toastTimer)
    session?.stop()
    snapRx.cancel()
    clipRx.cancel()
    if (snapToastTimer) clearTimeout(snapToastTimer)
    loop.dispose()
    touchSender.dispose()
    resetSurface()
    motion.stop()
  })

  $: swatch = colorHex(player.color)
  $: connLabel = {
    connecting: 'Connecting',
    online: 'Connected',
    fallback: 'Slow link',
    reconnecting: 'Reconnecting',
    kicked: 'Removed',
    ended: 'Ended',
    closed: 'Disconnected',
  }[conn]
</script>

<div class="pad" class:landscape style="--player:{swatch}">
  <header>
    <span class="slot" class:with-avatar={!!player.avatar}
      ><Avatar avatar={player.avatar} color={swatch} size={26} />{player.slot ? `P${player.slot}` : 'Spectator'}</span
    >
    <span class="name">{player.name}</span>
    {#if player.speaker}
      <span
        class="speaker-badge"
        class:paired={!!player.speaker_channel}
        title={player.speaker_channel ? `This phone plays the ${player.speaker_channel} channel` : 'This phone plays the sound'}
        aria-label={player.speaker_channel ? `${player.speaker_channel} speaker` : 'Speaker'}
      >
        <Icon name="sound" size={18} />
        {#if player.speaker_channel}<b class="channel" aria-hidden="true">{player.speaker_channel === 'left' ? 'L' : 'R'}</b>{/if}
      </span>
    {/if}
    {#if conn === 'fallback'}
      <button class="conn {conn}" type="button" title="Show Wi-Fi help" on:click={() => (wifiOpen = true)}
        ><span class="dot"></span><span class="txt">{connLabel}</span></button
      >
    {:else}
      <span class="conn {conn}" title={connLabel}><span class="dot"></span><span class="txt">{connLabel}</span></span>
    {/if}
    <!-- Round kit buttons. Features add their own white .tool button inside .tools
         (reactions, snapshot, ...); Home stays the yellow one at the far right. -->
    <div class="tools">
      <button class="tool" type="button" aria-label="Reactions" on:click={openReact}><Icon name="talk" size={20} /></button>
      {#if hasButtons(guide)}
        <button class="tool" type="button" aria-label="What the buttons do" on:click={openGuide}><span class="q" aria-hidden="true">?</span></button>
      {/if}
      <button class="tool" class:busy={snapBusy} type="button" aria-label="Snap the screen" disabled={snapBusy} on:click={takeSnap}>
        {#if snapBusy}<span class="spin" aria-hidden="true"></span>{:else}<Icon name="crosshair" size={20} />{/if}
      </button>
      <button class="home" type="button" aria-label="Home" on:click={openHome}>
        <Icon name="menu" size={22} />
      </button>
    </div>
  </header>

  <main class="stage">
    {#if needsGate}
      <section class="gate">
        <h1>Motion controls</h1>
        <p class="muted">This game uses your phone's motion. Allow it to play.</p>
        <button class="primary" on:click={allowMotion}>Allow motion</button>
        <button class="secondary" on:click={() => motion.setPermission(false)}>Play without motion</button>
      </section>
    {:else if needsCalib}
      <MotionCalibration
        view={$motionView}
        camera={motion.hasCamera}
        scan={(plane, image, frame) => motion.scanned(plane, image, frame)}
        skipScan={() => motion.skipScan()}
        on:start={() => {
          unlockAudio()
          motion.startCalibration()
        }}
        on:skip={() => motion.skip()}
        on:cancel={() => motion.cancelCalibration()}
        on:done={() => {
          pressTick()
          motion.finishCalibration()
        }}
      />
    {:else if shown}
      <div class="layout">
        <LayoutView node={shown} />
      </div>
      {#if sim && info.motion && simSource}
        <SimGyro source={simSource} />
      {/if}
    {:else}
      <section class="waiting">
        <div class="badge-card" class:with-avatar={!!player.avatar}>
          {#if player.avatar}
            <div class="big-avatar"><Avatar avatar={player.avatar} color={swatch} size={96} /></div>
          {/if}
          <span class="badge-name">{player.name}</span>
          <div class="badge"><small>{player.host ? 'Host' : 'Player'}</small>{player.slot ? `P${player.slot}` : '—'}</div>
        </div>
        <h1>{conn === 'online' || conn === 'fallback' ? "You're in" : conn === 'reconnecting' ? 'Reconnecting' : 'Connecting'}</h1>
        <ConnSteps {conn} />
        <p class="muted">
          {player.host ? "You're the host. " : ''}{conn === 'online' || conn === 'fallback'
            ? `Waiting for ${kioskName || 'the kiosk'} to start something.`
            : `Getting you to ${kioskName || 'the kiosk'}.`}
        </p>
      </section>
    {/if}

    {#if player.speaker && $speakerBlocked}
      <button class="sound-gate kit-btn" type="button" on:click={() => void playSpeaker()}>
        Tap to enable sound
        <span>This phone is the speaker</span>
      </button>
    {/if}

    {#if idleEndsAt}
      <div class="idle-warning kit-panel" role="alert">
        <strong>Still playing?</strong>
        <span>Press any button. The session ends in {idleLeft} s.</span>
      </div>
    {/if}

    {#if conn === 'fallback'}
      <!-- Input frames only travel peer to peer, so on the fallback the
           buttons don't reach the game: walk the player onto the kiosk Wi-Fi. -->
      <WifiHelp ssid={wifiSsid} {kioskName} onRetry={retryDirect} bind:open={wifiOpen} />
    {/if}

    {#if sensitive}
      <div class="sensitive" role="status">
        <div class="kit-panel">
        <strong>Use the screen for this</strong>
        <span>The kiosk is showing something private. Phones can't type or point here.</span>
        </div>
      </div>
    {/if}
  </main>

  <ClipSheet view={clipView} onMake={makeClip} onClose={closeClip} shareCode={shares && !demoTree ? code : ''} />
  <SnapOverlay
    card={snapCard}
    toast={snapToast}
    flash={snapFlash}
    clipSecs={clipInfo ? clipInfo.secs : 0}
    onClip={openClip}
    onClose={() => (snapCard = null)}
    shareCode={shares && !demoTree ? code : ''}
  />

  {#if homeOpen}
    <HomeSheet
      {player}
      {kioskName}
      {volume}
      onResume={resume}
      onQuit={quit}
      {playing}
      {showStats}
      onStats={(on) => {
        showStats = on
        send({ t: 'system', action: 'stats', value: on })
      }}
      onVolume={changeVolume}
      motion={$motionView.status === 'off' ? null : $motionView}
      onRecenter={recenterFromMenu}
      onCalibrate={() => {
        resume()
        motion.startCalibration()
      }}
      vibration={hapticsSupported() ? vibration : null}
      onVibration={changeVibration}
      onSpeaker={(channel) => send(channel ? { t: 'system', action: 'be_speaker', channel } : { t: 'system', action: 'be_speaker' })}
      onAvatar={changeAvatar}
      {ticket}
      onTicket={() => {
        homeOpen = false
        ticketOpen = true
      }}
      {accountName}
      onAccountUse={accountUse}
      onAccountForget={accountForget}
      onAccountLink={accountLink}
      {allowPokes}
      onPokes={changePokes}
      spectators={spectatorsOf(peers)}
      {seat}
      seatSeconds={seat.outgoing ? secondsLeft(seat.outgoing.until, seatNow) : 0}
      onSeatOffer={offerSeat}
      onSeatCancel={() => send({ t: 'seat_cancel' })}
      onSeatDismiss={() => setSeat({ ...seat, result: null })}
    />
  {/if}
  {#if ticketOpen && ticket}
    <TicketSheet {ticket} wallet={demoTicketOn ? demoWallet : null} onClose={() => (ticketOpen = false)} />
  {/if}
  {#if reactOpen && !homeOpen}
    <ReactSheet {player} {peers} {sensitive} onReact={reactWith} onPoke={pokePlayer} onClose={() => (reactOpen = false)} />
  {/if}
  {#if toast}
    <div class="toast kit-panel" role="status" aria-live="polite">{toast}</div>
  {/if}
  {#if guideOpen && !homeOpen}
    <GuideSheet entries={guide} onClose={() => (guideOpen = false)} />
  {/if}
  {#if seat.incoming}
    <SeatOfferCard
      from={seat.incoming.from}
      slot={seat.incoming.slot}
      secondsLeft={secondsLeft(seat.incoming.until, seatNow)}
      onAnswer={answerSeat}
    />
  {/if}
  {#if asks.length > 0 && player.account_linked}
    <ProfileSheet ask={asks[0]} account={accountName} busy={askBusy} onAnswer={answerAsk} />
  {/if}
</div>

<style>
  /* Pinned to the visible screen, so the browser bar sliding can't move it. */
  .pad {
    position: fixed;
    inset: 0;
    display: flex;
    flex-direction: column;
    padding: env(safe-area-inset-top) env(safe-area-inset-right) env(safe-area-inset-bottom) env(safe-area-inset-left);
    touch-action: none;
    user-select: none;
    -webkit-user-select: none;
    -webkit-touch-callout: none;
    overflow: hidden;
  }
  /* A light strip across the top, sitting on its own lip. */
  header {
    position: relative;
    z-index: 2;
    flex: 0 0 auto;
    display: flex;
    align-items: center;
    gap: 10px;
    margin: 8px 10px 0;
    padding: 6px 6px 6px 8px;
    border: 2px solid var(--kit-panel-line);
    border-radius: var(--yui-radius-shell);
    background: var(--kit-panel);
    color: var(--ink);
    box-shadow: 0 var(--yui-lip) 0 var(--kit-panel-lip);
  }
  /* The player's tab: their colour, chunky. */
  .slot {
    --edge: color-mix(in srgb, var(--player), #000 26%);
    display: inline-flex;
    align-items: center;
    gap: 6px;
    padding: 5px 12px;
    border: 2px solid var(--edge);
    border-radius: var(--yui-radius-control);
    background: linear-gradient(180deg, color-mix(in srgb, var(--player), #fff 16%) 0 50%, var(--player) 50%);
    color: #fff;
    font-weight: 900;
    text-shadow: 0 2px 0 var(--edge);
    box-shadow: 0 3px 0 var(--edge);
  }
  .slot.with-avatar {
    padding: 3px 12px 3px 3px;
  }
  .name {
    flex: 1;
    min-width: 0;
    font-weight: 800;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .conn {
    display: inline-flex;
    align-items: center;
    gap: 6px;
    padding: 4px 10px 4px 6px;
    border-radius: 99px;
    background: var(--kit-well);
    color: var(--ink-muted);
    font-size: 0.8rem;
    font-weight: 800;
  }
  button.conn {
    border: 0;
    box-shadow: inset 0 0 0 2px var(--kit-yellow);
  }
  .conn .dot {
    width: 12px;
    height: 12px;
    border-radius: 50%;
    background: var(--kit-yellow);
    box-shadow: inset 0 -2px 0 rgba(0, 0, 0, 0.18);
  }
  .conn.online {
    padding: 6px;
  }
  .conn.online .dot {
    background: var(--kit-green);
  }
  .conn.reconnecting .dot,
  .conn.closed .dot {
    background: var(--kit-red);
  }
  .conn.online .txt {
    display: none;
  }
  .speaker-badge {
    display: grid;
    place-items: center;
    width: 32px;
    height: 32px;
    border-radius: 50%;
    background: var(--kit-well);
  }
  .speaker-badge.paired {
    width: auto;
    min-width: 32px;
    padding: 0 9px 0 7px;
    border-radius: 16px;
    grid-auto-flow: column;
    gap: 4px;
  }
  .speaker-badge .channel {
    font-size: 0.8rem;
    line-height: 1;
    color: var(--ink);
  }
  .speaker-badge {
    color: var(--ink);
  }
  .sound-gate {
    --b: var(--player);
    position: absolute;
    left: 14px;
    right: 14px;
    bottom: 18px;
    z-index: 4;
    display: flex;
    flex-direction: column;
    align-items: center;
    gap: 2px;
    min-height: 64px;
  }
  .sound-gate span {
    font-weight: 700;
    font-size: 0.85rem;
    opacity: 0.9;
  }
  /* The round yellow button, like a game's play button. */
  .home {
    --edge: #cf9700;
    width: 46px;
    height: 46px;
    display: grid;
    place-items: center;
    padding: 0;
    border: 2px solid var(--edge);
    border-radius: 50%;
    background: linear-gradient(180deg, #ffd65a 0 50%, var(--kit-yellow) 50%);
    box-shadow: 0 3px 0 var(--edge), inset 0 0 0 3px rgba(255, 255, 255, 0.45);
    transition: transform var(--yui-press) var(--yui-ease-out), box-shadow var(--yui-press) var(--yui-ease-out);
  }
  .home:active {
    transform: translateY(3px);
    box-shadow: 0 0 0 var(--edge), inset 0 0 0 3px rgba(255, 255, 255, 0.45);
  }
  .home {
    color: #7a5600;
  }
  .tools {
    flex: 0 0 auto;
    display: flex;
    align-items: center;
    gap: 8px;
  }
  /* Neutral round header buttons: the white sibling of Home. */
  .tool {
    --edge: var(--kit-key-lip);
    width: 38px;
    height: 38px;
    display: grid;
    place-items: center;
    padding: 0;
    border: 2px solid var(--kit-key-line);
    border-radius: 50%;
    background: linear-gradient(180deg, #fff 0 50%, var(--kit-key) 50%);
    color: var(--ink);
    box-shadow: 0 3px 0 var(--edge);
    transition: transform var(--yui-press) var(--yui-ease-out), box-shadow var(--yui-press) var(--yui-ease-out);
  }
  .tool:active {
    transform: translateY(3px);
    box-shadow: 0 0 0 var(--edge);
  }
  .tool .spin {
    width: 18px;
    height: 18px;
    border: 3px solid var(--kit-key-line);
    border-top-color: var(--kit-blue);
    border-radius: 50%;
    animation: snap-spin 700ms linear infinite;
  }
  @keyframes snap-spin {
    to {
      transform: rotate(360deg);
    }
  }
  .tool .q {
    font-size: 1.25rem;
    font-weight: 900;
    line-height: 1;
  }
  /* "Bo poked you": a small panel dropping in from the top, above the sheets. */
  .toast {
    position: fixed;
    top: max(10px, env(safe-area-inset-top));
    left: 50%;
    z-index: 40;
    max-width: calc(100% - 32px);
    padding: 10px 18px;
    transform: translateX(-50%);
    border-radius: 99px;
    font-weight: 900;
    text-align: center;
    pointer-events: none;
    animation: toast-in 200ms var(--yui-ease-out);
  }
  @keyframes toast-in {
    from {
      transform: translate(-50%, -24px);
      opacity: 0;
    }
  }
  .stage {
    position: relative;
    flex: 1;
    min-height: 0;
    display: flex;
    flex-direction: column;
  }
  .layout {
    flex: 1;
    min-height: 0;
    display: flex;
    flex-direction: column;
    padding: 16px 14px 20px;
    overflow: auto;
  }
  .layout > :global(*) {
    flex: 1 1 auto;
  }
  /* Landscape phones have ~320px of height: a slimmer header and controls. */
  .landscape header {
    margin-top: 4px;
    padding: 3px 4px 3px 6px;
  }
  .landscape .home {
    width: 38px;
    height: 38px;
  }
  .landscape .tool {
    width: 32px;
    height: 32px;
  }
  .landscape .tools {
    gap: 6px;
  }
  .landscape .layout {
    padding: 10px 18px 12px;
  }
  .landscape .layout :global(.pb:not(.round)) {
    min-height: 50px;
  }
  .landscape .layout :global(.live),
  .landscape .layout :global(.field input) {
    min-height: 48px;
  }
  .landscape .layout :global(.field input) {
    padding: 10px 14px;
  }
  .gate,
  .waiting {
    flex: 1;
    display: flex;
    flex-direction: column;
    align-items: center;
    justify-content: center;
    gap: 14px;
    padding: 24px;
    text-align: center;
    max-width: 480px;
    margin: 0 auto;
  }
  .gate .primary,
  .gate .secondary {
    width: 100%;
    max-width: 320px;
  }
  /* The player card: their colour, a white plate with the slot. */
  .badge-card {
    --edge: color-mix(in srgb, var(--player), #000 26%);
    position: relative;
    display: flex;
    flex-direction: column;
    align-items: center;
    gap: 10px;
    min-width: 200px;
    max-width: 100%;
    margin-bottom: 8px;
    padding: 16px 16px 18px;
    border: 2px solid var(--edge);
    border-radius: var(--yui-radius-shell);
    background: var(--player);
    box-shadow: 0 var(--yui-lip) 0 var(--edge), 0 18px 40px rgba(10, 50, 90, 0.3);
  }
  .badge-card.with-avatar {
    margin-top: 48px;
    padding-top: 58px;
  }
  .big-avatar {
    position: absolute;
    top: -52px;
    left: 50%;
    transform: translateX(-50%);
    padding: 5px;
    border: 2px solid var(--edge);
    border-radius: 50%;
    background: #fff;
    box-shadow: 0 var(--yui-lip) 0 var(--edge);
  }
  .badge-name {
    max-width: 240px;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
    color: #fff;
    font-weight: 900;
    font-size: 1.05rem;
    text-shadow: 0 2px 0 var(--edge);
  }
  .badge {
    display: flex;
    flex-direction: column;
    align-items: center;
    gap: 2px;
    width: 100%;
    padding: 12px 28px 14px;
    border: 3px solid var(--kit-yellow);
    border-radius: var(--yui-radius-hero);
    background: var(--kit-panel);
    color: var(--ink);
    font-size: 3.6rem;
    font-weight: 900;
    line-height: 1;
    box-shadow: inset 0 0 0 3px #fff;
  }
  .badge small {
    color: var(--ink-muted);
    font-size: 0.9rem;
    font-weight: 800;
  }
  .idle-warning {
    position: absolute;
    left: 12px;
    right: 12px;
    z-index: 4;
    display: flex;
    flex-direction: column;
    gap: 4px;
    padding: 12px 14px;
    text-align: center;
  }
  .idle-warning {
    top: 12px;
    border-color: var(--kit-yellow);
  }
  .idle-warning strong {
    font-size: 1.1rem;
    font-weight: 900;
  }
  .idle-warning span {
    color: var(--ink-muted);
    font-weight: 600;
  }
  .sensitive {
    position: absolute;
    inset: 0;
    z-index: 5;
    display: grid;
    place-items: center;
    padding: 24px;
    background: var(--yui-scrim);
  }
  .sensitive .kit-panel {
    display: flex;
    flex-direction: column;
    align-items: center;
    gap: 10px;
    max-width: 340px;
    padding: 22px 20px;
    text-align: center;
    font-size: 1.05rem;
  }
  .sensitive strong {
    font-size: 1.4rem;
    font-weight: 900;
  }
  .sensitive span {
    color: var(--ink-muted);
    font-weight: 600;
  }
</style>
