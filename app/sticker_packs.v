// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import encoding.base64
import math
import os
import rand
import time
import x.json2
import ui

// Custom sticker packs, shared with the web client (`sticker_packs.v` on the
// server). A message carries a pack sticker as `<s:name:id>`, so encrypted
// DMs work: the server only serves the image for an id.
const sticker_upload_limit = 512 * 1024 // The server's sticker_image_limit.
const sticker_image_workers = 3
const sticker_name_max = 32
const sticker_pack_name_max = 64
const sticker_pack_sticker_limit = 120
const sticker_link_field = 'sticker_pack_link'
const sticker_name_field = 'sticker_pack_name'
const sticker_telegram_field = 'sticker_telegram_link'
const sticker_shortcode_field = 'sticker_shortcode'
const sticker_manager_cell = 76.0
const sticker_manager_size = 60.0

struct ApiSticker {
	id   int
	name string
}

struct ApiStickerPack {
mut:
	id           int
	name         string
	creator_id   int
	creator      string
	is_owner     bool
	is_installed bool
	stickers     []ApiSticker
}

struct StickerImage {
	path     string
	size     ui.ImageSize
	missing  bool // The sticker was deleted; messages show its shortcode.
	loading  bool
	retry_at i64
}

// A picked image waiting for its shortcode before upload.
struct StickerUpload {
mut:
	pack_id int
	data    []u8
	path    string
	busy    bool
	error   string
}

// A pending deletion: a sticker, or the whole pack when sticker_id is 0.
struct StickerConfirm {
	pack_id    int
	sticker_id int
	text       string
}

struct StickerPacks {
mut:
	installed []ApiStickerPack
	loaded    bool
	loading   bool
	// The manager overlay and a pack opened from a link or a message.
	open      bool
	shared    ApiStickerPack
	importing bool
	busy      bool
	error     string
	notice    string
	upload    StickerUpload
	confirm   StickerConfirm
	images    map[int]StickerImage
	queue     []int
	workers   int
}

struct StickerPackNameRequest {
	name string
}

struct StickerUploadRequest {
	name string
	data string
}

// ── API ───────────────────────────────────────────────────────────

fn (api Api) sticker_packs() ![]ApiStickerPack {
	return api.get[[]ApiStickerPack]('/sticker_packs')
}

fn (api Api) sticker_pack(pack_id int) !ApiStickerPack {
	return api.get[ApiStickerPack]('/sticker_packs/${pack_id}')
}

fn (api Api) sticker_pack_of_sticker(sticker_id int) !ApiStickerPack {
	return api.get[ApiStickerPack]('/stickers/${sticker_id}/pack')
}

fn (api Api) find_sticker_pack(pack_id int, sticker_id int) !ApiStickerPack {
	return if pack_id > 0 {
		api.sticker_pack(pack_id)!
	} else {
		api.sticker_pack_of_sticker(sticker_id)!
	}
}

fn (api Api) create_sticker_pack(name string) !ApiStickerPack {
	return api.post[ApiStickerPack]('/sticker_packs', json2.encode(StickerPackNameRequest{ name: name }))
}

// The server copies a Telegram sticker set into a new pack.
fn (api Api) import_telegram_sticker_set(link string) !ApiStickerPack {
	return api.post[ApiStickerPack]('/sticker_packs/import_telegram', json2.encode({
		'link': link
	}))
}

fn (api Api) install_sticker_pack(pack_id int) !ApiStickerPack {
	return api.post[ApiStickerPack]('/sticker_packs/${pack_id}/install', '')
}

fn (api Api) uninstall_sticker_pack(pack_id int) ! {
	api.request('DELETE', '/sticker_packs/${pack_id}/install', '')!
}

fn (api Api) delete_sticker_pack(pack_id int) ! {
	api.request('DELETE', '/sticker_packs/${pack_id}', '')!
}

fn (api Api) add_sticker(pack_id int, name string, data []u8) !ApiSticker {
	return api.post[ApiSticker]('/sticker_packs/${pack_id}/stickers', json2.encode(StickerUploadRequest{
		name: name
		data: base64.encode(data)
	}))
}

fn (api Api) delete_sticker(pack_id int, sticker_id int) ! {
	api.request('DELETE', '/sticker_packs/${pack_id}/stickers/${sticker_id}', '')!
}

// A sticker_id of 0 deletes the whole pack.
fn (api Api) delete_sticker_or_pack(pack_id int, sticker_id int) ! {
	if sticker_id > 0 {
		api.delete_sticker(pack_id, sticker_id)!
	} else {
		api.delete_sticker_pack(pack_id)!
	}
}

// ── Message text ──────────────────────────────────────────────────

struct StickerToken {
	name string
	id   int
	end  int // Rune index after `>`.
}

fn sticker_name_rune(r rune) bool {
	return (r >= `a` && r <= `z`) || (r >= `A` && r <= `Z`) || (r >= `0` && r <= `9`) || r in [
		`_`,
		`-`,
	]
}

