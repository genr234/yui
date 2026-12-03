import type { LibraryTitle, LibraryTitleInput } from "../library";
import type { YuiLaunchItem } from "./launch-intent";
import type { YuiWakeLock } from "../wake-lock";

export type { YuiWakeLock } from "../wake-lock";

export const SIMPLE_APP_SCHEMA = "yui.simple-js.v0" as const;

export type YuiPermission =
	| "storage"
	| "commands"
	| "clipboard.read"
	| "clipboard.write"
	| "notifications"
	| "network.fetch"
	| "fullscreen"
	| "native"
	| "library"
	| "virtual-pads"
	| "surfaces"
	| "controllers"
	| "profiles"
	| "audio.speaker"
	| "camera"
	| string;

export type YuiChildren =
	| YuiNode
	| string
	| number
	| boolean
	| null
	| undefined
	| YuiChildren[];

export type YuiNode = {
	type: string;
	props?: Record<string, unknown>;
	children?: YuiChildren[];
};

export type YuiRenderFunction = () => YuiNode | string | number | boolean | null | undefined;

export type YuiSimpleApp = {
	schema: typeof SIMPLE_APP_SCHEMA;
	id: string;
	name: string;
	version: string;
	description?: string;
	author?: string;
	homepage?: string;
	license?: string;
	icon?: string;
	category?: string;
	tags?: string[];
	permissions?: YuiPermission[];
	runtime?: string;
	/** `false` opts the app out of the letterbox bars (the host fills space around a game; components/bars). */
	bars?: boolean;
	/**
	 * Phone controllers. Declaring this (even `{}`) gives the app the phones
	 * while it is open; `keymap` drives an embedded web game with no code.
	 */
	controllers?: YuiControllersManifest;
	/**
	 * The app's own web page: a `web/` folder next to the app (or `web.zip`
	 * for installed apps), served on the app's loopback origin. `runtimes`
	 * lists runtime assets the page may mount under `/_runtime/<name>/`.
	 */
	web?: string | { runtimes?: string[]; sha256?: string };
	mount(ctx: YuiContext): YuiRenderFunction | Promise<YuiRenderFunction | void> | void;
	install?(ctx: YuiContext): void | Promise<void>;
	activate?(ctx: YuiContext): void | Promise<void>;
	suspend?(ctx: YuiContext): void | Promise<void>;
	unmount?(ctx: YuiContext): void | Promise<void>;
	uninstall?(ctx: YuiContext): void | Promise<void>;
};

export type YuiAppInfo = {
	id: string;
	name: string;
	version: string;
};

export type YuiContext = {
	app: YuiAppInfo;
	env: {
		runtimeVersion: string;
		platform: "windows" | "linux" | "darwin" | "web" | "unknown";
		mode: "dev" | "installed";
		theme: "light" | "dark" | "system";
	};
	ui: YuiUiApi;
	storage: YuiStorageApi;
	commands: YuiCommandApi;
	events: YuiEventApi;
	clipboard: YuiClipboardApi;
	notifications: YuiNotificationApi;
	network: YuiNetworkApi;
	fullscreen: YuiFullscreenApi;
	native: YuiNativeApi;
	library: YuiLibraryApi;
	assets: YuiAssetsApi;
	controllers: YuiControllersApi;
	/** The app's own loopback origin and runtime mounts (manifest `web`). */
	web: YuiWebApi;
	/** Messages to and from the app's own pages (`ctx.ui.embed({ web, channel })`). */
	embeds: YuiEmbedsApi;
	/** Save blobs for the kiosk's account or a player's (permission `saves`). */
	saves: YuiSavesApi;
	/** Only with the `profiles` permission declared. */
	profiles?: YuiProfilesApi;
	virtualPads: YuiVirtualPadsApi;
	/** Private video views of the program's windows (permission `surfaces`). */
	surfaces: YuiSurfacesApi;
	/** Keep the kiosk awake while nobody touches it (videos, cutscenes). */
	wakeLock: YuiWakeLockApi;
	stats: YuiStatsApi;
	/** The kiosk's own camera (permission `camera`). */
	camera: YuiCameraApi;
	/** Who is playing, saved so the group can pick up later (permission `sessions`). */
	sessions: YuiSessionsApi;
	/** What the shell opened this app for, e.g. a library title from Jump back in. */
	launch: { item: YuiLaunchItem | null };
	log: Console;
	state<T extends object>(initial: T): T;
	toast(message: string, options?: { kind?: string; durationMs?: number }): Promise<void>;
	open(target: string, options?: { where?: "shell" | "external" | "new-view" }): Promise<void>;
	dispose(): void;
};

