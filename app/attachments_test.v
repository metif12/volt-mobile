// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

fn test_attachment_tiles_follow_availability() {
	full := attachment_tiles(true, true, true, true).map(it.id)
	assert full == ['attach_gallery', 'attach_camera', 'attach_video', 'attach_file', 'attach_music',
		'attach_paste']
	chat := attachment_tiles(true, false, false, false).map(it.id)
	assert chat == ['attach_gallery', 'attach_file']
	bare := attachment_tiles(false, false, false, false).map(it.id)
	assert bare == ['attach_file']
}

fn test_document_mime_guesses_from_the_name() {
	assert document_mime('report.pdf') == 'application/pdf'
	assert document_mime('PHOTO.JPG') == 'image/jpeg'
	assert document_mime('archive.zip') == 'application/zip'
	assert document_mime('no-extension') == 'application/octet-stream'
}