// message_sticker_token parses `<s:name:123>` starting at `start`.
fn message_sticker_token(text []rune, start int) ?StickerToken {
	if start + 3 >= text.len || text[start] != `<` || text[start + 1] != `s` || text[start + 2] != `:` {
		return none
	}
	mut i := start + 3
	for i < text.len && sticker_name_rune(text[i]) {
		i++
	}
	name_len := i - start - 3
	if name_len < 1 || name_len > sticker_name_max || i >= text.len || text[i] != `:` {
		return none
	}
	name := text[start + 3..i].string()
	i++
	digits := i
	for i < text.len && text[i] >= `0` && text[i] <= `9` {
		i++
	}
	if i == digits || i - digits > 10 || i >= text.len || text[i] != `>` {
		return none
	}
	id := text[digits..i].string().int()
	if id <= 0 {
		return none
	}
	return StickerToken{
		name: name
		id:   id
		end:  i + 1
	}
}

// sticker_shortcodes turns sticker tokens into `:name:` for previews and
// notifications, where images cannot show.
fn sticker_shortcodes(text string) string {
	if !text.contains('<s:') {
		return text
	}
	runes := text.runes()
	mut out := []rune{cap: runes.len}
	mut i := 0
	for i < runes.len {
		if token := message_sticker_token(runes, i) {
			out << `:`
			out << token.name.runes()
			out << `:`
			i = token.end
			continue
		}
		out << runes[i]
		i++
	}
	return out.string()
}

// find_installed_sticker returns the first installed sticker with this
// shortcode. Built-in emotes take precedence, as on the web.
fn find_installed_sticker(packs []ApiStickerPack, emotes map[string]bool, name string) ?ApiSticker {
	if emotes[name] {
		return none
	}
	for pack in packs {
		for sticker in pack.stickers {
			if sticker.name == name {
				return sticker
			}
		}
	}
	return none
}

// expand_sticker_shortcodes turns typed `:name:` shortcodes of installed
// stickers into sticker tokens before a message is sent, like the web
// composer. Code spans keep their text.
fn expand_sticker_shortcodes(text string, packs []ApiStickerPack, emotes map[string]bool) string {
	if packs.len == 0 || !text.contains(':') {
		return text
	}
	runes := text.runes()
	codes := if `\`` in runes { message_code_ranges(runes) } else { []MessageCodeRange{} }
	mut out := []rune{cap: runes.len}
	mut i := 0
	mut next_code := 0
	for i < runes.len {
		r := runes[i]
		if next_code < codes.len && codes[next_code].start == i {
			end := codes[next_code].end
			out << runes[i..end]
			i = end
			next_code++
			continue
		}
		if r == `:` && (i == 0 || !(sticker_name_rune(runes[i - 1]) && runes[i - 1] != `-`)
			&& runes[i - 1] != `<`) {
			end := message_emote_end(runes, i)
			if end > 0 {
				name := runes[i + 1..end].string()
				if name.len >= 2 && name.len <= sticker_name_max {
					if sticker := find_installed_sticker(packs, emotes, name) {
						out << '<s:${name}:${sticker.id}>'.runes()
						i = end + 1
						continue
					}
				}
			}
		}
		out << r
		i++
	}
	return out.string()
}

// ── Images ────────────────────────────────────────────────────────

// Sticker images never change for an id, so copies are kept across sessions.
fn stickers_dir() string {
	return os.join_path(platform_data_dir(), 'stickers')
}

fn sticker_image_missing(id int) bool {
	return app().stickers.images[id].missing
}

// sticker_image returns the local copy of a sticker image, queueing its
// download when there is none yet.
fn sticker_image(id int) StickerImage {
	mut a := app()
	state := a.stickers.images[id]
	if state.path != '' || state.missing || state.loading || id <= 0 {
		return state
	}
	path := os.join_path(stickers_dir(), '${id}.img')
	if os.is_file(path) {
		if size := ui.image_natural_size(path) {
			ready := StickerImage{
				path: path
				size: size
			}
			a.stickers.images[id] = ready
			return ready
		}
	}
	if time.now().unix() < state.retry_at || a.api.token == '' {
		return state
	}
	a.stickers.images[id] = StickerImage{
		loading: true
	}
	a.stickers.queue << id
	return a.stickers.images[id]
}

fn pump_sticker_images(mut a App) {
	for a.stickers.workers < sticker_image_workers && a.stickers.queue.len > 0 {
		id := a.stickers.queue[0]
		a.stickers.queue.delete(0)
		a.stickers.workers++
		api := a.api
		gen := a.session_gen
		spawn fn [api, gen, id] () {
			mut missing := false
			result := api.load_sticker_image(id) or {
				missing = err.code() == 404
				StickerImage{}
			}
			post(-1, fn [gen, id, result, missing] (mut a App) {
				if a.session_gen != gen {
					return
				}
				a.stickers.workers--
				if result.path != '' {
					a.stickers.images[id] = result
				} else {
					a.stickers.images[id] = StickerImage{
						missing:  missing
						retry_at: time.now().unix() + 30
					}
				}
				// Stickers from deleted packs show their shortcode as text.
				if missing {
					a.transcript_layout.invalidate_from(0)
				}
			})
		}()
	}
}

