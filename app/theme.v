// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import os

struct Theme {
	bg          u32
	panel       u32
	nav         u32
	input       u32
	text        u32
	dim         u32
	accent      u32
	accent_text u32
	danger      u32
	online      u32
	line        u32
	outgoing    u32
	star        u32
}

const dark_palette = &Theme{
	bg:          0x1c1e26
	panel:       0x16181f
	nav:         0x101218
	input:       0x262933
	text:        0xe4e6ef
	dim:         0x9298ac
	accent:      0x96a3ff
	accent_text: 0xc4ccff
	danger:      0xf48185
	online:      0x63c7a0
	line:        0x2b2e39
	outgoing:    0x2b3150
	star:        0xffcf52
}

const light_palette = &Theme{
	bg:          0xf4f6fb
	panel:       0xffffff
	nav:         0xffffff
	input:       0xe9edf5
	text:        0x182034
	dim:         0x515d74
	accent:      0x384ab4
	accent_text: 0x283a91
	danger:      0xb1263a
	online:      0x087455
	line:        0xcbd2e0
	outgoing:    0xdce4ff
	star:        0x966000
}

fn theme() &Theme {
	return if app().dark_theme { dark_palette } else { light_palette }
}

const theme_file = 'interface-theme'

fn load_dark_theme(dir string) bool {
	value := os.read_file(os.join_path(dir, theme_file)) or { return true }
	return value.trim_space() != 'light'
}

fn save_dark_theme(dir string, dark bool) ! {
	os.mkdir_all(dir)!
	path := os.join_path(dir, theme_file)
	draft := path + '.tmp'
	os.write_file(draft, if dark { 'dark' } else { 'light' })!
	os.rename(draft, path) or {
		os.rm(draft) or {}
		return err
	}
}

fn C.volt_ios_set_theme(dark int)

fn apply_dark_theme(mut a App, dark bool) {
	a.dark_theme = dark
	$if ios {
		C.volt_ios_set_theme(int(dark))
	}
	a.transcript_layout.invalidate_from(0)
}

fn toggle_dark_theme(mut a App, dir string) {
	save_dark_theme(dir, !a.dark_theme) or {
		a.theme_save_failed = true
		return
	}
	apply_dark_theme(mut a, !a.dark_theme)
	a.theme_save_failed = false
}
