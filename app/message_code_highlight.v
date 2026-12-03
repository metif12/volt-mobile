module main

import ui2

const message_c_keywords = ['alignas', 'alignof', 'auto', 'break', 'case', 'const', 'constexpr',
	'continue', 'default', 'do', 'else', 'enum', 'extern', 'for', 'goto', 'if', 'inline', 'register',
	'restrict', 'return', 'sizeof', 'static', 'static_assert', 'struct', 'switch', 'thread_local',
	'typedef', 'typeof', 'typeof_unqual', 'union', 'volatile', 'while', '_Alignas', '_Alignof',
	'_Atomic', '_Generic', '_Noreturn', '_Static_assert', '_Thread_local']
const message_cpp_keywords = ['asm', 'catch', 'class', 'concept', 'consteval', 'constinit', 'const_cast',
	'co_await', 'co_return', 'co_yield', 'decltype', 'delete', 'dynamic_cast', 'explicit', 'export',
	'friend', 'mutable', 'namespace', 'new', 'noexcept', 'operator', 'private', 'protected', 'public',
	'reinterpret_cast', 'requires', 'static_cast', 'template', 'this', 'throw', 'try', 'typename',
	'using', 'virtual']
const message_c_types = ['bool', 'char', 'char8_t', 'char16_t', 'char32_t', 'double', 'FILE', 'float',
	'int', 'long', 'short', 'signed', 'unsigned', 'void', '_Bool', '_Complex', '_BitInt']
const message_c_directives = ['define', 'elif', 'elifdef', 'elifndef', 'else', 'embed', 'endif',
	'error', 'if', 'ifdef', 'ifndef', 'include', 'line', 'pragma', 'undef', 'warning']

fn message_code_spans(source string, language string, base ui2.TextStyle) []MessageSpan {
	// Keep long pastes responsive in the transcript.
	if language == '' || source.len > 32768 {
		return []MessageSpan{}
	}
	mut tokens := match language {
		'c', 'h' { message_c_code_tokens(source, false) }
		'c++', 'cpp', 'cc', 'cxx', 'h++', 'hh', 'hpp', 'hxx' { message_c_code_tokens(source, true) }
		else { ui2.code_tokens(source, ui2.code_language(language)) }
	}
	tokens.sort(a.start < b.start)
	palette := ui2.code_editor_theme(true)
	return tokens.filter(it.kind !in [.plain, .operator, .punctuation, .embedded]).map(MessageSpan{
		start: it.start
		end:   it.end
		color: palette.token_style(it.kind, base).color
	})
}

// Reuse ui2's C-style strings, comments and numbers. Classify the remaining
// words with C keywords and preprocessor directives instead of Go keywords.
fn message_c_code_tokens(source string, cpp bool) []ui2.CodeToken {
	runes := source.runes()
	literals := ui2.code_tokens(source, .go).filter(it.kind in [.comment, .comment_doc, .string,
		.string_escape, .number])
	mut tokens := []ui2.CodeToken{}
	mut next_literal := 0
	mut directive := -1
	for i := 0; i < runes.len; {
		if next_literal < literals.len && i == literals[next_literal].start {
			token := literals[next_literal]
			tokens << token
			i = token.end
			next_literal++
			directive = -1
			continue
		}
		if runes[i] == `#` {
			directive = i
		} else if message_c_identifier(runes[i]) {
			mut end := i + 1
			for end < runes.len && (message_c_identifier(runes[end]) || (runes[end] >= `0`
				&& runes[end] <= `9`)) {
				end++
			}
			word := runes[i..end].string()
			kind := match true {
				directive >= 0 && word in message_c_directives { ui2.CodeTokenKind.attribute }
				word in message_c_keywords || (cpp && word in message_cpp_keywords) { .keyword }
				word in message_c_types || word.ends_with('_t') { .type }
				word in ['NULL', 'true', 'false', 'nullptr'] { .constant }
				else { .plain }
			}
			if kind != .plain {
				tokens << ui2.CodeToken{
					start: if kind == .attribute { directive } else { i }
					end:   end
					kind:  kind
				}
			}
			directive = -1
			i = end
			continue
		} else if runes[i] !in [` `, `\t`] {
			directive = -1
		}
		i++
	}
	return tokens
}

fn message_c_identifier(r rune) bool {
	return (r >= `A` && r <= `Z`) || (r >= `a` && r <= `z`) || r == `_` || r >= 0x80
}
