<script lang="ts">
  /**
   * Renders a single Yui letterbox bar ("top" or "bottom") filling its entire
   * viewport. Used inside the floating WS_EX_TOPMOST | WS_EX_NOACTIVATE border
   * windows that sit over Lossless Scaling's black letterbox bands so the Yui
   * borders, social layer, and perf stats stay visible while LSFG scales the
   * emulator window between them.
   */
  import { onDestroy, onMount } from "svelte";
  import { bridge } from "../../sdk/bridge";
  import { barsApp, setBarsApp, type BarsApp, type Rect } from "../../sdk/game-rect";
  import { pad, type PadPlayer } from "../../sdk/pad";
  import "./items";
  import { barItems, onBarItemsChanged, type BarItem, type BarZone } from "./registry";

  export let bar: "top" | "bottom" = "top";

  let viewport = { w: window.innerWidth, h: window.innerHeight };
  let players: PadPlayer[] = [];
  let version = 0;
  const offs: Array<() => void> = [];

  const zones: BarZone[] = ["fill", "left", "center", "right"];

  function resize() {
    viewport = { w: window.innerWidth, h: window.innerHeight };
  }

  function syncState() {
    void pad.state().then((state) => (players = state.players)).catch(() => {});
    void bridge
      .send<BarsApp | null>("hud.bars.app.get")
      .then((app) => setBarsApp(app ?? null))
      .catch(() => {});
  }

  onMount(() => {
    offs.push(onBarItemsChanged(() => (version += 1)));
    offs.push(pad.onState((state) => (players = state.players)));
    offs.push(bridge.on<BarsApp | null>("hud.bars.app", (app) => setBarsApp(app ?? null)));
    offs.push(bridge.onOpen(syncState));
    syncState();
  });
  onDestroy(() => offs.forEach((off) => off()));

  $: hidden = $barsApp?.bars === false;
  $: rect = { x: 0, y: 0, w: viewport.w, h: viewport.h } satisfies Rect;
  $: gameRect = { x: 0, y: bar === "top" ? viewport.h : -608, w: viewport.w, h: 608 } satisfies Rect;

  function itemsFor(target: "top" | "bottom", zone: BarZone, _version: number): BarItem[] {
    return barItems(target, zone);
  }
</script>

<svelte:window on:resize={resize} />

{#if !hidden}
  <div class="letterbox-bar letterbox-{bar} standalone" data-bar={bar}>
    {#each zones as zone (zone)}
      {@const list = itemsFor(bar, zone, version)}
      {#if list.length > 0}
        <div class="bar-zone bar-zone-{zone}">
          {#each list as item (item.id)}
            <svelte:component this={item.component} {rect} {gameRect} {players} {bar} />
          {/each}
        </div>
      {/if}
    {/each}
  </div>
{/if}