fn (api Api) load_sticker_image(id int) !StickerImage {
	body := api.request('GET', '/stickers/${id}/image', '')!
	if body.len == 0 || body.len > sticker_upload_limit {
		return error('Invalid sticker')
	}
	dir := stickers_dir()
	os.mkdir_all(dir)!
	path := os.join_path(dir, '${id}.img')
	tmp := path + '.' + rand.uuid_v4()
	os.write_file(tmp, body) or {
		os.rm(tmp) or {}
		return err
	}
	size := ui.image_natural_size(tmp) or {
		os.rm(tmp) or {}
		return error('Invalid sticker')
	}
	os.mv(tmp, path) or {
		os.rm(tmp) or {}
		return err
	}
	return StickerImage{
		path: path
		size: size
	}
}

// sticker_view draws a sticker image fitted into frame, or a placeholder
// while it downloads.
fn sticker_view(id int, name string, frame ui.Rect) ui.Element {
	image := sticker_image(id)
	if image.path == '' {
		return ui.view('', frame, box(theme().input, 8), if image.missing {
			[
				label(':${name}:', ui.rect(0, 0, frame.width, frame.height), centered(theme().dim, 10,
					false)),
			]
		} else {
			[]ui.Element{}
		})
	}
	drawn := ui.image_fit_rect(.contain, frame.width, frame.height, image.size.width,
		image.size.height, 0.5, 0.5)
	return ui.Element{
		...ui.image('', image.path, ui.rect(frame.x + drawn.x, frame.y + drawn.y, drawn.width,
			drawn.height))
		accessibility_label: ':${name}:'
	}
}

// A sticker in a message opens its pack, where it can be added.
// The same sticker can appear in many messages, so key keeps element ids unique.
fn message_sticker_element(key string, id int, name string, frame ui.Rect) ui.Element {
	return ui.Element{
		...ui.button_view(key, frame, ui.BoxStyle{ transparent: true }, [
			sticker_view(id, name, ui.rect(0, 0, frame.width, frame.height)),
		])
		action_id:           'sticker_pack_of:${id}'
		accessibility_label: ':${name}:'
	}
}

// ── Packs ─────────────────────────────────────────────────────────

fn load_sticker_packs(mut a App) {
	if a.stickers.loading || a.api.token == '' {
		return
	}
	a.stickers.loading = true
	api := a.api
	gen := a.session_gen
	spawn fn [api, gen] () {
		packs := api.sticker_packs() or {
			post(gen, fn (mut a App) {
				a.stickers.loading = false
			})
			return
		}
		post(gen, fn [packs] (mut a App) {
			a.stickers.loading = false
			a.stickers.loaded = true
			a.stickers.installed = packs
		})
	}()
}

fn reset_sticker_packs(mut a App) {
	a.stickers.upload.remove()
	a.stickers = StickerPacks{}
}

fn (upload StickerUpload) remove() {
	if upload.path != '' {
		os.rm(upload.path) or {}
	}
}

fn replace_installed_pack(mut a App, pack ApiStickerPack) {
	for i, p in a.stickers.installed {
		if p.id == pack.id {
			a.stickers.installed[i] = pack
			return
		}
	}
	a.stickers.installed << pack
}

fn open_sticker_packs(mut a App) {
	if a.api.token == '' {
		return
	}
	volt_dismiss_keyboard()
	a.sticker_picker = false
	a.stickers.open = true
	a.stickers.error = ''
	a.stickers.notice = ''
	a.stickers.shared = ApiStickerPack{}
	load_sticker_packs(mut a)
}

fn close_sticker_packs(mut a App) {
	if a.stickers.upload.busy || a.stickers.busy {
		return
	}
	volt_dismiss_keyboard()
	a.stickers.upload.remove()
	a.stickers.upload = StickerUpload{}
	a.stickers.confirm = StickerConfirm{}
	a.stickers.shared = ApiStickerPack{}
	a.stickers.open = false
	if a.photo_pick.sticker_pack > 0 {
		a.photo_pick = PhotoPick{}
	}
}

// sticker_back closes the innermost sticker dialog. It reports whether the
// manager was open.
fn sticker_back(mut a App) bool {
	if !a.stickers.open {
		return false
	}
	if a.stickers.confirm.pack_id > 0 {
		if !a.stickers.busy {
			a.stickers.confirm = StickerConfirm{}
		}
	} else if a.stickers.upload.data.len > 0 {
		if !a.stickers.upload.busy {
			a.stickers.upload.remove()
			a.stickers.upload = StickerUpload{}
		}
	} else {
		close_sticker_packs(mut a)
	}
	return true
}

// parse_sticker_pack_link reads a pack number or a `/stickers?pack=N`
// (or `?sticker=N`) link. It returns the pack and sticker ids.
fn parse_sticker_pack_link(input string) (int, int) {
	text := input.trim_space()
	if text != '' && text.bytes().all(it.is_digit()) && text.len <= 10 {
		return text.int(), 0
	}
	if !text.contains('?') {
		return 0, 0
	}
	mut pack_id := 0
	mut sticker_id := 0
	for part in text.all_after('?').all_before('#').split('&') {
		value := part.all_after('=')
		if value == '' || value.len > 10 || !value.bytes().all(it.is_digit()) {
			continue
		}
		match part.all_before('=') {
			'pack' { pack_id = value.int() }
			'sticker' { sticker_id = value.int() }
			else {}
		}
	}
	return pack_id, sticker_id
}

