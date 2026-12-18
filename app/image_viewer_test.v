// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import ui

fn test_image_viewer_frame_fits() {
	image := ImageViewer{
		size: ui.ImageSize{
			width:  100.0
			height: 50.0
		}
	}
	frame := image_viewer_frame(image, ui.rect(0, 0, 200, 200))
	assert frame.x == 0 && frame.y == 50
	assert frame.width == 200 && frame.height == 100
}

fn test_image_viewer_frame_zooms_around_center() {
	image := ImageViewer{
		size: ui.ImageSize{
			width:  100.0
			height: 50.0
		}
		zoom: 2.0
	}
	frame := image_viewer_frame(image, ui.rect(0, 0, 200, 200))
	assert frame.x == -100 && frame.y == 0
	assert frame.width == 400 && frame.height == 200
}

fn test_image_viewer_offsets_clamp_to_edges() {
	image := ImageViewer{
		size:     ui.ImageSize{ width: 100.0, height: 50.0 }
		zoom:     2.0
		offset_x: 1000.0
		offset_y: -1000.0
	}
	x, y := image_viewer_offsets(image, ui.rect(0, 0, 200, 200))
	assert x == 100 && y == 0
}
