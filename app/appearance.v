module main

import math
import strconv
import ui2

const appearance_color_field = 'appearance_color'
const default_interface_font = 'system'
const interface_font_choices = ['system', 'serif', 'monospace']
const transparency_slider = 'bubble_transparency'

struct AppearanceSettings {
mut:
	hide_chat_avatars bool = true
	font              string = default_interface_font
	saved             ChatAppearance
	transparency      int
	busy              bool
	error             string
}

fn update_chat_appearance(mut a App, change ?ChatAppearanceChange) {
	if a.appearance.busy || a.api.token == '' {
		return
	}
	a.appearance.busy = true
	a.appearance.error = ''
	gen := a.session_gen
	api := a.api
	spawn fn [gen, api, change] () {
		result := if update := change {
			api.save_chat_appearance(update)
		} else {
			api.chat_appearance()
		} or {
			message := if change == none {
				'Could not load chat appearance'
			} else {
				'Could not save chat appearance'
			}
			post(gen, fn [message] (mut a App) {
				a.appearance.busy = false
				a.appearance.error = message
			})
			return
		}
		post(gen, fn [result] (mut a App) {
			a.appearance.busy = false
			a.appearance.saved = result
			a.appearance.hide_chat_avatars = result.hide_chat_avatars or { true }
			a.appearance.font = result.preferred_font()
			a.appearance.transparency = result.bubble_transparency
			if a.screen == .settings {
				volt_set_text(appearance_color_field, result.color)
			}
		})
	}()
}

fn save_appearance(mut a App) {
	if a.screen != .settings || a.appearance.busy {
		return
	}
	color := volt_text(appearance_color_field).trim_space().to_lower()
	if color != '' && !valid_appearance_color(color) {
		a.appearance.error = 'Enter a color like #5865f2'
		return
	}
	saved := a.appearance.saved
	update := ChatAppearanceChange{
		hide_chat_avatars:   if a.appearance.hide_chat_avatars != (saved.hide_chat_avatars or { true }) {
			?bool(a.appearance.hide_chat_avatars)
		} else {
			none
		}
		interface_font:      if a.appearance.font != saved.preferred_font() {
			?string(a.appearance.font)
		} else {
			none
		}
		color:               if color != saved.color { ?string(color) } else { none }
		bubble_transparency: if a.appearance.transparency != saved.bubble_transparency {
			?int(a.appearance.transparency)
		} else {
			none
		}
	}
	volt_dismiss_keyboard()
	if update.color != none || update.bubble_transparency != none || update.interface_font != none
		|| update.hide_chat_avatars != none {
		update_chat_appearance(mut a, update)
	} else {
		a.appearance.error = ''
	}
}

fn (appearance &ChatAppearance) preferred_font() string {
	return if appearance.interface_font in interface_font_choices {
		appearance.interface_font
	} else {
		default_interface_font
	}
}

fn set_appearance_font(mut a App, font string) {
	if a.screen == .settings && !a.appearance.busy && font in interface_font_choices {
		a.appearance.font = font
	}
}

fn interface_font_family(font string, bold bool) string {
	$if android {
		return if font in ['serif', 'monospace'] { font } else { '' }
	} $else $if ios {
		return match font {
			'serif' {
				if bold { 'Georgia-Bold' } else { 'Georgia' }
			}
			'monospace' {
				if bold { 'Menlo-Bold' } else { 'Menlo-Regular' }
			}
			else { '' }
		}
	} $else {
		return match font {
			'serif' { 'Georgia' }
			'monospace' { 'Menlo' }
			else { '' }
		}
	}
}

fn valid_appearance_color(color string) bool {
	return color.len == 7 && color[0] == `#`
		&& color[1..].bytes().all(it.is_digit() || it in [`a`, `b`, `c`, `d`, `e`, `f`])
}

fn update_transparency_draft(mut a App, value f64) {
	if a.screen == .settings && !a.appearance.busy {
		a.appearance.transparency = int(math.round(math.clamp(value, 0.0, 100.0)))
	}
}

// Match CSS color-mix(in srgb, chat-bg 80%, custom-color).
fn chat_panel_color(color string) u32 {
	if !valid_appearance_color(color) {
		return c_bg
	}
	custom := u32(strconv.parse_uint(color[1..], 16, 24) or { return c_bg })
	mut mixed := u32(0)
	for shift in [0, 8, 16] {
		channel := (4 * ((c_bg >> shift) & 0xff) + ((custom >> shift) & 0xff) + 2) / 5
		mixed |= channel << shift
	}
	return mixed
}

fn message_bubble_style(own bool, transparency int, highlighted bool) ui2.BoxStyle {
	background := if own { c_outgoing } else { c_input }
	bg := if highlighted { bordered_box(background, 12, c_accent) } else { box(background, 12) }
	return ui2.BoxStyle{
		...bg
		opacity: 1.0 - math.clamp(f64(transparency), 0.0, 100.0) / 100.0
	}
}

