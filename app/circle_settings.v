// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import os
import ui

struct CircleSettings {
mut:
	camera      string = 'ask'
	zoom        bool   = true
	static_zoom bool   = true
}

// Keep this device-local. A missing or invalid preference must never opt
// someone into using the front camera.
fn load_circle_settings(dir string) CircleSettings {
	data := os.read_file(os.join_path(dir, 'video-message-settings')) or { return CircleSettings{} }
	parts := data.split(',')
	if parts.len != 3 || parts[0] !in ['ask', 'rear', 'front'] || parts[1] !in ['true', 'false'] || parts[2] !in [
		'true',
		'false',
	] {
		return CircleSettings{}
	}
	return CircleSettings{ camera: parts[0], zoom: parts[1] == 'true', static_zoom: parts[2] == 'true' }
}

fn save_circle_settings(dir string, settings CircleSettings) ! {
	os.mkdir_all(dir)!
	path := os.join_path(dir, 'video-message-settings')
	tmp := path + '.tmp'
	os.write_file(tmp, '${settings.camera},${settings.zoom},${settings.static_zoom}')!
	os.rename(tmp, path) or {
		os.rm(tmp) or {}
		return err
	}
}

fn update_circle_settings(mut a App, id string) {
	if a.screen != .settings { return }
	mut next := a.circle_settings
	match id {
		'camera:ask', 'camera:front', 'camera:rear' { next.camera = id.all_after(':') }
		'circle_zoom' { next.zoom = !next.zoom }
		'circle_static' { next.static_zoom = !next.static_zoom }
		else { return }
	}
	save_circle_settings(platform_data_dir(), next) or {
		a.circle_save_failed = true
		return
	}
	a.circle_save_failed = false
	a.circle_settings = next
}

fn camera_label(camera string) string {
	return match camera {
		'front' { tr('Front') }
		'rear' { tr('Rear') }
		else { tr('Ask') }
	}
}

fn circle_settings_view(a &App, frame ui.Rect) ui.Element {
	w := frame.width
	button_w := (w - 12) / 3
	s := a.circle_settings
	mut children := [label(tr('Camera in Video Messages'), ui.rect(0, 0, w, 22), style(theme().dim, 13, true))]
	for i, camera in ['ask', 'rear', 'front'] {
		selected := s.camera == camera
		title := camera_label(camera)
		children << ui.Element{
			...ui.button('camera:${camera}', title, ui.rect(i * (button_w + 6), 26, button_w, 44),
				box(if selected { theme().outgoing } else { theme().input }, 8), centered(if selected {
					theme().accent_text
				} else {
					theme().text
				}, 13, selected))
			accessibility_label: if selected { '${title}, ${tr('Selected')}' } else { title }
		}
	}
	mut y := 78.0
	for i, id in ['circle_zoom', 'circle_static'] {
		title := if i == 0 { tr('Zoom Slider') } else { tr('Static Zoom') }
		detail := if i == 0 {
			tr('Show zoom controls below the camera.')
		} else {
			tr('Keep the zoom level when you lift your finger.')
		}
		children << ui.view('', ui.rect(0, y, w, 82), bordered_box(theme().panel, 10, theme().line), [
			label(title, ui.rect(12, 7, w - 84, 22), style(theme().text, 15, false)),
			label(detail, ui.rect(12, 30, w - 84, 48), ui.TextStyle{ color: theme().dim, size: 12, lines: 3 }),
			ui.switch_control(ui.SwitchConfig{
				id:                  id
				frame:               ui.rect(w - 70, 0, 60, 82)
				active:              if i == 0 { s.zoom } else { s.static_zoom }
				enabled:             i == 0 || s.zoom
				accessibility_label: title
				style:               ui.SwitchStyle{ active_track_color: theme().accent }
			}),
		])
		y += 90
	}
	if a.circle_save_failed {
		children << label(tr('Could not save video message settings'), ui.rect(0, y, w, 36), ui.TextStyle{ color: theme().danger, size: 13, lines: 2 })
		y += 40
	}
	return ui.view('circle_settings', ui.rect(frame.x, frame.y, w, y), ui.BoxStyle{ transparent: true }, children)
}

fn camera_choice(b ui.Rect) ui.Element {
	w := if b.width < 332 { b.width - 32 } else { 300.0 }
	mut buttons := [label(tr('Camera in Video Messages'), ui.rect(10, 6, w - 20, 46), centered(theme().text, 15, true))]
	for i, camera in ['rear', 'front'] {
		buttons << secondary_button('use_camera:${camera}', camera_label(camera), ui.rect(12, 56 + i * 52, w - 24, 44), true)
	}
	buttons << link_button('cancel_camera', tr('Cancel'), ui.rect(12, 160, w - 24, 44), theme().accent)
	return ui.view('camera_choice', b, ui.BoxStyle{ transparent: true }, [
		ui.button('cancel_camera_backdrop', '', b, ui.BoxStyle{ transparent: true }, ui.TextStyle{}),
		ui.view('', ui.rect((b.width - w) / 2, (b.height - 216) / 2, w, 216), box(theme().panel, 12), buttons),
	])
}
