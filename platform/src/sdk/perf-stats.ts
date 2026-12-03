import { get, writable } from "svelte/store";
import { bridge } from "./bridge";
import type { SystemStatsSample } from "./perf-stats-math";

export * from "./perf-stats-math";

/** Whether the kiosk live performance stats HUD is currently shown. */
export const perfStatsEnabled = writable(false);

export async function setPerfStats(enabled: boolean): Promise<void> {
	const next = Boolean(enabled);
	perfStatsEnabled.set(next);
	try {
		await bridge.send("hud.stats.set", { enabled: next });
	} catch {
		// Older controller or offline: local toggle still works.
	}
}

export function togglePerfStats(): Promise<void> {
	return setPerfStats(!get(perfStatsEnabled));
}

export function watchPerfStats(): () => void {
	void bridge
		.send<{ enabled?: boolean }>("hud.stats.get")
		.then((res) => {
			if (res && typeof res.enabled === "boolean") perfStatsEnabled.set(res.enabled);
		})
		.catch(() => {});

	const off = bridge.on<{ enabled?: boolean }>("hud.stats", (data) => {
		if (data && typeof data.enabled === "boolean") perfStatsEnabled.set(data.enabled);
	});
	return () => off();
}

export async function fetchSystemStats(): Promise<SystemStatsSample | null> {
	try {
		return await bridge.send<SystemStatsSample>("system.stats");
	} catch {
		return null;
	}
}