fn appearance_setting(a &App, frame ui2.Rect) ui2.Element {
	w := frame.width - 24
	draft := a.appearance.transparency
	ready := !a.appearance.busy
	mut children := [
		label(tr('Bubble transparency'), ui2.rect(12, 8, w - 56, 24), style(c_text, 15, true)),
		label('${draft}%', ui2.rect(12 + w - 52, 8, 52, 24),
			ui2.TextStyle{ color: c_dim, size: 13, align: .right }),
		ui2.slider(ui2.SliderConfig{
			id:                  transparency_slider
			frame:               ui2.rect(12, 32, w, 44)
			value:               f64(draft)
			step:                1
			padding:             8
			value_track:         true
			enabled:             ready
			accessibility_label: tr('Bubble transparency')
			style:               ui2.SliderStyle{
				track_color:       c_line
				value_track_color: c_outgoing
				thumb_color:       c_accent
			}
		}),
		appearance_preview(a, ui2.rect(12, 80, w, 61)),
		label(tr('Chat color'), ui2.rect(12, 150, w, 20), style(c_text, 14, true)),
		ui2.Element{
			...ui2.text_field_with_submit(appearance_color_field, 'save_chat_appearance',
				'#1c1e26', a.appearance.saved.color, ui2.rect(12, 176, w - 86, 44), field_box(),
				style(c_text, 15, false), ui2.keyboard_default)
			accessibility_label: tr('Chat color')
			enabled:             ready
			autocorrect:         false
		},
		secondary_button('reset_chat_color', tr('Reset'), ui2.rect(w - 66, 176, 78, 44), ready),
		label(tr('Font'), ui2.rect(12, 230, w, 20), style(c_text, 14, true)),
	]
	button_w := (w - 12) / 3
	for i, font in interface_font_choices {
		title := tr(match font {
			'serif' { 'Serif' }
			'monospace' { 'Monospace' }
			else { 'System' }
		})
		selected := font == a.appearance.font
		children << ui2.Element{
			...ui2.button('appearance_font:${font}', title,
				ui2.rect(12 + i * (button_w + 6), 254, button_w, 44),
				box(if selected { c_outgoing } else { c_input }, 8),
				ui2.TextStyle{
					...centered(if selected { c_accent_text } else { c_text }, 12, selected)
					font_family: interface_font_family(font, selected)
				})
			accessibility_label: if selected { '${title}, ${tr('Selected')}' } else { title }
			enabled:             ready
		}
	}
	avatars_label := tr('Hide avatars in chats')
	children << label(avatars_label, ui2.rect(12, 308, w - 66, 44), ui2.TextStyle{
		color:  c_text
		size:   14
		lines:  2
		valign: .middle
	})
	children << ui2.switch_control(ui2.SwitchConfig{
		id:                  'hide_chat_avatars'
		frame:               ui2.rect(w - 48, 308, 60, 44)
		active:              a.appearance.hide_chat_avatars
		enabled:             ready
		accessibility_label: avatars_label
		style:               ui2.SwitchStyle{ active_track_color: c_accent }
	})
	children << primary_button('save_chat_appearance', if ready {
		tr('Save appearance')
	} else {
		tr('Working…')
	},
		ui2.rect(12, 362, w, 44), ready)
	mut h := 418.0
	if a.appearance.error != '' {
		for line in volt_wrap_text_to_width(error_text(a.appearance.error), style(c_danger, 13, false), w) {
			children << label(line, ui2.rect(12, h - 4, w, 18), style(c_danger, 13, false))
			h += 18
		}
		h += 6
	}
	return ui2.view('appearance_setting', ui2.rect(frame.x, frame.y, frame.width, h),
		bordered_box(c_panel, 10, c_line), children)
}

fn appearance_preview(a &App, frame ui2.Rect) ui2.Element {
	w := (frame.width - 30) / 2
	bg := chat_panel_color(a.appearance.saved.color)
	mut children := []ui2.Element{}
	if a.wallpaper.active.path != '' {
		children << wallpaper_view('appearance_wallpaper', ui2.rect(0, 0, frame.width, frame.height),
			a.wallpaper.active, true, bg)
	}
	for i, title in [tr('Received'), tr('Sent')] {
		children << ui2.view('', ui2.rect(10 + f64(i) * (w + 10), 13, w, 35),
			message_bubble_style(i == 1, a.appearance.transparency, false), [
				ui2.label('', title, ui2.rect(0, 0, w, 35), ui2.TextStyle{
					...centered(c_text, 13, false)
					font_family: interface_font_family(a.appearance.font, false)
				}),
			])
	}
	return ui2.view('appearance_preview', frame, box(bg, 8), children)
}
