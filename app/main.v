// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import ui

const app_version = '0.3.0'

fn main() {
	$if ios {
		ui.run(build, on_event)
	} $else $if !android {
		$if macos && ui_custom_rendering ? {
			ui.on_scroll(fn (_ string) {})
		}
		ui.on_key_event(on_key_event)
		ui.run_window('Volt', 400, 820, build, on_event)
	}
}

fn build() ui.Element {
	mut a := app()
	if !a.started {
		start(mut a)
	}
	drain_inbox(mut a)
	voice_media_events(mut a)
	call_modal := a.call.is_modal(a.call_notice)
	if platform_take_paste() && a.screen == .chat && a.image_viewer.path == '' && !a.stickers.open
		&& a.music.profile.user_id == 0 && !a.media.open && !a.history_search.open && !a.rename_contact.open && !a.thread_browser.open
		&& thread_can_send(a) && a.voice_draft.id == 0 && a.message_edit.message.id == 0
		&& a.message_delete.message.id == 0 && a.message_actions_target == 0
		&& a.voice_transcript.id == 0 && a.reaction_target == 0 && !call_modal {
		paste_image(mut a)
	}
	if req := platform_take_open_chat() {
		a.image_viewer = ImageViewer{}
		reset_chat_media(mut a)
		open_chat_request(mut a, req)
	}
	if photo := platform_take_photo() {
		finish_photo_pick(mut a, photo)
	}
	if result := platform_take_gallery_result() {
		a.status = gallery_status(result)
	}
	$if android {
		update_share_destination(mut a)
	}
	viewing := viewing_for(a)
	if viewing != a.viewing {
		a.viewing = viewing
		platform_set_viewing(viewing)
	}
	send_read_receipt(mut a)
	if !composer_typing_available(a) {
		stop_composer_typing(mut a)
	}
	if a.screen != .chat || a.thread_browser.open {
		clear_chat_typing(mut a)
	}
	platform_set_back_enabled(mut a, call_modal
		|| a.screen in [.chat, .settings, .unlock, .music] || a.music.profile.user_id > 0 || a.stickers.open
		|| (a.screen == .home && (a.server.id > 0 || a.incoming_share.payload != '')))
	// The keyboard coming up shrinks the transcript from below; keep the
	// newest messages in view.
	inset := bottom_inset()
	if inset > a.bottom_inset && a.screen == .chat && a.message_edit.message.id == 0 {
		a.scroll_bottom = 2
	}
	a.bottom_inset = inset
	full := volt_bounds()
	top := top_inset()
	content_top := top + if a.call.minimized { call_return_bar_h } else { 0.0 }
	has_player := a.music.track.id != '' && a.screen in [.home, .chat, .music, .settings]
	b := ui.rect(0, 0, full.width, full.height - if has_player { music_player_h } else { 0.0 })
	mut children := []ui.Element{}
	// Chat overlays cover only the conversation pane in the two-pane layout.
	mut chat_pane := b
	if two_pane(b.width) && a.screen in [.home, .chat] {
		list_w, content_w := two_pane_widths(b.width)
		chat_pane = ui.rect(list_w, 0, content_w, b.height)
		children << ui.view('chat_list_pane', ui.rect(0, 0, list_w, b.height), box(theme().bg, 0), home_screen(mut a,
			ui.rect(0, 0, list_w, b.height), content_top))
		conversation := if a.screen == .chat {
			if a.thread_browser.open {
				thread_browser_view(a, ui.rect(0, 0, content_w, b.height), content_top)
			} else {
				chat_screen(mut a, ui.rect(0, 0, content_w, b.height), content_top)
			}
		} else {
			[empty_conversation(content_w, b.height)]
		}
		children << ui.view('conversation_pane', chat_pane, box(if a.screen == .chat {
			chat_panel_color(a.appearance.saved.color)
		} else {
			theme().bg
		}, 0), conversation)
	} else if two_pane(b.width) && a.screen == .settings {
		content_w := if b.width > settings_max_w { settings_max_w } else { b.width }
		children << ui.view('settings_pane', ui.rect((b.width - content_w) / 2, 0, content_w,
			b.height), box(theme().bg, 0), settings_screen(mut a, ui.rect(0, 0, content_w, b.height),
			content_top))
	} else {
		children = match a.screen {
			.login { login_screen(a, b, top) }
			.unlock { unlock_screen(a, b, top) }
			.home { home_screen(mut a, b, content_top) }
			.chat {
				if a.thread_browser.open {
					thread_browser_view(a, b, content_top)
				} else {
					chat_screen(mut a, b, content_top)
				}
			}
			.settings { settings_screen(mut a, b, content_top) }
			.music { music_library_view(a, b, content_top) }
		}
	}
	if a.call.minimized {
		children << primary_button('call_restore', tr('Return to call'),
			ui.rect(0, top, b.width, call_return_bar_h), true)
	}
	if has_player {
		children << music_player_view(a, ui.rect(0, b.height - a.bottom_inset, b.width, music_player_h))
	}
	if a.stickers.open {
		children << sticker_packs_view(a, b, top)
	}
	if a.music.profile.user_id > 0 {
		children << music_profile_view(mut a, full)
	}
	pump_avatars(mut a)
	pump_sticker_images(mut a)
	sync_voice_video(mut a, b, top)
	if a.image_viewer.path != '' {
		children << image_viewer(mut a, b, top)
	}
	if a.media.open && a.screen == .chat {
		children << in_chat_pane(chat_pane, media_gallery(mut a, ui.rect(0, 0, chat_pane.width,
			chat_pane.height), content_top))
	}
	if a.history_search.open && a.screen == .chat {
		children << in_chat_pane(chat_pane, history_search_view(a, ui.rect(0, 0, chat_pane.width,
			chat_pane.height), content_top))
	}
	if a.storage.open && (a.screen != .settings || a.music.profile.user_id > 0) {
		close_storage(mut a)
	}
	if a.storage.open {
		children << storage_view(mut a, b, content_top)
	}
	if a.rename_contact.open {
		children << contact_rename_dialog(a, b)
	}
	if a.message_actions_target > 0 {
		actions := active_message_actions(a)
		if actions.len > 0 {
			children << message_actions_dialog(actions, b, top, a.bottom_inset)
		} else {
			a.message_actions_target = 0
		}
	}
	if a.message_edit.message.id > 0 {
		children << message_edit_dialog(a, b)
	}
	if a.message_delete.message.id > 0 {
		children << message_delete_dialog(a, b)
	}
	if a.reaction_target > 0 {
		children << reaction_picker(b, a.bottom_inset)
	}
	if a.pending_image.bytes.len > 0 {
		children << send_image_dialog(b, top, a.bottom_inset, a.pending_image)
	}
	if a.choosing_camera && a.screen == .chat {
		children << camera_choice(b)
	}
	if a.voice_draft.id != 0 {
		children << voice_draft_view(a, b)
	}
	if a.voice_transcript.id != 0 {
		children << voice_transcript_view(a.voice_transcript, b)
	}
	if call_modal {
		children << voice_call_view(a.call, a.call_notice, b, top, a.bottom_inset)
	}
	if a.screen == .chat && a.bot_callback.chat_id == a.chat.id && a.bot_callback.notice != '' {
		children << in_chat_pane(chat_pane, bot_callback_feedback(a.bot_callback, ui.rect(0, 0,
			chat_pane.width, chat_pane.height), content_top))
	}
	return ui.screen(if a.screen == .chat {
		chat_panel_color(a.appearance.saved.color)
	} else {
		theme().bg
	},
		children)
}

