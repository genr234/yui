import { nativeWindowToWire } from "./native-window";
import { createUiApi } from "./ui";
import type {
	YuiAsset,
	YuiContext,
	YuiNativeEvent,
	YuiNativeSpec,
	YuiNativeStatus,
	YuiPermission,
	YuiSimpleApp,
} from "./types";
import type { LibraryTitle } from "../library";
import { getLaunchItem } from "./launch-intent";
import { createControllersHost, registerControllersHost } from "./controllers";
import { yuiControllersRuntime } from "./controllers-runtime";
import { createSurfacesHost } from "./surfaces";
import { createCameraHost } from "./camera";
import { createProfilesHost, registerProfilesHost } from "./profiles";
import { createSessionsHost, registerSessionsHost } from "./sessions";
import { createWebHost, listenForEmbeds, registerWebHost } from "./web";
import { yuiProfilesRuntime } from "./profiles-runtime";
import { isPermissionDeclared, isPermissionGranted, requestAppPermission } from "./permissions";
import { bridge } from "../bridge";
import { createWakeLocks } from "../wake-lock";
import { perfStatsEnabled, setPerfStats } from "../perf-stats";
import { get } from "svelte/store";
import {
	clearAppStorage,
	deleteAppStorageValue,
	getAppStorageValue,
	listAppStorageKeys,
	setAppStorageValue,
} from "./app-storage";

function permissionError(permission: YuiPermission) {
	return new Error(`YUI_PERMISSION_DENIED: ${permission} permission is required`);
}

let shellFullscreenActive = false;

window.addEventListener("yui:shell-fullscreen", (event) => {
	shellFullscreenActive = Boolean((event as CustomEvent<{ active: boolean }>).detail?.active);
});

function setShellFullscreen(app: YuiSimpleApp, active: boolean) {
	shellFullscreenActive = active;
	window.dispatchEvent(
		new CustomEvent("yui:shell-fullscreen", {
			detail: { active, appId: app.id },
		}),
	);
}

function isShellFullscreen() {
	return shellFullscreenActive;
}

function scheduleOnce(callback: () => void) {
	let scheduled = false;
	return () => {
		if (scheduled) return;
		scheduled = true;
		queueMicrotask(() => {
			scheduled = false;
			callback();
		});
	};
}

function createState<T extends object>(initial: T, scheduleRender: () => void): T {
	return new Proxy(initial, {
		set(target, key, value) {
			Reflect.set(target, key, value);
			scheduleRender();
			return true;
		},
		deleteProperty(target, key) {
			Reflect.deleteProperty(target, key);
			scheduleRender();
			return true;
		},
	});
}

type NetworkFetchBridgeResult = {
	url: string;
	status: number;
	headers?: Record<string, string[] | string>;
	body?: string;
};

function responseHeadersFromBridge(headers: NetworkFetchBridgeResult["headers"]) {
	const result = new Headers();
	for (const [key, value] of Object.entries(headers ?? {})) {
		if (Array.isArray(value)) {
			for (const item of value) {
				result.append(key, item);
			}
		} else {
			result.set(key, String(value));
		}
	}
	return result;
}

async function fetchThroughBridge(url: string, options?: RequestInit) {
	if (options?.body && typeof options.body !== "string") {
		throw new Error("YUI_NETWORK_ERROR: bridge fetch only supports string request bodies");
	}

	const headers: Record<string, string> = {};
	new Headers(options?.headers).forEach((value, key) => {
		headers[key] = value;
	});

	const result = await bridge.send<NetworkFetchBridgeResult>("network.fetch", {
		url,
		method: options?.method,
		headers,
		body: options?.body ?? "",
	});

	return new Response(result.body ?? "", {
		status: result.status,
		headers: responseHeadersFromBridge(result.headers),
	});
}

type NativeStatusWire = Omit<YuiNativeStatus, "state"> & { state: string };

const activeNativeStates = new Set(["preparing", "running", "stopping"]);

/** An app sees its own session in full; another app's only as "busy". */
export function nativeStatusFor(appId: string, status: NativeStatusWire | null | undefined): YuiNativeStatus {
	if (!status || typeof status.state !== "string") return { state: "idle" };
	if (status.app_id && status.app_id !== appId) {
		return { state: activeNativeStates.has(status.state) ? "busy" : "idle" };
	}
	return status as YuiNativeStatus;
}

