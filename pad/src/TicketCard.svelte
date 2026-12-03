<script lang="ts">
  /**
   * A session ticket, drawn like a paper ticket: the game at the top, who
   * this player was in the middle, the party, and a QR code on the stub. The
   * kiosk camera (Apps → Scan a ticket) reads the QR straight off the screen.
   */
  import Avatar from './Avatar.svelte'
  import { colorHex } from './colors'
  import { partyNames, playedOn, qrPath, seatLabel, type PadTicket } from './ticket'

  export let ticket: PadTicket
  /** Draw the QR stub (off for the compact "Jump back in" card). */
  export let qr = true

  let artFailed = false
  $: hex = colorHex(ticket.color)
  $: code = qr ? qrPath(ticket.url) : null
  $: others = ticket.party.filter((p) => !p.you)
  $: where = [playedOn(ticket.played_at), ticket.kiosk_name].filter(Boolean).join(' · ')
</script>

<article class="ticket" style="--seat:{hex}" aria-label={`Ticket: ${ticket.name} in ${ticket.title}`}>
  <header class="band">
    <span class="kind">Yui ticket</span>
    <span class="seat">{seatLabel(ticket)}</span>
    {#if ticket.host}<span class="host">Host</span>{/if}
  </header>

  <div class="game">
    {#if ticket.art_url && !artFailed}
      <img class="art" src={ticket.art_url} alt="" referrerpolicy="no-referrer" on:error={() => (artFailed = true)} />
    {/if}
    <div class="game-text">
      <strong class="title">{ticket.title}</strong>
      <span class="sub">{[ticket.app_name, where].filter(Boolean).join(' · ')}</span>
    </div>
  </div>

  <div class="perf" aria-hidden="true"></div>

  <div class="who">
    <span class="me">
      {#if ticket.avatar}
        <Avatar avatar={ticket.avatar} color={hex} view="full" size={76} />
      {:else}
        <span class="initial big">{ticket.name.slice(0, 1).toUpperCase()}</span>
      {/if}
    </span>
    <div class="who-text">
      <span class="admit">Admit</span>
      <strong class="name">{ticket.name}</strong>
      <span class="number">No. {ticket.number}</span>
    </div>
  </div>

  {#if ticket.party.length > 1}
    <div class="party">
      <ol aria-label="Your party, in order">
        {#each ticket.party as p (p.number)}
          <li class:you={p.you} style="--c:{colorHex(p.color)}" title={p.name}>
            {#if p.avatar}<Avatar avatar={p.avatar} color={colorHex(p.color)} size={34} still />{:else}<span class="initial">{p.name.slice(0, 1).toUpperCase()}</span>{/if}
            <span class="n">{p.number}</span>
          </li>
        {/each}
      </ol>
      <span class="with">With {partyNames(others.map((p) => p.name))}</span>
    </div>
  {/if}

  {#if code}
    <div class="perf" aria-hidden="true"></div>
    <div class="stub">
      <svg class="qr" viewBox="0 0 {code.size} {code.size}" role="img" aria-label="Ticket QR code" shape-rendering="crispEdges">
        <rect width={code.size} height={code.size} fill="#fff" />
        <path d={code.d} fill="#1c2230" />
      </svg>
      <span class="hint">Show this to the kiosk camera, or open it when the kiosk brings the game back.</span>
    </div>
  {/if}
</article>

<style>
  .ticket {
    --notch: 14px;
    position: relative;
    display: flex;
    flex-direction: column;
    width: 100%;
    color: var(--ink);
    background: #fffdf7;
    border: 2px solid var(--kit-panel-line);
    border-radius: var(--yui-radius-shell);
    box-shadow: 0 var(--yui-lip) 0 var(--kit-panel-lip), 0 14px 30px rgba(10, 50, 90, 0.25);
    overflow: hidden;
  }
  .band {
    display: flex;
    align-items: center;
    gap: 10px;
    padding: 10px 16px;
    border-bottom: 2px solid color-mix(in srgb, var(--seat), #000 24%);
    background: linear-gradient(180deg, color-mix(in srgb, var(--seat), #fff 16%) 0 50%, var(--seat) 50%);
    color: #fff;
    font-weight: 800;
    text-shadow: 0 2px 0 color-mix(in srgb, var(--seat), #000 25%);
  }
  .kind {
    font-size: 0.78rem;
    letter-spacing: 0.12em;
    text-transform: uppercase;
  }
  .seat {
    margin-left: auto;
    font-size: 1rem;
  }
  .host {
    padding: 2px 8px;
    border-radius: var(--yui-radius-badge);
    background: var(--kit-yellow);
    color: #5a4300;
    font-size: 0.75rem;
    text-shadow: none;
    box-shadow: 0 2px 0 #c99500;
  }
  .game {
    display: flex;
    align-items: center;
    gap: 12px;
    padding: 14px 16px 12px;
  }
  .art {
    width: 56px;
    height: 56px;
    flex: 0 0 auto;
    object-fit: cover;
    border: 2px solid var(--kit-key-line);
    border-radius: var(--yui-radius-card);
    background: var(--kit-well);
  }
  .game-text {
    display: flex;
    flex-direction: column;
    gap: 2px;
    min-width: 0;
  }
  .title {
    font-size: 1.3rem;
    font-weight: 900;
    line-height: 1.15;
    overflow-wrap: anywhere;
  }
  .sub {
    color: var(--ink-muted);
    font-size: 0.85rem;
    font-weight: 700;
  }
  /* The tear line: a dashed rule with a half-circle bite out of each edge. */
  .perf {
    position: relative;
    height: 0;
    margin: 0 18px;
    border-top: 2px dashed var(--kit-panel-line);
  }
  .perf::before,
  .perf::after {
    content: '';
    position: absolute;
    top: calc(-1 * var(--notch) / 2 - 1px);
    width: var(--notch);
    height: var(--notch);
    border-radius: 50%;
    /* What the ticket sits on shows through the bite. */
    background: var(--ticket-behind, var(--kit-sky-deep));
    border: 2px solid var(--kit-panel-line);
  }
  .perf::before {
    left: calc(-18px - var(--notch) / 2 - 2px);
  }
  .perf::after {
    right: calc(-18px - var(--notch) / 2 - 2px);
  }
  .who {
    display: flex;
    align-items: center;
    gap: 14px;
    padding: 14px 16px 10px;
  }
  .me {
    display: grid;
    place-items: center;
    width: 84px;
    height: 84px;
    flex: 0 0 auto;
    border-radius: var(--yui-radius-hero);
    background: color-mix(in srgb, var(--seat), #fff 82%);
    border: 2px solid color-mix(in srgb, var(--seat), #fff 50%);
  }
  .who-text {
    display: flex;
    flex-direction: column;
    min-width: 0;
  }
  .admit {
    color: var(--ink-muted);
    font-size: 0.75rem;
    font-weight: 800;
    letter-spacing: 0.12em;
    text-transform: uppercase;
  }
  .name {
    font-size: 1.7rem;
    font-weight: 900;
    line-height: 1.1;
    overflow-wrap: anywhere;
  }
  .number {
    color: var(--seat);
    font-weight: 900;
  }
  .initial {
    display: grid;
    place-items: center;
    width: 34px;
    height: 34px;
    border-radius: 50%;
    background: var(--c, var(--seat));
    color: #fff;
    font-weight: 900;
  }
  .initial.big {
    width: 64px;
    height: 64px;
    background: var(--seat);
    font-size: 2rem;
  }
  .party {
    display: flex;
    flex-direction: column;
    gap: 6px;
    padding: 0 16px 14px;
  }
  .party ol {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
    margin: 0;
    padding: 0;
    list-style: none;
  }
  .party li {
    position: relative;
    display: grid;
    place-items: center;
    width: 42px;
    height: 42px;
    border-radius: 50%;
    background: color-mix(in srgb, var(--c), #fff 80%);
    border: 2px solid var(--c);
  }
  .party li.you {
    box-shadow: 0 0 0 2px #fffdf7, 0 0 0 4px var(--c);
  }
  .party .n {
    position: absolute;
    right: -6px;
    bottom: -4px;
    min-width: 18px;
    height: 18px;
    padding: 0 4px;
    border-radius: 9px;
    background: var(--c);
    color: #fff;
    font-size: 0.7rem;
    font-weight: 900;
    line-height: 18px;
    text-align: center;
  }
  .with {
    color: var(--ink-muted);
    font-size: 0.85rem;
    font-weight: 700;
  }
  .stub {
    display: flex;
    align-items: center;
    gap: 14px;
    padding: 14px 16px 16px;
  }
  .qr {
    width: 132px;
    height: 132px;
    flex: 0 0 auto;
    border-radius: var(--yui-radius-control);
    border: 2px solid var(--kit-key-line);
  }
  .hint {
    color: var(--ink-muted);
    font-size: 0.85rem;
    font-weight: 700;
  }
</style>
