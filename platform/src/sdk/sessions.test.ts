import { describe, expect, test } from "bun:test";
import { partyNames, ticketToken, type SavedSession } from "./sessions";
import { restoredSession, welcomeLayouts } from "./apps/sessions";

const session: SavedSession = {
	id: "7",
	app_id: "dev.genr.wii-arcade",
	app_name: "Wii Arcade",
	key: "asset-1",
	title: "Mario Kart Wii",
	art_url: null,
	resume: { assetId: "1" },
	played_at: "2026-12-02T20:00:00Z",
	kiosk_name: "Lobby",
	restoring: true,
	tickets: [
		{ id: "t1", position: 0, name: "Ann", color: "red", avatar: null, slot: 1, host: true, label: "Wii Remote 1", data: { remote: 0 }, url: "https://y.example/t/AAAAAAAAAAAAAAAA", claimed_by: null },
		{ id: "t2", position: 1, name: "Bo", color: "green", avatar: null, slot: 2, host: false, label: null, data: { remote: 1 }, url: "https://y.example/t/BBBBBBBBBBBBBBBB", claimed_by: null },
	],
};

describe("ticket QR codes", () => {
	test("a ticket link, a join link with ?ticket= and a bare token all read", () => {
		expect(ticketToken("https://yui.example/t/Ab_-0123456789xy")).toBe("Ab_-0123456789xy");
		expect(ticketToken("  https://yui.example/t/Ab_-0123456789xy/ ")).toBe("Ab_-0123456789xy");
		expect(ticketToken("https://yui.example/play/KQXM?ticket=Ab_-0123456789xy")).toBe("Ab_-0123456789xy");
		expect(ticketToken("Ab_-0123456789xy")).toBe("Ab_-0123456789xy");
	});

	test("join codes, Wi-Fi codes and lookalikes do not", () => {
		expect(ticketToken("https://yui.example/play/KQXM")).toBeNull();
		expect(ticketToken("WIFI:T:WPA;S:Yui KQXM;P:secret;;")).toBeNull();
		expect(ticketToken("https://yui.example/t/short")).toBeNull();
		expect(ticketToken("https://yui.example/t/Ab_-0123456789xy/info")).toBeNull();
		expect(ticketToken("javascript:/t/Ab_-0123456789xy")).toBeNull();
	});
});

describe("bringing a group back", () => {
	test("each seat gets the connected player holding its ticket, others stay empty", () => {
		const players = [
			{ id: "p9", slot: 2, name: "Bo", color: "green", host: false, connected: false, ticket_id: "t2" },
			{ id: "p1", slot: 1, name: "Ann", color: "red", host: true, connected: true, ticket_id: "t1" },
		];
		const restored = restoredSession(session, players);
		expect(restored.seats.map((seat) => [seat.ticket, seat.playerId, seat.data])).toEqual([
			["t1", "p1", { remote: 0 }],
			["t2", null, { remote: 1 }],
		]);
		expect(restored.resume).toEqual({ assetId: "1" });
	});

	test("phones see who is missing; a phone without a ticket can pick a name", () => {
		const players = [
			{ id: "p1", slot: 1, name: "Ann", color: "red", host: true, connected: true, ticket_id: "t1" },
			{ id: "p2", slot: 2, name: "Phone", color: "blue", host: false, connected: true },
		];
		const layouts = welcomeLayouts(session, players, null) as Record<string, any>;
		const text = (id: string) => JSON.stringify(layouts[id]);
		expect(text("p1")).toContain("Welcome back, Ann!");
		expect(text("p1")).toContain("Waiting for Bo");
		expect(text("p1")).toContain("yui.restore.start");
		expect(text("p2")).toContain("yui.restore.claim.t2");
		expect(text("p2")).not.toContain("yui.restore.claim.t1");
		expect(text("p2")).not.toContain("yui.restore.start");
	});

	test("party names read naturally", () => {
		expect(partyNames(["Ann"])).toBe("Ann");
		expect(partyNames(["Ann", "Bo"])).toBe("Ann and Bo");
		expect(partyNames(["Ann", "Bo", "Cy"])).toBe("Ann, Bo and Cy");
		expect(partyNames(["Ann", "Bo", "Cy", "Di", "Ed"])).toBe("Ann, Bo and 3 more");
	});
});
