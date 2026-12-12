// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

package im.volt.android;

import android.content.Context;
import android.util.Base64;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.URL;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import javax.net.ssl.HttpsURLConnection;

final class VideoCodec {
	private static final String VERSION = "0.12.10";
	static final String PATH = "/video-codec/" + VERSION + "/ffmpeg-core.";
	// The WebAssembly binary from the same upstream archive as the bundled JS loader.
	private static final int SIZE = 32_232_419;
	private static final String SHA256_BASE64 = "n1eUelvVMNjwDFs/LLKjSS+qfl2CMxU0LWqGVtCmt7c=";

	interface Cancellation {
		boolean cancelled();
	}

	static synchronized File prepare(Context context, Cancellation cancellation) throws IOException {
		checkCancelled(cancellation);
		File wasm = new File(context.getCacheDir(), "volt-ffmpeg-" + VERSION + ".wasm");
		if (wasm.length() == SIZE) {
			try (InputStream input = new FileInputStream(wasm)) {
				if (verify(input, null, cancellation)) return wasm;
			}
		}

		File partial = new File(wasm.getPath() + ".part");
		HttpsURLConnection connection = (HttpsURLConnection) new URL("https://app.volt.im/static" + PATH + "wasm").openConnection();
		try {
			connection.setInstanceFollowRedirects(false);
			connection.setConnectTimeout(15_000);
			connection.setReadTimeout(30_000);
			int status = connection.getResponseCode();
			if (status != 200) throw new IOException("Video codec download failed (HTTP " + status + ")");
			try (InputStream input = connection.getInputStream(); FileOutputStream output = new FileOutputStream(partial)) {
				if (!verify(input, output, cancellation)) throw new IOException("Video codec checksum mismatch");
			}
			checkCancelled(cancellation);
			if (!partial.renameTo(wasm)) throw new IOException("Could not save video codec");
			return wasm;
		} finally {
			connection.disconnect();
			partial.delete();
		}
	}

	private static boolean verify(InputStream input, FileOutputStream output, Cancellation cancellation) throws IOException {
		MessageDigest digest;
		try {
			digest = MessageDigest.getInstance("SHA-256");
		} catch (NoSuchAlgorithmException exception) {
			throw new IOException(exception);
		}
		byte[] buffer = new byte[64 * 1024];
		int remaining = SIZE;
		for (int count; (count = input.read(buffer)) != -1;) {
			checkCancelled(cancellation);
			remaining -= count;
			if (remaining < 0) return false;
			digest.update(buffer, 0, count);
			if (output != null) output.write(buffer, 0, count);
		}
		return remaining == 0 && SHA256_BASE64.equals(Base64.encodeToString(digest.digest(), Base64.NO_WRAP));
	}

	private static void checkCancelled(Cancellation cancellation) throws IOException {
		if (cancellation.cancelled()) throw new IOException("Video codec preparation cancelled");
	}
}
