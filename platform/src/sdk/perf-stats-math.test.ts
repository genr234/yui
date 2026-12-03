import { describe, expect, test } from "bun:test";
import { computeFpsStats, formatPercent, formatRam, fpsLevel, metricLevel, sparklinePoints } from "./perf-stats-math";

describe("perf-stats math", () => {
	test("computes FPS, average frametime, and p99 from frame deltas", () => {
		const deltas = Array(59).fill(16.6667).concat([33.3333]);
		const stats = computeFpsStats(deltas);
		expect(stats).not.toBeNull();
		expect(stats!.fps).toBe(59);
		expect(stats!.frametimeMs).toBe(16.9);
		expect(stats!.p99Ms).toBe(33.3);
		expect(computeFpsStats([])).toBeNull();
	});

	test("builds SVG sparkline points clamped to maxMs", () => {
		const pts = sparklinePoints([16.7, 33.3, 100], 80, 22, 50);
		expect(pts.split(" ").length).toBe(3);
		expect(pts.endsWith("80,2")).toBe(true);
		expect(sparklinePoints([16.7])).toBe("");
	});

	test("formats percent, RAM, and alert thresholds", () => {
		expect(formatPercent(42.4)).toBe("42%");
		expect(formatPercent(undefined)).toBe("—");
		expect(formatRam(6554, 16384, 512)).toEqual({ main: "512M", sub: "6.4G/16.0G" });
		expect(formatRam(6554, 16384)).toEqual({ main: "6.4G", sub: "/16.0G" });
		expect(metricLevel(40, 75, 90)).toBe("ok");
		expect(metricLevel(80, 75, 90)).toBe("warm");
		expect(metricLevel(95, 75, 90)).toBe("hot");
		expect(fpsLevel(60)).toBe("ok");
		expect(fpsLevel(40)).toBe("warm");
		expect(fpsLevel(20)).toBe("hot");
	});
});
