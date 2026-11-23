module main

import crypto.sha256
import math
import os
import ui2

const wallpaper_limit = 640 * 1024

struct WallpaperImage {
	path string
	size ui2.ImageSize
}

struct WallpaperSettings {
mut:
	active WallpaperImage
	draft  WallpaperImage
	dirty  bool
	busy   bool
	error  string
}

fn (wallpaper &WallpaperSettings) preview() WallpaperImage {
	return if wallpaper.dirty { wallpaper.draft } else { wallpaper.active }
}

fn (mut wallpaper WallpaperSettings) discard_draft() {
	if wallpaper.draft.path != wallpaper.active.path {
		wallpaper.draft.remove()
	}
	wallpaper.draft = WallpaperImage{}
	wallpaper.dirty = false
	wallpaper.error = ''
}

fn (mut wallpaper WallpaperSettings) set_active(image WallpaperImage) {
	if wallpaper.active.path != image.path {
		wallpaper.active.remove()
	}
	wallpaper.active = image
}

fn (mut wallpaper WallpaperSettings) clear() {
	wallpaper.discard_draft()
	wallpaper.active.remove()
	wallpaper = WallpaperSettings{}
}

fn (image WallpaperImage) remove() {
	if image.path != '' {
		os.rm(image.path) or {}
	}
}

// A new path lets the native renderers cache each decoded image by its content.
fn write_wallpaper_image(data []u8, dir string) !WallpaperImage {
	if data.len == 0 {
		return WallpaperImage{}
	}
	if data.len < 33 || data.len > wallpaper_limit
		|| data[..8] != [u8(137), 80, 78, 71, 13, 10, 26, 10] {
		return error('Invalid wallpaper image')
	}
	os.mkdir_all(dir)!
	path := os.join_path(dir, sha256.sum(data).hex() + '.png')
	if !os.is_file(path) {
		os.write_file_array(path, data) or {
			os.rm(path) or {}
			return err
		}
		os.chmod(path, 0o600) or {}
	}
	size := ui2.image_natural_size(path) or {
		os.rm(path) or {}
		return error('Invalid wallpaper size')
	}
	if size.width > 1024 || size.height > 1024 {
		os.rm(path) or {}
		return error('Invalid wallpaper size')
	}
	return WallpaperImage{ path: path, size: size }
}

fn wallpaper_dir(a &App) string {
	return os.join_path(platform_data_dir(), 'wallpapers', a.user_id.str())
}

fn load_wallpaper(mut a App) {
	if a.wallpaper.busy || a.wallpaper.dirty || a.api.token == '' {
		return
	}
	a.wallpaper.busy = true
	a.wallpaper.error = ''
	gen := a.session_gen
	api := a.api
	spawn fn [gen, api] () {
		data := api.chat_wallpaper() or {
			post(gen, fn (mut a App) {
				a.wallpaper.busy = false
				a.wallpaper.error = 'Could not load chat wallpaper'
			})
			return
		}
		post(gen, fn [data] (mut a App) {
			a.wallpaper.busy = false
			image := write_wallpaper_image(data, wallpaper_dir(a)) or {
				a.wallpaper.error = 'Could not display chat wallpaper'
				return
			}
			a.wallpaper.set_active(image)
		})
	}()
}

fn pick_wallpaper(mut a App) {
	if a.screen != .settings || a.wallpaper.busy || a.photo_pick.request != 0 {
		return
	}
	a.wallpaper.error = ''
	request := platform_pick_photo(wallpaper_limit)
	if request == 0 {
		a.wallpaper.error = 'Could not open the photo picker'
		return
	}
	a.photo_pick = PhotoPick{ request: request, session_gen: a.session_gen, wallpaper: true }
}

fn set_wallpaper_draft(mut a App, image WallpaperImage) {
	if a.wallpaper.draft.path != image.path {
		a.wallpaper.discard_draft()
	}
	a.wallpaper.draft = image
	a.wallpaper.dirty = image.path != a.wallpaper.active.path
}

fn finish_wallpaper_pick(mut a App, photo PhotoResult) {
	if a.screen != .settings {
		return
	}
	if photo.problem != '' {
		a.wallpaper.error = photo.problem
	} else if photo.bytes.len > 0 {
		image := write_wallpaper_image(photo.bytes, wallpaper_dir(a)) or {
			a.wallpaper.error = 'Could not prepare the selected image'
			return
		}
		set_wallpaper_draft(mut a, image)
	}
}

