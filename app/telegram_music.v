// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import os
import rand
import time
import ui
import x.json2

fn C.volt_android_telegram_music(directory &char) bool

fn open_telegram_music_import(mut a App) {
	$if android {
		if a.screen != .music || a.user_id <= 0 || a.music.busy || a.music.picking != '' {
			return
		}
		parent := music_dir(a.user_id)
		// The previous process may have stopped before clearing its temporary files.
		for name in os.ls(parent) or { []string{} } {
			if name.starts_with('.telegram-') {
				os.rmdir_all(os.join_path(parent, name)) or {}
			}
		}
		dir := os.join_path(parent, '.telegram-${rand.uuid_v4()}')
		os.mkdir_all(dir) or {
			a.music.status = 'Could not open Telegram import'
			return
		}
		if !C.volt_android_telegram_music(&char(dir.str)) {
			os.rmdir_all(dir) or {}
			a.music.status = 'Could not open Telegram import'
			return
		}
		a.music.status = ''
		a.music.busy = true
		spawn process_telegram_music_import(dir, a.user_id, a.session_gen)
	}
}

// The importer hands off one complete file at a time and waits for the library
// to validate it. Closing the dialog cancels the current transfer.
fn process_telegram_music_import(dir string, user_id int, gen int) {
	ready := os.join_path(dir, 'ready')
	closed := os.join_path(dir, 'closed')
	for {
		if offer := os.read_file(ready) {
			result := save_telegram_music_track(dir, user_id, offer) or { 'failed' }
			os.rm(ready) or {}
			write_private_file(os.join_path(dir, 'result'), result.bytes()) or { break }
		} else if os.exists(closed) || !os.is_dir(dir) {
			break
		} else {
			time.sleep(150 * time.millisecond)
		}
	}
	os.rmdir_all(dir) or {}
	post(gen, fn (mut a App) {
		a.music.busy = false
		load_music_library(mut a)
	})
}

fn save_telegram_music_track(dir string, user_id int, offer string) !string {
	track := json2.decode[MusicTrack](offer)!
	if !valid_music_key(track.id) || !valid_local_music_format(track.format) {
		return error('Invalid track')
	}
	staged := os.join_path(dir, 'track.${track.format}')
	defer { os.rm(staged) or {} }
	if track.size == 0 || os.file_size(staged) != track.size {
		return error('Incomplete track')
	}
	if _ := read_music_track(user_id, track.id) {
		return 'duplicate'
	}
	meta := music_path(user_id, track.id)
	art := meta + '.jpg'
	tags := ui.audio_metadata(staged, art, music_cover_size) or {
		os.rm(art) or {}
		return 'unsupported'
	}
	path := music_audio_path(user_id, track)
	os.mv(staged, path) or {
		os.rm(art) or {}
		return err
	}
	imported := complete_music_track(track, tags)
	write_private_file(meta + '.json', json2.encode(imported).bytes()) or {
		os.rm(art) or {}
		os.rm(path) or {}
		return err
	}
	return 'imported'
}