// show_sticker_pack looks up a pack by id, or by one of its stickers.
fn show_sticker_pack(mut a App, pack_id int, sticker_id int) {
	if a.stickers.busy || (pack_id <= 0 && sticker_id <= 0) {
		return
	}
	for pack in a.stickers.installed {
		if pack.id == pack_id || (sticker_id > 0 && pack.stickers.any(it.id == sticker_id)) {
			a.stickers.shared = ApiStickerPack{}
			a.stickers.notice = tr('This pack is already in your sticker packs.')
			a.stickers.error = ''
			return
		}
	}
	a.stickers.busy = true
	a.stickers.error = ''
	a.stickers.notice = ''
	api := a.api
	gen := a.session_gen
	spawn fn [api, gen, pack_id, sticker_id] () {
		pack := api.find_sticker_pack(pack_id, sticker_id) or {
			msg := err.msg()
			post(gen, fn [msg] (mut a App) {
				a.stickers.busy = false
				a.stickers.error = msg
			})
			return
		}
		post(gen, fn [pack] (mut a App) {
			a.stickers.busy = false
			if pack.is_installed {
				replace_installed_pack(mut a, pack)
				a.stickers.notice = tr('This pack is already in your sticker packs.')
			} else {
				a.stickers.shared = pack
			}
		})
	}()
}

fn find_sticker_pack_link(mut a App) {
	link := volt_text(sticker_link_field)
	// A Telegram set is imported rather than added.
	if link.contains('addstickers') {
		volt_set_text(sticker_telegram_field, link.trim_space())
		volt_set_text(sticker_link_field, '')
		import_telegram_sticker_set(mut a)
		return
	}
	pack_id, sticker_id := parse_sticker_pack_link(link)
	if pack_id <= 0 && sticker_id <= 0 {
		a.stickers.error = 'Paste a sticker pack link or number.'
		return
	}
	volt_dismiss_keyboard()
	show_sticker_pack(mut a, pack_id, sticker_id)
}

fn create_sticker_pack(mut a App) {
	if a.stickers.busy {
		return
	}
	name := volt_text(sticker_name_field).trim_space()
	if name == '' || name.runes().len > sticker_pack_name_max || name.contains_any('\r\n\t') {
		a.stickers.error = 'Enter a pack name of up to 64 characters.'
		return
	}
	volt_dismiss_keyboard()
	a.stickers.busy = true
	a.stickers.error = ''
	a.stickers.notice = ''
	api := a.api
	gen := a.session_gen
	spawn fn [api, gen, name] () {
		pack := api.create_sticker_pack(name) or {
			msg := err.msg()
			post(gen, fn [msg] (mut a App) {
				a.stickers.busy = false
				a.stickers.error = msg
			})
			return
		}
		post(gen, fn [pack] (mut a App) {
			a.stickers.busy = false
			volt_set_text(sticker_name_field, '')
			replace_installed_pack(mut a, pack)
			a.stickers.notice = tr('Pack created. Add stickers to it below.')
		})
	}()
}

fn import_telegram_sticker_set(mut a App) {
	if a.stickers.busy {
		return
	}
	link := volt_text(sticker_telegram_field).trim_space()
	if !link.contains('addstickers') && !(link != ''
		&& link.bytes().all(it.is_alnum() || it == `_`)) {
		a.stickers.error = 'Paste a Telegram sticker link such as https://t.me/addstickers/name.'
		return
	}
	volt_dismiss_keyboard()
	a.stickers.busy = true
	a.stickers.importing = true
	a.stickers.error = ''
	a.stickers.notice = tr('Importing stickers from Telegram…')
	api := a.api
	gen := a.session_gen
	spawn fn [api, gen, link] () {
		pack := api.import_telegram_sticker_set(link) or {
			msg := err.msg()
			post(gen, fn [msg] (mut a App) {
				a.stickers.busy = false
				a.stickers.importing = false
				a.stickers.notice = ''
				a.stickers.error = msg
			})
			return
		}
		post(gen, fn [pack] (mut a App) {
			a.stickers.busy = false
			a.stickers.importing = false
			volt_set_text(sticker_telegram_field, '')
			replace_installed_pack(mut a, pack)
			a.stickers.notice = tr('Imported {count} stickers').replace('{count}', pack.stickers.len.str())
		})
	}()
}

fn install_sticker_pack(mut a App, pack_id int) {
	if a.stickers.busy || a.stickers.shared.id != pack_id {
		return
	}
	a.stickers.busy = true
	a.stickers.error = ''
	api := a.api
	gen := a.session_gen
	spawn fn [api, gen, pack_id] () {
		pack := api.install_sticker_pack(pack_id) or {
			msg := err.msg()
			post(gen, fn [msg] (mut a App) {
				a.stickers.busy = false
				a.stickers.error = msg
			})
			return
		}
		post(gen, fn [pack] (mut a App) {
			a.stickers.busy = false
			a.stickers.shared = ApiStickerPack{}
			replace_installed_pack(mut a, pack)
			volt_set_text(sticker_link_field, '')
			a.stickers.notice = tr('Sticker pack added.')
		})
	}()
}