fn save_wallpaper(mut a App) {
	if a.screen != .settings || !a.wallpaper.dirty || a.wallpaper.busy || a.photo_pick.request != 0 {
		return
	}
	a.wallpaper.busy = true
	a.wallpaper.error = ''
	gen := a.session_gen
	api := a.api
	draft := a.wallpaper.draft
	spawn fn [gen, api, draft] () {
		commit_wallpaper(api, draft) or {
			post(gen, fn (mut a App) {
				a.wallpaper.busy = false
				a.wallpaper.error = 'Could not save chat wallpaper'
			})
			return
		}
		post(gen, fn [draft] (mut a App) {
			a.wallpaper.busy = false
			a.wallpaper.set_active(draft)
			a.wallpaper.discard_draft()
		})
	}()
}

fn commit_wallpaper(api Api, draft WallpaperImage) ! {
	if draft.path == '' {
		api.save_chat_wallpaper([]u8{})!
		return
	}
	data := os.read_bytes(draft.path)!
	if data.len == 0 {
		return error('Missing wallpaper image')
	}
	api.save_chat_wallpaper(data)!
}

fn wallpaper_view(id string, frame ui2.Rect, image WallpaperImage, backdrop bool) ui2.Element {
	fit := if backdrop { ui2.ImageFit.cover } else { ui2.ImageFit.contain }
	drawn := ui2.image_fit_rect(fit, frame.width, frame.height, image.size.width,
		image.size.height, 0.5, 0.5)
	mut children := [
		ui2.Element{
			...ui2.image('', image.path, drawn)
			accessibility_label: if backdrop { '' } else { 'Chat wallpaper preview' }
		},
	]
	if backdrop {
		children << ui2.view('', ui2.rect(0, 0, frame.width, frame.height), ui2.BoxStyle{
			bg:      c_bg
			opacity: 0.82
		}, [])
	}
	return ui2.view(id, frame, box(c_bg, 0), children)
}

fn wallpaper_setting(a &App, frame ui2.Rect) ui2.Element {
	width := frame.width
	action_w := width - 24
	mut children := [
		label('Chat wallpaper', ui2.rect(12, 8, action_w, 24), style(c_text, 15, true)),
	]
	mut y := 38.0
	image := a.wallpaper.preview()
	if image.path != '' {
		preview_h := 116.0
		children << wallpaper_view('wallpaper_preview', ui2.rect(12, y, action_w, preview_h),
			image, false)
		y += preview_h + 8
	}
	picking := a.photo_pick.wallpaper && a.photo_pick.request != 0
	ready := !a.wallpaper.busy && !picking
	choose_w := if image.path == '' { action_w } else { (action_w - 8) * 0.52 }
	children << wallpaper_button('choose_wallpaper', if picking {
		'Preparing image…'
	} else if a.wallpaper.busy && !a.wallpaper.dirty {
		'Loading…'
	} else {
		'Choose image'
	},
		ui2.rect(12, y, choose_w, 44), ready)
	if image.path != '' {
		children << wallpaper_button('remove_wallpaper', 'Remove',
			ui2.rect(20 + choose_w, y, action_w - choose_w - 8, 44), ready)
	}
	y += 52
	if a.wallpaper.dirty {
		save_w := (action_w - 8) / 2
		children << primary_button('save_wallpaper', if a.wallpaper.busy {
			'Saving…'
		} else {
			'Save'
		},
			ui2.rect(12, y, save_w, 44), ready)
		children << wallpaper_button('cancel_wallpaper', 'Cancel',
			ui2.rect(20 + save_w, y, save_w, 44), ready)
		y += 52
	}
	if a.wallpaper.error != '' {
		lines := volt_wrap_text_to_width(a.wallpaper.error, style(c_danger, 13, false),
			math.max(1.0, action_w))
		for line in lines {
			children << label(line, ui2.rect(12, y, action_w, 18), style(c_danger, 13, false))
			y += 18
		}
		y += 8
	}
	return ui2.view('wallpaper_setting', ui2.rect(frame.x, frame.y, width, y + 4),
		bordered_box(c_panel, 10, c_line), children)
}

fn wallpaper_button(id string, title string, frame ui2.Rect, enabled bool) ui2.Element {
	return ui2.Element{
		...ui2.button(id, title, frame, box(c_input, 8),
			centered(if enabled { c_text } else { c_dim }, 14, false))
		enabled: enabled
	}
}
