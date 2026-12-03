<script lang="ts">
  /**
   * /t/<token>: a session ticket opened from a link, a Wallet pass or the
   * Yui Pad start page. While a kiosk brings the game back, the ticket goes
   * straight to that game (Rails redirects too; this covers a page left
   * open). Otherwise it shows the ticket and how to get back in, and checks
   * again every few seconds, so it moves on by itself once the kiosk is ready.
   */
  import { onDestroy, onMount } from 'svelte'
  import { ApiError, getTicket } from './api'
  import Icon from './Icon.svelte'
  import TicketView from './TicketView.svelte'
  import { forgetTicket, rememberTicket, type TicketInfo } from './ticket'

  export let token: string
  /** Dev preview: show this instead of asking the server. */
  export let demo: TicketInfo | null = null

  const POLL_MS = 5000
  const storage = (() => {
    try {
      return localStorage
    } catch {
      return null
    }
  })()

  let info: TicketInfo | null = demo
  let state: 'loading' | 'ready' | 'gone' | 'offline' = demo ? 'ready' : 'loading'
  let timer: ReturnType<typeof setTimeout> | null = null
  let stopped = false

  async function check() {
    if (demo || stopped) return
    if (timer) clearTimeout(timer)
    timer = null
    try {
      const next = await getTicket(token)
      if (next.play_code) {
        stopped = true
        location.replace(`/play/${encodeURIComponent(next.play_code)}?ticket=${encodeURIComponent(token)}`)
        return
      }
      info = next
      state = 'ready'
      rememberTicket(storage, next.ticket)
    } catch (e) {
      if (e instanceof ApiError && e.status === 404) {
        forgetTicket(storage, token)
        state = 'gone'
        return
      }
      if (!info) state = 'offline'
    }
    if (!stopped && document.visibilityState === 'visible') timer = setTimeout(check, POLL_MS)
  }

  // Back from the camera or another app: look again right away.
  const onVisible = () => document.visibilityState === 'visible' && void check()

  onMount(() => {
    void check()
    document.addEventListener('visibilitychange', onVisible)
  })
  onDestroy(() => {
    stopped = true
    if (timer) clearTimeout(timer)
    document.removeEventListener('visibilitychange', onVisible)
  })
</script>

<section class="page">
  {#if state === 'loading'}
    <div class="center"><div class="spinner" aria-label="Loading"></div></div>
  {:else if state === 'gone'}
    <div class="center">
      <div class="glyph kit-panel" aria-hidden="true"><Icon name="cross" size={48} /></div>
      <h1>This ticket no longer works</h1>
      <p class="muted">Its game was forgotten on the kiosk, or it is more than 90 days old.</p>
      <button class="primary" type="button" on:click={() => location.assign('/play/')}>Join a game</button>
    </div>
  {:else if state === 'offline' || !info}
    <div class="center">
      <h1>Can't reach Yui</h1>
      <p class="muted">Check your connection and try again.</p>
      <button class="primary" type="button" on:click={() => ((state = 'loading'), check())}>Retry</button>
    </div>
  {:else}
    <p class="eyebrow">Yui Pad</p>
    <h1>Your ticket</h1>
    <TicketView ticket={info.ticket} wallet={info.wallet} />
    <div class="how kit-panel">
      <strong>To jump back in</strong>
      <ol>
        <li>On the kiosk, open <b>Apps</b> and pick <b>{info.ticket.title}</b> under <i>Pick up where you left off</i>. Or tap <b>Scan a ticket</b> and show this code.</li>
        <li>Scan your own code on the kiosk, or come back to this page. It moves on by itself.</li>
      </ol>
      <p class="waiting"><span class="dot" aria-hidden="true"></span> Waiting for the kiosk…</p>
    </div>
    <button class="secondary" type="button" on:click={() => location.assign('/play/')}>Join a different game</button>
  {/if}
</section>

<style>
  .page {
    flex: 1;
    display: flex;
    flex-direction: column;
    gap: 14px;
    width: 100%;
    max-width: 440px;
    margin: 0 auto;
    --ticket-behind: var(--kit-sky);
  }
  .center {
    flex: 1;
    display: flex;
    flex-direction: column;
    align-items: center;
    justify-content: center;
    gap: 16px;
    text-align: center;
  }
  .eyebrow {
    align-self: flex-start;
    margin: 0;
    padding: 6px 14px;
    border: 2px solid var(--yui-blue-lip);
    border-radius: var(--yui-radius-control);
    background: linear-gradient(180deg, #4cb4f2 0 50%, var(--kit-blue) 50%);
    color: #fff;
    font-weight: 800;
    font-size: 0.85rem;
    letter-spacing: 0.04em;
    box-shadow: 0 3px 0 var(--yui-blue-lip);
  }
  .how {
    display: flex;
    flex-direction: column;
    gap: 8px;
    padding: 14px 16px;
  }
  .how ol {
    display: flex;
    flex-direction: column;
    gap: 6px;
    margin: 0;
    padding-left: 20px;
    font-weight: 600;
  }
  .waiting {
    display: flex;
    align-items: center;
    gap: 8px;
    margin: 2px 0 0;
    color: var(--ink-muted);
    font-weight: 800;
  }
  .dot {
    width: 10px;
    height: 10px;
    border-radius: 50%;
    background: var(--kit-green);
    animation: pulse 1.4s ease-in-out infinite;
  }
  @keyframes pulse {
    50% {
      opacity: 0.3;
      transform: scale(0.7);
    }
  }
  .glyph {
    width: 104px;
    height: 104px;
    display: grid;
    place-items: center;
    color: var(--kit-red);
  }
  .spinner {
    width: 48px;
    height: 48px;
    border-radius: 50%;
    border: 7px solid rgba(255, 255, 255, 0.3);
    border-top-color: #fff;
    animation: spin 0.8s linear infinite;
  }
  @keyframes spin {
    to {
      transform: rotate(360deg);
    }
  }
</style>