fn uninstall_sticker_pack(mut a App, pack_id int) {
	if a.stickers.busy {
		return
	}
	a.stickers.busy = true
	a.stickers.error = ''
	a.stickers.notice = ''
	api := a.api
	gen := a.session_gen
	spawn fn [api, gen, pack_id] () {
		api.uninstall_sticker_pack(pack_id) or {
			msg := err.msg()
			post(gen, fn [msg] (mut a App) {
				a.stickers.busy = false
				a.stickers.error = msg
			})
			return
		}
		post(gen, fn [pack_id] (mut a App) {
			a.stickers.busy = false
			a.stickers.installed = a.stickers.installed.filter(it.id != pack_id)
			if a.stickers.shared.id == pack_id {
				a.stickers.shared = ApiStickerPack{}
			}
		})
	}()
}

fn ask_delete_sticker(mut a App, pack_id int, sticker_id int) {
	for pack in a.stickers.installed {
		if pack.id != pack_id || !pack.is_owner {
			continue
		}
		if sticker_id == 0 {
			a.stickers.confirm = StickerConfirm{
				pack_id: pack_id
				text:    tr('Delete the pack “{name}” for everyone?').replace('{name}', pack.name)
			}
			return
		}
		for sticker in pack.stickers {
			if sticker.id == sticker_id {
				a.stickers.confirm = StickerConfirm{
					pack_id:    pack_id
					sticker_id: sticker_id
					text:       tr('Delete :{name}: from this pack?').replace('{name}', sticker.name)
				}
				return
			}
		}
	}
}

fn confirm_sticker_delete(mut a App) {
	confirm := a.stickers.confirm
	if a.stickers.busy || confirm.pack_id <= 0 {
		return
	}
	a.stickers.busy = true
	a.stickers.error = ''
	a.stickers.notice = ''
	api := a.api
	gen := a.session_gen
	spawn fn [api, gen, confirm] () {
		api.delete_sticker_or_pack(confirm.pack_id, confirm.sticker_id) or {
			msg := err.msg()
			post(gen, fn [msg] (mut a App) {
				a.stickers.busy = false
				a.stickers.confirm = StickerConfirm{}
				a.stickers.error = msg
			})
			return
		}
		post(gen, fn [confirm] (mut a App) {
			a.stickers.busy = false
			a.stickers.confirm = StickerConfirm{}
			if confirm.sticker_id == 0 {
				a.stickers.installed = a.stickers.installed.filter(it.id != confirm.pack_id)
				return
			}
			for mut pack in a.stickers.installed {
				if pack.id == confirm.pack_id {
					pack.stickers = pack.stickers.filter(it.id != confirm.sticker_id)
				}
			}
		})
	}()
}

fn pick_sticker_image(mut a App, pack_id int) {
	if a.stickers.busy || a.photo_pick.request != 0 || a.stickers.upload.data.len > 0
		|| !a.stickers.installed.any(it.id == pack_id && it.is_owner) {
		return
	}
	a.stickers.error = ''
	a.stickers.notice = ''
	request := platform_pick_photo(sticker_upload_limit)
	if request == 0 {
		a.stickers.error = 'Could not open the photo picker'
		return
	}
	a.photo_pick = PhotoPick{
		request:      request
		session_gen:  a.session_gen
		sticker_pack: pack_id
	}
}

// The platform pickers return a PNG of at most sticker_upload_limit bytes,
// so transparency survives.
fn finish_sticker_pick(mut a App, pack_id int, photo PhotoResult) {
	if !a.stickers.open {
		return
	}
	if photo.problem != '' {
		a.stickers.error = photo.problem
		return
	}
	if photo.bytes.len == 0 {
		return
	}
	if photo.bytes.len > sticker_upload_limit || sniff_image_mime(photo.bytes) == '' {
		a.stickers.error = 'Choose a PNG, JPEG, GIF or WebP image up to 512 KB.'
		return
	}
	dir := stickers_dir()
	os.mkdir_all(dir) or {}
	path := os.join_path(dir, 'upload-${rand.uuid_v4()}.img')
	os.write_file_array(path, photo.bytes) or {
		a.stickers.error = 'Could not prepare the selected image'
		return
	}
	count := a.stickers.installed.filter(it.id == pack_id).map(it.stickers.len)
	a.stickers.upload = StickerUpload{
		pack_id: pack_id
		data:    photo.bytes.clone()
		path:    path
	}
	volt_set_text(sticker_shortcode_field, 'sticker${if count.len > 0 { count[0] + 1 } else { 1 }}')
	volt_focus(sticker_shortcode_field)
}

fn valid_sticker_shortcode(name string) bool {
	return name.len >= 2 && name.len <= sticker_name_max && name.runes().all(sticker_name_rune(it))
}