fn go_back(mut a App) {
	if a.storage.open {
		close_storage(mut a)
		return
	}
	if a.music.profile.user_id > 0 {
		close_music_profile(mut a)
		return
	}
	if a.voice_draft.id != 0 {
		if a.voice_draft.phase != .sending {
			clear_voice_draft(mut a)
		}
		return
	}
	if a.call.phase != .idle && !a.call.minimized {
		voice_action(mut a, 'back')
		return
	}
	if a.call_notice != '' {
		a.call_notice = ''
		return
	}
	if sticker_back(mut a) {
		return
	}
	if a.image_viewer.path != '' {
		a.image_viewer = ImageViewer{}
		return
	}
	if a.pending_image.bytes.len > 0 {
		discard_pending_image(mut a)
		return
	}
	if a.message_actions_target > 0 {
		a.message_actions_target = 0
		return
	}
	if a.reaction_target > 0 {
		a.reaction_target = 0
		return
	}
	if a.sticker_picker {
		a.sticker_picker = false
		return
	}
	if a.media.open {
		reset_chat_media(mut a)
		return
	}
	if a.history_search.open {
		close_history_search(mut a)
		return
	}
	if a.rename_contact.open {
		close_contact_rename(mut a)
		return
	}
	if a.message_edit.message.id > 0 {
		if !a.message_edit.saving {
			close_message_edit(mut a)
		}
		return
	}
	if a.message_delete.message.id > 0 {
		if !a.message_delete.busy {
			a.message_delete = MessageDelete{}
		}
		return
	}
	if a.thread_browser.open {
		return_from_thread_browser(mut a)
		return
	}
	if a.screen == .chat && a.chat.thread_id > 0 {
		leave_thread(mut a)
		return
	}
	match a.screen {
		.chat, .settings {
			if a.screen == .settings {
				if !a.wallpaper.busy {
					a.wallpaper.discard_draft()
				}
				if a.photo_pick.wallpaper {
					a.photo_pick = PhotoPick{}
				}
			}
			leave_chat(mut a)
		}
		.home {
			if a.incoming_share.payload != '' && (a.tab == .direct || a.server.id == 0) {
				a.incoming_share = IncomingShare{}
			} else if a.server.id > 0 {
				a.server = ServerItem{}
				a.channels = []
			}
		}
		.unlock {
			logout(mut a, '')
		}
		.music {
			if !a.music.busy && a.music.picking == '' {
				a.screen = a.music.origin
			}
		}
		.login {}
	}
}

