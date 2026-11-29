<script lang="ts">
  import { onDestroy } from 'svelte'

  /*
   * Shown while the session is on the server fallback: the cable carries
   * control objects but input frames only travel peer to peer, so the
   * buttons don't reach the game. Walks the player onto the kiosk's Wi-Fi.
   */

  /** The kiosk hotspot (from `welcome`), or '' when it has none. */
  export let ssid = ''
  export let kioskName = ''
  /** Ask for a fresh direct link now; false when there was nothing to retry. */
  export let onRetry: () => boolean | void = () => {}

  /** Expanded card, or the small pill (bindable: the header chip opens it). */
  export let open = true

  const RETRY_SPIN_MS = 4000

  let checking = false
  let copied = false
  let checkTimer: ReturnType<typeof setTimeout> | null = null
  let copyTimer: ReturnType<typeof setTimeout> | null = null
  const canCopy = typeof navigator !== 'undefined' && !!navigator.clipboard?.writeText

  $: where = kioskName || 'the kiosk'

  function retry() {
    if (checking) return
    onRetry()
    checking = true
    checkTimer = setTimeout(() => (checking = false), RETRY_SPIN_MS)
  }

  async function copy() {
    try {
      await navigator.clipboard.writeText(ssid)
      copied = true
      if (copyTimer) clearTimeout(copyTimer)
      copyTimer = setTimeout(() => (copied = false), 2000)
    } catch {
      /* clipboard refused; the name is on screen anyway */
    }
  }

  onDestroy(() => {
    if (checkTimer) clearTimeout(checkTimer)
    if (copyTimer) clearTimeout(copyTimer)
  })
</script>