export type YuiUiApi = Record<string, (...args: any[]) => YuiNode | YuiNode[] | null>;

export type YuiStorageApi = {
	get<T = unknown>(key: string): Promise<T | null>;
	set(key: string, value: unknown): Promise<void>;
	delete(key: string): Promise<void>;
	keys(): Promise<string[]>;
	clear(): Promise<void>;
};

export type YuiCommandApi = {
	register(command: {
		id: string;
		title: string;
		subtitle?: string;
		icon?: string;
		shortcut?: string;
		run: () => void | Promise<void>;
	}): () => void;
};

export type YuiEventApi = {
	on(event: string, handler: (data: unknown) => void | Promise<void>): () => void;
	emit(event: string, data?: unknown): Promise<void>;
};

export type YuiClipboardApi = {
	readText(): Promise<string>;
	writeText(text: string): Promise<void>;
};

export type YuiNotificationApi = {
	send(notification: { title: string; body?: string; icon?: string }): Promise<void>;
};

export type YuiNetworkApi = {
	fetch(url: string, options?: RequestInit): Promise<Response>;
};

export type YuiFullscreenApi = {
	enter(): Promise<void>;
	exit(): Promise<void>;
	toggle(): Promise<void>;
	isActive(): boolean;
};

export type YuiNativeConfigFile = {
	/** Relative to {{dataDir}}, forward slashes. */
	path: string;
	/** Template: {{asset:<id>}}, {{dataDir}}, {{virtualPad:<n>}}. */
	content: string;
};

export type YuiNativeSpec = {
	/** Id of a `runtime` asset (.zip or .7z). */
	runtime: string;
	/** Path of the program inside the runtime, e.g. "bin/program.exe". */
	executable: string;
	/** Templated like config files. */
	args?: string[];
	files?: YuiNativeConfigFile[];
	virtualPads?: number[];
	audio?: "none" | "speaker";
	/**
	 * Paths inside the data directory that hold save data (relative, forward
	 * slashes, no ".."). They are backed up to the account when the session
	 * ends and a newer backup is restored before launch.
	 */
	saves?: string[];
	/**
	 * "shared" (default): the runtime is extracted once for the kiosk and is read-only to the program.
	 * "private": the runtime's files are placed in `{{dataDir}}/runtime/` and the program runs from
	 * there, for programs that keep settings beside their executable. Files the program or the app
	 * adds there survive launches and runtime updates. `executable`, `files` and `saves` paths
	 * under `runtime/` refer to that directory.
	 */
	install?: "shared" | "private";
	/**
	 * Other `runtime` assets whose files are placed in folders under `{{dataDir}}` before launch,
	 * such as add-ons the program loads from a folder. At most 4. `path` is relative, forward
	 * slashes, and may be inside `runtime/` but not `runtime/` itself. A newer asset replaces the
	 * files an older one placed; files the program adds there are kept.
	 */
	archives?: YuiNativeArchive[];
	/** Optional Windows Lossless Scaling runtime asset; Yui manages a temporary AutoScale profile in Settings.xml. */
	losslessScaling?: string;
	losslessScalingSetup?: boolean;
	losslessScalingProfile?: YuiLosslessScalingProfile;
	/** At most 2. Needs the `surfaces` permission. */
	surfaces?: YuiNativeSurface[];
	/**
	 * Ask the controller to place the program's main window borderless at this
	 * aspect ratio, centred on the screen, so the overlay's bars stay visible
	 * above and below it. Without it the program keeps its own window.
	 */
	window?: YuiNativeWindow;
};

