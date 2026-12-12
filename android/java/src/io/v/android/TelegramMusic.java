// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

package im.volt.android;

import android.app.Dialog;
import android.content.DialogInterface;
import android.graphics.Color;
import android.util.Base64;
import android.view.ViewGroup;
import android.view.Window;
import android.webkit.JavascriptInterface;
import android.webkit.RenderProcessGoneDetail;
import android.webkit.WebResourceRequest;
import android.webkit.WebResourceResponse;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.TextView;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.UUID;
import javax.net.ssl.HttpsURLConnection;
import org.json.JSONException;
import org.json.JSONObject;

// The WebView serves the local importer and connects to Telegram over MTProto.
// It receives Volt's application settings from the APK. User sign-in and
// session keys stay in the WebView.
final class TelegramMusic {
	private static final String ORIGIN = "https://telegram-music.volt.invalid";
	private static final String ASSETS = "telegram-music/";
	private static final String ENGINE = "telegram-music.js";
	private static final String RELEASES = "https://github.com/vlang/volt-android-releases/releases/download/android-";
	private static final int ENGINE_LIMIT = 3 * 1024 * 1024;
	private static final int CHUNK_LIMIT = 128 * 1024;

	private final VActivity activity;
	private final File directory;
	private final File ready;
	private final File result;
	private Dialog dialog;
	private WebView view;
	private volatile boolean closed;
	private File staging;
	private FileOutputStream output;
	private JSONObject track;
	private long remaining;

	TelegramMusic(VActivity activity, String dir) {
		this.activity = activity;
		this.directory = new File(dir);
		this.ready = new File(directory, "ready");
		this.result = new File(directory, "result");
	}

