<script lang="ts">
  import { onDestroy } from 'svelte'
  import Icon from './Icon.svelte'
  import { removeShare, shareErrorText, uploadShare, type ShareMeta } from './platform/share'

  /**
   * "Get a link" for a snapshot or clip already on this phone: uploads it to
   * the server (paced, so it never crowds the kiosk's connection) and shows
   * the link to copy or share. Nothing is uploaded until the player asks, and
   * closing the card stops an upload in progress.
   */
  export let code: string
  export let blob: Blob
  export let meta: ShareMeta

  type State = { stage: 'idle' } | { stage: 'uploading'; pct: number } | { stage: 'done'; url: string } | { stage: 'error'; text: string }
  let state: State = { stage: 'idle' }
  let ctl: AbortController | null = null
  let copied = false
  let copiedTimer: ReturnType<typeof setTimeout> | null = null
  let forBlob: Blob | null = null

  // A different picture or clip: start over.
  $: if (blob !== forBlob) {
    forBlob = blob
    stop()
    state = { stage: 'idle' }
  }

  function stop() {
    ctl?.abort()
    ctl = null
  }
  onDestroy(() => {
    stop()
    if (copiedTimer) clearTimeout(copiedTimer)
  })

  async function start() {
    stop()
    const mine = new AbortController()
    ctl = mine
    state = { stage: 'uploading', pct: 0 }
    try {
      const url = await uploadShare(code, blob, meta, (f) => {
        if (ctl === mine) state = { stage: 'uploading', pct: Math.round(f * 100) }
      }, mine.signal)
      if (ctl === mine) state = { stage: 'done', url }
    } catch (e) {
      if (ctl !== mine) return
      const text = shareErrorText(e)
      state = text ? { stage: 'error', text } : { stage: 'idle' }
    } finally {
      if (ctl === mine) ctl = null
    }
  }

  function cancel() {
    stop()
    state = { stage: 'idle' }
  }

  async function copy(url: string) {
    try {
      await navigator.clipboard.writeText(url)
      copied = true
      if (copiedTimer) clearTimeout(copiedTimer)
      copiedTimer = setTimeout(() => (copied = false), 1800)
    } catch {
      /* clipboard blocked: the link is still shown to select */
    }
  }

  $: canShareUrl = typeof navigator !== 'undefined' && typeof navigator.share === 'function'
  async function shareUrl(url: string) {
    try {
      await navigator.share({ url, title: meta.kind === 'clip' ? 'A clip from Yui' : 'A snapshot from Yui' })
    } catch {
      /* cancelled */
    }
  }

  async function takeDown(url: string) {
    state = { stage: 'idle' }
    try {
      await removeShare(code, url)
    } catch {
      /* the link expires on its own */
    }
  }
</script>

<div class="link">
  {#if state.stage === 'idle'}
    <button class="secondary get" type="button" on:click={start}>
      <Icon name="star" size={18} /> Get a link
    </button>
  {:else if state.stage === 'uploading'}
    <div class="up" role="status">
      <span>Putting it online… {state.pct}%</span>
      <div class="bar" aria-hidden="true"><span style:width={`${state.pct}%`}></span></div>
      <button class="text" type="button" on:click={cancel}>Cancel</button>
    </div>
  {:else if state.stage === 'done'}
    {@const url = state.url}
    <input class="url" type="text" readonly value={url} aria-label="Link" on:focus={(e) => e.currentTarget.select()} />
    <div class="row">
      <button class="secondary" type="button" on:click={() => copy(url)}>
        {#if copied}<Icon name="checkmark" size={16} /> Copied{:else}Copy link{/if}
      </button>
      {#if canShareUrl}<button class="primary" type="button" on:click={() => shareUrl(url)}>Send link</button>{/if}
    </div>
    <button class="text" type="button" on:click={() => takeDown(url)}>Remove link</button>
  {:else}
    <p class="err" role="alert">{state.text}</p>
    <button class="secondary get" type="button" on:click={start}>Try again</button>
  {/if}
</div>

<style>
  .link {
    display: flex;
    flex-direction: column;
    gap: 8px;
    animation: rise 220ms var(--yui-ease-out);
  }
  @keyframes rise {
    from {
      transform: translateY(8px);
      opacity: 0;
    }
  }
  .get {
    display: inline-flex;
    align-items: center;
    justify-content: center;
    gap: 8px;
    min-height: 54px;
  }
  .up {
    display: flex;
    flex-direction: column;
    gap: 8px;
    padding: 6px 2px;
    font-weight: 900;
    text-align: center;
  }
  .bar {
    width: 100%;
    height: 12px;
    overflow: hidden;
    border: 2px solid var(--kit-key-line);
    border-radius: 999px;
    background: var(--kit-well);
  }
  .bar span {
    display: block;
    height: 100%;
    background: var(--kit-blue);
    transition: width 160ms linear;
  }
  .url {
    width: 100%;
    min-height: 44px;
    padding: 8px 12px;
    border: 2px solid var(--kit-key-line);
    border-radius: var(--yui-radius-control);
    background: var(--kit-well);
    color: var(--ink);
    font: inherit;
    font-weight: 700;
  }
  .row {
    display: flex;
    gap: 10px;
  }
  .row button {
    flex: 1;
    display: inline-flex;
    align-items: center;
    justify-content: center;
    gap: 6px;
    min-height: 50px;
  }
  .text {
    min-height: 36px;
    border: 0;
    background: transparent;
    color: var(--ink-muted);
    font-weight: 800;
  }
  .err {
    margin: 0;
    color: var(--kit-red);
    font-weight: 800;
    text-align: center;
  }
  @media (prefers-reduced-motion: reduce) {
    .link {
      animation: none;
    }
  }
</style>