export type YuiLosslessScalingProfile = {
	frameGeneration?: "LSFG3" | "LSFG2" | "Off";
	multiplier?: number;
	performanceMode?: boolean;
	flowScale?: number;
	scalingType?: "Off" | "LS1" | "FSR" | "NIS" | "SGSR" | "BicubicCAS" | "Anime4K" | "XBR" | "SharpBilinear" | "Integer" | "Nearest";
	captureApi?: "WGC" | "DXGI";
	autoScaleDelay?: number;
	drawFps?: boolean;
};

export type YuiNativeArchive = {
	/** Id of a `runtime` asset (.zip or .7z). Omit to remove previously placed archive files. */
	asset?: string;
	/** Folder relative to `{{dataDir}}`, e.g. "runtime/portable/graphicPacks/yui". */
	path: string;
	/** When set, place only these folders from the archive. */
	folders?: string[];
};

/** Window placement for a native program. */
export type YuiNativeWindow = {
	/** Width / height: a number, or a ratio string such as "16:9" or "4:3". */
	aspect: number | `${number}:${number}`;
	/** Only "center" exists today. */
	align?: "center";
};

/** A video view of one of the program's windows, for one player's phone. */
export type YuiNativeSurface = {
	/** `[a-z0-9][a-z0-9-]{0,31}`; the id used in `ctx.surfaces` and in `surface` layout nodes. */
	id: string;
	/** Which top-level window of the program to capture: an RE2 pattern matched against window titles. */
	window: { title: string };
	/** Keep the window off the kiosk's display (default true). */
	hidden?: boolean;
	/** Encoded size, default 854x480. Even numbers, 160..1920 by 120..1080. */
	width?: number;
	height?: number;
};

export type YuiSurfaceStatus = {
	id: string;
	/** waiting: window not found yet. ready: can be shown. streaming: on a phone. */
	state: "waiting" | "ready" | "streaming" | "failed" | "closed";
	/** The player who sees it, or null. */
	player_id: string | null;
	width: number;
	height: number;
	fps: number;
	error?: string;
};

export type YuiSurfacesApi = {
	/** Whether this kiosk can stream surfaces at all. */
	available(): Promise<{ available: boolean; reason?: "unsupported" | "no_encoder" }>;
	/** This app's surfaces (those of its current native session). */
	list(): Promise<YuiSurfaceStatus[]>;
	/**
	 * Show a surface on one player's phone, or on nobody (null). Moves it if another
	 * player had it. Rejects with code "not_ready" | "no_video" | "no_video_link" |
	 * "unknown_surface" | "unknown_player" in the message after `YUI_SURFACES: `.
	 */
	show(surface: string, player: YuiPlayerRef | null): Promise<YuiSurfaceStatus>;
	on(event: "status", handler: (surfaces: YuiSurfaceStatus[]) => void): () => void;
};

/** Save-file backup progress of a session that declared `saves`. */
export type YuiNativeSaves = {
	state: "restoring" | "restored" | "up_to_date" | "kept_local" | "backing_up" | "saved" | "remote_newer" | "nothing" | "offline" | "error";
	error?: string;
	saved_at?: string;
};

export type YuiNativeStatus = {
	/** "busy" means another app's session is active. */
	state: "idle" | "preparing" | "running" | "stopping" | "exited" | "crashed" | "failed" | "busy";
	session_id?: string;
	app_id?: string;
	runtime?: string;
	audio?: string;
	virtual_pads?: number[];
	started_at?: string;
	ended_at?: string;
	exit_code?: number;
	error?: string;
	saves?: YuiNativeSaves;
	/** Status of the helper process only; it does not confirm frame generation. */
	lossless_scaling?: "unsupported" | "unavailable" | "start_failed" | "running" | "exited" | "stopped";
};

export type YuiNativeEvent = "status" | "started" | "exited" | "crashed";