// leave_chat closes the open conversation and returns to the chat list.
fn leave_chat(mut a App) {
	reset_chat_media(mut a)
	if a.history_search.open {
		close_history_search(mut a)
	}
	if a.thread_browser.open {
		close_thread_browser(mut a)
	}
	stop_voice_playback(mut a)
	volt_dismiss_keyboard()
	a.reply_to_id = 0
	a.status = ''
	a.screen = .home
}

// in_chat_pane places a chat overlay built at the pane's origin over the
// conversation pane.
fn in_chat_pane(pane ui.Rect, overlay ui.Element) ui.Element {
	if pane.x == 0 {
		return overlay
	}
	return ui.view('', pane, ui.BoxStyle{ transparent: true }, [overlay])
}

// on_key_event catches Cmd+V (Ctrl+V) with an image on the clipboard before
// the composer pastes it as nothing. iOS has its own key command
// (platform_ios.h), and Android handles paste in the native text field.
fn on_key_event(event ui.KeyEvent) {
	$if !ios && !android {
		mut a := app()
		if a.music.profile.user_id > 0 || a.stickers.open || a.storage.open || a.media.open || a.history_search.open || a.rename_contact.open || a.thread_browser.open || a.reaction_target > 0
			|| a.pending_image.bytes.len > 0 || a.voice_draft.id != 0 || a.message_edit.message.id > 0
			|| a.message_delete.message.id > 0 || a.message_actions_target > 0 {
			if event.code == .escape {
				go_back(mut a)
				ui.consume_key()
				volt_refresh()
			}
			return
		}
		if event.code != .v || !(event.cmd || event.ctrl) || event.shift || event.alt {
			return
		}
		if a.screen != .chat || a.image_viewer.path != '' || a.voice_draft.id != 0
			|| !thread_can_send(a) || !platform_clipboard_has_image() {
			return
		}
		ui.consume_key()
		paste_image(mut a)
		volt_refresh()
	}
}