{#if open}
  <section class="wifi kit-panel" role="status" aria-labelledby="wifi-title">
    <header>
      <span class="glyph" aria-hidden="true">
        <svg viewBox="0 0 24 24" width="24" height="24">
          <path d="M2.5 9a14 14 0 0 1 19 0M5.8 12.4a9.3 9.3 0 0 1 12.4 0M9.1 15.8a4.6 4.6 0 0 1 5.8 0" />
          <circle cx="12" cy="19.2" r="1.6" />
        </svg>
      </span>
      <div class="titles">
        <strong id="wifi-title">Buttons can't reach the game</strong>
        <span>Your phone can't talk to {where} directly.</span>
      </div>
      <button class="hide" type="button" aria-label="Hide Wi-Fi help" on:click={() => (open = false)}>
        <svg viewBox="0 0 24 24" width="20" height="20" aria-hidden="true"><path d="M6 9l6 6 6-6" /></svg>
      </button>
    </header>

    <ol class="steps">
      {#if ssid}
        <li>
          <span class="n">1</span>
          <span>Point your camera at the <b>Wi-Fi code</b> on the kiosk screen and join.</span>
        </li>
        <li class="alt">
          <span class="n">or</span>
          <span class="net">
            <span>Join this network in Settings:</span>
            <span class="ssid-row">
              <code class="ssid">{ssid}</code>
              {#if canCopy}
                <button class="copy" type="button" on:click={copy}>{copied ? 'Copied' : 'Copy'}</button>
              {/if}
            </span>
          </span>
        </li>
      {:else}
        <li>
          <span class="n">1</span>
          <span>Join the <b>same Wi-Fi</b> as {where}. Turn off mobile data if it keeps switching.</span>
        </li>
      {/if}
      <li>
        <span class="n">2</span>
        <span>Come back to this page. You'll reconnect on your own.</span>
      </li>
    </ol>

    <button class="secondary retry" type="button" on:click={retry} disabled={checking}>
      {#if checking}<span class="spin" aria-hidden="true"></span> Checking…{:else}Try again now{/if}
    </button>
  </section>
{:else}
  <button class="pill kit-panel" type="button" on:click={() => (open = true)}>
    <span class="dot" aria-hidden="true"></span>
    No direct link
    <b>Fix</b>
  </button>
{/if}

<style>
  .wifi {
    position: absolute;
    left: 12px;
    right: 12px;
    bottom: 16px;
    z-index: 4;
    display: flex;
    flex-direction: column;
    gap: 12px;
    max-width: 440px;
    margin: 0 auto;
    padding: 14px 14px 16px;
    border-color: var(--kit-yellow);
    animation: rise 240ms var(--yui-ease-out);
  }
  header {
    display: flex;
    align-items: center;
    gap: 12px;
  }
  .glyph {
    display: grid;
    flex: 0 0 auto;
    place-items: center;
    width: 44px;
    height: 44px;
    border: 2px solid color-mix(in srgb, var(--kit-yellow), #000 26%);
    border-radius: 50%;
    background: linear-gradient(180deg, color-mix(in srgb, var(--kit-yellow), #fff 18%) 0 50%, var(--kit-yellow) 50%);
    box-shadow: 0 3px 0 color-mix(in srgb, var(--kit-yellow), #000 26%);
    color: #5a4300;
  }
  .glyph path {
    fill: none;
    stroke: currentColor;
    stroke-width: 2.4;
    stroke-linecap: round;
  }
  .glyph circle {
    fill: currentColor;
  }
  .titles {
    display: flex;
    flex: 1;
    flex-direction: column;
    gap: 2px;
    min-width: 0;
  }
  .titles strong {
    font-size: 1.1rem;
    font-weight: 900;
    line-height: 1.2;
  }
  .titles span {
    color: var(--ink-muted);
    font-size: 0.9rem;
    font-weight: 700;
  }
  .hide {
    display: grid;
    flex: 0 0 auto;
    place-items: center;
    width: 40px;
    height: 40px;
    padding: 0;
    border: 0;
    border-radius: 50%;
    background: var(--kit-well);
    color: var(--ink-muted);
  }
  .hide path {
    fill: none;
    stroke: currentColor;
    stroke-width: 2.6;
    stroke-linecap: round;
    stroke-linejoin: round;
  }
  .steps {
    display: flex;
    flex-direction: column;
    gap: 8px;
    margin: 0;
    padding: 0;
    list-style: none;
  }
  .steps li {
    display: flex;
    align-items: flex-start;
    gap: 10px;
    padding: 10px 12px;
    border-radius: var(--yui-radius-card);
    background: var(--kit-key);
    box-shadow: inset 0 0 0 2px var(--kit-key-line);
    font-weight: 700;
    line-height: 1.35;
  }
  .steps li.alt {
    margin-top: -4px;
    background: transparent;
    box-shadow: inset 0 0 0 2px var(--kit-well);
  }
  .n {
    display: grid;
    flex: 0 0 auto;
    place-items: center;
    min-width: 26px;
    height: 26px;
    padding: 0 6px;
    border-radius: 99px;
    background: var(--kit-blue);
    color: #fff;
    font-size: 0.85rem;
    font-weight: 900;
  }
  .alt .n {
    background: var(--kit-well);
    color: var(--ink-muted);
    font-size: 0.75rem;
  }
  .net {
    display: flex;
    flex: 1;
    flex-direction: column;
    gap: 6px;
    min-width: 0;
  }
  .ssid-row {
    display: flex;
    align-items: center;
    gap: 8px;
  }
  .ssid {
    flex: 1;
    min-width: 0;
    overflow: hidden;
    padding: 6px 10px;
    border-radius: var(--yui-radius-control);
    background: var(--kit-well);
    font: 900 1rem/1.2 ui-monospace, SFMono-Regular, Menlo, monospace;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .copy {
    flex: 0 0 auto;
    min-width: 72px;
    padding: 6px 12px;
    border: 2px solid var(--kit-key-line);
    border-radius: var(--yui-radius-control);
    background: var(--kit-key);
    box-shadow: 0 3px 0 var(--kit-key-lip);
    font-size: 0.9rem;
    font-weight: 900;
  }
  .copy:active {
    transform: translateY(3px);
    box-shadow: none;
  }
  .retry {
    display: flex;
    align-items: center;
    justify-content: center;
    gap: 10px;
    min-height: 52px;
    padding: 10px 18px;
    font-size: 1.05rem;
  }
  .retry:disabled {
    filter: none;
    opacity: 0.8;
  }
  .spin {
    width: 18px;
    height: 18px;
    border: 3px solid var(--kit-well);
    border-top-color: var(--kit-blue);
    border-radius: 50%;
    animation: turn 0.9s linear infinite;
  }
  .pill {
    position: absolute;
    left: 50%;
    bottom: 16px;
    z-index: 4;
    display: flex;
    align-items: center;
    gap: 8px;
    padding: 10px 8px 10px 14px;
    transform: translateX(-50%);
    border-color: var(--kit-yellow);
    border-radius: 99px;
    font-weight: 800;
    white-space: nowrap;
  }
  .pill b {
    padding: 4px 12px;
    border-radius: 99px;
    background: var(--kit-blue);
    color: #fff;
    font-weight: 900;
  }
  .dot {
    width: 10px;
    height: 10px;
    border-radius: 50%;
    background: var(--kit-yellow);
    box-shadow: 0 0 0 3px color-mix(in srgb, var(--kit-yellow), transparent 60%);
  }
  @keyframes rise {
    from {
      opacity: 0;
      transform: translateY(16px);
    }
  }
  @keyframes turn {
    to {
      transform: rotate(360deg);
    }
  }
  @media (prefers-reduced-motion: reduce) {
    .wifi {
      animation: none;
    }
    .spin {
      animation-duration: 3s;
    }
  }
</style>
