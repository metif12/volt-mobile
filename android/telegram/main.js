// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

import { BaseTelegramClient, MemoryStorage, WebCryptoProvider } from "@mtcute/web";
import { start, getHistory, iterDialogs, getChat, downloadAsIterable, logOut } from "@mtcute/web/methods.js";
import wasm from "./node_modules/@mtcute/wasm/mtcute.wasm";
import { channelReference, importChannel } from "./import.js";
import { translations } from "./translations.js";

const bridge = window.VoltMusic;
const { apiId, apiHash } = JSON.parse(bridge.configuration());
const language = bridge.language();
const locale = translations[language] || translations.en;
const text = (key) => locale[key] || translations.en[key];
document.documentElement.lang = language;
for (const element of document.querySelectorAll("[data-text]")) element.textContent = text(element.dataset.text);

const field = (id) => document.getElementById(id);
const status = (message) => { field("status").textContent = message; };
const authorization = field("authorization");
const signIn = field("sign-in");
const challenge = field("challenge");
const channels = field("channels");
const selector = field("channel");
const link = field("link");
const submit = channels.querySelector("button[type=submit]");
const stop = field("stop");
const summary = field("summary");
const savedChannels = new Map();
let client;
let authorized = false;
let closing = false;
let importAbort;
let pendingAnswer;

function askForAnswer(isPassword) {
	authorization.hidden = true;
	challenge.hidden = false;
	field("challenge-label").textContent = text(isPassword ? "password" : "code");
	const answer = field("answer");
	answer.type = isPassword ? "password" : "text";
	answer.inputMode = isPassword ? "text" : "numeric";
	answer.value = "";
	answer.focus();
	return new Promise((resolve) => { pendingAnswer = resolve; });
}
challenge.addEventListener("submit", (event) => {
	event.preventDefault();
	if (!pendingAnswer) return;
	const value = field("answer").value;
	field("answer").value = "";
	const done = pendingAnswer;
	pendingAnswer = null;
	challenge.hidden = true;
	status(text("connecting"));
	done(value);
});

signIn.addEventListener("submit", async (event) => {
	event.preventDefault();
	if (client || closing) return;
	const phone = field("phone").value.trim();
	authorization.hidden = true;
	status(text("connecting"));
	try {
		client = new BaseTelegramClient({
			apiId, apiHash, storage: new MemoryStorage(), logLevel: 0,
			crypto: new WebCryptoProvider({ wasmInput: new WebAssembly.Module(wasm) }),
			initConnectionOptions: { deviceModel: "Volt for Android", langCode: language },
		});
		await start(client, {
			phone,
			code: () => askForAnswer(false),
			password: () => askForAnswer(true),
			invalidCodeCallback: (type) => status(text(type === "code" ? "invalidCode" : "invalidPassword")),
			codeSentCallback: (code) => {
				if (code.type === "email_required") throw new Error("email_required");
				status(text(code.type === "email" ? "emailCodeSent" : "codeSent"));
			},
		});
		if (closing) return;
		authorized = true;
		field("phone").value = "";
		status("");
		channels.hidden = false;
		void loadChannels(client);
	} catch (error) {
		if (closing) return;
		if (client) await client.destroy().catch(() => {});
		client = null;
		challenge.hidden = true;
		authorization.hidden = false;
		if (error.message === "email_required") status(text("emailRequired"));
		else if (error.text === "API_ID_INVALID" || error.text === "API_ID_PUBLISHED_FLOOD") status(text("appSignInUnavailable"));
		else status(text("signInFailed"));
	}
});

async function loadChannels(current) {
	try {
		for await (const dialog of iterDialogs(current, { archived: "keep" })) {
			if (closing) return;
			const peer = dialog.peer;
			if (peer.chatType !== "channel" || savedChannels.has(peer.id)) continue;
			savedChannels.set(peer.id, peer);
			selector.add(new Option(peer.title, String(peer.id)));
		}
	} catch {
		// The channel link field remains available if the dialog list fails.
	}
}

const updateCounts = (counts) => {
	summary.hidden = false;
	summary.textContent = text("counts").replace("{imported}", counts.imported)
		.replace("{duplicate}", counts.duplicate).replace("{skipped}", counts.unsupported + counts.protected)
		.replace("{failed}", counts.failed);
};

async function* channelHistory(peer, signal) {
	let offset;
	while (!signal.aborted) {
		const page = await getHistory(client, peer, { offset });
		yield* page;
		if (!page.next || signal.aborted) return;
		offset = page.next;
		// A channel with few tracks can otherwise page through history at RPC speed.
		await new Promise((resolve) => setTimeout(resolve, 1000));
	}
}

channels.addEventListener("submit", async (event) => {
	event.preventDefault();
	if (!authorized || importAbort || closing) return;
	const reference = link.value.trim() ? channelReference(link.value) : Number(selector.value);
	if (!reference) {
		status(text("chooseChannel"));
		return;
	}
	const selected = savedChannels.get(reference);
	const active = new AbortController();
	importAbort = active;
	summary.hidden = true;
	submit.disabled = selector.disabled = link.disabled = true;
	stop.hidden = false;
	stop.disabled = false;
	status(text("loadingChannel"));
	try {
		const chat = await getChat(client, selected ? selected.inputPeer : reference);
		if (active.signal.aborted) {
			status(text("stopped"));
			return;
		}
		if (chat.chatType !== "channel") {
			status(text("notChannel"));
			return;
		}
		if (chat.hasContentProtection) {
			status(text("protectedChannel"));
			return;
		}
		status(text("scanning"));
		const counts = await importChannel({
			messages: channelHistory(chat.inputPeer, active.signal),
			download: (media, signal) => downloadAsIterable(client, media, { abortSignal: signal, stallTimeout: 30000 }),
			bridge, signal: active.signal,
			progress: (counts, name) => {
				updateCounts(counts);
				status(name ? text("downloading").replace("{track}", name) : text("scanning"));
			},
		});
		updateCounts(counts);
		status(text(active.signal.aborted ? "stopped" : "finished"));
	} catch {
		status(text(active.signal.aborted ? "stopped" : "importFailed"));
	} finally {
		importAbort = null;
		submit.disabled = selector.disabled = link.disabled = false;
		stop.hidden = true;
	}
});

stop.addEventListener("click", () => {
	stop.disabled = true;
	status(text("stopped"));
	importAbort?.abort();
});
field("close").addEventListener("click", async () => {
	if (closing) return;
	closing = true;
	importAbort?.abort();
	bridge.abort();
	if (authorized) {
		await Promise.race([logOut(client).catch(() => {}), new Promise((resolve) => setTimeout(resolve, 1500))]);
	}
	bridge.close();
});
