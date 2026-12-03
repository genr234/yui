/**
 * Host side of `ctx.sessions` (session tickets).
 *
 * Saving: the app names the players in its order (player 1 first) and the
 * overlay sends their ids; the server reads their names, colours and avatars
 * itself and hands each phone its ticket. Saving the same key again while the
 * app is open updates that saved session, so a player who stays keeps their
 * ticket (and any Wallet pass of it).
 *
 * Restoring: when the shell opens the app to bring a saved session back
 * (Jump back in, or a ticket held up to the kiosk camera), this host turns
 * the saved session's tickets on in the play session and shows the
 * "Welcome back" screen over the app (RestoreScreen, from `view`). Each phone
 * that opens its ticket rejoins as that player: name, colour, avatar, seat
 * and host. Phones meanwhile see a welcome layout instead of the app's, and
 * one that came without its ticket can pick its name. Once everyone is back
 * (or the host starts early) the app gets `restore` with each seat's player.
 */
import { writable, type Readable } from "svelte/store";
import { bridge } from "../bridge";
import { pad, type PadPlayer } from "../pad";
import { claims, partyNames, type SavedSession, type SavedTicket } from "../sessions";
import { takeLaunchSession } from "./launch-intent";
import type { ControllersHost, LayoutOverride } from "./controllers";
import type {
	YuiPermission,
	YuiPlayer,
	YuiRestoredSession,
	YuiSavedSessionInfo,
	YuiSessionSave,
	YuiSessionsApi,
	YuiSimpleApp,
} from "./types";

type Ensure = (permission: YuiPermission) => Promise<void>;

/** How long "Everyone's here" shows before the game starts by itself. */
export const RESTORE_COUNTDOWN_S = 3;

export type RestoreView = {
	session: SavedSession;
	/** preparing: turning the tickets on. gathering: waiting for players. */
	phase: "preparing" | "gathering" | "error";
	players: PadPlayer[];
	/** ticket id → the player holding it now. */
	claimed: Map<string, PadPlayer>;
	/** Seconds left before an automatic start, or null. */
	countdown: number | null;
	error: string;
};

export type SessionsHost = {
	api: YuiSessionsApi;
	/** The "Welcome back" screen to draw over the app, or null. */
	view: Readable<RestoreView | null>;
	/** Start with whoever is back. */
	start(): void;
	/** Leave the saved session and play this app fresh. */
	skip(): void;
	/** Try turning the tickets on again after an error. */
	retry(): void;
	dispose(): void;
};

function toYuiPlayer(player: PadPlayer): YuiPlayer {
	return {
		id: String(player.id),
		slot: typeof player.slot === "number" ? player.slot : null,
		name: String(player.name ?? ""),
		color: String(player.color ?? ""),
		host: Boolean(player.host),
		speaker: Boolean(player.speaker),
		connected: player.connected !== false,
		accountLinked: Boolean(player.account_linked),
		ticketId: player.ticket_id ?? null,
	};
}

function playerIdOf(value: unknown): string {
	const id = typeof value === "string" ? value : (value as { id?: unknown } | null)?.id;
	if (typeof id !== "string" || !id) throw new Error("YUI_SESSIONS: every seat needs a player or player id");
	return id;
}

function errorText(error: unknown) {
	const text = error instanceof Error ? error.message : String(error ?? "");
	return text.replace(/^[a-z_]+: /, "") || "Something went wrong";
}

/** What a seat should say on the welcome layout: the app's label, or "Player 2". */
export function seatName(ticket: Pick<SavedTicket, "label" | "position">) {
	return ticket.label || `Player ${ticket.position + 1}`;
}