fn on_event(id string) {
	mut a := app()
	if a.call.is_modal(a.call_notice) || (a.call.minimized && id == 'call_restore') {
		voice_action(mut a, id)
		volt_refresh()
		return
	}
	// The music player bar stays visible below the storage view.
	if a.storage.open && (id == 'back' || id.starts_with('storage_')) {
		storage_action(mut a, id)
		volt_refresh()
		return
	}
	if a.music.profile.user_id > 0 {
		if id in ['back', 'close_music_profile', 'music_profile_backdrop'] {
			close_music_profile(mut a)
			volt_refresh()
		}
		return
	}
	if a.stickers.open {
		sticker_pack_action(mut a, id)
		volt_refresh()
		return
	}
	if a.voice_transcript.id != 0 {
		match id {
			'back', 'close_voice_transcript', 'close_voice_transcript_backdrop' {
				close_voice_transcript(mut a)
			}
			'download_transcript_model' { download_voice_transcript_model(mut a) }
			else {}
		}
		volt_refresh()
		return
	}
	if a.choosing_camera {
		if id in ['use_camera:rear', 'use_camera:front'] {
			a.choosing_camera = false
			start_circle(mut a, id.all_after(':'))
		} else if id in ['back', 'record_cancel', 'cancel_camera', 'cancel_camera_backdrop'] {
			a.choosing_camera = false
		}
		volt_refresh()
		return
	}
	if a.voice_draft.id != 0 {
		match id {
			'record_release' { release_voice_draft(mut a) }
			'record_cancel' { clear_voice_draft(mut a) }
			'voice_stop' { stop_voice_draft(mut a) }
			'voice_preview' { preview_voice_draft(mut a) }
			'voice_send' { send_voice_draft(mut a) }
			'voice_discard', 'back' { go_back(mut a) }
			else {}
		}
		volt_refresh()
		return
	}
	if a.image_viewer.path != '' {
		if image_viewer_event(mut a, id) {
			volt_refresh()
			return
		}
		if id.starts_with('image_open:') {
			open_image(mut a, id.all_after(':'))
			volt_refresh()
		} else if id == 'close_image' || id == 'back' {
			go_back(mut a)
			volt_refresh()
		}
		return
	}
	if a.pending_image.bytes.len > 0 {
		match id {
			'send_normal_image', 'send_blurred_image' {
				send_image(mut a, id == 'send_blurred_image')
			}
			'cancel_image', 'cancel_image_backdrop', 'back' { discard_pending_image(mut a) }
			else {}
		}
		volt_refresh()
		return
	}
	if a.reaction_target > 0 {
		if id.starts_with('reaction_choice:') {
			toggle_reaction(mut a, a.reaction_target, id.all_after(':'))
			a.reaction_target = 0
		} else if id == 'close_reaction_picker' || id == 'back' {
			a.reaction_target = 0
		}
		volt_refresh()
		return
	}
	if a.media.open {
		match id {
			'back' { reset_chat_media(mut a) }
			'media_older' { load_chat_media(mut a) }
			'media_images' { a.media.show_videos = false }
			'media_videos' { a.media.show_videos = true }
			else {
				if id.starts_with('media_jump:') {
					jump_from_media(mut a, id.all_after(':').int())
				} else if id.starts_with('video:') {
					open_video_attachment(mut a, id.all_after(':').int())
				}
			}
		}
		volt_refresh()
		return
	}
	if a.screen == .chat && a.bot_callback.chat_id == a.chat.id && a.bot_callback.alert {
		if id in ['dismiss_bot_callback', 'back'] {
			a.bot_callback.notice = ''
			a.bot_callback.alert = false
		}
		volt_refresh()
		return
	}
	if a.rename_contact.open {
		match id {
			'save_contact_nickname' { save_contact_nickname(mut a) }
			'cancel_contact_rename', 'cancel_contact_rename_backdrop', 'back' {
				close_contact_rename(mut a)
			}
			else {}
		}
		volt_refresh()
		return
	}
	if a.message_edit.message.id > 0 {
		match id {
			'save_message_edit' { save_message_edit(mut a) }
			'cancel_message_edit', 'cancel_message_edit_backdrop', 'back' { go_back(mut a) }
			else {}
		}
		volt_refresh()
		return
	}
	if a.message_delete.message.id > 0 {
		match id {
			'confirm_message_delete' { confirm_message_delete(mut a) }
			'cancel_message_delete', 'cancel_message_delete_backdrop', 'back' { go_back(mut a) }
			else {}
		}
		volt_refresh()
		return
	}
	if a.message_actions_target > 0 && !accept_message_action(mut a, id) {
		volt_refresh()
		return
	}
	if a.history_search.open {
		match id {
			'back' { close_history_search(mut a) }
			'search_submit' { start_history_search(mut a) }
			'retry_pins' { load_pinned_messages(mut a) }
			else {
				if id.starts_with('search_jump:') {
					message_id := id.all_after(':').int()
					if a.history_search.results.any(it.id == message_id) {
						close_history_search(mut a)
						jump_to_chat_message(mut a, message_id)
					}
				}
			}
		}
		volt_refresh()
		return
	}
	if a.thread_browser.open {
		match id {
			'back' { return_from_thread_browser(mut a) }
			'threads_older' { load_thread_list(mut a) }
			else {
				if id.starts_with('thread:') {
					open_thread(mut a, id.all_after(':').int())
				}
			}
		}
		volt_refresh()
		return
	}
	match id {
		'open_threads' {
			open_thread_browser(mut a)
		}
		'rename_contact' {
			open_contact_rename(mut a)
		}
		'language:auto', 'language:en', 'language:ru', 'language:ja' {
			if a.screen in [.login, .settings] {
				set_interface_language(mut a, interface_language_from_code(id.all_after(':')))
			}
		}
		'open_media' {
			open_chat_media(mut a)
		}
		'open_pinned_messages' {
			open_pinned_messages(mut a)
		}
		'open_storage' {
			open_storage(mut a)
		}
		'pinned_jump' {
			if a.chat_pins.items.len > 0 {
				pin := a.chat_pins.items[a.chat_pins.index]
				a.chat_pins.index = next_pin_index(a.chat_pins.index, a.chat_pins.items.len)
				jump_to_chat_message(mut a, pin.id)
			}
		}
		'pinned_hide' {
			a.chat_pins.hidden = true
		}
		'open_history_search' {
			open_history_search(mut a)
		}
		'register' {
			if a.screen == .login && !a.busy {
				a.status = if platform_open_browser(base_url + '/register', false) {
					''
				} else {
					'Could not open the link'
				}
			}
		}
		'login_next' {
			volt_focus('login_pass')
		}
		'login' {
			do_login(mut a)
		}
		'unlock' {
			do_unlock(mut a)
		}
		'logout' {
			logout(mut a, '')
		}
		'settings' {
			if a.screen == .chat {
				// The two-pane chat list stays visible beside an open chat.
				leave_chat(mut a)
			}
			stop_voice_playback(mut a)
			a.status = ''
			a.screen = .settings
			volt_set_text(display_name_field, a.display_name.value)
			update_display_name(mut a, none)
			update_message_alignment(mut a, none)
			update_chat_appearance(mut a, none)
			load_wallpaper(mut a)
		}
		'save_display_name' {
			save_display_name(mut a)
		}
		'retry_display_name' {
			if a.screen == .settings {
				update_display_name(mut a, none)
			}
		}
		'dark_theme' {
			if a.screen == .settings {
				toggle_dark_theme(mut a, platform_data_dir())
			}
		}
		'mobile_messages_left' {
			update_message_alignment(mut a, !a.mobile_messages_left)
		}
		'nice_emoji' {
			platform_toggle_nice_emoji()
		}
		'back', 'servers_back' {
			go_back(mut a)
		}
		'tab:direct' {
			a.tab = .direct
		}
		'tab:servers' {
			a.tab = .servers
		}
		'cancel_share' {
			a.incoming_share = IncomingShare{}
		}
		'open_web_workspace' {
			if !platform_open_browser(base_url + '/mobile/workspace', true) {
				a.status = 'Could not open the web workspace'
			}
		}
		'web_workspace_return' {
			if chat_list_visible(a) && a.private_key.is_valid() {
				load_home(mut a)
				update_display_name(mut a, none)
				update_message_alignment(mut a, none)
				update_chat_appearance(mut a, none)
				load_wallpaper(mut a)
				load_sticker_packs(mut a)
			}
		}
		'retry' {
			a.status = ''
			if a.private_key.is_valid() {
				load_home(mut a)
			} else {
				resume_session(mut a)
			}
		}
		'open_music' {
			open_music_library(mut a)
		}
		'open_music_library' {
			if a.screen == .chat {
				leave_chat(mut a)
			}
			open_music_library(mut a)
		}
		'pick_music' {
			pick_music(mut a)
		}
		'import_telegram_music' {
			open_telegram_music_import(mut a)
		}
		'music_toggle' {
			toggle_music(mut a)
		}
		'music_stop' {
			stop_music(mut a)
		}
		'music_repeat' {
			cycle_music_repeat(mut a)
		}
		'music_next' {
			skip_music(mut a, 1)
		}
		'music_previous' {
			skip_music(mut a, -1)
		}
		'music_rewind' {
			seek_music(mut a, -15000)
		}
		'music_forward' {
			seek_music(mut a, 15000)
		}
		'own_music_profile' {
			open_music_profile(mut a, a.user_id, a.visible_name())
		}
		'chat_music_profile' {
			if a.screen == .chat && a.chat.contact_user_id > 0 {
				open_music_profile(mut a, a.chat.contact_user_id, a.chat.display_name())
			}
		}
		'camera:ask', 'camera:rear', 'camera:front', 'circle_zoom', 'circle_static' {
			update_circle_settings(mut a, id)
		}
		'record_message' {
			a.video_mode = !a.video_mode
		}
		'record_hold' {
			if a.video_mode {
				start_circle(mut a, a.circle_settings.camera)
			} else {
				start_voice_draft(mut a)
			}
		}
		'send' {
			send_current(mut a)
		}
		'toggle_stickers' {
			toggle_sticker_picker(mut a)
		}
		'panel_tab:stickers' {
			a.panel_tab = .stickers
		}
		'panel_tab:emoji' {
			a.panel_tab = .emoji
		}
		'emoji_search_changed' {
			a.emoji_search = volt_text('emoji_search').trim_space()
		}
		'open_sticker_packs' {
			open_sticker_packs(mut a)
		}
		'composer_changed' {
			remember_composer_draft(mut a, volt_text('composer'))
			composer_typing_changed(mut a)
		}
		'cancel_reply' {
			a.reply_to_id = 0
		}
		'older' {
			load_older(mut a)
		}
		'paste_image' {
			paste_image(mut a)
		}
		'pick_photo' {
			pick_photo(mut a)
		}
		'choose_wallpaper' {
			pick_wallpaper(mut a)
		}
		'remove_wallpaper' {
			if a.screen == .settings && !a.wallpaper.busy && a.photo_pick.request == 0 {
				set_wallpaper_draft(mut a, WallpaperImage{})
			}
		}
		'cancel_wallpaper' {
			if a.screen == .settings && !a.wallpaper.busy && a.photo_pick.request == 0 {
				a.wallpaper.discard_draft()
			}
		}
		'save_wallpaper' {
			save_wallpaper(mut a)
		}
		'link_previews_enabled' {
			set_link_previews_enabled(mut a, !a.link_previews_enabled)
		}
		'hide_chat_avatars' {
			if a.screen == .settings && !a.appearance.busy {
				a.appearance.hide_chat_avatars = !a.appearance.hide_chat_avatars
			}
		}
		'save_chat_appearance' {
			save_appearance(mut a)
		}
		'appearance_font:system', 'appearance_font:serif', 'appearance_font:monospace' {
			set_appearance_font(mut a, id.all_after(':'))
		}
		'reset_chat_color' {
			volt_set_text(appearance_color_field, '')
		}
		transparency_slider {
			$if !android {
				update_transparency_draft(mut a, ui.slider_value(transparency_slider))
			}
		}
		'call_start' {
			if a.call.phase == .idle && platform_voice_supported() && a.chat.can_call
				&& a.chat.thread_id == 0 {
				a.call = VoiceCall{ phase: .choosing }
				volt_dismiss_keyboard()
			}
		}
		'notification_settings' {
			platform_open_notification_settings()
		}
		'battery_settings' {
			platform_open_battery_settings()
		}
		else {
			if id.starts_with('emoji_category:') {
				a.emoji_category = id.all_after(':').int()
			} else if id.starts_with('emoji:') {
				insert_emoji(mut a, id.all_after(':'))
			} else if id.starts_with('bot_callback:') {
				press_bot_button(mut a, id)
			} else if id.starts_with('slider:${transparency_slider}:') {
				update_transparency_draft(mut a, id.all_after_last(':').f64())
			} else if id.starts_with('chat:') {
				chat_id := id.all_after(':').int()
				if is_open_chat(a, chat_id) {
					return
				}
				for chat in a.dms {
					if chat.id == chat_id {
						open_selected_chat(mut a, chat)
						break
					}
				}
			} else if id.starts_with('channel:') {
				chat_id := id.all_after(':').int()
				if is_open_chat(a, chat_id) {
					return
				}
				for chat in a.channels {
					if chat.id == chat_id {
						open_selected_chat(mut a, chat)
						break
					}
				}
			} else if id.starts_with('transcribe_voice:') {
				transcribe_voice_message(mut a, id.all_after(':').int())
			} else if id.starts_with('music_message:') {
				open_music_message(mut a, id.all_after(':').int())
			} else if id.starts_with('music_play:') && a.screen == .music {
				if track := read_music_track(a.user_id, id.all_after(':')) {
					play_music(mut a, track)
				}
			} else if id.starts_with('music_share:') {
				share_music(mut a, id.all_after(':'))
			} else if id.starts_with('video:') {
				open_video_attachment(mut a, id.all_after(':').int())
			} else if id.starts_with('play_voice:') {
				play_voice_message(mut a, id.all_after(':').int())
			} else if id.starts_with('open_message_link:') {
				url := id.all_after(':')
				if a.screen == .chat && valid_message_link(url) && !platform_open_browser(url, false) {
					a.status = 'Could not open the link'
				}
			} else if id.starts_with('sticker:') {
				send_sticker(mut a, id.all_after(':'))
			} else if id.starts_with('custom_sticker:') {
				send_custom_sticker(mut a, id.all_after(':').int())
			} else if id.starts_with('sticker_pack_of:') {
				if a.screen == .chat {
					open_sticker_packs(mut a)
					show_sticker_pack(mut a, 0, id.all_after(':').int())
				}
			} else if id.starts_with('resend:') {
				resend(mut a, id.all_after(':'))
			} else if id.starts_with('long:message_actions:') || id.starts_with('message_actions:') {
				if a.screen == .chat {
					a.message_actions_target = id.all_after_last(':').int()
					if active_message_actions(a).len > 0 {
						volt_dismiss_keyboard()
					} else {
						a.message_actions_target = 0
					}
				}
			} else if id.starts_with('thread:') {
				open_thread(mut a, id.all_after(':').int())
			} else if id.starts_with('reply:') {
				begin_reply(mut a, id.all_after(':').int())
			} else if id.starts_with('edit:') {
				begin_message_edit(mut a, id.all_after(':').int())
			} else if id.starts_with('pin:') {
				toggle_message_pin(mut a, id.all_after(':').int())
			} else if id.starts_with('save_to_gallery:') {
				save_message_to_gallery(mut a, id.all_after(':').int())
			} else if id.starts_with('delete:') {
				begin_message_delete(mut a, id.all_after(':').int())
			} else if id.starts_with('reply_jump:') {
				jump_to_chat_message(mut a, id.all_after(':').int())
			} else if id.starts_with('reaction_picker:') {
				begin_reaction(mut a, id.all_after(':').int())
			} else if id.starts_with('reaction:') {
				target := id.all_after(':')
				toggle_reaction(mut a, target.all_before(':').int(), target.all_after(':'))
			} else if id.starts_with('image_open:') {
				open_image(mut a, id.all_after(':'))
			} else if id.starts_with('image_reveal:') {
				a.revealed_images[id.all_after(':').int()] = true
			} else if id.starts_with('image_recover:') {
				target := id.all_after(':')
				recover_image(mut a, target.all_before(':').int(), target.all_after(':').int())
			} else if id.starts_with('image_retry:') {
				parts := id.split(':')
				if parts.len == 3 {
					retry_image(mut a, parts[1].int(), parts[2].int())
				}
			} else if id.starts_with('server:') {
				server_id := id.all_after(':').int()
				for server in a.servers {
					if server.id == server_id {
						open_server(mut a, server)
						break
					}
				}
			} else if id.starts_with('refresh:') {
				refresh_list(mut a, id.all_after(':'))
			}
		}
	}
	volt_refresh()
}
