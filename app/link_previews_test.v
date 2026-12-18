// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import os
import ui

fn test_link_preview_metadata_og() {
	page := '<html><head><title>Fallback</title>
		<meta property="og:title" content="Volt &amp; friends">
		<meta property="og:description" content="A chat app">
		<meta property="og:site_name" content="volt.im">
		</head></html>'
	title, description, site := link_preview_metadata(page)
	assert title == 'Volt & friends'
	assert description == 'A chat app'
	assert site == 'volt.im'
}

fn test_link_preview_metadata_fallbacks() {
	page := "<HTML><HEAD><TITLE> Page  title </TITLE><META NAME='description' CONTENT='Plain desc'></HEAD></HTML>"
	title, description, _ := link_preview_metadata(page)
	assert title == 'Page title', 'title is "${title}"'
	assert description == 'Plain desc', 'description is "${description}"'
	twitter := '<meta name="twitter:title" content="Tweet title"><meta name="twitter:description" content="Tweet desc">'
	twitter_title, twitter_description, _ := link_preview_metadata(twitter)
	assert twitter_title == 'Tweet title', 'twitter title is "${twitter_title}"'
	assert twitter_description == 'Tweet desc', 'twitter description is "${twitter_description}"'
}

fn test_html_attributes() {
	attrs := html_attributes('meta content="a b" property=\'og:title\' data-x=1 /')
	assert attrs['content'] == 'a b'
	assert attrs['property'] == 'og:title'
	assert attrs['data-x'] == '1'
}

fn test_html_unescape() {
	assert html_unescape('a &amp; b &lt;c&gt; &#39;d&#x27; &#65;') == "a & b <c> 'd' A"
}

fn test_link_preview_allowed() {
	assert link_preview_allowed('https://volt.im')
	assert !link_preview_allowed('http://volt.im')
	assert !link_preview_allowed('https://localhost:8443/x')
	assert !link_preview_allowed('https://127.0.0.1/x')
	assert !link_preview_allowed('https://192.168.1.10/x')
	assert !link_preview_allowed('https://172.16.0.1/x')
	// Address literals are never fetched, public or not; names are resolved
	// and checked by link_preview_host_public.
	assert !link_preview_allowed('https://172.32.0.1/x')
	assert !link_preview_allowed('https://[::ffff:127.0.0.1]/x')
	assert !link_preview_allowed('https://[fe80::1]/x')
	assert !link_preview_allowed('https://[fc00::1]/x')
	assert !link_preview_allowed('https://100.64.0.1/x')
	assert !link_preview_allowed('https://0.1.2.3/x')
	assert !link_preview_allowed('https://127.1/x')
	assert !link_preview_allowed('https://0x7f.0.0.1/x')
	assert !link_preview_allowed('https://2130706433/x')
	assert !link_preview_allowed('https://router.home.arpa/x')
	assert link_preview_allowed('https://example.com./x')
}

fn test_ip_is_public() {
	for text in ['127.0.0.1', '10.1.2.3', '192.168.1.1', '172.16.0.1', '172.31.255.255', '169.254.1.1',
		'100.64.0.1', '100.127.255.255', '0.1.2.3', '224.0.0.1', '255.255.255.255', '198.18.0.1',
		'::', '::1', '::ffff:127.0.0.1', '::ffff:7f00:1', '::127.0.0.1', 'fc00::1', 'fd12:3456::1',
		'fe80::1', 'ff02::1', '64:ff9b::a00:1', '2002:c0a8:101::1'] {
		ip := ip_bytes(text) or { panic('could not parse ${text}') }
		assert !ip_is_public(ip), text
	}
	for text in ['93.184.216.34', '172.32.0.1', '100.128.0.1', '8.8.8.8', '2606:4700::1111',
		'::ffff:8.8.8.8', '64:ff9b::808:808', '2a00:1450:4001:80b::200e'] {
		ip := ip_bytes(text) or { panic('could not parse ${text}') }
		assert ip_is_public(ip), text
	}
	for text in ['', '1.2.3', '1.2.3.256', '1::2::3', '1:2:3:4:5:6:7:8:9', '12345::', 'g::1'] {
		assert ip_bytes(text) == none, text
	}
	assert ip_bytes('::ffff:127.0.0.1') or { []u8{} } == [u8(0), 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff,
		0xff, 127, 0, 0, 1]
}

fn test_link_preview_metadata_quoted_gt_and_encoding() {
	title, description, _ := link_preview_metadata('<meta property="og:title" content="a > b"><meta name="description" content="x">')
	assert title == 'a > b', 'title is "${title}"'
	assert description == 'x'
	// windows-1251 bytes are not UTF-8: no text rather than mojibake.
	cp1251 := [u8(`<`), `t`, `i`, `t`, `l`, `e`, `>`, 0xcf, 0xf0, 0xe8, `<`, `/`, `t`, `i`, `t`,
		`l`, `e`, `>`].bytestr()
	bad_title, _, _ := link_preview_metadata(cp1251)
	assert bad_title == ''
}

