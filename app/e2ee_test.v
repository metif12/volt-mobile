// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import encoding.base64
import os
import x.json2

struct E2eeVectors {
	password        string
	salt            string
	enc_private_key string
	enc_public_key  string
	wrapped         string
	raw             string
	message         string
}

// The vectors were produced by WebCrypto (see testdata), so these check
// that the app reads what browsers write and writes what they can read.
fn load_vectors() E2eeVectors {
	text := os.read_file(os.join_path(@DIR, 'testdata', 'e2ee_vectors.json')) or { panic(err) }
	return json2.decode[E2eeVectors](text) or { panic(err) }
}

fn test_decrypts_webcrypto_payloads() {
	v := load_vectors()
	wrap_key := derive_wrap_key(v.password, v.salt)!
	key := unlock_private_key(v.enc_private_key, wrap_key)!
	raw := rsa_unwrap(key, v.wrapped)!
	assert base64.encode(raw) == v.raw
	assert message_epoch(v.message) == 3
	assert decrypt_message(v.message, raw)! == 'Привет, Volt! 👋'
}

fn test_wrong_password_fails() {
	v := load_vectors()
	wrap_key := derive_wrap_key(v.password + 'x', v.salt)!
	if _ := unlock_private_key(v.enc_private_key, wrap_key) {
		assert false
	}
}

fn test_encrypt_round_trip() {
	v := load_vectors()
	key := unlock_private_key(v.enc_private_key, derive_wrap_key(v.password, v.salt)!)!
	chat_key := random_bytes(32)
	wrapped := rsa_wrap(v.enc_public_key, chat_key)!
	assert rsa_unwrap(key, wrapped)! == chat_key
	text := encrypt_message('hello\n"quoted"', chat_key, 7)!
	assert text.starts_with(e2ee_prefix)
	assert message_epoch(text) == 7
	assert decrypt_message(text, chat_key)! == 'hello\n"quoted"'
}

fn test_message_writes_encrypt_only_human_direct_messages() {
	text := 'edited\nmessage'
	key := random_bytes(32)
	mut c := Crypto{ user_id: 3, keys: &KeyCache{} }
	c.keys.set('42:7', key)
	c.keys.remember_send_epoch(42, 7)
	direct := c.write_message(ChatItem{ id: 42, is_dm: true }, text, fn [key, text] (body string) !ApiMsg {
		assert message_epoch(body) == 7
		assert decrypt_message(body, key)! == text
		return ApiMsg{ id: 9, user_id: 3, revision: 2 }
	})!
	assert direct.text == text
	assert direct.state == .sent
	assert direct.revision == 2
	channel := c.write_message(ChatItem{ id: 43 }, text, fn [text] (body string) !ApiMsg {
		assert body == text
		return ApiMsg{ id: 10, user_id: 3, revision: 2 }
	})!
	assert channel.text == text
	assert channel.revision == 2
	bot := c.write_message(ChatItem{ id: 44, is_dm: true, bot_id: 2 }, text, fn [text] (body string) !ApiMsg {
		assert body == text
		return ApiMsg{ id: 11, user_id: 3 }
	})!
	assert bot.text == text
}