export type YuiNativeApi = {
	launch(spec: YuiNativeSpec): Promise<YuiNativeStatus>;
	stop(options?: { force?: boolean }): Promise<YuiNativeStatus>;
	status(): Promise<YuiNativeStatus>;
	/** Back up the declared `saves` of this app's current or latest session now. */
	backupSaves(): Promise<YuiNativeStatus>;
	on(event: YuiNativeEvent, handler: (status: YuiNativeStatus) => void): () => void;
};

export type YuiLibraryApi = {
	publish(titles: LibraryTitleInput[], options?: { replace?: boolean }): Promise<LibraryTitle[]>;
	played(id: string, options?: { progress?: number; resume?: unknown }): Promise<LibraryTitle>;
	list(): Promise<LibraryTitle[]>;
	remove(ids: string[]): Promise<void>;
};

/** A synced asset (contracts §1). Never carries a file path. */
export type YuiAsset = {
	id: string;
	kind: string;
	title: string;
	/** What the server's analyzers or the upload form recorded, e.g. `platform`, `cover_url`, `runtime`, `version`. */
	metadata: Record<string, any>;
	/** "remote": listed but only downloaded on request (`ctx.assets.request`); "fetching": the server is getting it. */
	state: "remote" | "fetching" | "queued" | "downloading" | "paused" | "verifying" | "ready" | "failed" | string;
	bytes_done: number;
	byte_size: number;
	/** Why the last fetch of a remote asset failed. */
	error?: string;
};

/** `ctx.assets("game")` lists the synced assets of a kind (permission `assets:<kind>`). */
export type YuiAssetsApi = {
	(kind: string): Promise<YuiAsset[]>;
	/** A short-lived URL for a ready asset on the app's own origin (needs `assets:<kind>` and a web bundle). */
	url(id: string): Promise<string>;
	/**
	 * Asks for an on-demand asset (state "remote"), such as a game imported from a linked
	 * account. Resolves with its new state; `onChange` reports the download as usual.
	 */
	request(id: string): Promise<YuiAsset>;
	/** Runs when the asset list or sync progress changes; re-list to read it. */
	onChange(handler: () => void): () => void;
};

export type YuiDevApp = {
	id: string;
	name: string;
	version: string;
	type: "simple-js";
	entry: string;
	dev: boolean;
	installed?: boolean;
	sourceId?: string;
	sourceUrl?: string;
	installedAt?: string;
	app: YuiSimpleApp;
	source: string;
};

export type YuiKeymapDirection = "up" | "down" | "left" | "right";

/** Key names: Enter, Space, Tab, Escape, Backspace, Delete, Home, End, PageUp, PageDown, ArrowUp/Down/Left/Right, or one letter or digit. */
export type YuiKeymapKey = string;

export type YuiKeymapControl =
	| { type: "swipe"; keys: Partial<Record<YuiKeymapDirection, YuiKeymapKey>>; tap?: YuiKeymapKey; label?: string }
	| { type: "dpad"; keys: Partial<Record<YuiKeymapDirection, YuiKeymapKey>>; label?: string }
	| { type: "button"; label: string; key?: YuiKeymapKey; mouse?: "left" }
	| { type: "trackpad"; mode: "absolute"; mouse: "drag"; label?: string }
	| { type: "trackpad"; mode?: "relative"; label?: string };

export type YuiKeymap = {
	/** "host" (default): only the host plays; "all": every phone does. */
	players?: "host" | "all";
	controls: YuiKeymapControl[];
};

export type YuiControllersManifest = {
	keymap?: YuiKeymap;
};

/** A phone in the play session. */
export type YuiPlayer = {
	id: string;
	slot: number | null;
	name: string;
	color: string;
	host: boolean;
	speaker: boolean;
	connected: boolean;
	/** Playing as a Yui account this session. Never says which account. */
	accountLinked: boolean;
	/** The session ticket this player holds (`ctx.sessions`): saved with it, or opened to come back as its player. */
	ticketId: string | null;
	/** What this phone can do, once it has said hello. */
	caps?: { motion: boolean; haptics: boolean; video: boolean };
	/** True when the phone's link goes through a relay (higher latency). */
	relayed?: boolean;
};

