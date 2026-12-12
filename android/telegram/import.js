// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

const FORMATS = new Set(["mp3", "m4a", "aac", "flac", "ogg", "opus", "wav", "amr", "webm"]);
const MIME_FORMATS = new Map([
	["audio/mpeg", "mp3"], ["audio/mp3", "mp3"], ["audio/x-mpeg", "mp3"],
	["audio/x-mp3", "mp3"], ["audio/mp4", "m4a"],
	["audio/aac", "aac"], ["audio/x-m4a", "m4a"], ["audio/flac", "flac"],
	["audio/x-flac", "flac"], ["audio/ogg", "ogg"], ["audio/opus", "opus"],
	["audio/wav", "wav"], ["audio/x-wav", "wav"], ["audio/amr", "amr"], ["audio/webm", "webm"],
]);

// A channel can post an audio track as music or as a generic document.
export function musicFormat(media) {
	if (media?.type !== "audio" && media?.type !== "document") return null;
	const name = media.fileName || "";
	const mime = (media.mimeType || "").toLowerCase();
	const extension = name.split(".").pop().toLowerCase();
	if (MIME_FORMATS.has(mime)) return MIME_FORMATS.get(mime);
	if (mime.startsWith("video/")) return media.type === "audio" ? "" : null;
	if (name.includes(".") && FORMATS.has(extension) && extension !== "webm") return extension;
	return media.type === "audio" || mime.startsWith("audio/") ? "" : null;
}

export function channelReference(input) {
	const username = input.trim().match(/^@?([a-z\d_]{1,32})$/i);
	if (username) return username[1];
	const link = input.trim().match(/^(?:https?:\/\/)?(?:t\.me|telegram\.me)\/(?:s\/)?([^?#]+)(?:[?#].*)?$/i);
	if (!link) return "";
	const path = link[1].replace(/\/+$/, "");
	if (/^(?:\+|joinchat\/)[\w-]+$/.test(path)) return "https://t.me/" + path;
	const privateLink = path.match(/^c\/([1-9]\d{0,11})(?:\/\d+)?$/);
	if (privateLink) return Number("-100" + privateLink[1]);
	const publicLink = path.match(/^([a-z\d_]{1,32})(?:\/\d+)?$/i);
	return publicLink ? publicLink[1] : "";
}

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

export async function importChannel({ messages, download, bridge, signal, progress }) {
	const counts = { imported: 0, duplicate: 0, unsupported: 0, protected: 0, failed: 0 };
	for await (const message of messages) {
		if (signal.aborted) break;
		const media = message.media;
		const format = musicFormat(media);
		if (format === null) continue;
		const size = Number(media.fileSize);
		let result = !format || !Number.isSafeInteger(size) || size <= 0 ? "unsupported" : "";
		if (message.isContentProtected) result = "protected";
		const name = media.fileName || (media.title ? media.title + "." + format : "");
		if (!result) result = bridge.begin(media.raw.id.toString(), format, name, media.title || "", media.performer || "", size);
		if (result === "ready") {
			try {
				progress(counts, media.title || media.fileName || "");
				for await (const part of download(media, signal)) {
					for (let offset = 0; offset < part.length; offset += 128 * 1024) {
						const bytes = part.subarray(offset, offset + 128 * 1024);
						let binary = "";
						for (let start = 0; start < bytes.length; start += 8192) {
							binary += String.fromCharCode(...bytes.subarray(start, start + 8192));
						}
						if (signal.aborted || !bridge.write(btoa(binary))) throw new Error("write");
					}
				}
				if (signal.aborted || !bridge.offer()) throw new Error("offer");
				const until = Date.now() + 60000;
				while (!(result = bridge.consumeResult()) && Date.now() < until) await sleep(120);
				if (!result) throw new Error("result");
			} catch {
				bridge.abort();
				if (signal.aborted) break;
				result = "failed";
			}
		}
		counts[Object.prototype.hasOwnProperty.call(counts, result) ? result : "failed"]++;
		progress(counts, "");
	}
	return counts;
}
