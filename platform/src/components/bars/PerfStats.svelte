<script lang="ts">
  import { onDestroy, onMount } from "svelte";
  import { bridge } from "../../sdk/bridge";
  import { shellFullscreenState, type Rect } from "../../sdk/game-rect";
  import type { PadPlayer } from "../../sdk/pad";
  import {
    computeFpsStats,
    fetchSystemStats,
    formatPercent,
    formatRam,
    fpsLevel,
    metricLevel,
    perfStatsEnabled,
    sparklinePoints,
    togglePerfStats,
    watchPerfStats,
    type FpsSummary,
    type SystemStatsSample,
  } from "../../sdk/perf-stats";

  // Props every bar item receives (see registry.ts).
  // svelte-ignore unused-export-let
  export let rect: Rect | undefined = undefined;
  // svelte-ignore unused-export-let
  export let gameRect: Rect | undefined = undefined;
  // svelte-ignore unused-export-let
  export let players: PadPlayer[] = [];
  // svelte-ignore unused-export-let
  export let bar: "top" | "bottom" = "top";

  let sample: SystemStatsSample | null = null;
  let fps: FpsSummary | null = null;
  let spark = "";
  let nativeRunning = false;
  let lsfgRunning = false;

  const MAX_DELTAS = 48;
  let deltas: number[] = [];
  let rafId = 0;
  let lastFrame = 0;
  let lastPaint = 0;
  let pollTimer: ReturnType<typeof setInterval> | null = null;
  let unwatch: (() => void) | null = null;
  let offNative: (() => void) | null = null;

  function applyNativeStatus(st: { state?: string; lossless_scaling?: string } | null | undefined) {
    if (!st) return;
    nativeRunning = st.state === "running" || st.state === "preparing";
    lsfgRunning = nativeRunning && st.lossless_scaling === "running";
  }

  function startSampling() {
    if (pollTimer !== null) return;
    void pollOnce();
    pollTimer = setInterval(() => void pollOnce(), 1000);
    deltas = [];
    lastFrame = 0;
    lastPaint = 0;
    const tick = (now: number) => {
      if (!$perfStatsEnabled) {
        rafId = 0;
        return;
      }
      if (!nativeRunning && lastFrame > 0) {
        const dt = now - lastFrame;
        if (dt > 0 && dt < 2000) {
          deltas.push(dt);
          if (deltas.length > MAX_DELTAS) deltas.shift();
        }
        if (now - lastPaint >= 250) {
          lastPaint = now;
          fps = computeFpsStats(deltas);
          spark = sparklinePoints(deltas, 72, 22, 50);
        }
      }
      lastFrame = now;
      rafId = requestAnimationFrame(tick);
    };
    rafId = requestAnimationFrame(tick);
  }

  function stopSampling() {
    if (pollTimer !== null) {
      clearInterval(pollTimer);
      pollTimer = null;
    }
    if (rafId) {
      cancelAnimationFrame(rafId);
      rafId = 0;
    }
    deltas = [];
    fps = null;
    spark = "";
  }

  async function pollOnce() {
    const next = await fetchSystemStats();
    if (next) sample = next;
  }

  $: if ($perfStatsEnabled) {
    startSampling();
  } else {
    stopSampling();
  }

  onMount(() => {
    unwatch = watchPerfStats();
    void bridge
      .send<{ state?: string; lossless_scaling?: string }>("native.status")
      .then((st) => applyNativeStatus(st))
      .catch(() => {});
    offNative = bridge.on<{ state?: string; lossless_scaling?: string }>("native.status", (st) => applyNativeStatus(st));
  });

  onDestroy(() => {
    stopSampling();
    unwatch?.();
    offNative?.();
  });

  $: ram = formatRam(sample?.ram_used_mb, sample?.ram_total_mb, sample?.proc_ram_mb);
  $: cpuVal = sample?.cpu_percent;
  $: procCpuVal = sample?.proc_cpu_percent;
  $: gpuVal = sample?.gpu_percent;
  $: ramPct =
    sample?.ram_used_mb && sample?.ram_total_mb && sample.ram_total_mb > 0
      ? (sample.ram_used_mb / sample.ram_total_mb) * 100
      : undefined;
</script>

<button
  class="bar-stats-btn"
  class:on={$perfStatsEnabled}
  class:shifted={$shellFullscreenState}
  type="button"
  aria-label={$perfStatsEnabled ? "Hide performance stats" : "Show performance stats"}
  aria-pressed={$perfStatsEnabled}
  title={$perfStatsEnabled ? "Hide performance stats" : "Show performance stats"}
  on:click={() => void togglePerfStats()}
>
  <svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
    <path d="M4 19h16" />
    <path d="M7 15v-4" />
    <path d="M12 15V6" />
    <path d="M17 15v-6" />
  </svg>
</button>

{#if $perfStatsEnabled}
  <div class="perf-hud" role="status" aria-label="Performance stats">
    {#if !nativeRunning && fps}
      <div class="perf-metric perf-{fpsLevel(fps.fps)}">
        <span class="perf-label">FPS</span>
        <strong class="perf-val">{fps.fps}</strong>
        <span class="perf-sub">{fps.frametimeMs.toFixed(1)}ms</span>
      </div>
      {#if spark}
        <svg class="perf-spark" width="72" height="22" viewBox="0 0 72 22" aria-hidden="true">
          <polyline fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" points={spark} />
        </svg>
      {/if}
    {/if}

    <div class="perf-metric perf-{metricLevel(cpuVal, 75, 90)}">
      <span class="perf-label">CPU</span>
      <strong class="perf-val">{formatPercent(cpuVal)}</strong>
      {#if typeof procCpuVal === "number"}
        <span class="perf-sub">game {formatPercent(procCpuVal)}</span>
      {/if}
    </div>

    {#if typeof gpuVal === "number"}
      <div class="perf-metric perf-{metricLevel(gpuVal, 80, 95)}">
        <span class="perf-label">GPU</span>
        <strong class="perf-val">{formatPercent(gpuVal)}</strong>
      </div>
    {/if}

    <div class="perf-metric perf-{metricLevel(ramPct, 80, 92)}">
      <span class="perf-label">RAM</span>
      <strong class="perf-val">{ram.main}</strong>
      {#if ram.sub}
        <span class="perf-sub">{ram.sub}</span>
      {/if}
    </div>

    {#if lsfgRunning}
      <span class="perf-badge">LSFG</span>
    {/if}
  </div>
{/if}
