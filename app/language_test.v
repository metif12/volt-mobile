module main

import os
import ui2

fn test_mobile_language_preference_can_be_changed_after_saving() {
	dir := os.join_path(os.temp_dir(), 'volt_language_test_${os.getpid()}')
	defer {
		os.rmdir_all(dir) or {}
	}
	assert load_interface_language(dir) == .automatic
	save_interface_language(dir, .russian) or { panic(err) }
	assert load_interface_language(dir) == .russian
	assert interface_uses_russian(load_interface_language(dir))
	save_interface_language(dir, .english) or { panic(err) }
	assert load_interface_language(dir) == .english
	assert !interface_uses_russian(load_interface_language(dir))
	save_interface_language(dir, .automatic) or { panic(err) }
	assert load_interface_language(dir) == .automatic
}

fn test_mobile_login_renders_the_selected_language() {
	mut a := app()
	defer {
		a.use_russian = false
		a.language = .automatic
	}
	bounds := ui2.rect(0, 0, 320, 720)
	a.use_russian = true
	a.language = .russian
	russian := login_screen(a, bounds, 0).last()
	assert russian.children.any(it.id == 'login_user' && it.placeholder == 'Имя пользователя')
	assert russian.children.any(it.id == 'login' && it.text == 'Войти')
	a.use_russian = false
	a.language = .english
	english := login_screen(a, bounds, 0).last()
	assert english.children.any(it.id == 'login' && it.text == 'Sign in')
}

fn test_russian_message_labels_preserve_user_text() {
	text := '[encrypted message]'
	assert display_message_text(MsgItem{ text: text }, true) == text
	assert display_message_text(MsgItem{ text: text, decrypt_failed: true }, true) ==
		'[зашифрованное сообщение]'
	file := FileInfo{ id: 1, name: 'notes.pdf' }
	assert display_message_text(MsgItem{ file: file, text: file_row_text(file) }, true) ==
		'[Файл: notes.pdf]'
}

fn test_russian_search_count_uses_the_correct_plural() {
	assert search_match_count(0, true) == 'Совпадений нет'
	assert search_match_count(21, true) == '21 совпадение'
	assert search_match_count(22, true) == '22 совпадения'
	assert search_match_count(12, true) == '12 совпадений'
}
