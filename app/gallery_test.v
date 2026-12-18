// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import os

fn test_gallery_status_maps_results() {
	assert gallery_status(0) == tr('Saved to gallery')
	assert gallery_status(1) == tr('Allow access to save to the gallery')
	assert gallery_status(2) == tr('Could not save to gallery')
	assert gallery_status(3) == tr('Saving to gallery…')
}

const gallery_test_home = os.join_path(os.temp_dir(), 'volt_gallery_test_${os.getpid()}')
const gallery_real_home = os.getenv('HOME')
const gallery_real_xdg = os.getenv('XDG_CONFIG_HOME')

fn testsuite_begin() {
	// platform_data_dir is under the home directory on desktop builds.
	os.setenv('HOME', gallery_test_home, true)
	os.unsetenv('XDG_CONFIG_HOME')
	os.mkdir_all(gallery_test_home) or { panic(err) }
}

fn testsuite_end() {
	os.setenv('HOME', gallery_real_home, true)
	if gallery_real_xdg != '' {
		os.setenv('XDG_CONFIG_HOME', gallery_real_xdg, true)
	}
	os.rmdir_all(gallery_test_home) or {}
}

fn touch_gallery_file(path string) {
	os.mkdir_all(os.dir(path)) or { panic(err) }
	os.write_file(path, 'x') or { panic(err) }
}

fn test_local_message_media_finds_downloaded_images_and_videos() {
	assert platform_data_dir().starts_with(gallery_test_home)
	image := MsgItem{
		id:      1
		chat_id: 42
		file:    FileInfo{ id: 9, name: 'cat.png', is_image: true, mime: 'image/png' }
	}
	// Nothing until the file is downloaded.
	assert local_message_media(image) == none
	// Stored under whichever extension the bytes turned out to have.
	png := os.join_path(images_dir(), local_image_name(42, 9, 'image/webp'))
	touch_gallery_file(png)
	media := local_message_media(image) or { panic('image not found') }
	assert media.path == png
	assert !media.video
	assert local_message_media(MsgItem{ ...image, is_deleted: true }) == none
	assert local_message_media(MsgItem{ ...image, file: FileInfo{ ...image.file, id: 0 } }) == none

	mut a := app()
	a.user_id = 5
	video := MsgItem{
		id:      2
		chat_id: 42
		file:    FileInfo{ id: 11, name: 'clip.mp4', is_video: true, mime: video_mime }
	}
	assert local_message_media(video) == none
	mp4 := os.join_path(videos_dir(5), local_image_name(42, 11, video_mime))
	touch_gallery_file(mp4)
	clip := local_message_media(video) or { panic('video not found') }
	assert clip.path == mp4
	assert clip.video
	// Another account's download is not this user's.
	a.user_id = 6
	assert local_message_media(video) == none
	a.user_id = 0
}

fn test_save_to_gallery_action_needs_a_downloaded_file() {
	msg := MsgItem{
		id:      3
		chat_id: 42
		state:   .received
		file:    FileInfo{ id: 12, name: 'dog.jpg', is_image: true, mime: 'image/jpeg' }
	}
	mut a := App{
		screen:                 .chat
		chat:                   ChatItem{ id: 42 }
		msgs:                   [msg]
		message_actions_target: msg.id
	}
	assert 'save_to_gallery:3' !in active_message_actions(a).map(it.id)
	touch_gallery_file(os.join_path(images_dir(), local_image_name(42, 12, 'image/jpeg')))
	ids := active_message_actions(a).map(it.id)
	assert ('save_to_gallery:3' in ids) == platform_can_save_to_gallery()
}