export type YuiPlayerRef = YuiPlayer | string;
export type YuiHapticName = "tap" | "success" | "fail" | "hit" | "heavy" | "heartbeat" | "countdown" | "win";

/** A pad layout node (contracts §3); ctx.ui text nodes are converted. */
export type YuiPadNode = YuiNode;

export type YuiControllerEvents = {
	/** A control event: `tap` on a button or choice, `submit` on a keyboard, ... */
	event: { player: YuiPlayer; control: string; kind: string; value?: unknown };
	/** A whole input frame (buttons bitmask, sticks, motion, pointer). */
	input: {
		player: YuiPlayer;
		buttons: number;
		lx: number;
		ly: number;
		rx: number;
		ry: number;
		accel: number[];
		gyro: number[];
		px: number;
		py: number;
		seq: number;
		tMs: number;
	};
	text: { player: YuiPlayer; op: "insert" | "backspace" | "enter"; text?: string };
	/** A Home-sheet action: resume, quit, save_state, load_state, ... */
	system: { player: YuiPlayer; action: string; value?: unknown };
	join: YuiPlayer;
	leave: YuiPlayer;
	players: YuiPlayer[];
};

export type YuiControllersApi = {
	readonly players: YuiPlayer[];
	/** The play session's join code, or null. The QR is drawn by `joinCard()`. */
	readonly session: { code: string } | null;
	ready(): Promise<void>;
	player(id: string): YuiPlayer | null;
	joinCard(props?: { size?: number }): YuiNode;
	/** Each phone's layout; re-run when ctx.state or the players change. */
	layout(fn: (player: YuiPlayer) => YuiPadNode | null | undefined): () => void;
	on<E extends keyof YuiControllerEvents>(event: E, handler: (data: YuiControllerEvents[E]) => void): () => void;
	/**
	 * Vibrate a phone (or "all"): a named pattern or custom on/off ms steps
	 * (<= 16 steps, each <= 1000 ms, <= 4 s). Android only; others ignore it.
	 * The kiosk drops haptics to one phone sent less than 50 ms apart.
	 */
	haptic(player: YuiPlayerRef | "all", pattern: YuiHapticName | number | number[], options?: { intensity?: number }): Promise<unknown>;
	sound(player: YuiPlayerRef | "speaker", url: string, options?: { volume?: number }): Promise<unknown>;
	/** Pad node builders: button, choice, dpad, stick, trackpad, keyboard, list, motion, preset, surface, sketch, text, row, column, grid, spacer. */
	ui: Record<string, (...args: any[]) => YuiPadNode>;
};

/** Rejection from `ctx.profiles`: `code` is one of these, `version` is the current one on a conflict. */
export type YuiProfileError = Error & {
	name: "YuiProfileError";
	code: "not_linked" | "not_granted" | "version_conflict" | "too_large";
	version?: number;
};

export type YuiProfile = {
	/** Asks the player on their phone to let this app keep a profile. Resolves `{ granted: false }` for a "no" or no answer in 60 s. */
	request(): Promise<{ granted: boolean }>;
	/** Rejects with `code: "not_granted"` until the player allowed the app. `data` is null and `version` 0 before the first save. */
	get(): Promise<{ profileId: string; data: any; version: number }>;
	/** `version` is the one `get` returned; rejects with `code: "version_conflict"` and the current `version` when it moved. Up to 64 KB of JSON. */
	set(data: unknown, version: number): Promise<{ version: number }>;
};

/** Present only when the manifest declares the `profiles` permission. */
export type YuiProfilesApi = {
	/** Whether the player plays as a Yui account (false for guests, and before `ctx.controllers.ready()`). */
	available(player: YuiPlayerRef): boolean;
	/** The player's profile for this app, or null for a guest. */
	for(player: YuiPlayerRef): YuiProfile | null;
};

