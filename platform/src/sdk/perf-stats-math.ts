/**
 * Pure math and formatting helpers for the live in-game performance stats HUD.
 * Kept free of Svelte/DOM imports so it is directly unit-testable.
 */

export type SystemStatsSample = {
	cpu_percent?: number;
	proc_cpu_percent?: number;
	gpu_percent?: number;
	ram_used_mb?: number;
	ram_total_mb?: number;
	proc_ram_mb?: number;
	pid?: number;
	app_id?: string;
	sampled_at?: string;
};

export type FpsSummary = {
	fps: number;
	frametimeMs: number;
	p99Ms: number;
};

export type MetricLevel = "ok" | "warm" | "hot";

/** Computes smoothed FPS, average frametime (ms), and 99th-percentile frametime from recent rAF deltas. */
export function computeFpsStats(deltasMs: readonly number[]): FpsSummary | null {
	const valid = deltasMs.filter((d) => Number.isFinite(d) && d > 0 && d < 2000);
	if (valid.length === 0) return null;
	const sum = valid.reduce((acc, d) => acc + d, 0);
	const avg = sum / valid.length;
	const sorted = [...valid].sort((a, b) => a - b);
	const p99 = sorted[Math.min(sorted.length - 1, Math.floor(sorted.length * 0.99))];
	return {
		fps: Math.round(1000 / avg),
		frametimeMs: Math.round(avg * 10) / 10,
		p99Ms: Math.round(p99 * 10) / 10,
	};
}

/** Builds SVG polyline points for a live frametime sparkline (higher ms = higher spike, clamped to maxMs). */
export function sparklinePoints(deltasMs: readonly number[], width = 76, height = 22, maxMs = 50): string {
	const valid = deltasMs.filter((d) => Number.isFinite(d) && d > 0);
	if (valid.length < 2) return "";
	const pad = 2;
	const innerH = Math.max(1, height - pad * 2);
	const step = width / (valid.length - 1);
	return valid
		.map((ms, i) => {
			const clamped = Math.min(maxMs, Math.max(0, ms));
			const x = Math.round(i * step * 10) / 10;
			const y = Math.round((height - pad - (clamped / maxMs) * innerH) * 10) / 10;
			return `${x},${y}`;
		})
		.join(" ");
}

export function formatPercent(value: number | undefined): string {
	if (typeof value !== "number" || !Number.isFinite(value)) return "—";
	return `${Math.round(Math.max(0, Math.min(100, value)))}%`;
}

export function formatRam(usedMb?: number, totalMb?: number, procMb?: number): { main: string; sub: string } {
	const gb = (mb: number) => `${(mb / 1024).toFixed(1)}G`;
	const hasSys = typeof usedMb === "number" && usedMb > 0 && typeof totalMb === "number" && totalMb > 0;
	const hasProc = typeof procMb === "number" && procMb > 0;
	if (hasProc && hasSys) {
		const procText = procMb >= 1024 ? gb(procMb) : `${Math.round(procMb)}M`;
		return { main: procText, sub: `${gb(usedMb)}/${gb(totalMb)}` };
	}
	if (hasSys) {
		return { main: `${gb(usedMb)}`, sub: `/${gb(totalMb)}` };
	}
	if (hasProc) {
		return { main: procMb >= 1024 ? gb(procMb) : `${Math.round(procMb)}M`, sub: "" };
	}
	if (typeof usedMb === "number" && usedMb > 0) {
		return { main: usedMb >= 1024 ? gb(usedMb) : `${Math.round(usedMb)}M`, sub: "" };
	}
	return { main: "—", sub: "" };
}

export function metricLevel(value: number | undefined, warnAt: number, hotAt: number): MetricLevel {
	if (typeof value !== "number" || !Number.isFinite(value)) return "ok";
	if (value >= hotAt) return "hot";
	if (value >= warnAt) return "warm";
	return "ok";
}

export function fpsLevel(fps: number | undefined): MetricLevel {
	if (typeof fps !== "number" || !Number.isFinite(fps)) return "ok";
	if (fps < 25) return "hot";
	if (fps < 50) return "warm";
	return "ok";
}