function losslessProfileToWire(profile?: YuiNativeSpec["losslessScalingProfile"]) {
	if (!profile) return undefined;
	const wire: Record<string, unknown> = {};
	if (profile.frameGeneration) wire.frame_generation = profile.frameGeneration;
	if (typeof profile.multiplier === "number") wire.multiplier = profile.multiplier;
	if (typeof profile.performanceMode === "boolean") wire.performance_mode = profile.performanceMode;
	if (typeof profile.flowScale === "number") wire.flow_scale = profile.flowScale;
	if (profile.scalingType) wire.scaling_type = profile.scalingType;
	if (profile.captureApi) wire.capture_api = profile.captureApi;
	if (typeof profile.autoScaleDelay === "number") wire.auto_scale_delay = profile.autoScaleDelay;
	if (typeof profile.drawFps === "boolean") wire.draw_fps = profile.drawFps;
	return Object.keys(wire).length ? wire : undefined;
}

export function nativeSpecToWire(appId: string, spec: YuiNativeSpec) {
	const window = nativeWindowToWire(spec.window);
	const losslessProfile = spec.losslessScaling ? losslessProfileToWire(spec.losslessScalingProfile) : undefined;
	return {
		app_id: appId,
		runtime: spec.runtime,
		executable: spec.executable,
		args: spec.args ?? [],
		files: (spec.files ?? []).map((file) => ({ path: file.path, content: file.content })),
		virtual_pads: spec.virtualPads ?? [],
		audio: spec.audio ?? "none",
		saves: spec.saves ?? [],
		...(window ? { window } : {}),
		...(spec.install ? { install: spec.install } : {}),
		...(spec.losslessScaling
			? {
					lossless_scaling: spec.losslessScaling,
					...(spec.losslessScalingSetup ? { lossless_scaling_setup: true } : {}),
					...(losslessProfile ? { lossless_scaling_profile: losslessProfile } : {}),
				}
			: {}),
		...(spec.archives?.length ? { archives: spec.archives.map(({ asset, path, folders }) => ({ asset, path, ...(folders ? { folders } : {}) })) } : {}),
		...(spec.surfaces?.length
			? {
					surfaces: spec.surfaces.map((surface) => ({
						id: surface.id,
						title: surface.window?.title,
						hidden: surface.hidden ?? true,
						width: surface.width,
						height: surface.height,
					})),
				}
			: {}),
	};
}

const nativeEventStates: Record<YuiNativeEvent, string | null> = {
	status: null,
	started: "running",
	exited: "exited",
	crashed: "crashed",
};

