module main

import os
import ui2

enum InterfaceLanguage {
	automatic
	english
	russian
}

const interface_language_file = 'interface-language'

fn C.volt_android_system_uses_russian() bool
fn C.volt_ios_system_uses_russian() bool
fn C.volt_android_language_changed()

fn interface_language_from_code(code string) InterfaceLanguage {
	return match code {
		'en' { .english }
		'ru' { .russian }
		else { .automatic }
	}
}

fn (language InterfaceLanguage) code() string {
	return match language {
		.automatic { 'auto' }
		.english { 'en' }
		.russian { 'ru' }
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

fn interface_uses_russian(language InterfaceLanguage) bool {
	if language != .automatic {
		return language == .russian
	}
	$if android {
		return C.volt_android_system_uses_russian()
	} $else $if ios {
		return C.volt_ios_system_uses_russian()
	} $else {
		locale := os.getenv_opt('LC_ALL') or {
			os.getenv_opt('LC_MESSAGES') or { os.getenv('LANG') }
		}
		code := locale.to_lower().split_any('_-.@')[0] or { '' }
		return code == 'ru'
	}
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
	a.use_russian = interface_uses_russian(language)
	a.language_save_failed = false
	a.transcript_layout.invalidate_from(0)
	$if android {
		C.volt_android_language_changed()
	}
}

fn translated(text string, russian bool) string {
	return if russian { russian_text[text] or { text } } else { text }
}

// Only the UI thread reads the active language from App.
fn tr(text string) string {
	return translated(text, app().use_russian)
}

fn error_text(message string) string {
	if !app().use_russian {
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

fn display_message_text(message MsgItem, russian bool) string {
	if russian && message.file.id > 0 {
		return attachment_text(message.file, true)
	}
	if message.decrypt_failed {
		return translated(message.text, russian)
	}
	return message.text
}

fn search_match_count(count int, russian bool) string {
	if count == 0 {
		return translated('No matches found', russian)
	}
	if !russian {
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

fn language_setting(a &App, frame ui2.Rect) ui2.Element {
	button_w := (frame.width - 12) / 3
	mut controls := [label(tr('Interface language'), ui2.rect(0, 0, frame.width, 20),
		style(c_dim, 13, true))]
	for i, language in [InterfaceLanguage.automatic, .english, .russian] {
		title := match language {
			.automatic { tr('System default') }
			.english { 'English' }
			.russian { 'Русский' }
		}
		selected := language == a.language
		controls << ui2.Element{
			...ui2.button('language:${language.code()}', title,
				ui2.rect(i * (button_w + 6), 24, button_w, 44),
				box(if selected { c_outgoing } else { c_input }, 8),
				centered(if selected { c_accent_text } else { c_text }, 12, selected))
			accessibility_label: if selected { '${title}, ${tr('Selected')}' } else { title }
		}
	}
	if a.language_save_failed {
		controls << label(tr('Could not save the interface language'), ui2.rect(0, 72,
			frame.width, 32), ui2.TextStyle{ color: c_danger, size: 13, lines: 2 })
	}
	height := if a.language_save_failed { 104.0 } else { 68.0 }
	return ui2.view('interface_language', ui2.rect(frame.x, frame.y, frame.width, height),
		ui2.BoxStyle{ transparent: true }, controls)
}
