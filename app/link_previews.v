// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import encoding.utf8
import net.urllib
import os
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
	failed_at   i64 // When a transient failure may be retried, in ms; 0 never.
}

struct LinkPreviewResult {
	url         string
	title       string
	description string
	site        string
	ok          bool
	transient   bool // A network error or timeout, worth retrying later.
}

const link_preview_h = 68.0
const link_preview_gap = 4.0
const link_preview_w = 260.0
const max_link_previews = 128
const max_link_preview_workers = 2
const max_link_preview_bytes = 512 * 1024
const max_link_preview_redirects = 3
const link_preview_timeout_seconds = 15
const link_preview_retry_ms = i64(5 * 60 * 1000)
const max_link_preview_text = 200
const link_previews_setting_file = 'link-previews'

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

// Previews are off until the user turns them on: fetching a link tells its
// site the device's address and when the message was read.
fn load_link_previews_enabled(dir string) bool {
	return (os.read_file(os.join_path(dir, link_previews_setting_file)) or { '' }).trim_space() == 'on'
}

fn save_link_previews_enabled(dir string, enabled bool) ! {
	os.mkdir_all(dir)!
	path := os.join_path(dir, link_previews_setting_file)
	draft := path + '.tmp'
	os.write_file(draft, if enabled { 'on' } else { 'off' })!
	os.rename(draft, path) or {
		os.rm(draft) or {}
		return err
	}
}

fn set_link_previews_enabled(mut a App, enabled bool) {
	if enabled == a.link_previews_enabled {
		return
	}
	save_link_previews_enabled(platform_data_dir(), enabled) or { return }
	a.link_previews_enabled = enabled
	a.transcript_layout.invalidate_from(0)
	pump_link_previews(mut a)
}

// link_preview_allowed keeps a message from probing the device's own
// services: https only, a public-looking host name and no address literals.
// fetch_link_preview also checks what the name resolves to.
fn link_preview_allowed(url string) bool {
	parsed := urllib.parse(url) or { return false }
	host := parsed.hostname().to_lower().trim_right('.')
	if parsed.scheme != 'https' || host == '' || !host.contains('.') || host.contains(':')
		|| host.contains('%') {
		return false
	}
	if host == 'localhost' || host.ends_with('.local') || host.ends_with('.localhost')
		|| host.ends_with('.internal') || host.ends_with('.home.arpa') || host.ends_with('.arpa') {
		return false
	}
	// No top-level domain is numeric, so this rules out every IPv4 spelling
	// (127.0.0.1, 127.1, 0x7f.0.0.1) without parsing them.
	last := host.all_after_last('.')
	if last == '' || last.trim('0123456789') == '' || last.starts_with('0x') {
		return false
	}
	return true
}

// ip_bytes parses an IPv4 or IPv6 address in text form.
fn ip_bytes(text string) ?[]u8 {
	if !text.contains(':') {
		parts := text.split('.')
		if parts.len != 4 {
			return none
		}
		mut out := []u8{cap: 4}
		for part in parts {
			if part == '' || part.len > 3 || part.trim('0123456789') != '' {
				return none
			}
			v := part.int()
			if v > 255 {
				return none
			}
			out << u8(v)
		}
		return out
	}
	mut head := text
	mut tail := ''
	has_gap := text.contains('::')
	if has_gap {
		head = text.all_before('::')
		tail = text.all_after('::')
		if tail.contains('::') {
			return none
		}
	}
	head_words := ipv6_words(head)?
	tail_words := ipv6_words(tail)?
	missing := 8 - head_words.len - tail_words.len
	if missing < 0 || (!has_gap && missing != 0) || (has_gap && missing < 1) {
		return none
	}
	mut words := head_words.clone()
	for _ in 0 .. missing {
		words << 0
	}
	words << tail_words
	mut out := []u8{cap: 16}
	for w in words {
		out << u8(w >> 8)
		out << u8(w & 0xff)
	}
	return out
}

// ipv6_words parses colon-separated 16-bit groups, the last of which may be
// an embedded IPv4 address.
fn ipv6_words(text string) ?[]u16 {
	if text == '' {
		return []u16{}
	}
	groups := text.split(':')
	mut words := []u16{}
	for i, group in groups {
		if i == groups.len - 1 && group.contains('.') {
			v4 := ip_bytes(group)?
			words << (u16(v4[0]) << 8) | u16(v4[1])
			words << (u16(v4[2]) << 8) | u16(v4[3])
			continue
		}
		if group == '' || group.len > 4 || group.to_lower().trim('0123456789abcdef') != '' {
			return none
		}
		words << u16(group.parse_uint(16, 16) or { return none })
	}
	return words
}

