// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import encoding.base64
import math
import os
import rand
import ui

const music_player_h = 60.0
const music_message_h = 54.0

fn open_music_profile(mut a App, user_id int, name string) {
	if user_id <= 0 {
		return
	}
	close_music_profile(mut a)
	volt_dismiss_keyboard()
	a.music.profile_serial++
	a.music.profile = MusicProfile{ serial: a.music.profile_serial, user_id: user_id, name: name }
	refresh_music_profile(mut a)
}

fn close_music_profile(mut a App) {
	if a.music.profile.timer != 0 {
		volt_cancel_timer(a.music.profile.timer)
	}
	if a.music.profile.path != '' {
		os.rm(a.music.profile.path) or {}
	}
	a.music.profile = MusicProfile{}
}

fn refresh_music_profile(mut a App) {
	user_id := a.music.profile.user_id
	if user_id <= 0 || user_id == a.user_id {
		return
	}
	gen := a.session_gen
	api := a.api
	serial := a.music.profile.serial
	spawn fn [gen, api, user_id, serial] () {
		result := api.get[MusicActivity]('/users/${user_id}/music') or { MusicActivity{} }
		post(gen, fn [gen, serial, result] (mut a App) {
			profile := a.music.profile
			if profile.serial != serial {
				return
			}
			mut path := profile.path
			if result.cover != profile.music.cover {
				if path != '' {
					os.rm(path) or {}
					path = ''
				}
				if result.cover != '' && result.cover.len <= music_art_limit * 4 / 3 {
					bytes := base64.decode(result.cover)
					if sniff_image_mime(bytes) == 'image/jpeg' {
						target := os.join_path(music_dir(a.user_id), 'profile-${rand.uuid_v4()}.jpg')
						write_private_file(target, bytes) or {}
						if os.is_file(target) {
							path = target
						}
					}
				}
			}
			timer := volt_after(10, fn [gen, serial] () {
				mut a := app()
				if a.session_gen == gen && a.music.profile.serial == serial {
					refresh_music_profile(mut a)
				}
			})
			a.music.profile = MusicProfile{ ...profile, path: path, music: result, timer: timer }
		})
	}()
}

fn music_art(id string, path string, frame ui.Rect) ui.Element {
	if path != '' && os.is_file(path) {
		return ui.Element{ ...ui.image(id, path, frame), box: box(theme().input, 7) }
	}
	return ui.view(id, frame, box(theme().input, 7), [
		label('♫', ui.rect(0, 0, frame.width, frame.height), centered(theme().accent, 20, true)),
	])
}

fn music_profile_view(mut a App, b ui.Rect) ui.Element {
	profile := a.music.profile
	own := profile.user_id == a.user_id
	now_playing := if own && a.music.playing { a.music.track.title } else { profile.music.title }
	artist := if own && a.music.playing { a.music.track.artist } else { profile.music.artist }
	art := if own && a.music.playing {
		music_path(a.user_id, a.music.track.id) + '.jpg'
	} else {
		profile.path
	}
	width := math.min(360.0, b.width - 32)
	height := if now_playing == '' { 138.0 } else { 217.0 }
	mut children := [
		avatar(profile.name, 16, 17, 46, false, avatar_path(mut a, profile.user_id)),
		label(profile.name, ui.rect(74, 16, width - 90, 48), style(theme().text, 17, true)),
		secondary_button('close_music_profile', tr('Close'), ui.rect(16, height - 54, width - 32, 40), true),
	]
	if now_playing != '' {
		children << label(tr('Now playing'), ui.rect(16, 72, width - 32, 19), style(theme().accent, 12, true))
		children << music_art('profile_album', art, ui.rect(16, 98, 50, 50))
		children << label(now_playing, ui.rect(76, 99, width - 92, 24), style(theme().text, 15, true))
		if artist != '' {
			children << label(artist, ui.rect(76, 124, width - 92, 20), style(theme().dim, 13, false))
		}
	}
	return ui.view('music_profile', b, ui.BoxStyle{ transparent: true }, [
		ui.button('music_profile_backdrop', '', b, ui.BoxStyle{ bg: 0x000000, opacity: 0.55 },
			centered(theme().bg, 12, false)),
		ui.view('music_profile_card', ui.rect((b.width - width) / 2, (b.height - height) / 2,
			width, height), bordered_box(theme().panel, 14, theme().line), children),
	])
}

