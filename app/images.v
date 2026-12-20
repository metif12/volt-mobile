// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import os
import rand
import time
import ui

// Images in conversations: fetching and decrypting them into local copies,
// acknowledging ephemeral ones, and sending pasted or picked images.

const max_image_workers = 3
const ack_retry_ms = 30_000

enum ImageStatus {
	loading
	ready
	removed // erased from the server and never stored here
	failed
}

struct ImageState {
	status     ImageStatus
	path       string // the local copy, once ready
	error      string
	acked      bool
	acking     bool
	recovering bool
	// After a failed acknowledgement, when to try again (ms).
	ack_after i64
}

struct ImageJob {
	chat_id int
	info    FileInfo
}

// ImageResult is what a worker found for one image.
struct ImageResult {
	status ImageStatus
	path   string
	error  string
	acked  bool
	width  int
	height int
}

fn image_key(chat_id int, file_id int) string {
	return '${chat_id}:${file_id}'
}

fn now_ms() i64 {
	return time.now().unix_milli()
}

// image_state returns what an image message shows, queueing its download the
// first time it is drawn.
fn image_state(mut a App, chat_id int, info FileInfo) ImageState {
	key := image_key(chat_id, info.id)
	if st := a.images[key] {
		$if android {
			// Android can clear the derived preview from its cache.
			if st.status != .ready || os.is_file(st.path) {
				return st
			}
		} $else {
			return st
		}
	}
	st := ImageState{
		status: .loading
	}
	a.images[key] = st
	a.image_queue << ImageJob{
		chat_id: chat_id
		info:    info
	}
	pump_images(mut a)
	return st
}

// retry_image forgets a failed image so its next build queues it again.
fn retry_image(mut a App, chat_id int, file_id int) {
	key := image_key(chat_id, file_id)
	if st := a.images[key] {
		if st.status == .failed {
			a.images.delete(key)
		}
	}
}

// pump_images starts queued downloads, a few at a time.
fn pump_images(mut a App) {
	for a.image_workers < max_image_workers && a.image_queue.len > 0 {
		job := a.image_queue[0]
		a.image_queue.delete(0)
		a.image_workers++
		gen := a.session_gen
		c := a.crypto()
		spawn fn [gen, c, job] () {
			mut cr := c
			res := cr.load_image(job.chat_id, job.info)
			post(gen, fn [job, res] (mut a App) {
				a.image_workers--
				image_loaded(mut a, job, res)
				pump_images(mut a)
			})
		}()
	}
}

fn image_loaded(mut a App, job ImageJob, res ImageResult) {
	key := image_key(job.chat_id, job.info.id)
	was_removed := a.images[key].status == .removed
	a.images[key] = ImageState{
		status: res.status
		path:   res.path
		error:  res.error
		acked:  res.acked
	}
	// Reflow when a recovery button appears or the image dimensions change.
	has_dimensions := res.status == .ready && res.width > 0 && res.height > 0
	if !has_dimensions && was_removed == (res.status == .removed) {
		return
	}
	for i, m in a.msgs {
		if m.chat_id != job.chat_id || m.file.id != job.info.id {
			continue
		}
		dimensions_changed := has_dimensions && (m.file.width != res.width || m.file.height != res.height)
		if dimensions_changed {
			a.msgs[i] = MsgItem{
				...m
				file: FileInfo{
					...m.file
					width:  res.width
					height: res.height
				}
			}
		}
		if dimensions_changed || was_removed != (res.status == .removed) {
			a.transcript_layout.invalidate_from(i)
		}
	}
}

// Read a local attachment or download and save it on a worker.
fn (mut c Crypto) load_image(chat_id int, info FileInfo) ImageResult {
	video := info.is_video_message()
	dir := if video { videos_dir(c.user_id) } else { images_dir() }
	acked := is_image_acked(dir, chat_id, info.id)
	if video {
		path := os.join_path(dir, local_image_name(chat_id, info.id, video_mime))
		if os.is_file(path) {
			return c.video_result(dir, path, chat_id, info, acked)
		}
	} else if path := find_local_image(dir, chat_id, info.id) {
		return image_result(path, acked)
	}
	mut envelope := c.api.download_file(chat_id, info.id) or {
		if err.code() == 410 {
			return ImageResult{
				status: .removed
			}
		}
		return ImageResult{
			status: .failed
			error:  err.msg()
		}
	}
	defer {
		unsafe { envelope.free() }
	}
	return c.save_downloaded_image(dir, chat_id, info, envelope, acked)
}