// ip_is_public reports whether an address may be reached for a preview:
// not loopback, private, link-local, shared (CGNAT), multicast or reserved.
fn ip_is_public(ip []u8) bool {
	if ip.len == 4 {
		a, b := ip[0], ip[1]
		return !(a == 0 || a == 10 || a == 127 || a >= 224 || (a == 100 && b >= 64 && b < 128)
			|| (a == 169 && b == 254) || (a == 172 && b >= 16 && b < 32)
			|| (a == 192 && b == 168) || (a == 192 && b == 0 && ip[2] == 0)
			|| (a == 198 && (b == 18 || b == 19)))
	}
	if ip.len != 16 {
		return false
	}
	mut zero_prefix := true
	for i in 0 .. 10 {
		if ip[i] != 0 {
			zero_prefix = false
			break
		}
	}
	if zero_prefix {
		// ::, ::1 and IPv4-compatible addresses, or IPv4-mapped ones.
		if ip[10] == 0xff && ip[11] == 0xff {
			return ip_is_public(ip[12..])
		}
		return false
	}
	// NAT64 (64:ff9b::/96) carries an IPv4 address.
	if ip[0] == 0 && ip[1] == 0x64 && ip[2] == 0xff && ip[3] == 0x9b {
		for i in 4 .. 12 {
			if ip[i] != 0 {
				return false
			}
		}
		return ip_is_public(ip[12..])
	}
	// 6to4 (2002::/16) carries one too.
	if ip[0] == 0x20 && ip[1] == 0x02 {
		return ip_is_public(ip[2..6])
	}
	// Unique local fc00::/7, link-local fe80::/10, site-local fec0::/10 and
	// multicast ff00::/8.
	return !((ip[0] & 0xfe) == 0xfc || ip[0] == 0xfe || ip[0] == 0xff)
}

// link_preview_host_public resolves host and requires every address to be
// public, so a name pointing at the local network is not fetched either.
// It fails when the name does not resolve, which may be transient.
fn link_preview_host_public(host string) !bool {
	ips := resolve_host_ips(host)!
	if ips.len == 0 {
		return error('${host} has no addresses')
	}
	for text in ips {
		ip := ip_bytes(text) or { return false }
		if !ip_is_public(ip) {
			return false
		}
	}
	return true
}

// link_preview returns the card state for a URL, queueing the fetch the first
// time a visible message asks for it, or again once a transient failure ages.
fn link_preview(mut a App, url string) LinkPreview {
	if st := a.link_previews[url] {
		if st.status != .failed || st.failed_at == 0 || now_ms() < st.failed_at {
			return st
		}
	}
	if !link_preview_allowed(url) {
		remember_link_preview(mut a, LinkPreview{
			status: .failed
			url:    url
		})
		return a.link_previews[url]
	}
	remember_link_preview(mut a, LinkPreview{
		status: .loading
		url:    url
	})
	a.link_preview_queue << url
	pump_link_previews(mut a)
	return a.link_previews[url]
}

// remember_link_preview stores a URL's state, keeping the cache to
// max_link_previews entries. Loading entries are never evicted, so a visible
// message cannot queue the same fetch again while it runs.
fn remember_link_preview(mut a App, st LinkPreview) {
	if st.url !in a.link_previews {
		a.link_preview_order << st.url
	}
	a.link_previews[st.url] = st
	mut i := 0
	for a.link_preview_order.len > max_link_previews && i < a.link_preview_order.len {
		oldest := a.link_preview_order[i]
		if old := a.link_previews[oldest] {
			if old.status == .loading {
				i++
				continue
			}
		}
		a.link_preview_order.delete(i)
		a.link_previews.delete(oldest)
	}
}

