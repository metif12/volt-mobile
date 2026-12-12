// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import encoding.base64
import os
import time
import x.json2

struct ImageRecoveryRequest {
	id        string
	chat_id   int
	file_id   int
	encrypted bool
}

fn (r ImageRecoveryRequest) path() string {
	return '/chats/${r.chat_id}/files/${r.file_id}/recovery/${r.id}'
}

// Supply local originals even when the conversation is closed.
fn watch_image_recoveries(gen int, c Crypto) {
	mut cr := c
	for app().session_gen == gen {
		cr.supply_image_recoveries(gen)
		time.sleep(20 * time.second)
	}
}

fn (mut c Crypto) supply_image_recoveries(gen int) {
	requests := c.api.get[[]ImageRecoveryRequest]('/image-recoveries') or { return }
	for request in requests {
		if app().session_gen != gen {
			return
		}
		c.supply_image_recovery(request) or { continue }
	}
}

fn (mut c Crypto) supply_image_recovery(request ImageRecoveryRequest) ! {
	voice := local_voice_path(c.user_id, request.chat_id, request.file_id)
	is_voice := os.is_file(voice)
	path := if is_voice {
		voice
	} else {
		find_local_image(images_dir(), request.chat_id, request.file_id) or { return }
	}
	if os.file_size(path) > (if is_voice { u64(voice_max_bytes) } else { u64(max_download_bytes) }) {
		return
	}
	mut bytes := os.read_bytes(path)!
	defer { unsafe { bytes.free() } }
	if (is_voice && voice_message_duration(bytes) == 0) || (!is_voice && sniff_image_mime(bytes) == '') {
		return
	}
	mut data := if request.encrypted {
		key, epoch := c.current_key(ChatItem{ id: request.chat_id, is_dm: true, can_call: true })!
		encrypt_file_data(bytes, key, epoch)!
	} else {
		mut encoded := base64.encode(bytes)
		plain := plain_file_prefix + encoded
		unsafe { encoded.free() }
		plain
	}
	defer { unsafe { data.free() } }
	mut body := json2.encode(FileDataResponse{ data: data })
	defer { unsafe { body.free() } }
	c.api.request('PUT', request.path(), body)!
}

fn recover_image(mut a App, chat_id int, file_id int) {
	key := image_key(chat_id, file_id)
	st := a.images[key] or { return }
	if st.status != .removed || st.recovering {
		return
	}
	a.images[key] = ImageState{ status: .removed, recovering: true }
	gen := a.session_gen
	c := a.crypto()
	info := FileInfo{ id: file_id, is_image: true }
	spawn fn [gen, c, chat_id, info] () {
		mut cr := c
		res := cr.receive_image_recovery(gen, chat_id, info) or {
			ImageResult{
				status: .removed
				error:  if err.code() == 410 {
					'No copy received. Try again.'
				} else {
					'Could not download the image. Try again.'
				}
			}
		}
		post(gen, fn [chat_id, info, res] (mut a App) {
			image_loaded(mut a, ImageJob{ chat_id: chat_id, info: info }, res)
		})
	}()
}

fn (mut c Crypto) receive_image_recovery(gen int, chat_id int, info FileInfo) !ImageResult {
	mut data := c.receive_file_recovery(gen, chat_id, info.id, 5 * 60 * 1000)!
	defer { unsafe { data.free() } }
	dir := images_dir()
	res := c.save_downloaded_image(dir, chat_id, info, data, true)
	if res.status != .ready {
		return error(res.error)
	}
	mark_image_acked(dir, chat_id, info.id)
	return res
}

// receive_file_recovery asks the other participants' devices for an erased
// file and returns its data in the server's file format.
fn (mut c Crypto) receive_file_recovery(gen int, chat_id int, file_id int, timeout_ms i64) !string {
	mut nonce := random_bytes(16)
	id := nonce.hex()
	unsafe { nonce.free() }
	path := ImageRecoveryRequest{ id: id, chat_id: chat_id, file_id: file_id }.path()
	c.api.request('POST', path, '{}')!
	defer { spawn finish_image_recovery(c.api, path) }
	deadline := now_ms() + timeout_ms
	for app().session_gen == gen && now_ms() < deadline {
		data := c.api.download_file_data(path) or {
			if err.code() > 0 && err.code() < 500 {
				return err
			}
			time.sleep(3 * time.second)
			continue
		}
		if data != '' {
			return data
		}
		time.sleep(3 * time.second)
	}
	return error_with_code('file request expired', 410)
}

fn finish_image_recovery(api Api, path string) {
	for _ in 0 .. 3 {
		api.request('DELETE', path, '') or {
			time.sleep(3 * time.second)
			continue
		}
		return
	}
}
