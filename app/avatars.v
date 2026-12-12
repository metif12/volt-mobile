// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import encoding.base64
import os
import rand
import time
import x.json2
import ui

const avatar_max_bytes = 2 * 1024 * 1024
const avatar_max_workers = 3

struct AvatarResponse {
	user_id   int
	revision  int
	data      string
	hidden    bool
	unchanged bool
}

struct AvatarEvent {
	event   string
	user_id int
}

struct AvatarState {
	path     string
	revision int
	retry_at i64
	request  int
}

struct AvatarResult {
	state     AvatarState
	unchanged bool
}

struct AvatarJob {
	user_id  int
	revision int
	request  int
}

fn avatars_dir() string {
	return os.join_path(platform_data_dir(), 'avatars')
}

fn avatar_path(mut a App, user_id int) string {
	if user_id <= 0 || a.api.token == '' {
		return ''
	}
	state := a.avatars[user_id]
	if state.request == 0 && time.now().unix() >= state.retry_at {
		a.avatar_request++
		a.avatars[user_id] = AvatarState{
			...state
			request: a.avatar_request
		}
		a.avatar_queue << AvatarJob{
			user_id:  user_id
			revision: state.revision
			request:  a.avatar_request
		}
	}
	return state.path
}

fn pump_avatars(mut a App) {
	for a.avatar_workers < avatar_max_workers && a.avatar_queue.len > 0 {
		job := a.avatar_queue[0]
		a.avatar_queue.delete(0)
		if a.avatars[job.user_id].request != job.request {
			continue
		}
		a.avatar_workers++
		gen := a.session_gen
		api := a.api
		spawn fn [gen, api, job] () {
			result := api.load_avatar(job) or { AvatarResult{} }
			// Clean up image files even when the session ends during a download.
			post(-1, fn [gen, job, result] (mut a App) {
				if a.session_gen != gen {
					remove_avatar_file(result.state.path)
					return
				}
				a.avatar_workers--
				apply_avatar(mut a, job, result)
			})
		}()
	}
}

fn (api Api) load_avatar(job AvatarJob) !AvatarResult {
	photo := api.get[AvatarResponse]('/users/${job.user_id}/avatar?known_revision=${job.revision}')!
	if photo.user_id != job.user_id {
		return error('Unexpected avatar response')
	}
	retry_at := time.now().unix() + 300
	if photo.hidden || photo.unchanged || photo.data == '' {
		return AvatarResult{
			state:     AvatarState{ revision: photo.revision, retry_at: retry_at }
			unchanged: photo.unchanged && !photo.hidden
		}
	}
	if photo.data.len > ((avatar_max_bytes + 2) / 3) * 4 {
		return error('Profile photo exceeds 2 MB')
	}
	bytes := base64.decode(photo.data)
	if bytes.len > avatar_max_bytes {
		return error('Profile photo exceeds 2 MB')
	}
	dir := avatars_dir()
	os.mkdir_all(dir)!
	path := os.join_path(dir, rand.uuid_v4() + '.img')
	os.write_file_array(path, bytes) or {
		remove_avatar_file(path)
		return err
	}
	os.chmod(path, 0o600) or {}
	if _ := ui.image_natural_size(path) {
		return AvatarResult{ state: AvatarState{ path: path, revision: photo.revision, retry_at: retry_at } }
	}
	remove_avatar_file(path)
	return error('Invalid profile photo')
}

fn apply_avatar(mut a App, job AvatarJob, result AvatarResult) {
	current := a.avatars[job.user_id]
	if current.request != job.request {
		remove_avatar_file(result.state.path)
		return
	}
	if result.state.retry_at == 0 {
		a.avatars[job.user_id] = AvatarState{
			...current
			request:  0
			retry_at: time.now().unix() + 30
		}
	} else if result.unchanged {
		a.avatars[job.user_id] = AvatarState{
			...current
			request:  0
			retry_at: result.state.retry_at
		}
	} else {
		remove_avatar_file(current.path)
		a.avatars[job.user_id] = result.state
	}
}

fn remove_avatar_file(path string) {
	if path != '' {
		os.rm(path) or {}
	}
}

fn invalidate_avatar(mut a App, user_id int) {
	remove_avatar_file(a.avatars[user_id].path)
	a.avatars.delete(user_id)
}

fn clear_avatar_cache(mut a App) {
	for _, state in a.avatars {
		remove_avatar_file(state.path)
	}
	a.avatars.clear()
	a.avatar_queue.clear()
}

fn parse_avatar_event(frame string) ?AvatarEvent {
	if !frame.contains('"avatar_updated"') {
		return none
	}
	event := json2.decode[AvatarEvent](frame) or { return none }
	if event.event != 'avatar_updated' || event.user_id <= 0 {
		return none
	}
	return event
}
