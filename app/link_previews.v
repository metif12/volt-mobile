// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import net.urllib
import strings
import ui

// Link previews in messages: the first https link of a text message is fetched
// once, bounded, and shown as a small card under the text.

enum LinkPreviewStatus {
	loading
	ready
	failed
}

struct LinkPreview {
	status      LinkPreviewStatus
	url         string
	title       string
	description string
	site        string
}

struct LinkPreviewResult {
	url         string
	title       string
	description string
	site        string
	ok          bool
}

const link_preview_h = 68.0
const link_preview_gap = 4.0
const link_preview_w = 260.0
const max_link_previews = 128
const max_link_preview_workers = 2
const max_link_preview_bytes = 512 * 1024
const max_link_preview_text = 200

// link_preview_url is the first https link of a text message, if any.
fn link_preview_url(m MsgItem) string {
	if m.is_deleted || m.file.id > 0 || m.text == '' || m.decrypt_failed {
		return ''
	}
	links := message_links(m.text.runes())
	if links.len == 0 {
		return ''
	}
	return links[0].url
}

// link_preview_allowed keeps a message from probing the device's own services.
fn link_preview_allowed(url string) bool {
	parsed := urllib.parse(url) or { return false }
	host := parsed.hostname().to_lower()
	if parsed.scheme != 'https' || host == '' || !host.contains('.') {
		return false
	}
	if host == 'localhost' || host.ends_with('.local') || host.ends_with('.localhost') {
		return false
	}
	if host.starts_with('10.') || host.starts_with('127.') || host.starts_with('192.168.')
		|| host.starts_with('169.254.') || host == '0.0.0.0' || host == '::1' || host == '[::1]' {
		return false
	}
	if host.starts_with('172.') {
		parts := host.split('.')
		if parts.len > 1 && parts[1].trim('0123456789') == '' {
			second := parts[1].int()
			return second < 16 || second > 31
		}
	}
	return true
}

// link_preview returns the card state for a URL, queueing the fetch the first
// time a visible message asks for it.
fn link_preview(mut a App, url string) LinkPreview {
	if st := a.link_previews[url] {
		return st
	}
	if !link_preview_allowed(url) {
		a.link_previews[url] = LinkPreview{
			status: .failed
			url:    url
		}
		return a.link_previews[url]
	}
	a.link_previews[url] = LinkPreview{
		status: .loading
		url:    url
	}
	a.link_preview_order << url
	if a.link_preview_order.len > max_link_previews {
		oldest := a.link_preview_order[0]
		a.link_preview_order.delete(0)
		a.link_previews.delete(oldest)
	}
	a.link_preview_queue << url
	pump_link_previews(mut a)
	return a.link_previews[url]
}

fn pump_link_previews(mut a App) {
	for a.link_preview_workers < max_link_preview_workers && a.link_preview_queue.len > 0 {
		url := a.link_preview_queue[0]
		a.link_preview_queue.delete(0)
		if !(url in a.link_previews) || a.link_previews[url].status != .loading {
			continue
		}
		a.link_preview_workers++
		gen := a.session_gen
		spawn fn [gen, url] () {
			res := fetch_link_preview(url)
			post(gen, fn [res] (mut a App) {
				link_preview_loaded(mut a, res)
				pump_link_previews(mut a)
			})
		}()
	}
}

fn link_preview_loaded(mut a App, res LinkPreviewResult) {
	a.link_preview_workers--
	if res.url !in a.link_previews {
		return
	}
	a.link_previews[res.url] = LinkPreview{
		status:      if res.ok { .ready } else { .failed }
		url:         res.url
		title:       res.title
		description: res.description
		site:        res.site
	}
	// Reflow the rows that show this link so the card's height appears or goes.
	for i, m in a.msgs {
		if m.text.contains(res.url) {
			a.transcript_layout.invalidate_from(i)
			break
		}
	}
}

fn fetch_link_preview(url string) LinkPreviewResult {
	resp := http_request('GET', url, '', '') or {
		return LinkPreviewResult{
			url: url
		}
	}
	if resp.status != 200 || resp.body.len > max_link_preview_bytes {
		return LinkPreviewResult{
			url: url
		}
	}
	title, description, site := link_preview_metadata(resp.body)
	if title == '' {
		return LinkPreviewResult{
			url: url
		}
	}
	return LinkPreviewResult{
		url:         url
		title:       title
		description: description
		site:        site
		ok:          true
	}
}

fn link_preview_metadata(page string) (string, string, string) {
	mut og_title := ''
	mut og_description := ''
	mut og_site := ''
	mut twitter_title := ''
	mut twitter_description := ''
	mut plain_description := ''
	mut i := 0
	for {
		start := index_after_ascii_lower(page, '<meta', i) or { break }
		end := index_after_ascii_lower(page, '>', start) or { break }
		i = end
		attributes := html_attributes(page[start..end])
		value := attributes['content']
		if value == '' {
			continue
		}
		match attributes['property'].trim_space().to_lower() {
			'og:title' {
				if og_title == '' { og_title = value }
			}
			'og:description' {
				if og_description == '' { og_description = value }
			}
			'og:site_name' {
				if og_site == '' { og_site = value }
			}
			else {}
		}
		match attributes['name'].trim_space().to_lower() {
			'twitter:title' {
				if twitter_title == '' { twitter_title = value }
			}
			'twitter:description' {
				if twitter_description == '' { twitter_description = value }
			}
			'description' {
				if plain_description == '' { plain_description = value }
			}
			else {}
		}
	}
	mut title := ''
	if start := index_after_ascii_lower(page, '<title', 0) {
		if open_end := index_after_ascii_lower(page, '>', start) {
			if close := index_after_ascii_lower(page, '</title', open_end) {
				title = page[open_end..close - '</title'.len]
			}
		}
	}
	if og_title != '' {
		title = og_title
	} else if twitter_title != '' {
		title = twitter_title
	}
	mut description := og_description
	if description == '' {
		description = if twitter_description != '' {
			twitter_description
		} else {
			plain_description
		}
	}
	return preview_text(title), preview_text(description), preview_text(og_site)
}

