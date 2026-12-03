<script lang="ts">
  /**
   * "Your ticket": opens by itself when the kiosk saves the game at the end
   * (and from Home → Game any time after a save). See ticket.ts.
   */
  import Icon from './Icon.svelte'
  import TicketView from './TicketView.svelte'
  import { colorHex } from './colors'
  import type { PadTicket, TicketInfo } from './ticket'

  export let ticket: PadTicket
  export let onClose: () => void
  export let wallet: TicketInfo['wallet'] | null = null
</script>

<div class="scrim" role="presentation" on:click|self={onClose}>
  <div class="sheet kit-panel" role="dialog" aria-modal="true" aria-label="Your ticket" style="--player:{colorHex(ticket.color)}">
    <header>
      <strong>Your ticket</strong>
      <button class="close" type="button" aria-label="Close" on:click={onClose}><Icon name="cross" size={18} /></button>
    </header>
    <p class="lede">The game is saved. Use this ticket to jump back in as {ticket.name}, with the same seat and avatar.</p>
    <TicketView {ticket} {wallet} />
    <button class="primary big" type="button" on:click={onClose}>Done</button>
  </div>
</div>

<style>
  .scrim {
    position: fixed;
    inset: 0;
    z-index: 25;
    display: flex;
    align-items: flex-end;
    justify-content: center;
    background: var(--yui-scrim);
  }
  .sheet {
    --ticket-behind: var(--kit-panel);
    width: 100%;
    max-width: 480px;
    max-height: 100%;
    overflow-y: auto;
    display: flex;
    flex-direction: column;
    gap: 12px;
    padding: 0 max(16px, env(safe-area-inset-right)) max(24px, env(safe-area-inset-bottom)) max(16px, env(safe-area-inset-left));
    border-bottom: 0;
    border-radius: var(--yui-radius-shell) var(--yui-radius-shell) 0 0;
    animation: up 220ms var(--yui-ease-out);
  }
  @keyframes up {
    from {
      transform: translateY(40px);
      opacity: 0;
    }
  }
  header {
    --edge: color-mix(in srgb, var(--player), #000 26%);
    position: sticky;
    top: 0;
    z-index: 1;
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 12px;
    margin: 0 calc(-1 * max(16px, env(safe-area-inset-left))) 4px;
    padding: 12px max(16px, env(safe-area-inset-left));
    border-bottom: 2px solid var(--edge);
    background: linear-gradient(180deg, color-mix(in srgb, var(--player), #fff 16%) 0 50%, var(--player) 50%);
    color: #fff;
    font-size: 1.2rem;
    text-shadow: 0 2px 0 var(--edge);
  }
  .close {
    display: grid;
    place-items: center;
    width: 38px;
    height: 38px;
    padding: 0;
    border: 2px solid var(--edge);
    border-radius: 50%;
    background: #fff;
    color: var(--ink);
    box-shadow: 0 3px 0 var(--edge);
    text-shadow: none;
  }
  .close:active {
    transform: translateY(3px);
    box-shadow: none;
  }
  .lede {
    margin: 0;
    font-weight: 700;
  }
  .big {
    min-height: 64px;
  }
</style>
