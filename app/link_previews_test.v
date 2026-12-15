// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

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
	assert link_preview_allowed('https://172.32.0.1/x')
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