/** The pad layout each phone sees while the group gathers (contracts §3 nodes). */
export function welcomeLayouts(session: SavedSession, players: PadPlayer[], countdown: number | null) {
	const held = claims(session, players);
	const missing = session.tickets.filter((ticket) => !held.has(ticket.id));
	const waiting = missing.length
		? `Waiting for ${partyNames(missing.map((ticket) => ticket.name))}…`
		: countdown !== null
			? `Everyone's here. Starting in ${countdown}…`
			: "Everyone's here!";
	const anyBack = held.size > 0;
	const layouts: Record<string, unknown> = {};
	for (const player of players) {
		const ticket = session.tickets.find((t) => held.get(t.id)?.id === player.id);
		const children: unknown[] = [];
		if (ticket) {
			children.push(
				{ type: "text", props: { text: `Welcome back, ${ticket.name}!`, size: "large", align: "center" } },
				{ type: "text", props: { text: `${seatName(ticket)} · ${session.title}`, align: "center" } },
				{ type: "text", props: { text: waiting, size: "small", align: "center" } },
			);
			if (player.host && missing.length) {
				children.push({ type: "button", props: { id: "yui.restore.start", label: `Start without ${partyNames(missing.map((t) => t.name))}` } });
			}
		} else {
			children.push(
				{ type: "text", props: { text: "Welcome back!", size: "large", align: "center" } },
				{ type: "text", props: { text: missing.length ? "Which one are you?" : `${session.title} is about to start.`, align: "center" } },
				...missing.map((t) => ({ type: "button", props: { id: `yui.restore.claim.${t.id}`, label: `I'm ${t.name}`, variant: "ghost" } })),
			);
			if (missing.length) children.push({ type: "text", props: { text: "Or scan your code on the screen.", size: "small", align: "center" } });
			if (player.host && anyBack && missing.length) {
				children.push({ type: "button", props: { id: "yui.restore.start", label: "Start now" } });
			}
		}
		layouts[player.id] = { type: "column", props: { gap: 14 }, children };
	}
	return layouts;
}

export function restoredSession(session: SavedSession, players: PadPlayer[]): YuiRestoredSession {
	const held = claims(session, players);
	return {
		id: session.id,
		key: session.key,
		title: session.title,
		resume: session.resume ?? null,
		savedAt: session.played_at,
		seats: session.tickets.map((ticket) => {
			const player = held.get(ticket.id);
			return {
				ticket: ticket.id,
				position: ticket.position,
				name: ticket.name,
				color: ticket.color,
				label: ticket.label,
				data: ticket.data ?? null,
				player: player ? toYuiPlayer(player) : null,
				playerId: player ? String(player.id) : null,
			};
		}),
	};
}