fn save_sticker_upload(mut a App) {
	upload := a.stickers.upload
	if upload.busy || upload.data.len == 0 {
		return
	}
	name := volt_text(sticker_shortcode_field).trim_space().trim(':')
	if !valid_sticker_shortcode(name) {
		a.stickers.upload.error = 'Use 2–32 letters, digits, _ or -.'
		return
	}
	volt_dismiss_keyboard()
	a.stickers.upload.busy = true
	a.stickers.upload.error = ''
	api := a.api
	gen := a.session_gen
	spawn fn [api, gen, upload, name] () {
		sticker := api.add_sticker(upload.pack_id, name, upload.data) or {
			msg := err.msg()
			post(gen, fn [msg] (mut a App) {
				a.stickers.upload.busy = false
				a.stickers.upload.error = msg
			})
			return
		}
		post(gen, fn [upload, sticker] (mut a App) {
			// The uploaded file becomes the sticker's cached image.
			dir := stickers_dir()
			cached := os.join_path(dir, '${sticker.id}.img')
			mut moved := true
			os.mv(upload.path, cached) or {
				moved = false
				upload.remove()
			}
			if moved {
				if size := ui.image_natural_size(cached) {
					a.stickers.images[sticker.id] = StickerImage{
						path: cached
						size: size
					}
				}
			}
			a.stickers.upload = StickerUpload{}
			for mut pack in a.stickers.installed {
				if pack.id == upload.pack_id {
					pack.stickers << sticker
				}
			}
		})
	}()
}

fn send_custom_sticker(mut a App, sticker_id int) {
	if !a.sticker_picker {
		return
	}
	for pack in a.stickers.installed {
		for sticker in pack.stickers {
			if sticker.id == sticker_id {
				a.sticker_picker = false
				send_text(mut a, '<s:${sticker.name}:${sticker.id}>')
				return
			}
		}
	}
}

fn sticker_pack_action(mut a App, id string) {
	match id {
		'back', 'close_sticker_packs' {
			sticker_back(mut a)
		}
		'sticker_pack_find' {
			find_sticker_pack_link(mut a)
		}
		'sticker_pack_create' {
			create_sticker_pack(mut a)
		}
		'sticker_pack_import' {
			import_telegram_sticker_set(mut a)
		}
		'sticker_upload_save' {
			save_sticker_upload(mut a)
		}
		'sticker_upload_cancel', 'sticker_upload_backdrop', 'sticker_confirm_cancel',
		'sticker_confirm_backdrop' {
			sticker_back(mut a)
		}
		'sticker_confirm_delete' {
			confirm_sticker_delete(mut a)
		}
		else {
			arg := id.all_after(':').int()
			if id.starts_with('sticker_pack_install:') {
				install_sticker_pack(mut a, arg)
			} else if id.starts_with('sticker_pack_remove:') {
				uninstall_sticker_pack(mut a, arg)
			} else if id.starts_with('sticker_pack_delete:') {
				ask_delete_sticker(mut a, arg, 0)
			} else if id.starts_with('sticker_add:') {
				pick_sticker_image(mut a, arg)
			} else if id.starts_with('sticker_cell:') {
				parts := id.split(':')
				if parts.len == 3 {
					ask_delete_sticker(mut a, parts[1].int(), parts[2].int())
				}
			}
		}
	}
}

// ── Views ─────────────────────────────────────────────────────────

fn sticker_grid(pack ApiStickerPack, x f64, y f64, width f64) ([]ui.Element, f64) {
	columns := math.max(1, int(width / sticker_manager_cell))
	cell_w := width / columns
	mut cells := []ui.Element{}
	for i, sticker in pack.stickers {
		cx := x + f64(i % columns) * cell_w
		cy := y + f64(i / columns) * sticker_manager_cell
		image := sticker_view(sticker.id, sticker.name, ui.rect((cell_w - sticker_manager_size) / 2,
			4, sticker_manager_size, sticker_manager_size - 12))
		caption := label(':${sticker.name}:', ui.rect(2, sticker_manager_size - 6, cell_w - 4, 16),
			centered(theme().dim, 10, false))
		frame := ui.rect(cx, cy, cell_w, sticker_manager_cell - 4)
		cells << if pack.is_owner {
			ui.Element{
				...ui.button_view('sticker_cell:${pack.id}:${sticker.id}', frame,
					ui.BoxStyle{ transparent: true, radius: 9 }, [image, caption])
				accessibility_label: tr('Delete :{name}: from this pack?').replace('{name}',
					sticker.name)
			}
		} else {
			ui.view('', frame, ui.BoxStyle{ transparent: true }, [image, caption])
		}
	}
	rows := (pack.stickers.len + columns - 1) / columns
	return cells, f64(rows) * sticker_manager_cell
}