fn music_library_view(a &App, b ui.Rect, top f64) []ui.Element {
	sharing := a.music.share_to_chat
	busy := a.music.busy || a.music.picking != ''
	title := if sharing { tr('Share music') } else { tr('Music') }
	header := page_header(b.width, top, title, '', true, false, false, false, false)
	bar_y := top + header_h + pad
	row_w := b.width - 2 * pad
	mut list_y := bar_y + 52
	mut views := [
		header,
		primary_button('pick_music', if busy { tr('Working…') } else { tr('Import MP3') },
			ui.rect(pad, bar_y, row_w, 44), !busy),
	]
	$if android {
		views << secondary_button('import_telegram_music', tr('Import Telegram channel'),
			ui.rect(pad, list_y, row_w, 44), !busy)
		list_y += 52
	}
	if a.music.status != '' {
		views << label(tr(a.music.status), ui.rect(pad, list_y, row_w, 34),
			ui.TextStyle{ color: theme().danger, size: 13, lines: 2 })
		list_y += 38
	}
	scroll_id := 'music_library'
	list_h := math.max(0.0, b.height - list_y - a.bottom_inset)
	track_height := 64.0
	mut rows := []ui.Element{}
	if a.music.tracks.len == 0 {
		rows << label(tr('Your music library is empty.'), ui.rect(12, 48, row_w - 24, 52), ui.TextStyle{
			...centered(theme().dim, 14, false)
			lines: 2
		})
	}
	mut first := 0
	mut end := a.music.tracks.len
	$if android || (macos && ui_custom_rendering ?) {
		if end > 0 {
			layout := ui.virtual_list_fixed(end, track_height, 0) or { panic(err) }
			range := layout.range(list_h, volt_scroll_offset(scroll_id), 4)
			first, end = range.start, range.end
			rows << scroll_extent(range.total)
		}
	}
	for i in first .. end {
		track := a.music.tracks[i]
		track_id := track.id
		play_or_pause := if a.music.track.id == track_id && a.music.playing { 'Ⅱ' } else { '▶' }
		can_share := sharing && track.can_share()
		play_w := row_w - if can_share { 76.0 } else { 0.0 }
		y := f64(i) * track_height
		rows << ui.Element{
			...ui.button_view('music_play:${track_id}', ui.rect(0, y, play_w, 58),
				bordered_box(theme().panel, 10, theme().line), [
					music_art('library_art:${track_id}', music_path(a.user_id, track_id) + '.jpg',
						ui.rect(8, 7, 44, 44)),
					label(track.title, ui.rect(62, 6, play_w - 100, 24), style(theme().text, 15, true)),
					label(if track.artist != '' {
						track.artist
					} else {
						music_time(track.duration_ms)
					},
						ui.rect(62, 31, play_w - 100, 19), style(theme().dim, 12, false)),
					label(play_or_pause, ui.rect(play_w - 36, 0, 32, 58), centered(theme().accent, 16, true)),
				])
			accessibility_label: '${if play_or_pause == 'Ⅱ' { tr('Pause') } else { tr('Play') }} ${track.title}'
		}
		if can_share {
			rows << secondary_button('music_share:${track_id}', tr('Share'), ui.rect(play_w + 6, y + 7,
				70, 44), !busy)
		}
	}
	views << ui.scroll(scroll_id, ui.rect(pad, list_y, row_w, list_h), theme().bg, rows)
	return views
}

fn music_time(ms int) string {
	seconds := ms / 1000
	return '${seconds / 60}:${seconds % 60:02}'
}

