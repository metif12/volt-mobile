// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import ui

fn cats_pack() ApiStickerPack {
	return ApiStickerPack{
		id:           3
		name:         'Cats'
		is_installed: true
		stickers:     [ApiSticker{
			id:   41
			name: 'meow'
		}, ApiSticker{
			id:   42
			name: 'hehe'
		}]
	}
}

fn test_sticker_tokens_parse_and_fall_back_to_shortcodes() {
	token := message_sticker_token('<s:meow:41>'.runes(), 0) or { panic('no token') }
	assert token.name == 'meow' && token.id == 41 && token.end == 11
	for bad in ['<s::41>', '<s:meow:>', '<s:meow:41', '<s:me ow:41>', '<s:meow:12345678901>'] {
		assert message_sticker_token(bad.runes(), 0) == none
	}
	assert sticker_shortcodes('hi <s:meow:41> <s:bad> <s:x:7>') == 'hi :meow: <s:bad> :x:'
	assert notification_text('<s:meow:41>') == ':meow:'
}

fn test_typed_shortcodes_of_installed_stickers_become_tokens() {
	packs := [cats_pack()]
	emotes := {
		'hehe': true
	}
	text := ':meow: a:meow: <:meow:1> :hehe: `:meow:` :unknown: :meow::meow:'
	assert expand_sticker_shortcodes(text, packs, emotes) == '<s:meow:41> a:meow: <:meow:1> :hehe: `:meow:` :unknown: <s:meow:41><s:meow:41>'
	assert expand_sticker_shortcodes(':meow:', []ApiStickerPack{}, emotes) == ':meow:'
}

fn test_sticker_pack_links_and_numbers() {
	pack, sticker := parse_sticker_pack_link(' https://app.volt.im/stickers?pack=12 ')
	assert pack == 12 && sticker == 0
	pack2, sticker2 := parse_sticker_pack_link('https://app.volt.im/stickers?sticker=9#x')
	assert pack2 == 0 && sticker2 == 9
	pack3, _ := parse_sticker_pack_link('77')
	assert pack3 == 77
	pack4, sticker4 := parse_sticker_pack_link('cats')
	assert pack4 == 0 && sticker4 == 0
}

fn test_message_sticker_renders_large_alone_and_inline_with_text() {
	mut a := App{}
	msgs := [MsgItem{
		id:   1
		text: '<s:meow:41>'
	}, MsgItem{
		id:   2
		text: 'look <s:meow:41> here'
	}]
	a.transcript_layout.update(msgs, 350, false, a.chat, a.emotes)
	alone := a.transcript_layout.rows[0]
	assert alone.end - alone.y == message_meta_h + 2 * bubble_pad_y + standalone_emote_size
	bubble := message_bubble(mut a, msgs[0], alone, '1', 0, 0, false)
	buttons := bubble.children.filter(it.action_id == 'sticker_pack_of:41')
	assert buttons.len == 1
	assert buttons[0].accessibility_label == ':meow:'
	assert buttons[0].frame.height == standalone_emote_size
	inline := a.transcript_layout.rows[1]
	assert inline.lines.len == 1
	assert inline.lines[0].spans.len == 1
	assert inline.lines[0].spans[0].sticker == 41
	assert inline.lines[0].spans[0].size == inline_emote_size
}

fn test_sticker_picker_lists_installed_packs_before_built_in_emotes() {
	a := App{
		emotes:   {
			'pog': true
		}
		stickers: StickerPacks{
			loaded:    true
			installed: [cats_pack(), ApiStickerPack{
				id:   4
				name: 'Empty'
			}]
		}
	}
	picker := sticker_picker(a, ui.rect(0, 0, 300, sticker_picker_h))
	ids := picker.children.map(it.id).filter(it != '')
	assert ids == ['open_sticker_packs', 'custom_sticker:41', 'custom_sticker:42', 'sticker:pog']
	labels := picker.children.filter(it.kind == .label).map(it.text)
	assert labels == ['Cats', 'Built-in']
}

fn test_picking_a_pack_sticker_sends_its_token() {
	mut a := App{
		screen:      .chat
		chat:        ChatItem{
			id: 42
		}
		stickers:    StickerPacks{
			loaded:    true
			installed: [cats_pack()]
		}
		outbox_busy: true
	}
	toggle_sticker_picker(mut a)
	assert a.sticker_picker
	send_custom_sticker(mut a, 999)
	assert a.outbox.len == 0
	send_custom_sticker(mut a, 42)
	assert !a.sticker_picker
	assert a.outbox[0].item.text == '<s:hehe:42>'
}

fn test_sticker_manager_shows_owner_and_shared_pack_actions() {
	mut own := cats_pack()
	own.is_owner = true
	a := App{
		stickers: StickerPacks{
			open:      true
			loaded:    true
			installed: [own]
			shared:    ApiStickerPack{
				id:   9
				name: 'Dogs'
			}
		}
	}
	view := sticker_packs_view(a, ui.rect(0, 0, 400, 800), 0)
	mut ids := []string{}
	collect_ids(view, mut ids)
	for id in ['sticker_pack_link', 'sticker_pack_find', 'sticker_pack_name', 'sticker_pack_create',
		'sticker_pack_install:9', 'sticker_add:3', 'sticker_pack_delete:3', 'sticker_cell:3:41'] {
		assert id in ids, id
	}
	assert 'sticker_pack_remove:3' !in ids
}

fn collect_ids(e ui.Element, mut ids []string) {
	if e.id != '' {
		ids << e.id
	}
	for child in e.children {
		collect_ids(child, mut ids)
	}
}

fn test_sticker_manager_offers_a_telegram_import() {
	a := App{
		stickers: StickerPacks{
			open:      true
			loaded:    true
			importing: true
			busy:      true
		}
	}
	view := sticker_packs_view(a, ui.rect(0, 0, 400, 800), 0)
	mut ids := []string{}
	collect_ids(view, mut ids)
	assert 'sticker_telegram_link' in ids
	assert 'sticker_pack_import' in ids
	mut a2 := App{
		stickers: StickerPacks{
			open: true
		}
	}
	import_telegram_sticker_set(mut a2)
	assert !a2.stickers.busy
	assert a2.stickers.error.contains('addstickers')
}