export function createSessionsHost(app: YuiSimpleApp, ensure: Ensure, controllers: ControllersHost): SessionsHost {
	const view = writable<RestoreView | null>(null);
	/** key → saved session id, so saving a key again updates it. */
	const savedIds = new Map<string, string>();
	const restoreHandlers = new Set<(session: YuiRestoredSession) => void>();
	let restored: YuiRestoredSession | null = null;
	let disposed = false;
	let restoring = false;
	let current: RestoreView | null = null;
	let offPad: (() => void) | null = null;
	let tick: ReturnType<typeof setInterval> | undefined;

	const set = (next: RestoreView | null) => {
		current = next;
		view.set(next);
	};

	const override: LayoutOverride = {
		layouts: () => (current ? welcomeLayouts(current.session, current.players, current.countdown) : {}),
		onControl(playerId, control, kind) {
			if (!current || current.phase !== "gathering" || kind !== "tap") return;
			if (control === "yui.restore.start") {
				if (current.players.find((p) => p.id === playerId)?.host) start();
				return;
			}
			const prefix = "yui.restore.claim.";
			if (control.startsWith(prefix)) {
				const ticketId = control.slice(prefix.length);
				if (current.claimed.has(ticketId)) return;
				void bridge.send("sessions.claim", { player_id: playerId, ticket_id: ticketId }).catch((error) => console.warn("[sessions] claim", error));
			}
		},
	};

	function clearCountdown() {
		clearInterval(tick);
		tick = undefined;
	}

	function update(players: PadPlayer[]) {
		if (!current || current.phase !== "gathering") return;
		const claimed = claims(current.session, players);
		const everyone = current.session.tickets.length > 0 && claimed.size === current.session.tickets.length;
		let countdown = current.countdown;
		if (everyone && countdown === null) {
			countdown = RESTORE_COUNTDOWN_S;
			clearCountdown();
			tick = setInterval(() => {
				if (!current || current.countdown === null) return clearCountdown();
				if (current.countdown <= 1) {
					clearCountdown();
					start();
					return;
				}
				set({ ...current, countdown: current.countdown - 1 });
				controllers.override(override);
			}, 1000);
		} else if (!everyone && countdown !== null) {
			clearCountdown();
			countdown = null;
		}
		set({ ...current, players, claimed, countdown });
		controllers.override(override);
	}

	async function begin(session: SavedSession) {
		savedIds.set(session.key, session.id);
		set({ session, phase: "preparing", players: [], claimed: new Map(), countdown: null, error: "" });
		try {
			await ensure("sessions");
			const result = await bridge.send<{ saved: SavedSession }>("sessions.restore", { id: session.id });
			if (disposed) return;
			restoring = true;
			const fresh = result?.saved ?? session;
			set({ session: fresh, phase: "gathering", players: [], claimed: new Map(), countdown: null, error: "" });
			offPad?.();
			offPad = pad.onState((state) => update(state.players));
			update((await pad.state()).players);
		} catch (error) {
			if (disposed) return;
			set({ session, phase: "error", players: [], claimed: new Map(), countdown: null, error: errorText(error) });
		}
	}

	function stopGathering() {
		clearCountdown();
		offPad?.();
		offPad = null;
		set(null);
		controllers.override(null);
	}

	function start() {
		if (!current || current.phase !== "gathering") return;
		const session = restoredSession(current.session, current.players);
		stopGathering();
		restored = session;
		for (const handler of [...restoreHandlers]) {
			try {
				handler(session);
			} catch (error) {
				console.error(error);
			}
		}
	}

	const launch = takeLaunchSession(app.id);
	if (launch) void begin(launch);

	const api: YuiSessionsApi = {
		async save(input: YuiSessionSave): Promise<YuiSavedSessionInfo> {
			await ensure("sessions");
			if (!input || typeof input !== "object") throw new Error("YUI_SESSIONS: save({ key, title, ... }) needs an object");
			const key = String(input.key ?? "").trim();
			const title = String(input.title ?? "").trim();
			if (!key || !title) throw new Error("YUI_SESSIONS: a key and a title are required");
			let seats: Array<{ player_id: string; label?: string; data?: unknown }>;
			if (Array.isArray(input.seats)) {
				seats = input.seats.map((seat) => ({
					player_id: playerIdOf(seat?.player),
					...(typeof seat?.label === "string" ? { label: seat.label } : {}),
					...(seat?.data !== undefined ? { data: seat.data } : {}),
				}));
			} else {
				const { players } = await pad.state();
				seats = players
					.filter((p) => typeof p.slot === "number" && p.connected !== false)
					.sort((a, b) => (a.slot ?? 9) - (b.slot ?? 9))
					.map((p) => ({ player_id: String(p.id) }));
			}
			if (!seats.length) throw new Error("YUI_SESSIONS: nobody to save");
			const saved = await bridge.send<SavedSession>("sessions.save", {
				app_id: app.id,
				app_name: app.name,
				key,
				title,
				...(typeof input.art === "string" && input.art ? { art_url: input.art } : {}),
				...(input.resume !== undefined ? { resume: input.resume } : {}),
				seats,
				show: Boolean(input.show),
				...(savedIds.has(key) ? { saved_session_id: savedIds.get(key) } : {}),
			});
			savedIds.set(key, saved.id);
			return {
				id: saved.id,
				key: saved.key,
				tickets: saved.tickets.map((ticket) => ({ id: ticket.id, playerId: ticket.claimed_by, name: ticket.name, label: ticket.label, url: ticket.url })),
			};
		},
		on(event, handler) {
			if (event !== "restore") throw new Error(`YUI_SESSIONS: unknown event ${String(event)}`);
			if (typeof handler !== "function") throw new Error("YUI_SESSIONS: on(event, handler) needs a function");
			restoreHandlers.add(handler);
			// The group may be back before the app subscribed.
			if (restored) queueMicrotask(() => restored && restoreHandlers.has(handler) && handler(restored));
			return () => restoreHandlers.delete(handler);
		},
	};

	return {
		api,
		view,
		start,
		skip() {
			stopGathering();
		},
		retry() {
			if (current?.phase === "error") void begin(current.session);
		},
		dispose() {
			if (disposed) return;
			disposed = true;
			clearCountdown();
			offPad?.();
			offPad = null;
			restoreHandlers.clear();
			view.set(null);
			// Late players could still come back with their ticket while the app was open.
			if (restoring) void bridge.send("sessions.restore.end").catch(() => {});
		},
	};
}

const hosts = new WeakMap<object, SessionsHost>();

/** The sessions host behind a host ctx (for AppHost and the sandbox RPC). */
export function sessionsHostFor(ctx: object) {
	return hosts.get(ctx);
}

export function registerSessionsHost(ctx: object, host: SessionsHost) {
	hosts.set(ctx, host);
}
