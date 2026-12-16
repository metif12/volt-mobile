// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import os
import ui

enum InterfaceLanguage {
	automatic
	english
	russian
	japanese
}

const interface_language_file = 'interface-language'

fn C.volt_android_system_language() &char
fn C.volt_ios_system_language() &char
fn C.volt_android_language_changed()

fn interface_language_from_code(code string) InterfaceLanguage {
	return match code {
		'en' { .english }
		'ru' { .russian }
		'ja' { .japanese }
		else { .automatic }
	}
}

fn (language InterfaceLanguage) code() string {
	return match language {
		.automatic { 'auto' }
		.english { 'en' }
		.russian { 'ru' }
		.japanese { 'ja' }
	}
}

fn load_interface_language(dir string) InterfaceLanguage {
	code := os.read_file(os.join_path(dir, interface_language_file)) or { return .automatic }
	return interface_language_from_code(code)
}

fn save_interface_language(dir string, language InterfaceLanguage) ! {
	os.mkdir_all(dir)!
	path := os.join_path(dir, interface_language_file)
	draft := path + '.tmp'
	os.write_file(draft, language.code())!
	os.rename(draft, path) or {
		os.rm(draft) or {}
		return err
	}
}

fn effective_interface_language(language InterfaceLanguage) InterfaceLanguage {
	if language != .automatic {
		return language
	}
	mut code := ''
	$if android {
		code = unsafe { cstring_to_vstring(C.volt_android_system_language()) }
	} $else $if ios {
		code = unsafe { cstring_to_vstring(C.volt_ios_system_language()) }
	} $else {
		locale := os.getenv_opt('LC_ALL') or {
			os.getenv_opt('LC_MESSAGES') or { os.getenv('LANG') }
		}
		code = locale.to_lower().split_any('_-.@')[0] or { '' }
	}
	selected := interface_language_from_code(code)
	return if selected == .automatic { .english } else { selected }
}

fn set_interface_language(mut a App, language InterfaceLanguage) {
	if language == a.language {
		a.language_save_failed = false
		return
	}
	save_interface_language(platform_data_dir(), language) or {
		a.language_save_failed = true
		return
	}
	a.language = language
	a.active_language = effective_interface_language(language)
	a.language_save_failed = false
	a.transcript_layout.invalidate_from(0)
	$if android {
		C.volt_android_language_changed()
	}
}

fn translated(text string, language InterfaceLanguage) string {
	return match language {
		.russian { russian_text[text] or { text } }
		.japanese { japanese_text[text] or { text } }
		else { text }
	}
}

// Only the UI thread reads the active language from App.
fn tr(text string) string {
	return translated(text, app().active_language)
}

fn error_text(message string) string {
	if app().active_language == .english {
		return message
	}
	network_prefix := 'Network error: '
	login_prefix := 'Login failed (HTTP '
	if message.starts_with(network_prefix) {
		return tr('Network error: {detail}').replace('{detail}', message[network_prefix.len..])
	}
	if message.starts_with(login_prefix) {
		return tr('Login failed (HTTP {status})').replace('{status}', message[login_prefix.len..].trim_right(')'))
	}
	return tr(message)
}

fn display_message_text(message MsgItem, language InterfaceLanguage) string {
	if language != .english && message.file.id > 0 {
		return attachment_text(message.file, language)
	}
	if message.decrypt_failed {
		return translated(message.text, language)
	}
	return message.text
}

fn search_match_count(count int, language InterfaceLanguage) string {
	if count == 0 {
		return translated('No matches found', language)
	}
	if language == .japanese {
		return '検索結果${count}件'
	}
	if language != .russian {
		return if count == 1 { '1 match' } else { '${count} matches' }
	}
	mod10 := count % 10
	mod100 := count % 100
	if mod10 == 1 && mod100 != 11 {
		return '${count} совпадение'
	}
	if mod10 >= 2 && mod10 <= 4 && (mod100 < 12 || mod100 > 14) {
		return '${count} совпадения'
	}
	return '${count} совпадений'
}

fn language_setting(a &App, frame ui.Rect) ui.Element {
	button_w := (frame.width - 6) / 2
	mut controls := [label(tr('Interface language'), ui.rect(0, 0, frame.width, 20),
		style(theme().dim, 13, true))]
	for i, language in [InterfaceLanguage.automatic, .english, .russian, .japanese] {
		title := match language {
			.automatic { tr('System default') }
			.english { 'English' }
			.russian { 'Русский' }
			.japanese { '日本語' }
		}
		selected := language == a.language
		controls << ui.Element{
			...ui.button('language:${language.code()}', title,
				ui.rect((i % 2) * (button_w + 6), 24 + (i / 2) * 50, button_w, 44),
				box(if selected { theme().outgoing } else { theme().input }, 8),
				centered(if selected { theme().accent_text } else { theme().text }, 12, selected))
			accessibility_label: if selected { '${title}, ${tr('Selected')}' } else { title }
		}
	}
	if a.language_save_failed {
		controls << label(tr('Could not save the interface language'), ui.rect(0, 122,
			frame.width, 32), ui.TextStyle{ color: theme().danger, size: 13, lines: 2 })
	}
	height := if a.language_save_failed { 154.0 } else { 118.0 }
	return ui.view('interface_language', ui.rect(frame.x, frame.y, frame.width, height),
		ui.BoxStyle{ transparent: true }, controls)
}