// index_after_ascii_lower finds needle from byte offset from, ignoring ASCII
// case, and returns the index just past it. Indices stay valid for the caller.
fn index_after_ascii_lower(text string, needle string, from int) ?int {
	if needle == '' || from < 0 {
		return none
	}
	mut i := from
	for i + needle.len <= text.len {
		mut matches := true
		for j in 0 .. needle.len {
			if ascii_lower(text[i + j]) != ascii_lower(needle[j]) {
				matches = false
				break
			}
		}
		if matches {
			return i + needle.len
		}
		i++
	}
	return none
}

fn ascii_lower(c u8) u8 {
	return if c >= `A` && c <= `Z` { c + 32 } else { c }
}

fn html_attributes(tag string) map[string]string {
	mut attributes := map[string]string{}
	mut i := 0
	for i < tag.len {
		for i < tag.len && (tag[i] in [` `, `\t`, `\n`, `\r`, `/`]) {
			i++
		}
		mut name_start := i
		for i < tag.len && tag[i] !in [`=`, ` `, `\t`, `\n`, `\r`, `>`, `/`] {
			i++
		}
		if name_start == i {
			i++
			continue
		}
		name := tag[name_start..i].to_lower()
		for i < tag.len && tag[i] in [` `, `\t`] {
			i++
		}
		if i >= tag.len || tag[i] != `=` {
			attributes[name] = ''
			continue
		}
		i++
		for i < tag.len && tag[i] in [` `, `\t`] {
			i++
		}
		if i >= tag.len {
			break
		}
		quote := tag[i]
		mut value := ''
		if quote == `"` || quote == `'` {
			i++
			start := i
			for i < tag.len && tag[i] != quote {
				i++
			}
			value = tag[start..i]
			if i < tag.len {
				i++
			}
		} else {
			start := i
			for i < tag.len && tag[i] !in [` `, `\t`, `>`] {
				i++
			}
			value = tag[start..i]
		}
		attributes[name] = value
	}
	return attributes
}

fn preview_text(text string) string {
	flat := collapse_whitespace(html_unescape(text))
	runes := flat.runes()
	if runes.len > max_link_preview_text {
		mut shortened := ''
		for r in runes[..max_link_preview_text] {
			shortened += r.str()
		}
		return shortened + '…'
	}
	return flat
}

fn collapse_whitespace(text string) string {
	mut out := strings.Builder{}
	mut space := false
	mut wrote := false
	for c in text.bytes() {
		if c in [` `, `\t`, `\n`, `\r`] {
			space = true
			continue
		}
		if space && wrote {
			out.write_string(' ')
		}
		space = false
		wrote = true
		out.write_string(c.ascii_str())
	}
	return out.str()
}

fn html_unescape(text string) string {
	mut out := strings.Builder{}
	mut i := 0
	for i < text.len {
		if text[i] == `&` {
			offset := text[i..].index_u8(`;`)
			if offset > 1 && offset <= 10 {
				if decoded := decode_entity(text[(i + 1)..(i + offset)]) {
					out.write_string(decoded)
					i += offset + 1
					continue
				}
			}
		}
		out.write_string(text[i].ascii_str())
		i++
	}
	return out.str()
}

fn decode_entity(entity string) ?string {
	named := match entity {
		'amp' { '&' }
		'lt' { '<' }
		'gt' { '>' }
		'quot' { '"' }
		'apos' { "'" }
		'nbsp' { ' ' }
		else { '' }
	}
	if named != '' {
		return named
	}
	if !entity.starts_with('#') || entity.len < 2 {
		return none
	}
	mut base := 10
	mut digits := entity[1..]
	if digits.starts_with('x') || digits.starts_with('X') {
		base = 16
		digits = digits[1..]
	}
	if digits == '' {
		return none
	}
	mut value := 0
	for c in digits.bytes() {
		digit := if c >= `0` && c <= `9` {
			int(c - `0`)
		} else if c >= `a` && c <= `f` {
			int(c - `a` + 10)
		} else if c >= `A` && c <= `F` {
			int(c - `A` + 10)
		} else {
			return none
		}
		if digit >= base {
			return none
		}
		value = value * base + digit
		if value > 0x10ffff {
			return none
		}
	}
	if value == 0 {
		return none
	}
	return rune(value).str()
}

fn link_preview_card(mut a App, url string, frame ui.Rect) ui.Element {
	st := a.link_previews[url] or { LinkPreview{ url: url } }
	site := if st.site != '' { st.site } else { link_host(url) }
	mut children := [
		label(site, ui.rect(8, 5, frame.width - 16, 12), ui.TextStyle{
			color: c_accent
			size:  10
			lines: 1
		}),
		label(if st.title != '' { st.title } else { url }, ui.rect(8, 19, frame.width - 16, 16),
			ui.TextStyle{
				color: c_text
				size:  13
				lines: 1
			}),
	]
	if st.description != '' {
		children << label(st.description, ui.rect(8, 36, frame.width - 16, 28), ui.TextStyle{
			color: c_dim
			size:  11
			lines: 2
		})
	}
	return ui.Element{
		...ui.button_view('link_preview:${url}', frame, box(c_input, 8), children)
		action_id:           'open_message_link:${url}'
		accessibility_role:  'link'
		accessibility_label: url
	}
}

fn link_host(url string) string {
	parsed := urllib.parse(url) or { return url }
	host := parsed.hostname()
	return if host != '' { host } else { url }
}