export type YuiVirtualPadAttachment = {
	player_id: string;
	backend: "dsu";
	slot: number;
	pointer_stick?: boolean;
	touch?: "surface" | "pointer";
	/** "host:port/slot", the same value {{virtualPad:<slot>}} expands to. */
	address: string;
};

export type YuiVirtualPadsApi = {
	attach(
		player: YuiPlayerRef,
		options: { backend?: "dsu"; slot: number; pointerStick?: boolean; touch?: "surface" | "pointer" },
	): Promise<YuiVirtualPadAttachment>;
	detach(player: YuiPlayerRef): Promise<void>;
	list(): Promise<YuiVirtualPadAttachment[]>;
	/** The pad whose buttons the app binds to its program's hotkeys ({{systemPad}}). */
	systemPad(): Promise<{ backend: "dsu"; slot: 0; address: string; buttons: string[] }>;
	/** Press, release or tap (default) a system pad button by name ("Start", "L1", ...). */
	press(button: string, action?: "press" | "release" | "tap"): Promise<void>;
};

export type YuiWebApi = {
	/** `http://<key>.apps.localhost:<port>`: where the app's web bundle is served. */
	origin(): Promise<string>;
	/** Mounts a runtime asset named in `web.runtimes`; resolves its URL (ends with "/"). */
	runtime(name: string): Promise<string>;
};

export type YuiEmbedsApi = {
	post(channel: string, data: unknown): void;
	on(channel: string, handler: (data: any) => void): () => void;
};

export type YuiSaveOptions = { player?: YuiPlayerRef };
export type YuiSaveEntry = { key: string; size: number; updatedAt: string; queued?: boolean };

/**
 * `ctx.wakeLock.request(reason)` keeps the kiosk awake: no screensaver, no
 * display or system sleep, no idle tool closing the browser, and no attract
 * screen over the app. Hold it only while something plays with nobody
 * touching the kiosk, and release it after; it is released for you when
 * the app closes.
 */
export type YuiWakeLockApi = {
	request(reason?: string): Promise<YuiWakeLock>;
};

/** Codes after `YUI_CAMERA: ` in a `ctx.camera` rejection. */
export type YuiCameraErrorCode = "unsupported" | "blocked" | "not_found" | "busy" | "not_open" | "failed";

export type YuiCameraOptions = {
	/** Ideal capture size; the camera may give something else (see the handle). Default 640x480. */
	width?: number;
	height?: number;
	/** "user" faces the people at the kiosk, "environment" faces away. Default: the camera's choice. */
	facing?: "user" | "environment";
};

export type YuiCameraHandle = {
	id: string;
	/** What the camera actually delivers. */
	width: number;
	height: number;
	/** Gives this handle back; the camera turns off when the last one is stopped. Safe to call twice. */
	stop(): Promise<void>;
};

export type YuiCameraSnapshot = { dataUrl: string; width: number; height: number };

/** A face center and box dimensions in shares of the unmirrored camera frame. */
export type YuiCameraFace = { x: number; y: number; width: number; height: number };

export type YuiCameraState = {
	state: "open" | "closed" | "error";
	width?: number;
	height?: number;
	/** With state "error": the camera was lost (unplugged, taken by another program). */
	error?: YuiCameraErrorCode;
};

/**
 * `ctx.camera`: the kiosk's own camera, behind the `camera` permission. The
 * platform draws a "Camera on" badge over everything for as long as it runs,
 * and turns it off when the app closes. Pictures never leave the kiosk unless
 * the app sends them somewhere; the platform uploads nothing.
 *
 * Live video does not cross into the app. Show it with
 * `ctx.ui.camera({ mirror?, fit?: "cover" | "contain", width?, height?, radius? })`,
 * a preview of the open camera (a placeholder while it is closed), and take
 * pictures with `snapshot`.
 */
