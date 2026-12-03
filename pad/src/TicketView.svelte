<script lang="ts">
  /**
   * A ticket with its "Add to Wallet" buttons, for the in-game sheet and the
   * /t/<token> page. Wallet links come from /t/<token>/info (they are only
   * there when this server can sign passes).
   */
  import { onMount } from 'svelte'
  import { getTicket } from './api'
  import TicketCard from './TicketCard.svelte'
  import { isIOS } from './platform/pwa'
  import { walletLinks, type PadTicket, type TicketInfo } from './ticket'

  export let ticket: PadTicket
  /** Already known (the ticket page loaded it); otherwise fetched here. */
  export let wallet: TicketInfo['wallet'] | null = null

  const ua = typeof navigator === 'undefined' ? { apple: false, android: false } : { apple: isIOS(), android: /Android/i.test(navigator.userAgent) }

  onMount(() => {
    if (wallet) return
    getTicket(ticket.token)
      .then((info) => (wallet = info.wallet))
      .catch(() => {
        /* offline: the ticket still shows, without Wallet buttons */
      })
  })

  $: links = walletLinks(wallet, ua)
</script>

<div class="ticket-view">
  <TicketCard {ticket} />
  {#if links.length}
    <div class="wallets">
      {#each links as link (link.kind)}
        <a class="kit-btn wallet" href={link.url} rel="noopener" target={link.kind === 'google' ? '_blank' : undefined}>
          <svg class="glyph" viewBox="0 0 24 24" aria-hidden="true">
            {#if link.kind === 'apple'}
              <rect x="3" y="5" width="18" height="14" rx="3" fill="#fff" />
              <path d="M3 9h18" stroke="#ff9f0a" stroke-width="2" /><path d="M3 12h18" stroke="#30d158" stroke-width="2" /><path d="M3 15h18" stroke="#0a84ff" stroke-width="2" />
            {:else}
              <rect x="3" y="5" width="18" height="14" rx="3" fill="#fff" />
              <path d="M3 9h18" stroke="#ea4335" stroke-width="2" /><path d="M3 12h18" stroke="#fbbc04" stroke-width="2" /><path d="M3 15h18" stroke="#34a853" stroke-width="2" />
            {/if}
          </svg>
          {link.kind === 'apple' ? 'Add to Apple Wallet' : 'Add to Google Wallet'}
        </a>
      {/each}
    </div>
  {/if}
  <p class="keep">This ticket also stays on this phone, on the Yui Pad start page.</p>
</div>

<style>
  .ticket-view {
    display: flex;
    flex-direction: column;
    gap: 14px;
  }
  .wallets {
    display: flex;
    flex-direction: column;
    gap: 10px;
  }
  .wallet {
    --b: #1c1f26;
    --b-hi: #2d313b;
    --b-edge: #000;
    display: flex;
    align-items: center;
    justify-content: center;
    gap: 10px;
    min-height: 56px;
    text-decoration: none;
  }
  .glyph {
    width: 26px;
    height: 26px;
    flex: 0 0 auto;
  }
  .keep {
    margin: 0;
    color: var(--muted);
    font-size: 0.85rem;
    font-weight: 700;
    text-align: center;
  }
</style>