fn test_link_preview_setting_defaults_off() {
	dir := os.join_path(os.temp_dir(), 'volt_link_preview_setting_${os.getpid()}')
	defer {
		os.rmdir_all(dir) or {}
	}
	assert !load_link_previews_enabled(dir)
	save_link_previews_enabled(dir, true)!
	assert load_link_previews_enabled(dir)
	save_link_previews_enabled(dir, false)!
	assert !load_link_previews_enabled(dir)
}

fn test_link_preview_cache_stays_bounded() {
	mut a := App{}
	for i in 0 .. max_link_previews + 40 {
		// Disallowed links are cached as failed and count toward the bound.
		link_preview(mut a, 'http://host${i}.example/')
	}
	assert a.link_previews.len == max_link_previews
	assert a.link_preview_order.len == max_link_previews
	assert 'http://host0.example/' !in a.link_previews
	assert a.link_preview_queue.len == 0

	// Previews are off, so allowed links queue but nothing starts.
	for i in 0 .. max_link_previews + 10 {
		link_preview(mut a, 'https://site${i}.example/')
	}
	assert a.link_preview_workers == 0
	// Loading entries are never evicted; only the failed ones made room.
	assert a.link_previews.len == max_link_previews + 10
	for i in 0 .. max_link_previews + 10 {
		assert a.link_previews['https://site${i}.example/'].status == .loading
	}
	assert a.link_preview_queue.len == max_link_previews + 10
}

fn test_link_preview_retries_transient_failures() {
	mut a := App{}
	url := 'https://volt.im/x'
	link_preview(mut a, url)
	a.link_preview_queue.clear()
	a.link_preview_workers = 1
	link_preview_loaded(mut a, LinkPreviewResult{ url: url, transient: true })
	assert a.link_preview_workers == 0
	assert a.link_previews[url].status == .failed
	assert link_preview(mut a, url).status == .failed
	assert a.link_preview_queue.len == 0
	a.link_previews[url] = LinkPreview{
		...a.link_previews[url]
		failed_at: now_ms() - 1
	}
	assert link_preview(mut a, url).status == .loading
	assert a.link_preview_queue == [url]

	// A page without a title is not retried.
	a.link_preview_queue.clear()
	a.link_preview_workers = 1
	link_preview_loaded(mut a, LinkPreviewResult{ url: url })
	assert a.link_previews[url].failed_at == 0
	assert link_preview(mut a, url).status == .failed
	assert a.link_preview_queue.len == 0
}

fn test_transcript_reserves_a_ready_preview() {
	mut g := app()
	defer {
		g.link_previews = map[string]LinkPreview{}
		g.link_preview_order = []
		g.link_preview_queue = []
		g.link_preview_workers = 0
		g.link_previews_enabled = false
		g.msgs = []
		g.transcript_layout = TranscriptLayout{}
	}
	url := 'https://volt.im/docs'
	msg := MsgItem{
		id:   1
		user: 'alice'
		text: 'see HTTPS://volt.im/docs'
	}
	assert link_preview_url(msg) == url
	g.msgs = [msg]
	g.transcript_layout.update(g.msgs, 320, false, g.chat, g.emotes)
	plain_h := g.transcript_layout.rows[0].end - g.transcript_layout.rows[0].y
	assert g.transcript_layout.rows[0].preview_h == 0

	g.link_previews_enabled = true
	g.link_previews[url] = LinkPreview{
		status: .loading
		url:    url
	}
	g.link_preview_order << url
	g.transcript_layout.invalidate_from(0)
	g.transcript_layout.update(g.msgs, 320, false, g.chat, g.emotes)
	assert g.transcript_layout.rows[0].preview_h == 0

	g.link_preview_workers = 1
	link_preview_loaded(mut g, LinkPreviewResult{
		url:   url
		title: 'Volt'
		ok:    true
	})
	assert g.link_preview_workers == 0
	assert g.transcript_layout.rows.len == 0, 'the row with the link is laid out again'
	g.transcript_layout.update(g.msgs, 320, false, g.chat, g.emotes)
	row := g.transcript_layout.rows[0]
	assert row.preview_url == url
	assert row.preview_h == link_preview_h + link_preview_gap
	assert row.end - row.y == plain_h + link_preview_h + link_preview_gap

	card := message_bubble(mut g, msg, row, 'k1', 0, 0, false)
	ids := element_ids(card)
	assert 'link_preview:k1' in ids

	// Turning previews off drops the card from the layout.
	g.link_previews_enabled = false
	g.transcript_layout.invalidate_from(0)
	g.transcript_layout.update(g.msgs, 320, false, g.chat, g.emotes)
	assert g.transcript_layout.rows[0].preview_h == 0
}

fn element_ids(e ui.Element) []string {
	mut ids := [e.id]
	for child in e.children {
		ids << element_ids(child)
	}
	return ids
}

fn test_link_preview_url() {
	assert link_preview_url(MsgItem{
		id:   1
		text: 'see https://volt.im/docs and https://example.com'
	}) == 'https://volt.im/docs'
	assert link_preview_url(MsgItem{
		id:   2
		text: 'no links'
	}) == ''
}