fn pump_link_previews(mut a App) {
	if !a.link_previews_enabled {
		return
	}
	for a.link_preview_workers < max_link_preview_workers && a.link_preview_queue.len > 0 {
		url := a.link_preview_queue[0]
		a.link_preview_queue.delete(0)
		if url !in a.link_previews || a.link_previews[url].status != .loading {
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
		failed_at:   if !res.ok && res.transient { now_ms() + link_preview_retry_ms } else { 0 }
	}
	// Reflow from the first row that shows this link so the card's height
	// appears or goes.
	for i, m in a.msgs {
		if link_preview_url(m) == res.url {
			a.transcript_layout.invalidate_from(i)
			break
		}
	}
}

// fetch_link_preview runs on a worker thread. Redirects are followed by hand
// so every hop passes the same checks as the link itself.
fn fetch_link_preview(url string) LinkPreviewResult {
	failed := LinkPreviewResult{
		url: url
	}
	mut current := url
	for hop := 0; true; hop++ {
		parsed := urllib.parse(current) or { return failed }
		if !link_preview_allowed(current) {
			return failed
		}
		public := link_preview_host_public(parsed.hostname()) or {
			return LinkPreviewResult{
				url:       url
				transient: true
			}
		}
		if !public {
			return failed
		}
		resp := http_get_preview(current, max_link_preview_bytes, link_preview_timeout_seconds) or {
			return LinkPreviewResult{
				url:       url
				transient: true
			}
		}
		if resp.status in [301, 302, 303, 307, 308] {
			if hop >= max_link_preview_redirects || resp.location == '' {
				return failed
			}
			next := parsed.resolve_reference(urllib.parse(resp.location) or { return failed }) or {
				return failed
			}
			current = next.str()
			continue
		}
		if resp.status != 200 {
			return LinkPreviewResult{
				url:       url
				transient: resp.status >= 500 || resp.status == 429
			}
		}
		kind := resp.content_type.all_before(';').trim_space().to_lower()
		if kind != '' && kind != 'text/html' && kind != 'application/xhtml+xml' {
			return failed
		}
		title, description, site := link_preview_metadata(resp.body)
		if title == '' {
			return failed
		}
		return LinkPreviewResult{
			url:         url
			title:       title
			description: description
			site:        site
			ok:          true
		}
	}
	return failed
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
		tag_start := index_after_ascii_lower(page, '<meta', i) or { break }
		tag_end := html_tag_end(page, tag_start) or { break }
		i = tag_end
		attributes := html_attributes(page[tag_start..tag_end])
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
	if title_start := index_after_ascii_lower(page, '<title', 0) {
		if open_end := html_tag_end(page, title_start) {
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

// html_tag_end returns the index just past the `>` that closes the tag whose
// attributes start at from, skipping a `>` inside a quoted attribute value.
fn html_tag_end(page string, from int) ?int {
	mut quote := u8(0)
	for i in from .. page.len {
		c := page[i]
		if quote != 0 {
			if c == quote {
				quote = 0
			}
		} else if c == `"` || c == `'` {
			// Only a quote right after `=` opens a value.
			mut j := i - 1
			for j >= from && page[j] in [` `, `\t`, `\n`, `\r`] {
				j--
			}
			if j >= from && page[j] == `=` {
				quote = c
			}
		} else if c == `>` {
			return i + 1
		}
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
			value_start := i
			for i < tag.len && tag[i] != quote {
				i++
			}
			value = tag[value_start..i]
			if i < tag.len {
				i++
			}
		} else {
			value_start := i
			for i < tag.len && tag[i] !in [` `, `\t`, `>`] {
				i++
			}
			value = tag[value_start..i]
		}
		attributes[name] = value
	}
	return attributes
}

fn preview_text(text string) string {
	// Pages in other encodings would draw as mojibake; show no text instead.
	if !utf8.validate_str(text) {
		return ''
	}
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

fn link_preview_card(mut a App, key string, url string, frame ui.Rect) ui.Element {
	st := a.link_previews[url] or { LinkPreview{ url: url } }
	site := if st.site != '' { st.site } else { link_host(url) }
	mut children := [
		label(site, ui.rect(8, 5, frame.width - 16, 12), ui.TextStyle{
			color: theme().accent
			size:  10
			lines: 1
		}),
		label(if st.title != '' { st.title } else { url }, ui.rect(8, 19, frame.width - 16, 16),
			ui.TextStyle{
				color: theme().text
				size:  13
				lines: 1
			}),
	]
	if st.description != '' {
		children << label(st.description, ui.rect(8, 36, frame.width - 16, 28), ui.TextStyle{
			color: theme().dim
			size:  11
			lines: 2
		})
	}
	return ui.Element{
		...ui.button_view('link_preview:${key}', frame, box(theme().input, 8), children)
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