fn (mut c Crypto) save_downloaded_image(dir string, chat_id int, info FileInfo, envelope string, acked bool) ImageResult {
	video := info.is_video_message()
	mut bytes := c.decode_chat_file(chat_id, envelope) or {
		return ImageResult{
			status: .failed
			error:  err.msg()
		}
	}
	defer {
		unsafe { bytes.free() }
	}
	if bytes.len > (if video { max_video_bytes } else { max_download_bytes }) {
		return ImageResult{
			status: .failed
			error:  'attachment is too large'
		}
	}
	mime := if video && is_mp4(bytes) {
		video_mime
	} else if !video {
		sniff_image_mime(bytes)
	} else {
		''
	}
	if mime == '' {
		return ImageResult{
			status: .failed
			error:  'unsupported attachment'
		}
	}
	path := os.join_path(dir, local_image_name(chat_id, info.id, mime))
	write_private_file(path, bytes) or {
		return ImageResult{
			status: .failed
			error:  'could not save attachment'
		}
	}
	if video {
		return c.video_result(dir, path, chat_id, info, acked)
	}
	return image_result(path, acked)
}

fn (c &Crypto) video_result(dir string, path string, chat_id int, info FileInfo, acked bool) ImageResult {
	mut confirmed := acked
	if info.ephemeral && !confirmed {
		// Confirm within the download worker as soon as the local write finishes.
		confirmed = c.api.confirm_local_media(dir, chat_id, info.id)
	}
	return ImageResult{ status: .ready, path: path, acked: confirmed }
}

fn (api Api) confirm_local_media(dir string, chat_id int, file_id int) bool {
	api.file_seen(chat_id, file_id) or { return false }
	mark_image_acked(dir, chat_id, file_id)
	return true
}

fn image_result(path string, acked bool) ImageResult {
	preview := chat_image_preview(path) or {
		return ImageResult{
			status: .failed
			error:  err.msg()
		}
	}
	size := ui.image_natural_size(path) or { ui.ImageSize{} }
	return ImageResult{
		status: .ready
		path:   preview
		acked:  acked
		width:  int(size.width)
		height: int(size.height)
	}
}

// ack_image tells the server, once, that this device keeps an ephemeral
// image it has shown. Only an unreachable server is worth trying again.
fn ack_image(mut a App, chat_id int, file_id int) {
	ack_local_media(mut a, chat_id, file_id, images_dir())
}

fn ack_local_media(mut a App, chat_id int, file_id int, dir string) {
	key := image_key(chat_id, file_id)
	st := a.images[key] or { return }
	if st.status != .ready || st.acked || st.acking || now_ms() < st.ack_after {
		return
	}
	a.images[key] = ImageState{
		...st
		acking: true
	}
	gen := a.session_gen
	api := a.api
	spawn fn [gen, api, chat_id, file_id, key, dir] () {
		done := api.confirm_local_media(dir, chat_id, file_id)
		post(gen, fn [key, done] (mut a App) {
			st := a.images[key] or { return }
			a.images[key] = ImageState{
				...st
				acking:    false
				acked:     done
				ack_after: if done { i64(0) } else { now_ms() + ack_retry_ms }
			}
		})
	}()
}

// ── Sending ───────────────────────────────────────────────────────

struct PhotoPick {
	circle      bool
	thread_id   int
	request     int
	chat_id     int
	session_gen int
	wallpaper   bool
	// The picker returns a document rather than a photo or video.
	document bool
	// The sticker pack an image is picked for.
	sticker_pack int
}

struct PendingImage {
	bytes        []u8
	manifest     FileManifest
	preview_path string
}

