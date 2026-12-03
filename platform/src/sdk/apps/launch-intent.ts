import type { SavedSession } from "../sessions";

/**
 * What the shell asked an app to open, read by `ctx.launch.item`.
 *
 * The Apps page sets the item right before it mounts the app (for example
 * when a library title is tapped in Jump back in) and clears it for a plain
 * launch. A reload of the same app keeps it, so the app reopens the same
 * title.
 */
export type YuiLaunchItem = {
	/** The library title id the app published. */
	id: string;
	title: string;
	/** The resume value the app published or last passed to `played`. */
	resume: unknown;
};

const items = new Map<string, YuiLaunchItem>();
/** Saved sessions the shell opened apps to bring back (Jump back in, a scanned ticket). */
const sessions = new Map<string, SavedSession>();

export function setLaunchItem(appId: string, item: YuiLaunchItem | null) {
	if (item) items.set(appId, item);
	else items.delete(appId);
}

export function getLaunchItem(appId: string): YuiLaunchItem | null {
	return items.get(appId) ?? null;
}

/**
 * The saved session to bring back when the app mounts, or null. It is taken
 * once: a reload of the app does not bring the group back a second time.
 */
export function setLaunchSession(appId: string, session: SavedSession | null) {
	if (session) sessions.set(appId, session);
	else sessions.delete(appId);
}

export function takeLaunchSession(appId: string): SavedSession | null {
	const session = sessions.get(appId) ?? null;
	sessions.delete(appId);
	return session;
}
