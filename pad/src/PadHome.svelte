<script lang="ts">
  /**
   * /play with no code: where the installed app opens. Rejoin the last game,
   * scan the kiosk's QR code, or type the four-letter code. A code is checked
   * before the app goes there, so a typo or a finished game shows a message
   * here instead of a dead end.
   */
  import { onMount } from 'svelte'
  import { ApiError, getInfo } from './api'
  import Icon from './Icon.svelte'
  import InstallHint from './InstallHint.svelte'
  import QrScan from './QrScan.svelte'
  import { canScan, cleanCode, forgetCode, joinTarget, lastCode } from './platform/pwa'
  import Avatar from './Avatar.svelte'
  import { colorHex } from './colors'
  import { playedOn, savedTickets, seatLabel, ticketFromPath, type PadTicket } from './ticket'

  /** Navigates the app to a /play/<CODE> path (location.assign in the app). */
  export let go: (path: string) => void
  /** Why the app is back here, e.g. the code it was opened with has no game. */
  export let notice = ''

  const scanner = typeof window !== 'undefined' && canScan()
  // Offered only once the server says that game is still running.
  let last: string | null = null
  let typed = ''
  let scanning = false
  let checking = false
  let error = notice
  // Tickets from saved games, newest first (ticket.ts).
  let tickets: PadTicket[] = []

  $: code = cleanCode(typed)

  onMount(() => {
    try {
      tickets = savedTickets(localStorage)
    } catch {
      /* storage unavailable */
    }
    const remembered = lastCode()
    if (!remembered) return
    getInfo(remembered)
      .then(() => (last = remembered))
      .catch((e) => {
        if (e instanceof ApiError && e.status === 404) forgetCode(remembered)
        else last = remembered // offline or a hiccup: let them try
      })
  })

  async function open(target: string) {
    if (checking) return
    checking = true
    error = ''
    try {
      await getInfo(target)
      go(`/play/${target}`)
    } catch (e) {
      if (e instanceof ApiError && e.status === 404) {
        forgetCode(target)
        if (last === target) last = null
        error = `There's no game with code ${target} right now. Check the four letters on the kiosk.`
      } else {
        error = "Can't reach Yui. Check your connection and try again."
      }
    } finally {
      checking = false
    }
  }

  function submit() {
    if (code) void open(code)
  }

  function scanned(text: string) {
    scanning = false
    // A ticket (on a friend's phone, or printed): open it.
    let path = ''
    try {
      path = new URL(text.trim()).pathname
    } catch {
      /* not a link */
    }
    const ticket = ticketFromPath(path)
    if (ticket) return go(`/t/${ticket}`)
    const target = joinTarget(text)
    if (target) void open(target)
    else error = "That QR code isn't a Yui game. Scan the \"Scan to play\" code on the kiosk, or type its code."
  }
</script>