fn pick_photo(mut a App) {
	if a.stickers.open || a.screen != .chat || a.chat.id == 0 || a.photo_pick.request != 0 || a.pending_image.bytes.len > 0 {
		return
	}
	volt_dismiss_keyboard()
	request := platform_pick_photo(0)
	if request == 0 {
		a.status = 'Could not open the media picker'
		return
	}
	a.status = ''
	a.photo_pick = PhotoPick{
		request:     request
		chat_id:     a.chat.id
		session_gen: a.session_gen
	}
}

fn finish_photo_pick(mut a App, photo PhotoResult) {
	mut transferred := false
	defer {
		$if ios {
			if !transferred && photo.bytes.len > 0 {
				unsafe { photo.bytes.free() }
			}
		}
	}
	pick := a.photo_pick
	if pick.request == 0 || pick.request != photo.request {
		return
	}
	a.photo_pick = PhotoPick{}
	if pick.session_gen != a.session_gen {
		return
	}
	if pick.wallpaper {
		finish_wallpaper_pick(mut a, photo)
		return
	}
	if pick.sticker_pack > 0 {
		finish_sticker_pick(mut a, pick.sticker_pack, photo)
		return
	}
	if a.screen != .chat || pick.chat_id != a.chat.id {
		return
	}
	if photo.problem != '' {
		a.status = photo.problem
	} else if pick.document {
		transferred = finish_document_pick(mut a, photo)
	} else if pick.circle {
		if photo.bytes.len == 0 || a.chat.thread_id != pick.thread_id || !thread_can_send(a) {
			return
		}
		manifest := circle_manifest(photo.bytes, photo.duration_ms, a.chat.private) or {
			a.status = 'Could not compress the video.'
			return
		}
		transferred = true
		a.pending_image = PendingImage{
			bytes:    photo.bytes
			manifest: manifest
		}
		send_image(mut a, false)
	} else if is_mp4(photo.bytes) {
		transferred = true
		choose_image_visibility(mut a, photo.bytes, video_mime, 0, 0, 'video', '')
	} else if sniff_image_mime(photo.bytes) == 'image/jpeg' {
		transferred = true
		choose_image_visibility(mut a, photo.bytes, 'image/jpeg', photo.width, photo.height, 'photo',
			'')
	} else if photo.bytes.len > 0 {
		a.status = 'Could not read the selected attachment'
	}
}

// clipboard_image reports, rechecking at most once a second, whether the
// clipboard holds an image the chat could paste.
fn clipboard_image(mut a App) bool {
	now := now_ms()
	if now - a.clip_checked >= 1000 {
		a.clip_checked = now
		a.clip_image = platform_clipboard_has_image()
	}
	return a.clip_image
}

// paste_image prepares the clipboard's image for the open chat.
fn paste_image(mut a App) {
	if a.chat.id == 0 || a.pending_image.bytes.len > 0 {
		return
	}
	dir := images_dir()
	os.mkdir_all(dir) or {}
	tmp := os.join_path(dir, 'paste-${rand.uuid_v4()}.tmp')
	saved := platform_save_clipboard_image(tmp)
	a.clip_checked = 0
	if !saved {
		os.rm(tmp) or {}
		a.status = 'There is no image on the clipboard'
		return
	}
	size := os.file_size(tmp)
	if size > max_image_bytes {
		os.rm(tmp) or {}
		a.status = 'Image is too large (the limit is 4 MB)'
		return
	}
	bytes := os.read_bytes(tmp) or { []u8{} }
	mime := sniff_image_mime(bytes)
	if mime == '' {
		os.rm(tmp) or {}
		a.status = 'The clipboard image is not PNG, JPEG, GIF or WebP'
		return
	}
	natural := ui.image_natural_size(tmp) or { ui.ImageSize{} }
	choose_image_visibility(mut a, bytes, mime, int(natural.width), int(natural.height), 'pasted-image',
		tmp)
}

fn choose_image_visibility(mut a App, bytes []u8, mime string, width int, height int, name string, preview_path string) {
	volt_dismiss_keyboard()
	discard_pending_image(mut a)
	a.pending_image = PendingImage{
		bytes:        bytes
		preview_path: preview_path
		manifest:     FileManifest{
			name:      '${name}.${mime_ext(mime)}'
			size:      bytes.len
			width:     width
			height:    height
			mime:      mime
			is_image:  mime != video_mime
			is_video:  mime == video_mime
			ephemeral: a.chat.private
		}
	}
}