export function createYuiContext(app: YuiSimpleApp, onRender: () => void): YuiContext {
	const disposables = new Set<() => void>();
	const eventHandlers = new Map<string, Set<(data: unknown) => void | Promise<void>>>();
	const scheduleRender = scheduleOnce(onRender);

	const ensurePermission = async (permission: YuiPermission) => {
		if (!isPermissionDeclared(app, permission)) {
			throw permissionError(permission);
		}
		if (isPermissionGranted(app.id, permission)) {
			return;
		}
		if (!(await requestAppPermission(app, permission))) {
			throw permissionError(permission);
		}
	};

	const requireGrantedPermission = (permission: YuiPermission) => {
		if (!isPermissionDeclared(app, permission) || !isPermissionGranted(app.id, permission)) {
			throw permissionError(permission);
		}
	};

	// ctx.controllers: the host half checks permissions and talks to the
	// controller; the runtime is the app-facing API (the sandbox runs its own
	// copy against the same host).
	const controllersHost = createControllersHost(app, ensurePermission);
	let controllersPushOff: (() => void) | undefined;
	const controllers = yuiControllersRuntime({
		call: (method, args) => {
			if (method === "start" && !controllersPushOff) {
				controllersPushOff = controllersHost.addPush((event, data) => controllers.push(event, data));
			}
			return controllersHost.call(method, args ?? []);
		},
		changed: scheduleRender,
	});
	disposables.add(() => {
		controllers.dispose();
		controllersHost.dispose();
	});

	// Web bundles, the embed channel, asset URLs and saves (plan 11).
	const webHost = createWebHost(app, ensurePermission, controllersHost);
	listenForEmbeds();
	const offWebHost = registerWebHost(app.id, webHost);
	disposables.add(() => {
		offWebHost();
		webHost.dispose();
	});

	// ctx.surfaces: private video views of the program's windows.
	const surfacesHost = createSurfacesHost(app, ensurePermission, requireGrantedPermission);
	disposables.add(() => surfacesHost.dispose());

	// ctx.wakeLock: every lock this app holds ends when the app closes.
	const wakeLocks = createWakeLocks(app.id);
	disposables.add(() => {
		void wakeLocks.releaseAll();
	});

	// ctx.camera: the host owns the stream; it stops when the app closes.
	const cameraHost = createCameraHost(app, ensurePermission, requireGrantedPermission);
	disposables.add(() => cameraHost.dispose());

	// ctx.sessions: save who is playing; a saved session the shell opened
	// this app for is brought back (the "Welcome back" screen) right away.
	const sessionsHost = createSessionsHost(app, ensurePermission, controllersHost);
	disposables.add(() => sessionsHost.dispose());

	// ctx.profiles exists only when the manifest declares `profiles`.
	const profilesHost = isPermissionDeclared(app, "profiles") ? createProfilesHost(app, ensurePermission) : undefined;
	const profiles = profilesHost
		? yuiProfilesRuntime({
				call: (method, args) => profilesHost.call(method, args),
				players: () => controllers.api.players,
			})
		: undefined;

	const ctx: YuiContext = {
		app: {
			id: app.id,
			name: app.name,
			version: app.version,
		},
		env: {
			runtimeVersion: "0.1.0",
			platform: "web",
			mode: "dev",
			theme: "system",
		},
		ui: createUiApi(),
		storage: {
			async get(key) {
				await ensurePermission("storage");
				return getAppStorageValue(app.id, key);
			},
			async set(key, value) {
				await ensurePermission("storage");
				await setAppStorageValue(app.id, key, value);
			},
			async delete(key) {
				await ensurePermission("storage");
				await deleteAppStorageValue(app.id, key);
			},
			async keys() {
				await ensurePermission("storage");
				return listAppStorageKeys(app.id);
			},
			async clear() {
				await ensurePermission("storage");
				await clearAppStorage(app.id);
			},
		},
		commands: {
			register(command) {
				let active = true;
				void requestAppPermission(app, "commands").then((granted) => {
					if (granted && active) {
						console.info(`[${app.id}] registered command ${app.id}:${command.id}`);
					}
				});
				const dispose = () => console.info(`[${app.id}] unregistered command ${app.id}:${command.id}`);
				disposables.add(dispose);
				return () => {
					active = false;
					disposables.delete(dispose);
					dispose();
				};
			},
		},
		events: {
			on(event, handler) {
				const handlers = eventHandlers.get(event) ?? new Set();
				handlers.add(handler);
				eventHandlers.set(event, handlers);
				const dispose = () => handlers.delete(handler);
				disposables.add(dispose);
				return dispose;
			},
			async emit(event, data) {
				const handlers = eventHandlers.get(event);
				if (!handlers) return;
				for (const handler of handlers) {
					await handler(data);
				}
			},
		},
		clipboard: {
			async readText() {
				await ensurePermission("clipboard.read");
				return navigator.clipboard.readText();
			},
			async writeText(text) {
				await ensurePermission("clipboard.write");
				await navigator.clipboard.writeText(text);
			},
		},
		notifications: {
			async send(notification) {
				await ensurePermission("notifications");
				new Notification(notification.title, { body: notification.body, icon: notification.icon });
			},
		},
		network: {
			async fetch(url, options) {
				await ensurePermission("network.fetch");
				return fetchThroughBridge(url, options);
			},
		},
		fullscreen: {
			async enter() {
				await ensurePermission("fullscreen");
				setShellFullscreen(app, true);
			},
			async exit() {
				await ensurePermission("fullscreen");
				setShellFullscreen(app, false);
			},
			async toggle() {
				await ensurePermission("fullscreen");
				setShellFullscreen(app, !isShellFullscreen());
			},
			isActive() {
				requireGrantedPermission("fullscreen");
				return isShellFullscreen();
			},
		},
		native: {
			async launch(spec) {
				await ensurePermission("native");
				if (spec.surfaces?.length) await ensurePermission("surfaces");
				const status = await bridge.send<NativeStatusWire>("native.launch", nativeSpecToWire(app.id, spec));
				return nativeStatusFor(app.id, status);
			},
			async stop(options) {
				await ensurePermission("native");
				const status = await bridge.send<NativeStatusWire>("native.stop", {
					app_id: app.id,
					force: Boolean(options?.force),
				});
				return nativeStatusFor(app.id, status);
			},
			async status() {
				await ensurePermission("native");
				return nativeStatusFor(app.id, await bridge.send<NativeStatusWire>("native.status"));
			},
			async backupSaves() {
				await ensurePermission("native");
				const status = await bridge.send<NativeStatusWire>("native.saves.backup", { app_id: app.id });
				return nativeStatusFor(app.id, status);
			},
			on(event, handler) {
				requireGrantedPermission("native");
				const wanted = nativeEventStates[event];
				let last = "";
				const off = bridge.on<NativeStatusWire>("native.status", (data) => {
					if (!data || data.app_id !== app.id) return;
					const key = `${data.session_id}:${data.state}`;
					if (wanted === null) {
						handler(nativeStatusFor(app.id, data));
					} else if (data.state === wanted && key !== last) {
						last = key;
						handler(nativeStatusFor(app.id, data));
					}
				});
				disposables.add(off);
				return () => {
					disposables.delete(off);
					off();
				};
			},
		},
		library: {
			async publish(titles, options) {
				await ensurePermission("library");
				return bridge.send<LibraryTitle[]>("library.publish", {
					app_id: app.id,
					titles,
					replace: Boolean(options?.replace),
				});
			},
			async played(id, options) {
				await ensurePermission("library");
				return bridge.send<LibraryTitle>("library.played", {
					app_id: app.id,
					id,
					progress: options?.progress,
					resume: options?.resume,
				});
			},
			async list() {
				await ensurePermission("library");
				return (await bridge.send<LibraryTitle[] | null>("library.list", { app_id: app.id })) ?? [];
			},
			async remove(ids) {
				await ensurePermission("library");
				await bridge.send("library.remove", { app_id: app.id, ids });
			},
		},
		assets: Object.assign(
			async (kind: string) => {
				if (typeof kind !== "string" || !kind) throw new Error("YUI_ASSETS: a kind is required");
				await ensurePermission(`assets:${kind}`);
				return (await bridge.send<YuiAsset[] | null>("assets.list", { kind })) ?? [];
			},
			{
				url: (id: string) => webHost.assetUrl(id),
				async request(id: string) {
					if (typeof id !== "string" || !id) throw new Error("YUI_ASSETS: an asset id is required");
					const kinds = (app.permissions ?? [])
						.filter((permission) => permission.startsWith("assets:") && isPermissionGranted(app.id, permission))
						.map((permission) => permission.slice("assets:".length));
					if (!kinds.length) throw permissionError("assets:<kind>");
					return await bridge.send<YuiAsset>("assets.request", { id, kinds });
				},
				onChange(handler: () => void) {
					const granted = (app.permissions ?? []).some(
						(permission) => permission.startsWith("assets:") && isPermissionGranted(app.id, permission),
					);
					if (!granted) throw permissionError("assets:<kind>");
					const off = bridge.on("assets.changed", () => handler());
					disposables.add(off);
					return () => {
						disposables.delete(off);
						off();
					};
				},
			},
		),
		controllers: controllers.api,
		web: {
			origin: () => webHost.origin(),
			runtime: (name: string) => webHost.runtime(name),
		},
		embeds: {
			post: (channel: string, data: unknown) => webHost.post(channel, data),
			on: (channel: string, handler: (data: any) => void) => {
				const off = webHost.on(channel, handler);
				disposables.add(off);
				return () => {
					disposables.delete(off);
					off();
				};
			},
		},
		saves: webHost.saves,
		...(profiles ? { profiles: profiles.api } : {}),
		virtualPads: {
			attach: (player, options) =>
				controllersHost.virtualPads("attach", [typeof player === "string" ? player : player.id, options]) as any,
			detach: async (player) => {
				await controllersHost.virtualPads("detach", [typeof player === "string" ? player : player.id]);
			},
			list: () => controllersHost.virtualPads("list", []) as any,
			systemPad: () => controllersHost.virtualPads("systemPad", []) as any,
			press: async (button, action) => {
				await controllersHost.virtualPads("press", [button, action ?? "tap"]);
			},
		},
		surfaces: surfacesHost.api,
		sessions: sessionsHost.api,
		wakeLock: {
			request: (reason) => wakeLocks.request(reason),
		},
		stats: {
			set: (enabled) => setPerfStats(Boolean(enabled)),
			get: async () => get(perfStatsEnabled),
		},
		camera: cameraHost.api,
		launch: {
			item: getLaunchItem(app.id),
		},
		log: console,
		state: (initial) =>
			createState(initial, () => {
				scheduleRender();
				controllers.stateChanged();
			}),
		async toast(message) {
			console.info(`[${app.id}] ${message}`);
		},
		dispose() {
			for (const dispose of disposables) {
				dispose();
			}
			disposables.clear();
			eventHandlers.clear();
		},
	};
	registerControllersHost(ctx, controllersHost);
	registerSessionsHost(ctx, sessionsHost);
	if (profilesHost) registerProfilesHost(ctx, profilesHost);
	return ctx;
}
