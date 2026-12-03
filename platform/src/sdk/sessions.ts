/**
 * Saved sessions (session tickets), shell side: who played what, so a group
 * can pick a game up where they left it, with the same names, colours,
 * avatars and order. The account's server keeps them; each player has a
 * ticket (a link and QR code, also on their phone and in their Wallet).
 *
 * Apps save through `ctx.sessions` (sdk/apps/sessions.ts). The shell lists
 * them in Jump back in, finds one from a ticket the kiosk camera read, and
 * brings it back with `sessions.restore`.
 */
import { bridge } from "./bridge";
import type { PadPlayer } from "./pad";

export type SavedTicket = {
	id: string;
	/** 0-based: the order the app saved the players in (player 1 first). */
	position: number;
	name: string;
	color: string;
	avatar: string | null;
	/** The Yui seat (1-4) they had, or null for a spectator. */
	slot: number | null;
	host: boolean;
	/** The app's name for the seat, e.g. "Wii Remote 1". */
	label: string | null;
	data: unknown;
	/** The ticket link: the QR code a phone scans to come back as this player. */
	url: string;
	/** The player who holds it in the kiosk's current play session, or null. */
	claimed_by: string | null;
};

export type SavedSession = {
	id: string;
	app_id: string;
	app_name: string | null;
	/** The app's own key for what was played, e.g. its library title id. */
	key: string;
	title: string;
	art_url: string | null;
	resume: unknown;
	played_at: string;
	kiosk_name: string | null;
	/** Being brought back in the kiosk's current play session. */
	restoring: boolean;
	tickets: SavedTicket[];
};

export async function loadSavedSessions(limit = 12): Promise<SavedSession[]> {
	try {
		const result = await bridge.send<SavedSession[] | null>("sessions.list", { limit });
		return Array.isArray(result) ? result : [];
	} catch {
		return [];
	}
}

export function onSavedSessionsChanged(fn: () => void) {
	return bridge.on("sessions.changed", () => fn());
}

/** The saved session a ticket belongs to. Rejects with a message that starts with not_found or other_account. */
export function lookupTicket(token: string) {
	return bridge.send<SavedSession>("sessions.ticket", { token });
}

const TOKEN = /^[A-Za-z0-9_-]{16}$/;

/**
 * The ticket token in what a QR code said: a ticket link (`…/t/<token>`,
 * also with a `?ticket=` join link), or the bare token. Null for anything
 * else, such as a join code or a Wi-Fi code.
 */
export function ticketToken(text: string): string | null {
	const value = text.trim();
	if (TOKEN.test(value)) return value;
	let url: URL;
	try {
		url = new URL(value);
	} catch {
		return null;
	}
	if (url.protocol !== "https:" && url.protocol !== "http:") return null;
	const path = url.pathname.match(/^\/t\/([A-Za-z0-9_-]{16})\/?$/);
	if (path) return path[1];
	const query = url.searchParams.get("ticket");
	return query && TOKEN.test(query) ? query : null;
}

/** The ticket each player holds now, from the live roster (`ticket_id`). */
export function claims(session: Pick<SavedSession, "tickets">, players: PadPlayer[]): Map<string, PadPlayer> {
	const out = new Map<string, PadPlayer>();
	for (const ticket of session.tickets) {
		const player = players.find((p) => p.ticket_id === ticket.id && p.connected !== false);
		if (player) out.set(ticket.id, player);
	}
	return out;
}

/** "Ada", "Ada and Ben", "Ada, Ben and Cy", "Ada, Ben and 2 more". */
export function partyNames(names: string[], max = 3): string {
	const list = names.filter(Boolean);
	if (list.length <= 1) return list[0] ?? "";
	if (list.length <= max) return `${list.slice(0, -1).join(", ")} and ${list[list.length - 1]}`;
	return `${list.slice(0, max - 1).join(", ")} and ${list.length - max + 1} more`;
}
