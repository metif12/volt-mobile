// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

fn test_camera_available_only_in_a_live_chat() {
	mut a := App{
		chat: ChatItem{
			id: 7
		}
	}
	a.call = VoiceCall{
		phase: .idle
	}
	assert camera_available(a)
	a.chat = ChatItem{}
	assert !camera_available(a)
	a.chat = ChatItem{
		id:     7
		bot_id: 3
	}
	assert !camera_available(a)
	a.chat = ChatItem{
		id: 7
	}
	a.call = VoiceCall{
		phase: .connected
	}
	assert !camera_available(a)
}
