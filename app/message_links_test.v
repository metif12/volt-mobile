// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import ui

fn test_transcript_quotes_keep_wrapped_links_and_inline_emotes_inside_the_rail() {
	mut a := App{
		emotes: {
			'hehe': true
		}
	}
	url := 'https://example.com/a-quoted-link-that-wraps-on-a-narrow-screen'
	msg := MsgItem{ id: 42, text: '> :hehe:\n> ${url}\nReply' }
	a.transcript_layout.update([msg], 175, false, a.chat, a.emotes)
	row := a.transcript_layout.rows[0]
	assert row.lines.len > 3
	assert row.lines[..row.lines.len - 1].all(it.quoted)
	assert row.lines.last().text == 'Reply'
	assert !row.lines.last().quoted
	bubble := message_bubble(mut a, msg, row, '42', 0, 0, false)
	assert bubble.children.filter(it.kind == .image)[0].frame.width == inline_emote_size
	links := bubble.children.filter(it.accessibility_role == 'link')
	assert links.len > 1
	assert links.all(it.action_id == 'open_message_link:${url}' && it.frame.x >= bubble_pad_x + message_quote_indent)
}

fn test_multiline_quote_and_code_preserve_literal_markers() {
	text := '```\r\n> code\r\n```\r\n>word\r\n>>> One\r\n\r\n> Two'
	lines := wrap_message_text(text, style(theme().text, text_size, false), 300, false, {})
	assert lines.map(it.text) == ['> code', '>word', 'One', '', '> Two']
	assert lines.map(it.quoted) == [false, false, true, true, true]
	assert lines[0].code_block
}

fn test_code_blocks_keep_indentation_blank_lines_and_literal_markup() {
	text_style := style(theme().text, text_size, false)
	text := 'Before\n```unknown-language\n    **literal**\n\n    https://example.com\n```\nAfter'
	lines := wrap_message_text(text, text_style, 280, true, {})
	assert lines.map(it.text) == ['Before', '    **literal**', '', '    https://example.com', 'After']
	assert lines.map(it.code_block) == [false, true, true, true, false]
	assert lines[1].code_block_height == 3 * line_h
	assert lines[1..4].all(it.spans.len == 0)
	with_unclosed := wrap_message_text('Unclosed `inline\n```\n`literal`\n```', text_style, 280, true, {})
	assert with_unclosed.map(it.text) == ['Unclosed `inline', '`literal`']
	assert with_unclosed[1].code_block
	wide := '    abc    def    ghi'
	wrapped := wrap_message_text('```${wide}```', text_style, 90, true, {})
	assert wrapped.len > 1
	assert wrapped.map(it.text).join('') == wide
}

fn test_inline_code_keeps_url_literal_and_text_after_it_linked() {
	url := 'https://example.com/a'
	text_style := style(theme().text, text_size, false)
	lines := wrap_message_text('``**before** `tick` ${url}`` ${url}', text_style, 700, true, {})
	assert lines.len == 1
	assert lines[0].text == '**before** `tick` ${url} ${url}'
	assert lines[0].spans.len == 2
	assert lines[0].spans[0].format == message_code
	assert lines[0].spans[0].url == ''
	assert lines[0].spans[1].url == url
	elements := message_line_elements(lines[0], 'inline_code', ui.rect(0, 0, 700, line_h), text_style)
	assert elements[0].children[0].text_style.font_family == interface_font_family('monospace', false)
}

fn test_tagged_code_colors_language_tokens_and_keeps_code_text() {
	text_style := style(theme().text, text_size, false)
	for language, source in {
		'Go': 'func main() { println(42) }'
		'c':  'int main(void) { return 42; }'
		'v':  'fn main() { println(42) }'
		'py': 'return 42'
	} {
		lines := wrap_message_text('```${language}\n${source}\n```', text_style, 500, true, {})
		assert lines.len == 1 && lines[0].text == source
		assert lines[0].spans.len >= 2
		assert lines[0].spans.all(it.color != 0 && it.url == '')
	}
	palette := ui.code_editor_theme(true)
	assert message_code_spans('#include <stdio.h>', 'c', text_style)[0].color == palette.attribute
	assert message_code_spans("var := r'\\d+'", 'v', text_style).map(it.start).sorted() ==
		message_code_spans("var := r'\\d+'", 'v', text_style).map(it.start)
	assert message_code_spans('func main() {}', 'unknown-language', text_style).len == 0
}

