import { beforeEach, expect, test } from "bun:test";
import { requestAppPermission, type PermissionRequest } from "./permissions";
import type { YuiSimpleApp } from "./types";

const prompts: PermissionRequest[] = [];
const store = new Map<string, string>();
(globalThis as any).localStorage = {
	getItem: (k: string) => store.get(k) ?? null,
	setItem: (k: string, v: string) => void store.set(k, v),
	removeItem: (k: string) => void store.delete(k),
};
(globalThis as any).window = {
	dispatchEvent: (event: CustomEvent<PermissionRequest>) => {
		if (event.type === "yui:permission-request") prompts.push(event.detail);
		return true;
	},
};
(globalThis as any).CustomEvent ??= class<T> {
	constructor(
		public type: string,
		init: { detail: T },
	) {
		(this as any).detail = init.detail;
	}
};

const app = { id: "dev.test.app", name: "Test", permissions: ["controllers", "sessions", "library"] } as unknown as YuiSimpleApp;
const flush = () => new Promise((resolve) => setTimeout(resolve, 0));

beforeEach(() => {
	prompts.length = 0;
	store.clear();
});

test("a request made while a prompt is open waits for it, so neither hangs", async () => {
	// An app starting up and a saved session coming back ask at the same moment.
	const controllers = requestAppPermission(app, "controllers");
	const sessions = requestAppPermission(app, "sessions");
	await flush();
	expect(prompts).toHaveLength(1);

	prompts[0].resolveAll(true);
	expect(await controllers).toBe(true);
	expect(await sessions).toBe(true);
	expect(prompts).toHaveLength(1);
});

test("after a single answer, the waiting request gets its own prompt", async () => {
	const controllers = requestAppPermission(app, "controllers");
	const sessions = requestAppPermission(app, "sessions");
	await flush();
	prompts[0].resolve(false);
	expect(await controllers).toBe(false);
	await flush();
	expect(prompts).toHaveLength(2);
	expect(prompts[1].permission).toBe("sessions");
	prompts[1].resolve(true);
	expect(await sessions).toBe(true);
});