fn discard_pending_image(mut a App) {
	if a.pending_image.preview_path != '' {
		os.rm(a.pending_image.preview_path) or {}
	}
	$if ios {
		if a.pending_image.bytes.len > 0 {
			unsafe { a.pending_image.bytes.free() }
		}
	}
	a.pending_image = PendingImage{}
}

fn send_image(mut a App, blurred bool) {
	if a.screen != .chat || a.pending_image.bytes.len == 0 {
		return
	}
	pending := a.pending_image
	a.pending_image = PendingImage{}
	if pending.preview_path != '' {
		os.rm(pending.preview_path) or {}
	}
	a.sending++
	a.status = ''
	gen := a.session_gen
	c := a.crypto()
	chat := a.chat
	reply_to_id := a.reply_to_id
	reply_scope := a.reply_scope
	a.reply_to_id = 0
	manifest := FileManifest{
		...pending.manifest
		blurred: blurred
	}
	client_id := rand.uuid_v4()
	bytes := pending.bytes
	spawn fn [gen, c, chat, bytes, manifest, client_id, reply_to_id, reply_scope] () {
		defer {
			$if ios {
				unsafe { bytes.free() }
			}
		}
		mut cr := c
		msg := cr.send_media(chat, bytes, manifest, client_id, reply_to_id) or {
			reason := err.msg()
			notice := if manifest.is_video {
				'Video not sent: {reason}'
			} else if manifest.is_image {
				'Image not sent: {reason}'
			} else {
				'File not sent: {reason}'
			}
			post(gen, fn [reason, reply_to_id, reply_scope, notice] (mut a App) {
				a.sending--
				if reply_to_id > 0 && a.reply_scope == reply_scope && a.reply_to_id == 0 {
					source := reply_source(a, reply_to_id)
					if source.user != '' && !source.is_deleted {
						a.reply_to_id = reply_to_id
					}
				}
				a.status = tr(notice).replace('{reason}', error_text(reason))
			})
			return
		}
		post(gen, fn [msg] (mut a App) {
			a.sending--
			// The local copy goes through the same preview worker as a download.
			add_live_message(mut a, msg)
		})
	}()
}

// Keep the upload type internally, but omit media flags on hidden attachments
// so older clients cannot display them without a reveal action.
fn media_message_text(manifest FileManifest, file_id int) string {
	return file_message_text(FileManifest{
		...manifest
		id:       file_id
		is_video: manifest.is_video && !manifest.blurred
		is_image: manifest.is_image && !manifest.blurred
	})
}

// The uploader counts as having a copy. Persist it before posting the message.
fn (mut c Crypto) send_media(chat ChatItem, bytes []u8, manifest FileManifest, client_id string, reply_to_id int) !MsgItem {
	if manifest.is_video && bytes.len > max_video_bytes {
		return error('The compressed video exceeds 20 MiB.')
	}
	kind := if manifest.is_video && bytes.len > max_image_bytes {
		FileUploadKind.video
	} else {
		FileUploadKind.attachment
	}
	file_id := c.upload_chat_file(chat, bytes, manifest.ephemeral, kind)!
	// Documents re-download on demand; only media keeps a local copy.
	if manifest.is_image || manifest.is_video {
		dir := if manifest.is_video { videos_dir(c.user_id) } else { images_dir() }
		write_private_file(os.join_path(dir, local_image_name(chat.id, file_id, manifest.mime)),
			bytes) or { return error('could not keep a local copy: ${err.msg()}') }
		if manifest.ephemeral {
			mark_image_acked(dir, chat.id, file_id)
		}
	}
	text := media_message_text(manifest, file_id)
	bridge_text := if manifest.is_video {
		'[Video]'
	} else if manifest.is_image {
		'[Image]'
	} else {
		'[File]'
	}
	return c.send_with_bridge_text(chat, text, bridge_text, client_id, reply_to_id)
}
