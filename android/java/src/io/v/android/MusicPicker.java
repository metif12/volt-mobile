// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

package im.volt.android;

import android.app.Activity;
import android.content.Intent;
import android.database.Cursor;
import android.net.Uri;
import android.provider.OpenableColumns;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;

// Copies MP3 imports from the system document picker and Android Sharesheet.
final class MusicPicker {
	static final int PICK_MUSIC = 43;
	private static final int LIMIT = 20 * 1024 * 1024;

	private final VActivity activity;
	private String pickPath;

	MusicPicker(VActivity activity) {
		this.activity = activity;
	}

	boolean pick(String path) {
		if (pickPath != null) return false;
		Intent intent = new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
			.setType("audio/*");
		try {
			activity.startActivityForResult(intent, PICK_MUSIC);
			pickPath = path;
			return true;
		} catch (RuntimeException exception) {
			return false;
		}
	}

	void picked(int result, Intent data) {
		String path = pickPath;
		pickPath = null;
		if (path == null) return;
		Uri uri = data != null ? data.getData() : null;
		if (result != Activity.RESULT_OK || uri == null) {
			finishPick(path, result == Activity.RESULT_OK ? "error" : "cancelled");
			return;
		}
		importTrack(uri, path);
	}

	void importTrack(final Uri uri, final String path) {
		new Thread(new Runnable() {
			@Override
			public void run() {
				copyPick(uri, path);
			}
		}, "Volt MP3 import").start();
	}

	private void copyPick(Uri uri, String path) {
		String name = "Track.mp3";
		try (Cursor cursor = activity.getContentResolver().query(uri,
				new String[] {OpenableColumns.DISPLAY_NAME}, null, null, null)) {
			if (cursor != null && cursor.moveToFirst() && cursor.getString(0) != null) {
				name = cursor.getString(0);
			}
		} catch (RuntimeException ignored) {
			// Some document providers do not supply a display name.
		}
		String outcome = "error";
		try (InputStream in = activity.getContentResolver().openInputStream(uri);
				FileOutputStream out = new FileOutputStream(path)) {
			byte[] buffer = new byte[64 * 1024];
			int total = 0;
			if (in == null) throw new IOException("Missing audio");
			for (int read; (read = in.read(buffer)) != -1;) {
				total += read;
				if (total > LIMIT) {
					outcome = "too-large";
					break;
				}
				out.write(buffer, 0, read);
			}
			if (total > 0 && total <= LIMIT) outcome = "name:" + name;
		} catch (IOException | RuntimeException ignored) {
			outcome = "error";
		}
		finishPick(path, outcome);
	}

	private static void finishPick(String path, String result) {
		try (FileOutputStream out = new FileOutputStream(path + ".result-tmp")) {
			out.write(result.getBytes(StandardCharsets.UTF_8));
		} catch (IOException ignored) {
			return;
		}
		new File(path + ".result-tmp").renameTo(new File(path + ".result"));
	}
}
