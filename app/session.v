// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import encoding.hex
import os
import x.json2

// Session is what survives a restart. The password itself is not kept: the
// PBKDF2 wrap key unlocks the account's private key without it, and spares the
// slow derivation on every launch.
struct Session {
	token    string
	username string
	user_id  int
	wrap_key string // hex
	host     string // base_url the token belongs to
}

fn session_path() string {
	return os.join_path(platform_data_dir(), 'session.json')
}

fn load_session() ?Session {
	return load_session_file(session_path())
}

fn load_session_file(path string) ?Session {
	text := os.read_file(path) or { return none }
	s := json2.decode[Session](text) or { return none }
	if s.token == '' || s.host != base_url {
		return none
	}
	return s
}

fn save_session(s Session) {
	dir := platform_data_dir()
	os.mkdir_all(dir) or {}
	path := session_path()
	os.write_file(path, json2.encode(s)) or { eprintln('volt: could not save session: ${err}') }
	os.chmod(path, 0o600) or {}
}

fn clear_session() {
	os.rm(session_path()) or {}
}

fn (s Session) wrap_key_bytes() []u8 {
	return hex.decode(s.wrap_key) or { []u8{} }
}
