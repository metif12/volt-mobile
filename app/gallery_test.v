// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

fn test_gallery_status_maps_results() {
	assert gallery_status(0) == tr('Saved to gallery')
	assert gallery_status(1) == tr('Allow access to save to the gallery')
	assert gallery_status(2) == tr('Could not save to gallery')
	assert gallery_status(3) == tr('Saving to gallery…')
}
