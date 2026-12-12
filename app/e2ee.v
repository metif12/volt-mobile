// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import encoding.base64
import x.json2

// mbedtls is linked by net.mbedtls on Android and the desktop, and compiled
// by the iOS build script there.
#flag -I @VEXEROOT/thirdparty/mbedtls/include
#flag -I @VEXEROOT/thirdparty/mbedtls/library
#include "@DIR/e2ee.h"

fn C.volt_e2ee_random(out &u8, len int)
fn C.volt_e2ee_pbkdf2_sha256(password &u8, password_len int, salt &u8, salt_len int, iterations int, out &u8, out_len int) int
fn C.volt_e2ee_gcm_encrypt(key &u8, key_len int, iv &u8, iv_len int, input &u8, len int, out &u8) int
fn C.volt_e2ee_gcm_decrypt(key &u8, key_len int, iv &u8, iv_len int, input &u8, in_len int, out &u8) int
fn C.volt_e2ee_rsa_oaep_decrypt(n &u8, n_len int, e &u8, e_len int, d &u8, d_len int, p &u8, p_len int, q &u8, q_len int, input &u8, in_len int, out &u8, out_max int, out_len &int) int
fn C.volt_e2ee_rsa_oaep_encrypt(n &u8, n_len int, e &u8, e_len int, input &u8, in_len int, out &u8) int

// The prefix of every encrypted message body (static/volt.js E2EE_PREFIX).
const e2ee_prefix = 'enc:v1:'
const e2ee_pbkdf2_iterations = 210000
const e2ee_tag_len = 16

// RsaKey is the account's RSA-OAEP private key, from its JWK.
struct RsaKey {
	n []u8
	e []u8
	d []u8
	p []u8
	q []u8
}

fn (k RsaKey) is_valid() bool {
	return k.n.len > 0 && k.e.len > 0 && k.d.len > 0 && k.p.len > 0 && k.q.len > 0
}

struct Envelope {
	iv    string
	data  string
	epoch int
}

fn random_bytes(len int) []u8 {
	mut out := []u8{len: len}
	C.volt_e2ee_random(out.data, len)
	return out
}

fn b64url_decode(s string) []u8 {
	mut t := s.replace('-', '+').replace('_', '/')
	for t.len % 4 != 0 {
		t += '='
	}
	return base64.decode(t)
}

// derive_wrap_key turns the password (or separate encryption key) into the
// AES key that wraps the account's private key.
fn derive_wrap_key(material string, salt_b64 string) ![]u8 {
	salt := base64.decode(salt_b64)
	if salt.len == 0 {
		return error('missing key salt')
	}
	mut out := []u8{len: 32}
	if C.volt_e2ee_pbkdf2_sha256(material.str, material.len, salt.data, salt.len, e2ee_pbkdf2_iterations,
		out.data, out.len) != 0 {
		return error('key derivation failed')
	}
	return out
}

fn gcm_encrypt(key []u8, plain []u8) !(string, string) {
	iv := random_bytes(12)
	mut out := []u8{len: plain.len + e2ee_tag_len}
	if C.volt_e2ee_gcm_encrypt(key.data, key.len, iv.data, iv.len, plain.data, plain.len, out.data) != 0 {
		return error('encryption failed')
	}
	encoded := base64.encode(out)
	unsafe { out.free() }
	return base64.encode(iv), encoded
}

fn gcm_decrypt(key []u8, iv_b64 string, data_b64 string) ![]u8 {
	iv := base64.decode(iv_b64)
	mut data := base64.decode(data_b64)
	if iv.len == 0 || data.len < e2ee_tag_len {
		return error('bad envelope')
	}
	mut out := []u8{len: data.len - e2ee_tag_len}
	ok := C.volt_e2ee_gcm_decrypt(key.data, key.len, iv.data, iv.len, data.data, data.len,
		out.data) == 0
	unsafe { data.free() }
	if !ok {
		return error('decryption failed')
	}
	return out
}