	boolean open() {
		try {
			dialog = new Dialog(activity);
			dialog.requestWindowFeature(Window.FEATURE_NO_TITLE);
			dialog.setOnDismissListener(new DialogInterface.OnDismissListener() {
				@Override public void onDismiss(DialogInterface dialog) { close(); }
			});
			showMessage(R.string.telegram_music_loading);
			dialog.show();
			dialog.getWindow().setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT);
			new Thread(new Runnable() {
				@Override public void run() { prepareImporter(); }
			}, "Volt Telegram importer").start();
			return true;
		} catch (RuntimeException e) {
			close();
			return false;
		}
	}

	private void prepareImporter() {
		String config = "";
		byte[] engine = null;
		try (InputStream input = activity.getAssets().open(ASSETS + "config.json")) {
			config = new String(read(input, 128), StandardCharsets.US_ASCII);
			engine = loadEngine();
		} catch (Exception ignored) {}
		final String configuration = config;
		final byte[] script = engine;
		activity.runOnUiThread(new Runnable() {
			@Override public void run() {
				if (closed) return;
				if (configuration.isEmpty()) showMessage(R.string.telegram_music_unconfigured);
				else if (script == null) showMessage(R.string.telegram_music_unavailable);
				else showImporter(script, configuration);
			}
		});
	}

	private void showMessage(int text) {
		TextView message = new TextView(activity);
		message.setText(VoltLanguage.resources(activity).getText(text));
		message.setTextSize(16);
		message.setPadding(24, 24, 24, 24);
		dialog.setContentView(message);
	}

	private void showImporter(final byte[] script, String configuration) {
		try {
			view = new WebView(activity);
			view.setBackgroundColor(Color.rgb(20, 22, 28));
			view.getSettings().setJavaScriptEnabled(true);
			view.getSettings().setAllowFileAccess(false);
			view.getSettings().setAllowContentAccess(false);
			view.getSettings().setSaveFormData(false);
			view.getSettings().setMixedContentMode(android.webkit.WebSettings.MIXED_CONTENT_NEVER_ALLOW);
			view.addJavascriptInterface(new Bridge(configuration), "VoltMusic");
			view.setWebViewClient(new WebViewClient() {
				@Override public boolean shouldOverrideUrlLoading(WebView webView, WebResourceRequest request) {
					return true;
				}

				@Override public WebResourceResponse shouldInterceptRequest(WebView webView, WebResourceRequest request) {
					String url = request.getUrl().toString();
					if ((ORIGIN + "/" + ENGINE).equals(url)) {
						return new WebResourceResponse("text/javascript", "UTF-8", new ByteArrayInputStream(script));
					}
					if ((ORIGIN + "/").equals(url)) {
						try {
							return new WebResourceResponse("text/html", "UTF-8", activity.getAssets().open(ASSETS + "index.html"));
						} catch (IOException ignored) {}
					}
					return new WebResourceResponse("text/plain", "UTF-8", new ByteArrayInputStream(new byte[0]));
				}

				@Override public boolean onRenderProcessGone(WebView webView, RenderProcessGoneDetail detail) {
					close();
					return true;
				}
			});
			dialog.setContentView(view);
			view.loadUrl(ORIGIN + "/");
		} catch (RuntimeException e) {
			destroyView();
			showMessage(R.string.telegram_music_unavailable);
		}
	}

	private byte[] loadEngine() throws Exception {
		final String expected;
		try (InputStream input = activity.getAssets().open(ASSETS + "sha256")) {
			expected = new String(read(input, 128), StandardCharsets.US_ASCII).trim();
		}
		if (!expected.matches("[A-Za-z0-9+/]{43}=")) throw new IOException("Invalid Telegram importer checksum");
		try (InputStream input = activity.getAssets().open(ASSETS + ENGINE)) {
			return verify(read(input, ENGINE_LIMIT), expected);
		} catch (IOException ignored) {
			// The release APK downloads the engine on first use to stay within its size limit.
		}
		File cache = new File(activity.getCacheDir(), "telegram-music-" + expected.replace('/', '_') + ".js");
		try (InputStream input = new FileInputStream(cache)) {
			return verify(read(input, ENGINE_LIMIT), expected);
		} catch (IOException ignored) {}
		int version = activity.getPackageManager().getPackageInfo(activity.getPackageName(), 0).versionCode;
		URL url = new URL(RELEASES + version + "/" + ENGINE);
		for (int redirects = 0; redirects < 3; redirects++) {
			if (closed || !"https".equals(url.getProtocol())
				|| !("github.com".equals(url.getHost()) || "release-assets.githubusercontent.com".equals(url.getHost()))) break;
			HttpsURLConnection connection = (HttpsURLConnection) url.openConnection();
			try {
				connection.setInstanceFollowRedirects(false);
				connection.setConnectTimeout(15000);
				connection.setReadTimeout(30000);
				int code = connection.getResponseCode();
				if (code == 200) {
					try (InputStream in = connection.getInputStream()) {
						byte[] bytes = verify(read(in, ENGINE_LIMIT), expected);
						try (FileOutputStream out = new FileOutputStream(cache)) {
							out.write(bytes);
						} catch (IOException ignored) {}
						return bytes;
					}
				}
				if (code < 300 || code >= 400 || connection.getHeaderField("Location") == null) break;
				url = new URL(url, connection.getHeaderField("Location"));
			} finally {
				connection.disconnect();
			}
		}
		throw new IOException("Telegram importer runtime unavailable");
	}

	private static byte[] read(InputStream input, int limit) throws IOException {
		ByteArrayOutputStream bytes = new ByteArrayOutputStream();
		byte[] buffer = new byte[8192];
		for (int count; (count = input.read(buffer)) != -1;) {
			if (count > limit - bytes.size()) throw new IOException("Response too large");
			bytes.write(buffer, 0, count);
		}
		return bytes.toByteArray();
	}

	private static byte[] verify(byte[] bytes, String expected) throws Exception {
		String digest = Base64.encodeToString(MessageDigest.getInstance("SHA-256").digest(bytes), Base64.NO_WRAP);
		if (!expected.equals(digest)) throw new IOException("Telegram importer checksum mismatch");
		return bytes;
	}

	private void destroyView() {
		if (view == null) return;
		view.removeJavascriptInterface("VoltMusic");
		if (view.getParent() instanceof ViewGroup) ((ViewGroup) view.getParent()).removeView(view);
		view.destroy();
		view = null;
	}

	void close() {
		synchronized (this) {
			if (closed) return;
			closed = true;
			abortTrack();
			try {
				new File(directory, "closed").createNewFile();
			} catch (IOException ignored) {}
		}
		destroyView();
		if (dialog != null && dialog.isShowing()) dialog.dismiss();
		activity.telegramMusicClosed(this);
	}

	private synchronized String beginTrack(String id, String format, String name, String title, String artist, long size) {
		if (closed || output != null || ready.exists() || result.exists()) return "failed";
		if (!id.matches("-?[0-9]{1,20}") || !format.matches("mp3|m4a|aac|flac|ogg|opus|wav|amr|webm") || size <= 0) {
			return "unsupported";
		}
		String key = UUID.nameUUIDFromBytes(("telegram:" + id).getBytes(StandardCharsets.UTF_8)).toString();
		File library = directory.getParentFile();
		if (new File(library, key + ".mp3.json").isFile() && new File(library, key + "." + format).isFile()) {
			return "duplicate";
		}
		try {
			track = new JSONObject();
			track.put("id", key);
			track.put("format", format);
			track.put("name", name);
			track.put("title", title);
			track.put("artist", artist);
			track.put("size", size);
			staging = new File(directory, "track." + format);
			output = new FileOutputStream(staging);
			remaining = size;
			return "ready";
		} catch (IOException | JSONException e) {
			abortTrack();
			return "failed";
		}
	}

	private synchronized boolean writeChunk(String encoded) {
		if (closed || output == null || encoded.length() > ((CHUNK_LIMIT + 2) / 3) * 4) return false;
		try {
			byte[] bytes = Base64.decode(encoded, Base64.DEFAULT);
			if (bytes.length == 0 || bytes.length > CHUNK_LIMIT || bytes.length > remaining) return false;
			output.write(bytes);
			remaining -= bytes.length;
			return true;
		} catch (IOException | IllegalArgumentException e) {
			return false;
		}
	}

	private synchronized boolean offerTrack() {
		if (closed || output == null || remaining != 0) return false;
		File temporary = new File(directory, "offer");
		try {
			output.close();
			output = null;
			try (FileOutputStream offer = new FileOutputStream(temporary)) {
				offer.write(track.toString().getBytes(StandardCharsets.UTF_8));
			}
			if (!temporary.renameTo(ready)) return false;
			staging = null; // Volt owns the complete file from here.
			track = null;
			return true;
		} catch (IOException e) {
			return false;
		} finally {
			temporary.delete();
		}
	}

	private synchronized void abortTrack() {
		if (output != null) {
			try { output.close(); } catch (IOException ignored) {}
			output = null;
		}
		if (staging != null) staging.delete();
		staging = null;
		track = null;
	}

	private final class Bridge {
		private final String configuration;

		Bridge(String configuration) { this.configuration = configuration; }

		@JavascriptInterface public String configuration() { return configuration; }

		@JavascriptInterface public String language() {
			return VoltLanguage.resources(activity).getResources().getConfiguration().getLocales().get(0).getLanguage();
		}

		@JavascriptInterface public void close() {
			activity.runOnUiThread(new Runnable() {
				@Override public void run() { TelegramMusic.this.close(); }
			});
		}

		@JavascriptInterface public String begin(String id, String format, String name, String title, String artist, long size) {
			return beginTrack(id, format, name, title, artist, size);
		}

		@JavascriptInterface public boolean write(String encoded) { return writeChunk(encoded); }

		@JavascriptInterface public boolean offer() { return offerTrack(); }

		@JavascriptInterface public String consumeResult() {
			try (InputStream input = new FileInputStream(result)) {
				String value = new String(read(input, 64), StandardCharsets.US_ASCII);
				return result.delete() ? value : "failed";
			} catch (IOException e) {
				return "";
			}
		}

		@JavascriptInterface public void abort() { abortTrack(); }
	}
}