fn sticker_pack_card(a &App, pack ApiStickerPack, frame ui.Rect) ui.Element {
	inner_w := frame.width - 24
	mut children := [
		label(pack.name, ui.rect(12, 10, inner_w, 22), style(theme().text, 15, true)),
		label(tr(if pack.stickers.len == 1 {
			'by {creator} · 1 sticker'
		} else {
			'by {creator} · {count} stickers'
		}).replace('{creator}', if pack.creator == '' {
			'?'
		} else {
			pack.creator
		}).replace('{count}', pack.stickers.len.str()), ui.rect(12, 32, inner_w, 18), style(theme().dim,
			12, false)),
	]
	mut y := 56.0
	if pack.stickers.len > 0 {
		cells, grid_h := sticker_grid(pack, 12, y, inner_w)
		children << cells
		y += grid_h + 4
	} else if pack.is_owner {
		children << label(tr('No stickers yet.'), ui.rect(12, y, inner_w, 20), style(theme().dim, 13,
			false))
		y += 28
	}
	ready := !a.stickers.busy && a.photo_pick.request == 0
	half := (inner_w - 8) / 2
	if !pack.is_installed {
		children << primary_button('sticker_pack_install:${pack.id}', tr('Add to my stickers'),
			ui.rect(12, y, inner_w, 42), ready)
	} else if pack.is_owner {
		picking := a.photo_pick.sticker_pack == pack.id && a.photo_pick.request != 0
		children << secondary_button('sticker_add:${pack.id}', if picking {
			tr('Preparing image…')
		} else {
			tr('Add sticker')
		}, ui.rect(12, y, half, 42), ready && pack.stickers.len < sticker_pack_sticker_limit)
		children << ui.Element{
			...ui.button('sticker_pack_delete:${pack.id}', tr('Delete pack'), ui.rect(20 + half,
				y, half, 42), box(theme().input, 8), centered(theme().danger, 14, false))
			enabled: ready
		}
	} else {
		children << ui.Element{
			...ui.button('sticker_pack_remove:${pack.id}', tr('Remove from my stickers'),
				ui.rect(12, y, inner_w, 42), box(theme().input, 8), centered(theme().danger, 14, false))
			enabled: ready
		}
	}
	y += 52
	children << label(tr('Link: {url}').replace('{url}', '${base_url.all_after('://')}/stickers?pack=${pack.id}'),
		ui.rect(12, y - 4, inner_w, 18), style(theme().dim, 11, false))
	y += 20
	return ui.view('sticker_pack:${pack.id}', ui.rect(frame.x, frame.y, frame.width, y),
		bordered_box(theme().panel, 12, theme().line), children)
}

fn sticker_packs_view(a &App, b ui.Rect, top f64) ui.Element {
	row_w := b.width - 2 * pad
	field_w := row_w - 24
	button_w := 96.0
	mut content := []ui.Element{}
	mut y := 16.0
	content << label(tr('Create sticker packs, add stickers from your photos, and add packs others share with you.'),
		ui.rect(pad, y, row_w, 36), ui.TextStyle{ color: theme().dim, size: 13, lines: 2 })
	y += 44
	if a.stickers.error != '' || a.stickers.notice != '' {
		failed := a.stickers.error != ''
		content << label(if failed { error_text(a.stickers.error) } else { a.stickers.notice },
			ui.rect(pad, y, row_w, 36), ui.TextStyle{
				color: if failed { theme().danger } else { theme().accent_text }
				size:  13
				lines: 2
			})
		y += 42
	}
	// Add a shared pack by link.
	content << ui.view('sticker_find_card', ui.rect(pad, y, row_w, 104), bordered_box(theme().panel,
		12, theme().line), [
		label(tr('Add a shared pack'), ui.rect(12, 10, field_w, 22), style(theme().text, 15, true)),
		ui.text_field_with_submit(sticker_link_field, 'sticker_pack_find', tr('Pack link or number'),
			'', ui.rect(12, 44, field_w - button_w - 8, 44), field_box(), style(theme().text, 15,
				false), ui.keyboard_default),
		primary_button('sticker_pack_find', if a.stickers.busy && !a.stickers.importing && a.stickers.shared.id == 0 {
			tr('Loading…')
		} else {
			tr('Find')
		}, ui.rect(field_w - button_w + 12, 44, button_w, 44), !a.stickers.busy),
	])
	y += 112
	if a.stickers.shared.id > 0 && !a.stickers.installed.any(it.id == a.stickers.shared.id) {
		card := sticker_pack_card(a, a.stickers.shared, ui.rect(pad, y, row_w, 0))
		content << card
		y += card.frame.height + 8
	}
	content << ui.view('sticker_create_card', ui.rect(pad, y, row_w, 104), bordered_box(theme().panel,
		12, theme().line), [
		label(tr('Create a pack'), ui.rect(12, 10, field_w, 22), style(theme().text, 15, true)),
		ui.text_field_with_submit(sticker_name_field, 'sticker_pack_create', tr('Pack name'),
			'', ui.rect(12, 44, field_w - button_w - 8, 44), field_box(), style(theme().text, 15,
				false), ui.keyboard_default),
		primary_button('sticker_pack_create', tr('Create'), ui.rect(field_w - button_w + 12,
			44, button_w, 44), !a.stickers.busy),
	])
	y += 112
	content << ui.view('sticker_import_card', ui.rect(pad, y, row_w, 140), bordered_box(theme().panel,
		12, theme().line), [
		label(tr('Import from Telegram'), ui.rect(12, 10, field_w, 22), style(theme().text, 15, true)),
		label(tr('Animated and video stickers become still images.'), ui.rect(12, 32, field_w,
			34), ui.TextStyle{ color: theme().dim, size: 12, lines: 2 }),
		ui.text_field_with_submit(sticker_telegram_field, 'sticker_pack_import', 't.me/addstickers/…',
			'', ui.rect(12, 80, field_w - button_w - 8, 44), field_box(), style(theme().text, 15,
				false), ui.keyboard_default),
		primary_button('sticker_pack_import', if a.stickers.importing {
			tr('Importing…')
		} else {
			tr('Import')
		}, ui.rect(field_w - button_w + 12, 80, button_w, 44), !a.stickers.busy),
	])
	y += 156
	content << label(tr('MY STICKER PACKS'), ui.rect(pad, y, row_w, 18), style(theme().dim, 11, true))
	y += 24
	if a.stickers.installed.len == 0 {
		content << label(if a.stickers.loaded {
			tr('No sticker packs yet.')
		} else {
			tr('Loading…')
		}, ui.rect(pad, y, row_w, 24), style(theme().dim, 14, false))
		y += 32
	}
	for pack in a.stickers.installed {
		card := sticker_pack_card(a, pack, ui.rect(pad, y, row_w, 0))
		content << card
		y += card.frame.height + 10
	}
	content << scroll_extent(y + 16)
	list_y := top + header_h
	mut children := [
		sticker_packs_header(b.width, top),
		ui.scroll('sticker_packs_scroll', ui.rect(0, list_y, b.width, math.max(0.0,
			b.height - list_y - a.bottom_inset)), theme().bg, content),
	]
	if a.stickers.upload.data.len > 0 {
		children << sticker_upload_dialog(a, b)
	} else if a.stickers.confirm.pack_id > 0 {
		children << sticker_confirm_dialog(a, b)
	}
	return ui.view('sticker_packs', b, box(theme().bg, 0), children)
}

// The manager opens over other screens, so its header needs its own ids.
fn sticker_packs_header(width f64, top f64) ui.Element {
	y := top + (header_h - 44) / 2
	return ui.view('sticker_packs_header', ui.rect(0, 0, width, top + header_h), box(theme().bg, 0), [
		label(tr('Sticker packs'), ui.rect(58, y + 10, width - 58 - pad, 24), style(theme().text, 16,
			true)),
		ui.view('', ui.rect(0, top + header_h - 1, width, 1), box(theme().line, 0), []),
		icon_button('close_sticker_packs', tr('Back'), 'back', '‹', ui.rect(8, y, 44, 44),
			ui.BoxStyle{ transparent: true, radius: 9 }, theme().dim, 20, true),
	])
}

fn sticker_upload_dialog(a &App, b ui.Rect) ui.Element {
	upload := a.stickers.upload
	width := math.min(360.0, b.width - 2 * pad)
	field_w := width - 32
	preview := 96.0
	has_error := upload.error != ''
	button_y := 196.0 + if has_error { 40.0 } else { 0.0 }
	height := button_y + 60
	mut children := [
		label(tr('New sticker'), ui.rect(16, 12, field_w, 28), style(theme().text, 17, true)),
		ui.image('sticker_upload_preview', upload.path, ui.rect((width - preview) / 2, 44,
			preview, preview)),
		ui.text_field_with_submit(sticker_shortcode_field, 'sticker_upload_save', tr('Shortcode'),
			'', ui.rect(16, 148, field_w, 42), field_box(), style(theme().text, 15, false),
			ui.keyboard_default),
		link_button('sticker_upload_cancel', tr('Cancel'), ui.rect(16, button_y, (field_w - 8) / 2,
			44), theme().dim),
		primary_button('sticker_upload_save', if upload.busy {
			tr('Uploading…')
		} else {
			tr('Add')
		}, ui.rect(24 + (field_w - 8) / 2, button_y, (field_w - 8) / 2, 44), !upload.busy),
	]
	if has_error {
		children << label(error_text(upload.error), ui.rect(16, 194, field_w, 36), ui.TextStyle{
			color: theme().danger
			size:  13
			lines: 2
		})
	}
	return sticker_dialog('sticker_upload', b, a.bottom_inset, width, height, children)
}

fn sticker_confirm_dialog(a &App, b ui.Rect) ui.Element {
	width := math.min(360.0, b.width - 2 * pad)
	field_w := width - 32
	children := [
		label(a.stickers.confirm.text, ui.rect(16, 14, field_w, 60), ui.TextStyle{
			color: theme().text
			size:  15
			lines: 3
		}),
		link_button('sticker_confirm_cancel', tr('Cancel'), ui.rect(16, 82, (field_w - 8) / 2,
			44), theme().dim),
		ui.Element{
			...ui.button('sticker_confirm_delete', if a.stickers.busy {
				tr('Deleting…')
			} else {
				tr('Delete')
			}, ui.rect(24 + (field_w - 8) / 2, 82, (field_w - 8) / 2, 44), box(theme().danger,
				10), centered(theme().nav, 15, true))
			enabled: !a.stickers.busy
		},
	]
	return sticker_dialog('sticker_confirm', b, a.bottom_inset, width, 140, children)
}

fn sticker_dialog(id string, b ui.Rect, bottom f64, width f64, height f64, children []ui.Element) ui.Element {
	return ui.view('${id}_dialog', b, ui.BoxStyle{ transparent: true }, [
		ui.Element{
			...ui.button('${id}_backdrop', '', b, ui.BoxStyle{ bg: 0x000000, opacity: 0.45 },
				ui.TextStyle{})
			accessibility_role: 'presentation'
		},
		ui.view('${id}_panel', ui.rect((b.width - width) / 2, math.max(pad, (b.height - bottom - height) / 2),
			width, height), box(theme().panel, 12), children),
	])
}
