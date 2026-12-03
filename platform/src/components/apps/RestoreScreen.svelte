<script lang="ts">
  /**
   * "Welcome back": drawn over an app while a saved session gathers its
   * players. One ticket stub per player, in the saved order, with the QR code
   * their phone scans to come back as themselves (name, colour, avatar,
   * seat). A stub flips to "Back" once its player is in. Styles: apps.css.
   */
  import CheckIcon from "lucide-svelte/icons/check";
  import PlayIcon from "lucide-svelte/icons/play";
  import TicketIcon from "lucide-svelte/icons/ticket";
  import JoinQr from "../JoinQr.svelte";
  import { mountAvatar, type AvatarProps } from "../../../../avatar/src";
  import { playerSwatch } from "../../sdk/pad";
  import { partyNames } from "../../sdk/sessions";
  import { openedAgo } from "../../recent-apps";
  import { seatName, type RestoreView } from "../../sdk/apps/sessions";

  export let view: RestoreView;
  export let onStart: () => void;
  export let onSkip: () => void;
  export let onRetry: () => void;

  function avatarView(node: HTMLElement, props: AvatarProps) {
    const handle = mountAvatar(node, props);
    return { update: handle.update, destroy: handle.destroy };
  }

  const swatch = (color: string) => playerSwatch[color] ?? playerSwatch.blue;

  $: session = view.session;
  $: back = session.tickets.filter((ticket) => view.claimed.has(ticket.id));
  $: missing = session.tickets.filter((ticket) => !view.claimed.has(ticket.id));
  $: savedAgo = openedAgo(Date.parse(session.played_at), Date.now());
</script>

<section class="restore-screen" aria-label={`Welcome back to ${session.title}`}>
  <header class="restore-head">
    <span class="restore-eyebrow"><TicketIcon size={16} strokeWidth={2.4} /> WELCOME BACK</span>
    <h1>{session.title}</h1>
    <p>
      {session.app_name ?? "Saved session"} · saved {savedAgo}{session.kiosk_name ? ` at ${session.kiosk_name}` : ""}
    </p>
  </header>

  {#if view.phase === "preparing"}
    <div class="restore-status">
      <span class="restore-spinner" aria-hidden="true"></span>
      <p>Getting your seats ready…</p>
    </div>
  {:else if view.phase === "error"}
    <div class="restore-status restore-status--error" role="alert">
      <strong>Couldn't bring this session back</strong>
      <p>{view.error}</p>
      <div class="restore-actions">
        <button class="restore-primary" type="button" on:click={onRetry}>Try again</button>
        <button class="restore-ghost" type="button" on:click={onSkip}>Play without it</button>
      </div>
    </div>
  {:else}
    <p class="restore-lede">Scan your own code with your phone camera. You come back with your name, colour, avatar and seat.</p>
    <ol class="restore-tickets" class:restore-tickets--many={session.tickets.length > 4}>
      {#each session.tickets as ticket (ticket.id)}
        {@const player = view.claimed.get(ticket.id)}
        <li class="restore-ticket" class:back={Boolean(player)} style={`--seat: ${swatch(ticket.color)}`}>
          <div class="restore-ticket-band">
            <span class="restore-ticket-number">{ticket.position + 1}</span>
            <span class="restore-ticket-seat">{seatName(ticket)}</span>
          </div>
          <div class="restore-ticket-who">
            <span class="restore-ticket-avatar" use:avatarView={{ avatar: ticket.avatar, color: swatch(ticket.color), fallback: ticket.name.slice(0, 1).toUpperCase() }}></span>
            <span class="restore-ticket-name">
              <strong>{ticket.name}</strong>
              {#if ticket.host}<span class="restore-ticket-host">Host</span>{/if}
            </span>
          </div>
          <div class="restore-ticket-perf" aria-hidden="true"></div>
          <div class="restore-ticket-code">
            {#if player}
              <span class="restore-ticket-check"><CheckIcon size={64} strokeWidth={3} /></span>
              <span class="restore-ticket-state">Back</span>
            {:else}
              <JoinQr value={ticket.url} size={176} label={`QR code: come back as ${ticket.name}`} />
              <span class="restore-ticket-state">Scan me, {ticket.name}</span>
            {/if}
          </div>
        </li>
      {/each}
    </ol>

    <footer class="restore-foot">
      {#if view.countdown !== null}
        <p class="restore-ready" aria-live="polite">Everyone's here! Starting in {view.countdown}…</p>
        <button class="restore-primary" type="button" on:click={onStart}>
          <PlayIcon size={18} strokeWidth={0} fill="currentColor" /> Start now
        </button>
      {:else}
        <p class="restore-count" aria-live="polite">
          <strong>{back.length} of {session.tickets.length}</strong> back{missing.length ? ` · waiting for ${partyNames(missing.map((t) => t.name))}` : ""}
        </p>
        <div class="restore-actions">
          <button class="restore-primary" type="button" disabled={back.length === 0} on:click={onStart}>
            <PlayIcon size={18} strokeWidth={0} fill="currentColor" />
            {back.length && missing.length ? `Start without ${partyNames(missing.map((t) => t.name), 2)}` : "Start"}
          </button>
          <button class="restore-ghost" type="button" on:click={onSkip}>Play something new</button>
        </div>
      {/if}
    </footer>
  {/if}
</section>
