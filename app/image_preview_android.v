// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

#include "@DIR/platform_android.h"
#include "@DIR/image_preview_android.h"

fn C.volt_android_prepare_image_preview(source &char, preview &char, capacity int) int

// Keep the original attachment in the local archive. Only this bounded copy
// is passed to Android's renderer, including in the full-screen viewer.
fn chat_image_preview(path string) !string {
	mut preview := [4096]u8{}
	if C.volt_android_prepare_image_preview(&char(path.str), &char(&preview[0]), preview.len) == 0 {
		return error('Could not prepare image preview')
	}
	return unsafe { tos_clone(&char(&preview[0])) }
}
