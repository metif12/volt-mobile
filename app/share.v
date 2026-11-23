module main

enum ShareKind {
	text
	photo
	video
}

struct IncomingShare {
	kind    ShareKind
	payload string
}

fn take_incoming_share() ?IncomingShare {
	$if android {
		mut len := 0
		data := C.volt_ui_take_share(&len)
		if data == unsafe { nil } {
			return none
		}
		defer {
			C.volt_android_free_buffer(data)
		}
		encoded := unsafe { data.vstring_with_len(len) }
		kind := match encoded.all_before(':') {
			'text' { ShareKind.text }
			'photo' { ShareKind.photo }
			'video' { ShareKind.video }
			else { return none }
		}
		return IncomingShare{
			kind:    kind
			payload: encoded.all_after(':').clone()
		}
	} $else {
		return none
	}
}

fn update_share_destination(mut a App) {
	if share := take_incoming_share() {
		a.incoming_share = share
	}
	if a.incoming_share.payload == '' || a.screen !in [.chat, .settings]
		|| a.call.phase != .idle || a.call_notice != '' || a.voice_draft.id != 0
		|| a.voice_transcript.id != 0 || a.image_viewer.path != '' || a.media.open
		|| a.history_search.open || a.rename_contact.open || a.reaction_target != 0
		|| a.photo_pick.request != 0 || a.pending_image.bytes.len > 0 {
		return
	}
	if a.screen == .chat {
		draft := volt_text('composer')
		if draft != '' {
			a.share_saved_drafts[a.chat.id] = draft
		}
	}
	go_back(mut a)
}

fn open_selected_chat(mut a App, chat ChatItem) {
	share := a.incoming_share
	a.incoming_share = IncomingShare{}
	open_chat(mut a, chat)
	if share.payload == '' {
		return
	}
	if share.kind == .text {
		draft := a.composer_seed
		a.composer_seed = if draft == '' { share.payload } else { draft + '\n' + share.payload }
		return
	}
	request := platform_prepare_shared_media(share.payload, share.kind == .video)
	if request == 0 {
		a.status = 'Could not open the shared attachment'
		return
	}
	a.photo_pick = PhotoPick{
		request:     request
		chat_id:     chat.id
		session_gen: a.session_gen
	}
}
