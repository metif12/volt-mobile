// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

module main

import crypto.sha256
import math
import x.json2

struct MusicUploadRequest {
	client_id string
	size      int
	music     bool = true
}

struct MusicUpload {
	id         int
	size       int
	chunk_size int
	chunks     []int
	complete   bool
}

fn (mut c Crypto) upload_music_chunks(chat ChatItem, bytes []u8, client_id string) !int {
	root := '/chats/${chat.id}/uploads'
	upload := c.api.post[MusicUpload](root, json2.encode(MusicUploadRequest{
		client_id: client_id
		size:      bytes.len
	}))!
	if upload.id <= 0 || upload.size != bytes.len || upload.chunk_size != music_chunk_size {
		return error('Invalid upload response')
	}
	if !upload.complete {
		path := '${root}/${upload.id}'
		for offset := 0; offset < bytes.len; offset += music_chunk_size {
			index := offset / music_chunk_size
			if index in upload.chunks {
				continue
			}
			end := math.min(offset + music_chunk_size, bytes.len)
			c.put_music_chunk(chat, '${path}/chunks/${index}', bytes[offset..end])!
		}
		mut response := c.api.request('POST', '${path}/complete', '{}')!
		unsafe { response.free() }
	}
	return upload.id
}

fn (mut c Crypto) put_music_chunk(chat ChatItem, path string, bytes []u8) ! {
	for attempt in 0 .. 3 {
		key, epoch := c.current_key(chat)!
		mut envelope := encrypt_file_data(bytes, key, epoch)!
		mut body := json2.encode(FileDataResponse{ data: envelope })
		unsafe { envelope.free() }
		result := c.api.request('PUT', path, body)
		unsafe { body.free() }
		mut response := result or {
			if err.code() == 409 && attempt < 2 {
				c.keys.forget_send_epoch(chat.id, epoch)
				continue
			}
			return err
		}
		unsafe { response.free() }
		return
	}
}

fn (mut c Crypto) decrypt_music_part(chat_id int, path string) ![]u8 {
	mut envelope := c.api.download_file_data(path)!
	defer { unsafe { envelope.free() } }
	return c.decode_chat_file(chat_id, envelope)
}

fn (mut c Crypto) download_music_chunks(chat_id int, info FileInfo) ![]u8 {
	mut bytes := []u8{len: info.size}
	for offset := 0; offset < info.size; offset += music_chunk_size {
		index := offset / music_chunk_size
		end := math.min(offset + music_chunk_size, info.size)
		mut chunk := c.decrypt_music_part(chat_id, '/chats/${chat_id}/uploads/${info.id}/chunks/${index}') or {
			unsafe { bytes.free() }
			return err
		}
		if chunk.len != end - offset {
			unsafe {
				chunk.free()
				bytes.free()
			}
			return error('Invalid music chunk size')
		}
		copy(mut bytes[offset..end], chunk)
		unsafe { chunk.free() }
	}
	if sha256.sum(bytes).hex() != info.digest {
		unsafe { bytes.free() }
		return error('Music attachment checksum does not match')
	}
	return bytes
}