fn test_emphasis_keeps_styles_on_wrapped_quote_text_and_links() {
	url := 'https://example.com/bold*link-that-needs-wrapping'
	text_style := style(theme().text, text_size, false)
	lines := wrap_message_text('> ~~**New *plan***~~ **${url}**.', text_style, 115, true, {})
	assert lines.all(it.quoted)
	assert lines.map(it.text).join('').replace(' ', '') == 'Newplan${url}.'
	mut linked := ''
	for i, line in lines {
		for element in message_line_elements(line, i.str(), ui.rect(0, 0, 115, line.height),
			text_style) {
			if element.accessibility_role == 'link' {
				assert element.action_id == 'open_message_link:${url}'
				assert element.children[0].text_style.bold
				linked += element.children[0].text
			} else if element.text.trim_space() == 'plan' {
				assert element.text_style.bold && element.text_style.italic
				assert element.text_style.strikethrough
			} else if element.text.trim_space() == 'New' {
				assert element.text_style.bold && !element.text_style.italic
				assert element.text_style.strikethrough
			}
		}
	}
	assert linked == url
}

fn test_unformatted_markers_stay_literal_in_code_urls_and_arithmetic() {
	text := '\`~~literal~~ **code**\` 2 * 3 * 4 https://example.com/a*b*c?label=~~raw~~ **dangling'
	plain, formats := message_emphasis(text.runes())
	assert plain.string() == text
	assert formats.len == 0
}

fn test_attachment_filename_retains_emphasis_markers() {
	file := FileInfo{ id: 1, name: '**draft**.txt', mime: 'text/plain' }
	msg := MsgItem{ id: 42, file: file, text: file_row_text(file) }
	mut a := App{}
	a.transcript_layout.update([msg], 350, false, a.chat, a.emotes)
	assert a.transcript_layout.rows[0].lines[0].text.contains('**draft**.txt')
	assert a.transcript_layout.rows[0].lines[0].spans.len == 0
}

fn test_message_links_keep_query_and_balanced_punctuation() {
	text := 'Вот (HTTPS://example.com/wiki/A_(B)?q=hello%20world&x=1#top), <https://[::1]/😀> and https://example.org/end.'
	runes := text.runes()
	links := message_links(runes)
	assert links.map(it.url) == [
		'https://example.com/wiki/A_(B)?q=hello%20world&x=1#top',
		'https://[::1]/😀',
		'https://example.org/end',
	]
	assert runes[links[0].start..links[0].end].string().starts_with('HTTPS://')
	assert message_links('http://example.com https:///path https:// javascript:alert(1)'.runes()).len == 0
}

fn test_each_wrapped_part_opens_the_full_message_link() {
	url := 'https://example.com/very/long/path/that/continues/after/wrapping?query=1#end'
	text_style := style(theme().text, text_size, false)
	lines := wrap_message_text('See ${url}, please.', text_style, 145, true, {})
	mut fragments := []string{}
	for i, line in lines {
		for element in message_line_elements(line, '42:${i}', ui.rect(0, i * line_h, 147, line_h),
			text_style) {
			if element.button_behavior {
				assert element.action_id == 'open_message_link:${url}'
				fragments << element.children[0].text
			}
		}
	}
	assert fragments.len > 1
	assert fragments.join('') == url
}

fn test_transcript_links_only_in_confirmed_text_messages() {
	url := 'https://example.com'
	mut a := App{}
	msgs := [MsgItem{ id: 42, text: url }, MsgItem{ client_id: 'pending', text: url, state: .failed }]
	a.transcript_layout.update(msgs, 350, false, a.chat, a.emotes)
	for i, msg in msgs {
		bubble := message_bubble(mut a, msg, a.transcript_layout.rows[i], i.str(), 0, 0, false)
		links := bubble.children.filter(it.accessibility_role == 'link')
		if msg.id > 0 {
			assert links.len == 1
			assert links[0].action_id == 'open_message_link:${url}'
		} else {
			assert links.len == 0
			assert bubble.id == 'resend:pending'
		}
	}
}
