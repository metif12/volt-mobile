// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

fn test_newest_pins_orders_newest_first() {
	pins := [
		MsgItem{
			id:        1
			pinned_at: 10
		},
		MsgItem{
			id:        2
			pinned_at: 0
		},
		MsgItem{
			id:        3
			pinned_at: 30
		},
	]
	newest := newest_pins(pins)
	assert newest.len == 2
	assert newest[0].id == 3 && newest[1].id == 1
}

fn test_next_pin_index_wraps() {
	assert next_pin_index(0, 3) == 1
	assert next_pin_index(2, 3) == 0
	assert next_pin_index(0, 0) == 0
	assert next_pin_index(4, 1) == 0
}

fn test_has_new_pin_ignores_unpins() {
	previous := [MsgItem{
		id: 3
	}, MsgItem{
		id: 1
	}]
	assert !has_new_pin(previous, [MsgItem{
		id: 1
	}])
	assert !has_new_pin(previous, []MsgItem{})
	assert has_new_pin(previous, [MsgItem{
		id: 4
	}, MsgItem{
		id: 3
	}])
}