<section class="home">
  <p class="eyebrow">Yui Pad</p>
  <h1>Join a game</h1>

  {#if last}
    <button class="primary" type="button" disabled={checking} on:click={() => last && open(last)}>
      <Icon name="play" size={22} /> Rejoin {last}
    </button>
  {/if}

  {#if scanner}
    <button class={last ? 'secondary' : 'primary'} type="button" on:click={() => ((error = ''), (scanning = true))}>
      <Icon name="crosshair" size={22} /> Scan the kiosk's QR code
    </button>
  {/if}

  <form class="card kit-panel" on:submit|preventDefault={submit}>
    <label class="field">
      <span>Game code</span>
      <input
        class="code"
        bind:value={typed}
        on:input={() => (error = '')}
        maxlength="4"
        autocapitalize="characters"
        autocomplete="off"
        spellcheck="false"
        placeholder="ABCD"
        aria-label="Four-letter game code"
      />
    </label>
    <p class="muted hint">The four letters on the kiosk, under its QR code.</p>
    {#if error}<p class="err" role="alert">{error}</p>{/if}
    <button class={last || scanner ? 'secondary' : 'primary'} type="submit" disabled={!code || checking}>
      {checking ? 'Checking…' : 'Join with code'}
    </button>
  </form>

  {#if tickets.length}
    <section class="tickets" aria-label="Your tickets">
      <h2>Your tickets</h2>
      {#each tickets as t (t.token)}
        <a class="ticket-row" href={`/t/${t.token}`} style="--seat:{colorHex(t.color)}">
          <span class="ticket-avatar">
            {#if t.avatar}<Avatar avatar={t.avatar} color={colorHex(t.color)} size={40} still />{:else}{t.name.slice(0, 1).toUpperCase()}{/if}
          </span>
          <span class="ticket-text">
            <strong>{t.title}</strong>
            <small>{t.name} · {seatLabel(t)} · {playedOn(t.played_at)}</small>
          </span>
          <span class="ticket-go" aria-hidden="true">›</span>
        </a>
      {/each}
    </section>
  {/if}

  <InstallHint />
</section>

{#if scanning}
  <QrScan onResult={scanned} onCancel={() => (scanning = false)} />
{/if}

<style>
  .home {
    flex: 1;
    display: flex;
    flex-direction: column;
    align-items: stretch;
    justify-content: center;
    gap: 14px;
    width: 100%;
    max-width: 420px;
    margin: 0 auto;
    padding: 24px 20px;
    text-align: center;
  }
  h1 {
    margin: 0 0 6px;
  }
  .eyebrow {
    align-self: center;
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
  button {
    display: inline-flex;
    align-items: center;
    justify-content: center;
    gap: 8px;
  }
  .card {
    display: grid;
    gap: 10px;
    padding: 14px;
    color: var(--ink);
    text-align: left;
  }
  .field {
    display: grid;
    gap: 6px;
    font-weight: 800;
  }
  .code {
    font-size: 1.6rem;
    letter-spacing: 0.3em;
    text-transform: uppercase;
    text-align: center;
  }
  .hint {
    margin: 0;
    color: var(--ink-muted);
    font-size: 0.9rem;
  }
  .tickets {
    display: flex;
    flex-direction: column;
    gap: 8px;
    margin-top: 6px;
    text-align: left;
  }
  h2 {
    margin: 0;
    font-size: 1.05rem;
    font-weight: 900;
    text-shadow: 0 2px 0 var(--kit-sky-line);
  }
  /* A ticket stub: the seat colour down the left edge, a dashed tear line before the arrow. */
  .ticket-row {
    display: flex;
    align-items: center;
    gap: 12px;
    min-height: 64px;
    padding: 8px 0 8px 12px;
    border: 2px solid var(--kit-panel-line);
    border-left: 8px solid var(--seat);
    border-radius: var(--yui-radius-hero);
    background: #fffdf7;
    color: var(--ink);
    text-decoration: none;
    box-shadow: 0 var(--yui-lip) 0 var(--kit-panel-lip);
  }
  .ticket-row:active {
    transform: translateY(var(--yui-lip));
    box-shadow: none;
  }
  .ticket-avatar {
    display: grid;
    place-items: center;
    width: 44px;
    height: 44px;
    flex: 0 0 auto;
    border-radius: 50%;
    background: color-mix(in srgb, var(--seat), #fff 80%);
    color: var(--seat);
    font-weight: 900;
  }
  .ticket-text {
    display: flex;
    flex-direction: column;
    flex: 1;
    min-width: 0;
  }
  .ticket-text strong {
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .ticket-text small {
    color: var(--ink-muted);
    font-weight: 700;
  }
  .ticket-go {
    align-self: stretch;
    display: grid;
    place-items: center;
    width: 44px;
    border-left: 2px dashed var(--kit-panel-line);
    color: var(--seat);
    font-size: 1.8rem;
    font-weight: 900;
  }
  .err {
    margin: 0;
    padding: 10px 12px;
    border: 2px solid #b8263a;
    border-radius: var(--yui-radius-hero);
    background: var(--kit-red);
    color: #fff;
    font-weight: 800;
    box-shadow: 0 3px 0 #b8263a;
  }
</style>