export type YuiCameraApi = {
	/** Whether this kiosk has a camera the page can use. Does not turn it on. */
	available(): Promise<boolean>;
	/**
	 * Turns the camera on (asking for the permission if needed). Rejects with
	 * `YUI_CAMERA: blocked | not_found | busy | unsupported | failed`.
	 */
	open(options?: YuiCameraOptions): Promise<YuiCameraHandle>;
	/**
	 * A JPEG still of the open camera, scaled down to `maxWidth` (default 640,
	 * never above 1280, never enlarged). Rejects with `YUI_CAMERA: not_open`.
	 */
	snapshot(options?: { maxWidth?: number; quality?: number }): Promise<YuiCameraSnapshot>;
	on(event: "state", handler: (state: YuiCameraState) => void): () => void;
	/** Local face tracking on the open camera. Null means tracking is unavailable. */
	on(event: "face", handler: (face: YuiCameraFace | null) => void): () => void;
};

export type YuiSavesApi = {
	/** Up to 8 MiB; key `[a-z0-9][a-z0-9._-]{0,79}`; 64 keys per scope. With `player`, needs the player's grant (like ctx.profiles). */
	put(key: string, data: Uint8Array | ArrayBuffer | string, options?: YuiSaveOptions): Promise<YuiSaveEntry>;
	get(key: string, options?: YuiSaveOptions): Promise<(YuiSaveEntry & { data: Uint8Array }) | null>;
	list(options?: YuiSaveOptions): Promise<YuiSaveEntry[]>;
	delete(key: string, options?: YuiSaveOptions): Promise<void>;
};

/** One player to put on a session ticket, in the order the app wants them. */
export type YuiSessionSeatInput = {
	player: YuiPlayerRef;
	/** The app's name for the seat, shown on the ticket: "Wii Remote 1", "Blue team". */
	label?: string;
	/** Anything the app needs to put the player back, as JSON (up to 2 KB). */
	data?: unknown;
};

export type YuiSessionSave = {
	/**
	 * What was played, e.g. the library title id. Saving the same key again
	 * while the app is open updates that saved session; a player who stays
	 * keeps their ticket.
	 */
	key: string;
	title: string;
	/** An http(s) picture of the game for Jump back in and the tickets. */
	art?: string;
	/** What the app needs to continue, as JSON (up to 16 KB). It comes back in `restore`. */
	resume?: unknown;
	/** Default: every seated, connected player in seat order. */
	seats?: YuiSessionSeatInput[];
	/** Open the ticket on the players' phones now (the game ended). Otherwise it waits in their menu. */
	show?: boolean;
};

export type YuiSavedSessionInfo = {
	id: string;
	key: string;
	tickets: Array<{ id: string; playerId: string | null; name: string; label: string | null; url: string }>;
};

export type YuiRestoredSeat = {
	/** The ticket id; a player who comes back later carries it as `player.ticketId`. */
	ticket: string;
	position: number;
	name: string;
	color: string;
	label: string | null;
	data: unknown;
	/** Who holds this seat now, or null when they did not come back (yet). */
	player: YuiPlayer | null;
	playerId: string | null;
};

export type YuiStatsApi = {
	/** Turn the kiosk's live performance stats HUD on or off. */
	set(enabled: boolean): Promise<void>;
	/** Whether the kiosk's live performance stats HUD is currently shown. */
	get(): Promise<boolean>;
};

export type YuiRestoredSession = {
	id: string;
	key: string;
	title: string;
	resume: unknown;
	savedAt: string;
	seats: YuiRestoredSeat[];
};

/**
 * `ctx.sessions`: save who is playing so the same group can pick the game up
 * later. Each player gets a ticket on their phone (and in their Wallet). When
 * the kiosk brings a saved session back (Jump back in, or a ticket held up to
 * its camera), the platform shows each player's QR code, seats everyone as
 * they were, and then fires `restore`.
 */
export type YuiSessionsApi = {
	save(session: YuiSessionSave): Promise<YuiSavedSessionInfo>;
	/** The group is back: start the game from `resume`, with each seat's player. Fires at most once per launch. */
	on(event: "restore", handler: (session: YuiRestoredSession) => void): () => void;
};
