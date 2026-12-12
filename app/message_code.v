// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import math
import ui

const message_code = u8(8)
const message_code_padding = 8.0

struct MessageCodeRange {
	start      int
	end        int
	body_start int
	body_end   int
	block      bool
}

struct MessageBackticks {
	start int
	end   int
	close int
}

fn message_code_ranges(text []rune) []MessageCodeRange {
	mut fences := []MessageBackticks{}
	mut next_by_length := map[int]int{}
	mut block_start := -1
	for end := text.len; end > 0; {
		if text[end - 1] != `\`` {
			end--
			continue
		}
		mut fence_start := end - 1
		for fence_start > 0 && text[fence_start - 1] == `\`` {
			fence_start--
		}
		length := end - fence_start
		mut close := next_by_length[length] or { -1 }
		// An inline span cannot take the contents of a fenced block on a later line.
		if length < 3 && close <= block_start {
			close = -1
		}
		fences << MessageBackticks{fence_start, end, close}
		if length >= 3 && close >= 0 && (fence_start == 0 || text[fence_start - 1] in [
			`\r`,
			`\n`,
		]) {
			block_start = fences.len - 1
		}
		next_by_length[length] = fences.len - 1
		end = fence_start
	}
	mut ranges := []MessageCodeRange{}
	for i := fences.len - 1; i >= 0; i-- {
		opening := fences[i]
		if opening.close < 0 {
			continue
		}
		closing := fences[opening.close]
		ranges << MessageCodeRange{
			start:      opening.start
			end:        closing.end
			body_start: opening.end
			body_end:   closing.start
			block:      opening.end - opening.start >= 3
		}
		i = opening.close
	}
	return ranges
}

fn message_code_block_body(code []rune) (string, string) {
	mut body_start := 0
	mut end := code.len
	mut info_end := 0
	mut language := ''
	for info_end < end && code[info_end] in [` `, `\t`] {
		info_end++
	}
	for info_end < end {
		r := code[info_end]
		if !((r >= `a` && r <= `z`) || (r >= `A` && r <= `Z`) || (r >= `0` && r <= `9`)
			|| r in [`_`, `.`, `+`, `#`, `-`]) {
			break
		}
		info_end++
	}
	for info_end < end && code[info_end] in [` `, `\t`] {
		info_end++
	}
	if info_end < end && code[info_end] == `\n` {
		language = code[..info_end].string().trim_space().to_lower()
		body_start = info_end + 1
	}
	mut fence_indent := end
	for fence_indent > body_start && code[fence_indent - 1] in [` `, `\t`] {
		fence_indent--
	}
	if fence_indent > body_start && code[fence_indent - 1] == `\n` {
		end = fence_indent - 1
	}
	return code[body_start..end].string(), language
}

fn wrap_message_code_block(body []rune, text_style ui.TextStyle, width f64) []MessageLine {
	source, language := message_code_block_body(body)
	code := source.replace('\t', '    ')
	code_style := message_text_style(text_style, message_code)
	spans := message_code_spans(code, language, code_style)
	mut lines := wrap_message_spans(code.runes(), spans, code_style,
		math.max(1.0, width - 2 * message_code_padding), true)
	for i, line in lines {
		lines[i] = MessageLine{
			...line
			width:             line.width + 2 * message_code_padding
			code_block:        true
			code_block_height: if i == 0 { lines.len * line_h } else { 0.0 }
		}
	}
	return lines
}
