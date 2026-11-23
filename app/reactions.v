module main

import math
import ui2

const quick_reactions = ['👍', '❤️', '🔥', '👏', '😁', '🎉', '👎', '🥰', '🤔',
	'😢', '😱', '🤡']
const quick_reaction_names = ['Thumbs up', 'Heart', 'Fire', 'Clapping hands', 'Grinning face',
	'Party popper', 'Thumbs down', 'Smiling face with hearts', 'Thinking face', 'Crying face',
	'Face screaming in fear', 'Clown face']
const reaction_action_w = 32.0
const reaction_chip_h = 26.0
const reaction_gap = 4.0
const reaction_error = 'Could not update the reaction.'

fn begin_reaction(mut a App, id int) {
	i := message_index(a.msgs, id)
	if a.screen != .chat || id <= 0 || i == a.msgs.len || a.msgs[i].id != id {
		return
	}
	volt_dismiss_keyboard()
	a.reaction_target = id
}

fn toggle_reaction(mut a App, id int, emoji string) {
	i := message_index(a.msgs, id)
	if a.screen != .chat || id <= 0 || i == a.msgs.len || a.msgs[i].id != id || emoji == '' {
		return
	}
	chat_id := a.chat.id
	key := '${id}:${emoji}'
	if key in a.pending_reactions {
		return
	}
	a.pending_reactions[key] = true
	gen := a.session_gen
	c := a.crypto()
	spawn fn [gen, c, chat_id, id, emoji, key] () {
		raw := c.api.toggle_reaction(chat_id, id, emoji) or {
			post(gen, fn [chat_id, key] (mut a App) {
				a.pending_reactions.delete(key)
				if a.screen == .chat && a.chat.id == chat_id {
					a.status = reaction_error
				}
			})
			return
		}
		mut cr := c
		msg := cr.decrypt_item(raw, mut map[string]bool{})
		post(gen, fn [key, msg] (mut a App) {
			a.pending_reactions.delete(key)
			if a.screen == .chat && a.chat.id == msg.chat_id && a.status == reaction_error {
				a.status = ''
			}
			apply_message_change(mut a, msg)
		})
	}()
}

fn reaction_action(id int, x f64, y f64, over_image bool) ui2.Element {
	background := if over_image { box(c_panel, 6) } else { ui2.BoxStyle{ transparent: true } }
	return ui2.Element{
		...ui2.button('reaction_picker:${id}', '☺', ui2.rect(x, y, reaction_action_w, line_h),
			background, centered(if over_image { c_text } else { c_dim }, 18, false))
		accessibility_label: 'Add reaction'
	}
}

fn reaction_picker(b ui2.Rect, bottom f64) ui2.Element {
	width := math.min(304.0, b.width - 2 * pad)
	cell := (width - 16) / 6
	height := 2 * cell + 16
	mut buttons := []ui2.Element{cap: quick_reactions.len}
	for i, emoji in quick_reactions {
		buttons << ui2.Element{
			...ui2.button('reaction_choice:${emoji}', if emoji == '❤️' {
				'❤︎'
			} else {
				emoji
			},
				ui2.rect(8 + (i % 6) * cell, 8 + (i / 6) * cell, cell, cell),
				box(c_input, 8), centered(c_text, 23, false))
			accessibility_label: quick_reaction_names[i]
		}
	}
	return ui2.view('reaction_picker', b, ui2.BoxStyle{ transparent: true }, [
		ui2.Element{
			...ui2.button('close_reaction_picker', '', b, ui2.BoxStyle{ transparent: true },
				ui2.TextStyle{})
			accessibility_label: 'Close reaction picker'
		},
		ui2.view('quick_reactions', ui2.rect((b.width - width) / 2, b.height - bottom - height - pad,
			width, height), box(c_panel, 12), buttons),
	])
}

fn reaction_frames(reactions []ApiReaction, width f64, right_aligned bool) []ui2.Rect {
	mut frames := []ui2.Rect{cap: reactions.len}
	mut x := 0.0
	mut y := reaction_gap
	for reaction in reactions {
		chip_width := math.min(width, 30 + 9 * reaction.count.str().len)
		if x > 0 && x + chip_width > width {
			x = 0
			y += reaction_chip_h + reaction_gap
		}
		frames << ui2.rect(if right_aligned { width - x - chip_width } else { x }, y,
			chip_width, reaction_chip_h)
		x += chip_width + reaction_gap
	}
	return frames
}

fn reaction_chip(m MsgItem, reaction ApiReaction, user_id int, frame ui2.Rect) ui2.Element {
	selected := user_id in reaction.user_ids
	emoji := reaction.name
	index := quick_reactions.index(if emoji == '❤' { '❤️' } else { emoji })
	name := if index >= 0 { quick_reaction_names[index] } else { emoji }
	return ui2.Element{
		...ui2.button('reaction:${m.id}:${emoji}', '${emoji} ${reaction.count}', frame,
			box(if selected { c_outgoing } else { c_panel }, 13),
			centered(if selected { c_accent } else { c_text }, 14, false))
		accessibility_label: '${name}, ${reaction.count}'
		accessibility_value: if selected { 'Selected' } else { '' }
	}
}
