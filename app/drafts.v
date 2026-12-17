// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import os
import x.json2

// Unsent composer text by chat, kept across app restarts like Telegram
// drafts. Threads keep their parent chat's text separately (threads.v).
const chat_drafts_file = 'chat-drafts.json'

struct StoredChatDrafts {
	user_id int
	drafts  map[string]string
}

fn load_chat_drafts(dir string, user_id int) map[int]string {
	mut drafts := map[int]string{}
	if user_id <= 0 {
		return drafts
	}
	raw := os.read_file(os.join_path(dir, chat_drafts_file)) or { return drafts }
	stored := json2.decode[StoredChatDrafts](raw) or { return drafts }
	if stored.user_id != user_id {
		return drafts
	}
	for id, text in stored.drafts {
		if id.int() > 0 && text != '' {
			drafts[id.int()] = text
		}
	}
	return drafts
}

fn save_chat_drafts(dir string, user_id int, drafts map[int]string) ! {
	path := os.join_path(dir, chat_drafts_file)
	if drafts.len == 0 {
		os.rm(path) or {}
		return
	}
	mut by_id := map[string]string{}
	for id, text in drafts {
		by_id[id.str()] = text
	}
	stored := StoredChatDrafts{
		user_id: user_id
		drafts:  by_id
	}
	os.mkdir_all(dir)!
	tmp := path + '.tmp'
	os.write_file(tmp, json2.encode(stored))!
	os.rename(tmp, path) or {
		os.rm(tmp) or {}
		return err
	}
}

fn ensure_chat_drafts(mut a App) {
	if a.chat_drafts_user == a.user_id {
		return
	}
	a.chat_drafts_user = a.user_id
	a.chat_drafts = load_chat_drafts(platform_data_dir(), a.user_id)
}

fn chat_draft(mut a App, chat_id int) string {
	ensure_chat_drafts(mut a)
	return a.chat_drafts[chat_id] or { '' }
}

fn set_chat_draft(mut a App, chat_id int, text string) {
	if a.user_id <= 0 || chat_id <= 0 {
		return
	}
	ensure_chat_drafts(mut a)
	if (a.chat_drafts[chat_id] or { '' }) == text {
		return
	}
	if text.trim_space() == '' {
		a.chat_drafts.delete(chat_id)
	} else {
		a.chat_drafts[chat_id] = text
	}
	save_chat_drafts(platform_data_dir(), a.user_id, a.chat_drafts) or {}
}

// remember_composer_draft keeps the open chat's composer text as its draft.
fn remember_composer_draft(mut a App, text string) {
	if a.screen == .chat && a.chat.thread_id == 0 && !a.thread_browser.open {
		set_chat_draft(mut a, a.chat.id, text)
	}
}

fn forget_chat_drafts(mut a App) {
	a.chat_drafts.clear()
	a.chat_drafts_user = 0
	os.rm(os.join_path(platform_data_dir(), chat_drafts_file)) or {}
}
