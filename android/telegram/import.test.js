// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

import assert from "node:assert/strict";
import test from "node:test";
import { channelReference, importChannel, musicFormat } from "./import.js";

test("recognizes public links, private channel links and joined invite links", () => {
	assert.equal(channelReference("@ambient"), "ambient");
	assert.equal(channelReference("https://t.me/s/ambient/123?single"), "ambient");
	assert.equal(channelReference("https://t.me/c/1234567890/24"), -1001234567890);
	assert.equal(channelReference("https://t.me/+A-b_C"), "https://t.me/+A-b_C");
	assert.equal(channelReference("https://t.me.example.com/ambient"), "");
	assert.equal(channelReference("https://t.me/ambient/comments/25"), "");
});

test("accepts music documents and excludes voice notes and videos", () => {
	assert.equal(musicFormat({ type: "audio", fileName: "track", mimeType: "audio/mp4" }), "m4a");
	assert.equal(musicFormat({ type: "document", fileName: "track.MP3", mimeType: "application/octet-stream" }), "mp3");
	assert.equal(musicFormat({ type: "voice", fileName: "note.ogg", mimeType: "audio/ogg" }), null);
	assert.equal(musicFormat({ type: "document", fileName: "video.webm", mimeType: "video/webm" }), null);
});

test("imports through multiple history pages and skips duplicate or protected tracks", async () => {
	const media = (id) => ({
		type: "audio", mimeType: "audio/mpeg", fileName: `track ${id}.mp3`, fileSize: 4, raw: { id },
	});
	const messages = async function* () {
		yield { media: media(1) };
		yield { media: media(2), isContentProtected: true };
		yield { media: { type: "document", fileName: "cover.jpg" } };
		yield { media: media(1) };
		yield { media: media(3) };
	};
	const seen = new Set();
	const saved = [];
	let current;
	let written;
	const bridge = {
		begin(id) {
			if (seen.has(id)) return "duplicate";
			current = id;
			written = [];
			return "ready";
		},
		write(part) {
			written.push(...Buffer.from(part, "base64"));
			return true;
		},
		offer() {
			assert.deepEqual(written, [4, 3, 2, 1]);
			saved.push(current);
			seen.add(current);
			return true;
		},
		consumeResult: () => "imported",
		abort: () => assert.fail("an import was unexpectedly aborted"),
	};
	const download = async function* ({ raw }) {
		assert.notEqual(raw.id, 2);
		yield Uint8Array.of(4, 3);
		yield Uint8Array.of(2, 1);
	};
	const counts = await importChannel({
		messages: messages(), download, bridge, signal: new AbortController().signal, progress: () => {},
	});
	assert.deepEqual(saved, ["1", "3"]);
	assert.deepEqual(counts, { imported: 2, duplicate: 1, protected: 1, unsupported: 0, failed: 0 });
});

test("a cancelled track's partial download is discarded", async () => {
	const controller = new AbortController();
	let aborted = false;
	const messages = [{ media: { type: "audio", mimeType: "audio/mpeg", fileSize: 1, raw: { id: 7 } } }];
	const download = async function* () {
		controller.abort();
		yield Uint8Array.of(8);
	};
	const bridge = {
		begin: () => "ready",
		write: () => assert.fail("a cancelled track cannot be written"),
		offer: () => assert.fail("a cancelled track cannot be saved"),
		abort: () => { aborted = true; },
	};
	const counts = await importChannel({ messages, download, bridge, signal: controller.signal, progress: () => {} });
	assert.equal(aborted, true);
	assert.equal(counts.imported, 0);
});
