// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import os
import ui

fn test_mobile_language_preference_can_be_changed_after_saving() {
	dir := os.join_path(os.temp_dir(), 'volt_language_test_${os.getpid()}')
	defer {
		os.rmdir_all(dir) or {}
	}
	assert load_interface_language(dir) == .automatic
	save_interface_language(dir, .russian) or { panic(err) }
	assert load_interface_language(dir) == .russian
	assert effective_interface_language(load_interface_language(dir)) == .russian
	save_interface_language(dir, .japanese) or { panic(err) }
	assert load_interface_language(dir) == .japanese
	assert effective_interface_language(load_interface_language(dir)) == .japanese
	save_interface_language(dir, .english) or { panic(err) }
	assert load_interface_language(dir) == .english
	assert effective_interface_language(load_interface_language(dir)) == .english
	save_interface_language(dir, .automatic) or { panic(err) }
	assert load_interface_language(dir) == .automatic
}

fn test_mobile_login_renders_the_selected_language() {
	mut a := app()
	defer {
		a.active_language = .english
		a.language = .automatic
	}
	bounds := ui.rect(0, 0, 320, 720)
	a.active_language = .russian
	a.language = .russian
	russian := login_screen(a, bounds, 0).last()
	assert russian.children.any(it.id == 'login_user' && it.placeholder == 'Имя пользователя')
	assert russian.children.any(it.id == 'register' && it.text == 'Создать аккаунт')
	assert russian.children.any(it.id == 'login' && it.text == 'Войти')
	a.active_language = .japanese
	a.language = .japanese
	japanese := login_screen(a, bounds, 0).last()
	assert japanese.children.any(it.id == 'login_user' && it.placeholder == 'ユーザー名')
	assert japanese.children.any(it.id == 'register' && it.text == 'アカウントを作成')
	assert japanese.children.any(it.id == 'login' && it.text == 'ログイン')
	picker := japanese.children.filter(it.id == 'interface_language')[0]
	assert picker.children.any(it.id == 'language:ja' && it.accessibility_label == '日本語, 選択済み')
	a.active_language = .english
	a.language = .english
	english := login_screen(a, bounds, 0).last()
	assert english.children.any(it.id == 'register' && it.text == 'Create account')
	assert english.children.any(it.id == 'login' && it.text == 'Sign in')
}

fn test_russian_message_labels_preserve_user_text() {
	text := '[encrypted message]'
	assert display_message_text(MsgItem{ text: text }, .russian) == text
	assert display_message_text(MsgItem{ text: text, decrypt_failed: true }, .russian) ==
		'[зашифрованное сообщение]'
	file := FileInfo{ id: 1, name: 'notes.pdf' }
	assert display_message_text(MsgItem{ file: file, text: file_row_text(file) }, .russian) ==
		'[Файл: notes.pdf]'
}

fn test_russian_search_count_uses_the_correct_plural() {
	assert search_match_count(0, .russian) == 'Совпадений нет'
	assert search_match_count(21, .russian) == '21 совпадение'
	assert search_match_count(22, .russian) == '22 совпадения'
	assert search_match_count(12, .russian) == '12 совпадений'
}

fn test_japanese_message_labels_and_search_count() {
	text := '[encrypted message]'
	assert display_message_text(MsgItem{ text: text }, .japanese) == text
	assert display_message_text(MsgItem{ text: text, decrypt_failed: true }, .japanese) ==
		'［暗号化されたメッセージ］'
	file := FileInfo{ id: 1, name: '案内.pdf' }
	assert display_message_text(MsgItem{ file: file, text: file_row_text(file) }, .japanese) ==
		'［ファイル：案内.pdf］'
	assert search_match_count(0, .japanese) == '一致するメッセージがありません'
	assert search_match_count(1, .japanese) == '検索結果1件'
	assert search_match_count(12, .japanese) == '検索結果12件'
}