fn music_player_view(a &App, frame ui.Rect) ui.Element {
	track := a.music.track
	w := frame.width
	progress := math.clamp(f64(a.music.position) / math.max(1.0, f64(track.duration_ms)), 0.0, 1.0)
	bg := ui.BoxStyle{ transparent: true }
	repeat_name, repeat_icon, repeat_text := match a.music.repeat {
		.off { tr('Repeat off'), 'repeat', '↻' }
		.all { tr('Repeat all'), 'repeat', '↻' }
		.one { tr('Repeat track'), 'repeat_one', '↻1' }
	}
	mut buttons := [
		icon_button('music_repeat', repeat_name, repeat_icon, repeat_text, ui.rect(0, 0, 36, 44), bg,
			if a.music.repeat == .off { theme().dim } else { theme().accent }, 18, true),
		icon_button('music_previous', tr('Previous track'), 'previous', '|◀', ui.rect(0, 0, 36, 44), bg,
			theme().dim, 16, true),
	]
	// Wide screens have room for the 15-second jumps as well.
	wide := w >= 440
	if wide {
		buttons << icon_button('music_rewind', tr('Back 15 seconds'), '', '−15', ui.rect(0, 0, 38, 44), bg,
			theme().dim, 12, true)
	}
	buttons << icon_button('music_toggle', if a.music.playing { tr('Pause') } else { tr('Play') },
		if a.music.playing { 'pause' } else { 'play' }, if a.music.playing { 'Ⅱ' } else { '▶' },
		ui.rect(0, 0, 40, 44), bg, theme().accent, 20, true)
	if wide {
		buttons << icon_button('music_forward', tr('Forward 15 seconds'), '', '+15', ui.rect(0, 0, 38, 44), bg,
			theme().dim, 12, true)
	}
	buttons << icon_button('music_next', tr('Next track'), 'next', '▶|', ui.rect(0, 0, 36, 44), bg, theme().dim,
		16, true)
	buttons << icon_button('music_stop', tr('Close player'), 'close', '×', ui.rect(0, 0, 36, 44), bg, theme().dim,
		16, true)
	mut controls_w := 4.0
	for button in buttons {
		controls_w += button.frame.width
	}
	mut x := w - controls_w
	text_w := math.max(0.0, x - 64)
	mut children := [
		ui.view('', ui.rect(0, 0, w, 2), box(theme().line, 0), []),
		ui.view('', ui.rect(0, 0, w * progress, 2), box(theme().accent, 0), []),
		music_art('playing_cover', music_path(a.user_id, track.id) + '.jpg', ui.rect(10, 9, 42, 42)),
		label(track.title, ui.rect(60, 7, text_w, 24), style(theme().text, 14, true)),
		label('${music_time(a.music.position)} / ${music_time(track.duration_ms)}', ui.rect(60, 32, text_w, 19),
			style(theme().dim, 11, false)),
	]
	for button in buttons {
		children << ui.Element{
			...button
			frame: ui.rect(x, 8, button.frame.width, button.frame.height)
		}
		x += button.frame.width
	}
	return ui.view('music_player', frame, box(theme().panel, 0), children)
}

fn music_message_button(mut a App, m MsgItem, frame ui.Rect) ui.Element {
	track := cached_music_message(mut a, m.chat_id, m.file.id, m.file.chunked) or { MusicTrack{} }
	status := a.music.downloads[music_file_key(m.chat_id, m.file.id, m.file.chunked)] or { ImageStatus.ready }
	title := if track.title != '' {
		track.title
	} else if m.file.title != '' {
		m.file.title
	} else {
		m.file.name
	}
	playing := track.id != '' && track.id == a.music.track.id && a.music.playing
	caption := match status {
		.loading { tr('Saving MP3…') }
		.removed { tr('Track no longer available') }
		.failed { tr('Retry download') }
		.ready {
			if track.id == '' {
				tr('Save MP3')
			} else if playing {
				tr('Pause')
			} else {
				tr('Play')
			}
		}
	}
	art := if track.id != '' { music_path(a.user_id, track.id) + '.jpg' } else { '' }
	return ui.Element{
		...ui.button_view('music_message:${m.id}', frame, box(theme().panel, 8), [
			music_art('message_cover:${m.id}', art, ui.rect(6, 6, 42, 42)),
			label(title, ui.rect(56, 4, frame.width - 62, 23), style(theme().text, 14, true)),
			label(caption, ui.rect(56, 27, frame.width - 62, 22), style(theme().accent, 12, true)),
		])
		accessibility_label: '${caption} ${title}'
		enabled:             music_available() && status !in [.loading, .removed]
	}
}
