// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

package im.volt.android;

import android.app.ActivityManager;
import android.content.Context;
import android.os.Process;
import android.system.ErrnoException;
import android.system.Os;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.URL;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import javax.net.ssl.HttpsURLConnection;

final class VoiceModelDownload {
	private static final String NAME = "ggml-medium-q5_0.bin";
	private static final String PARTIAL_NAME = NAME + ".part";
	private static final String DOWNLOAD_URL = "https://github.com/vlang/volt-android-releases/"
		+ "releases/download/whisper-medium-q5-0/" + NAME;
	private static final String SHA256 = "19fea4b380c3a618ec4723c3eef2eb785ffba0d0538cf43f8f235e7b3b34220f";
	private static final long SIZE = 539_212_467L;
	private static final long MIN_RAM = 3L * 1024 * 1024 * 1024;
	private static final Object downloadLock = new Object();

	interface Transfer {
		boolean cancelled();
		void progress(int percent);
	}

	static boolean canRunMedium(Context context) {
		ActivityManager manager = (ActivityManager) context.getSystemService(Context.ACTIVITY_SERVICE);
		if (!Process.is64Bit() || manager == null || manager.isLowRamDevice()) return false;
		ActivityManager.MemoryInfo memory = new ActivityManager.MemoryInfo();
		manager.getMemoryInfo(memory);
		return memory.totalMem >= MIN_RAM && !memory.lowMemory;
	}

	static File model(Context context) {
		return new File(context.getNoBackupFilesDir(), NAME);
	}

	static boolean available(File model) {
		return model.isFile() && model.length() == SIZE;
	}

	static void download(Context context, File model, Transfer transfer) throws IOException {
		synchronized (downloadLock) {
			checkCancelled(transfer);
			// Free any partial left in the cache by an older version of Volt.
			new File(context.getCacheDir(), PARTIAL_NAME).delete();
			if (available(model)) return;
			// Android can reject renames between the cache and persistent storage.
			File directory = model.getParentFile();
			File partial = new File(directory, PARTIAL_NAME);
			try {
				if (partial.exists() && !partial.delete()) throw new IOException("Cannot remove partial model");
				if (directory.getUsableSpace() < SIZE) throw new IOException("Insufficient space for model");
				fetch(partial, transfer);
				checkCancelled(transfer);
				Os.rename(partial.getAbsolutePath(), model.getAbsolutePath());
			} catch (ErrnoException exception) {
				throw new IOException("Cannot save transcription model", exception);
			} finally {
				partial.delete();
			}
		}
	}

	private static void fetch(File partial, Transfer transfer) throws IOException {
		MessageDigest sha256;
		try {
			sha256 = MessageDigest.getInstance("SHA-256");
		} catch (NoSuchAlgorithmException exception) {
			throw new IOException(exception);
		}
		HttpsURLConnection connection = open(transfer);
		try (InputStream input = connection.getInputStream(); FileOutputStream output = new FileOutputStream(partial)) {
			long length = connection.getContentLengthLong();
			if (length >= 0 && length != SIZE) throw new IOException("Unexpected model size");
			byte[] buffer = new byte[64 * 1024];
			long total = 0;
			int lastProgress = 0;
			int count;
			while ((count = input.read(buffer)) != -1) {
				checkCancelled(transfer);
				total += count;
				if (total > SIZE) throw new IOException("Model exceeds expected size");
				sha256.update(buffer, 0, count);
				output.write(buffer, 0, count);
				int progress = (int) (total * 100 / SIZE);
				if (progress >= lastProgress + 5 && progress < 100) {
					lastProgress = progress;
					transfer.progress(progress);
				}
			}
			if (total != SIZE) throw new IOException("Incomplete model download");
			transfer.progress(100);
			if (!SHA256.equals(hex(sha256.digest()))) {
				throw new IOException("Model checksum mismatch");
			}
			output.getFD().sync();
		} finally {
			connection.disconnect();
		}
	}

	private static HttpsURLConnection open(Transfer transfer) throws IOException {
		URL url = new URL(DOWNLOAD_URL);
		for (int hop = 0; hop < 5; hop++) {
			checkCancelled(transfer);
			String host = url.getHost();
			if (!"https".equals(url.getProtocol()) || url.getUserInfo() != null
				|| (url.getPort() != -1 && url.getPort() != 443)
				|| !("github.com".equals(host) || "release-assets.githubusercontent.com".equals(host))) {
				throw new IOException("Unexpected model download host");
			}
			HttpsURLConnection connection = (HttpsURLConnection) url.openConnection();
			boolean accepted = false;
			try {
				connection.setInstanceFollowRedirects(false);
				connection.setUseCaches(false);
				connection.setRequestProperty("Accept-Encoding", "identity");
				connection.setConnectTimeout(15_000);
				connection.setReadTimeout(30_000);
				int status = connection.getResponseCode();
				if (status == 200) {
					accepted = true;
					return connection;
				}
				String redirect = connection.getHeaderField("Location");
				if (status < 300 || status >= 400 || redirect == null) throw new IOException("HTTP " + status);
				url = new URL(url, redirect);
			} finally {
				if (!accepted) connection.disconnect();
			}
		}
		throw new IOException("Too many model download redirects");
	}

	private static void checkCancelled(Transfer transfer) throws IOException {
		if (transfer.cancelled()) throw new IOException("Model download cancelled");
	}

	private static String hex(byte[] bytes) {
		StringBuilder result = new StringBuilder(bytes.length * 2);
		for (byte value : bytes) {
			result.append(Character.forDigit((value >> 4) & 15, 16));
			result.append(Character.forDigit(value & 15, 16));
		}
		return result.toString();
	}
}