// unlock_private_key decrypts the account's private JWK with the wrap key.
fn unlock_private_key(enc_private_key string, wrap_key []u8) !RsaKey {
	env := json2.decode[Envelope](enc_private_key)!
	jwk_text := gcm_decrypt(wrap_key, env.iv, env.data)!.bytestr()
	jwk := json2.decode[json2.Any](jwk_text)!.as_map()
	key := RsaKey{
		n: b64url_decode((jwk['n'] or { '' }).str())
		e: b64url_decode((jwk['e'] or { '' }).str())
		d: b64url_decode((jwk['d'] or { '' }).str())
		p: b64url_decode((jwk['p'] or { '' }).str())
		q: b64url_decode((jwk['q'] or { '' }).str())
	}
	if !key.is_valid() {
		return error('bad private key')
	}
	return key
}

// rsa_unwrap decrypts a chat key wrapped for this account.
fn rsa_unwrap(key RsaKey, wrapped_b64 string) ![]u8 {
	wrapped := base64.decode(wrapped_b64)
	if wrapped.len == 0 {
		return error('missing wrapped key')
	}
	mut out := []u8{len: key.n.len}
	mut out_len := 0
	if C.volt_e2ee_rsa_oaep_decrypt(key.n.data, key.n.len, key.e.data, key.e.len, key.d.data,
		key.d.len, key.p.data, key.p.len, key.q.data, key.q.len, wrapped.data, wrapped.len,
		out.data, out.len, &out_len) != 0 {
		return error('could not unwrap chat key')
	}
	return out[..out_len].clone()
}

// rsa_wrap encrypts a raw chat key for a member's public JWK.
fn rsa_wrap(public_jwk string, raw []u8) !string {
	jwk := json2.decode[json2.Any](public_jwk)!.as_map()
	n := b64url_decode((jwk['n'] or { '' }).str())
	e := b64url_decode((jwk['e'] or { '' }).str())
	if n.len == 0 || e.len == 0 {
		return error('bad public key')
	}
	mut out := []u8{len: n.len}
	if C.volt_e2ee_rsa_oaep_encrypt(n.data, n.len, e.data, e.len, raw.data, raw.len, out.data) != 0 {
		return error('could not wrap chat key')
	}
	return base64.encode(out)
}

fn is_encrypted_text(text string) bool {
	return text.starts_with(e2ee_prefix)
}

// message_epoch reads which key epoch an encrypted message was written with.
fn message_epoch(text string) int {
	env := json2.decode[Envelope](text[e2ee_prefix.len..]) or { return 0 }
	return env.epoch
}

fn decrypt_message(text string, key []u8) !string {
	env := json2.decode[Envelope](text[e2ee_prefix.len..])!
	return gcm_decrypt(key, env.iv, env.data)!.bytestr()
}

fn encrypt_message(plain string, key []u8, epoch int) !string {
	iv, data := gcm_encrypt(key, plain.bytes())!
	return e2ee_prefix + '{"iv":"${iv}","data":"${data}","epoch":${epoch}}'
}

// encrypt_file_data seals an attachment the way static/chat.js does: AES-GCM
// over the base64 text of the file's bytes, in a bare envelope (no prefix).
// The intermediate copies are freed by hand: an image is megabytes, and the
// iOS build runs without a garbage collector.
fn encrypt_file_data(bytes []u8, key []u8, epoch int) !string {
	mut text := base64.encode(bytes)
	result := gcm_encrypt(key, unsafe { text.str.vbytes(text.len) })
	unsafe { text.free() }
	mut iv, mut data := result!
	envelope := '{"iv":"${iv}","data":"${data}","epoch":${epoch}}'
	unsafe {
		iv.free()
		data.free()
	}
	return envelope
}

struct FileEnvelopeEpoch {
	epoch int
}

// envelope_epoch reads the key epoch of a bare envelope, such as a file's.
fn envelope_epoch(envelope string) int {
	env := json2.decode[FileEnvelopeEpoch](envelope) or { return 0 }
	return env.epoch
}

fn decrypt_file_data(envelope string, key []u8) ![]u8 {
	mut env := json2.decode[Envelope](envelope)!
	defer {
		unsafe { env.data.free() }
	}
	mut plain := gcm_decrypt(key, env.iv, env.data)!
	mut text := plain.bytestr()
	unsafe { plain.free() }
	bytes := base64.decode(text)
	unsafe { text.free() }
	if bytes.len == 0 {
		return error('bad file data')
	}
	return bytes
}
