// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

package im.volt.android;

import android.app.Dialog;
import android.content.Context;
import android.content.DialogInterface;
import android.media.MediaMetadataRetriever;
import android.net.Uri;
import android.os.Handler;
import android.os.Looper;
import android.util.Base64;
import android.util.Log;
import android.view.ViewGroup;
import android.webkit.JavascriptInterface;
import android.webkit.RenderProcessGoneDetail;
import android.webkit.WebResourceRequest;
import android.webkit.WebResourceResponse;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.MediaController;
import android.widget.Toast;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.RandomAccessFile;
import java.nio.charset.StandardCharsets;
import java.util.Collections;

// The synthetic origin serves the verified encoder and its input from local files.
public final class VideoAttachment {
	static final int TOO_LONG = 4;
	static final int ENCODE_FAILED = 5;
	static final int OUTPUT_TOO_LARGE = 6;
	private static final int MAX_VIDEO_BYTES = 20 * 1024 * 1024;
	private static final String ORIGIN = "https://volt-video.invalid";
	private static final String CODEC = VideoCodec.PATH;
	private static final String ENCODER_PAGE = "<!doctype html>"
		+ "<meta http-equiv='Content-Security-Policy' content=\"default-src 'none'; connect-src 'self'; "
		+ "script-src 'self' 'unsafe-inline' 'wasm-unsafe-eval'\">"
		+ "<script src='" + CODEC + "js'></script><script src='/video-encoder.js'></script>"
		+ "<script>(async () => {"
		+ " const params = new URLSearchParams(location.search);"
		+ " const result = await voltEncodeVideo({size: Number(params.get('bytes'))}, undefined, {"
		+ "   readSource: (position, length) => VoltVideo.readSource(position, length),"
		+ "   outputLimit: Number(params.get('limit')),"
		+ "   startMs: Number(params.get('start')), endMs: Number(params.get('end')),"
		+ "   maxSide: Number(params.get('size')), crop: params.get('crop').split(',').map(Number)});"
		+ " if (result.error) { VoltVideo.complete(result.error); return; }"
		+ " for (let i=0; i<result.bytes.length; i+=16384)"
		+ "   VoltVideo.append(btoa(String.fromCharCode(...result.bytes.subarray(i, i+16384))));"
		+ " VoltVideo.complete('');"
		+ "})().catch(() => VoltVideo.complete('video_encode_failed'));</script>";
	private static final Handler MAIN = new Handler(Looper.getMainLooper());
	private final VActivity activity;
	private final int request;
	private final ByteArrayOutputStream output = new ByteArrayOutputStream();
	private final byte[] sourceBuffer = new byte[64 * 1024];
	private final Runnable timeout = new Runnable() {
		public void run() { finish(ENCODE_FAILED, null); }
	};
	private File source;
	private int circleDuration;

	void convertCircle(final byte[] data, int duration) {
		circleDuration = duration;
		new Thread(new Runnable() {
			public void run() {
				File temp = null;
				try {
					temp = File.createTempFile("volt-circle-", ".webm", activity.getCacheDir());
					try (FileOutputStream out = new FileOutputStream(temp)) { out.write(data); }
				} catch (IOException e) {
					if (temp != null) temp.delete();
					temp = null;
				}
				final File file = temp;
				MAIN.post(new Runnable() {
					public void run() {
						if (finished) {
							if (file != null) file.delete();
							return;
						}
						if (file == null) { finish(ENCODE_FAILED, null); return; }
						source = file;
						prepareCodec(new VideoEditor.Selection(0, circleDuration, 480, "0,0,1000,1000"));
					}
				});
			}
		}, "Volt video message").start();
	}
	private RandomAccessFile encoderSource;
	private File wasm;
	private VideoEditor editor;
	private WebView web;
	private volatile boolean finished;
	private boolean outputTooLarge;

	VideoAttachment(VActivity activity, int request) {
		this.activity = activity;
		this.request = request;
	}

	void prepare(final Uri uri) {
		MAIN.postDelayed(timeout, 180_000);
		new Thread(new Runnable() {
			public void run() { copySource(uri); }
		}, "Volt video picker").start();
	}

	private void copySource(Uri uri) {
		File file = null;
		int failure = 0;
		int duration = 0;
		try {
			file = File.createTempFile("volt-video-", ".source", activity.getCacheDir());
			try (InputStream in = activity.getContentResolver().openInputStream(uri);
					FileOutputStream out = new FileOutputStream(file)) {
				if (in == null) throw new IOException("Video is unavailable");
				byte[] buffer = new byte[64 * 1024];
				for (int read; !finished && (read = in.read(buffer)) != -1;) {
					out.write(buffer, 0, read);
				}
				if (file.length() == 0) failure = ENCODE_FAILED;
			}
			if (!finished && failure == 0) duration = videoDuration(file);
		} catch (IOException | RuntimeException e) {
			if (!finished) Log.w("VoltVideo", "Could not read selected video", e);
			failure = ENCODE_FAILED;
		}
		final File prepared = file;
		final int durationMs = duration;
		final int status = failure;
		MAIN.post(new Runnable() {
			public void run() {
				if (finished) {
					if (prepared != null) prepared.delete();
					return;
				}
				source = prepared;
				if (status == 0) showEditor(durationMs);
				else finish(status, null);
			}
		});
	}

	private static int videoDuration(File file) {
		// Some files FFmpeg can encode cannot be read by the platform player.
		MediaMetadataRetriever metadata = new MediaMetadataRetriever();
		try {
			metadata.setDataSource(file.getPath());
			return Math.max(0, Integer.parseInt(metadata.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)));
		} catch (RuntimeException ignored) {
			return 0;
		} finally {
			try {
				metadata.release();
			} catch (IOException | RuntimeException ignored) {}
		}
	}

	private void showEditor(int durationMs) {
		MAIN.removeCallbacks(timeout);
		try {
			editor = new VideoEditor(activity, source, durationMs, new VideoEditor.Listener() {
				@Override public void closed(VideoEditor.Selection selection) {
					editor = null;
					if (finished) return;
					if (selection == null) cancel();
					else prepareCodec(selection);
				}
			});
			editor.show();
		} catch (RuntimeException e) {
			finish(ENCODE_FAILED, null);
		}
	}

	private void prepareCodec(final VideoEditor.Selection selection) {
		MAIN.postDelayed(timeout, 180_000);
		new Thread(new Runnable() {
			@Override public void run() {
				try {
					final File codec = VideoCodec.prepare(activity, new VideoCodec.Cancellation() {
						@Override public boolean cancelled() { return finished; }
					});
					MAIN.post(new Runnable() {
						@Override public void run() {
							if (finished) return;
							wasm = codec;
							startEncoder(selection);
						}
					});
				} catch (IOException | RuntimeException e) {
					if (!finished) Log.w("VoltVideo", "Could not prepare video encoder", e);
					MAIN.post(new Runnable() {
						@Override public void run() { finish(ENCODE_FAILED, null); }
					});
				}
			}
		}, "Volt video encoder").start();
	}

	private void startEncoder(VideoEditor.Selection selection) {
		MAIN.removeCallbacks(timeout);
		try {
			synchronized (this) {
				encoderSource = new RandomAccessFile(source, "r");
			}
			web = new WebView(activity);
			web.getSettings().setJavaScriptEnabled(true);
			web.getSettings().setAllowFileAccess(false);
			web.getSettings().setAllowContentAccess(false);
			web.addJavascriptInterface(this, "VoltVideo");
			web.setWebViewClient(new WebViewClient() {
				@Override
				public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest req) {
					return true;
				}

				@Override
				public WebResourceResponse shouldInterceptRequest(WebView view, WebResourceRequest req) {
					Uri url = req.getUrl();
					if ("https".equals(url.getScheme()) && "volt-video.invalid".equals(url.getAuthority())) {
						String path = url.getPath();
						try {
							if ("/".equals(path)) {
								return new WebResourceResponse("text/html", "utf-8",
									new ByteArrayInputStream(ENCODER_PAGE.getBytes(StandardCharsets.UTF_8)));
							}
							if ("/video-encoder.js".equals(path) || (CODEC + "js").equals(path)) {
								return response("application/javascript", activity.getAssets().open(path.substring(1)));
							}
							if ((CODEC + "wasm").equals(path)) {
								return response("application/wasm", new FileInputStream(wasm));
							}
						} catch (IOException ignored) {}
					}
					return new WebResourceResponse("text/plain", "utf-8", 404, "Not Found",
						Collections.<String, String>emptyMap(), new ByteArrayInputStream(new byte[0]));
				}

				@Override
				public boolean onRenderProcessGone(WebView view, RenderProcessGoneDetail detail) {
					finish(ENCODE_FAILED, null);
					return true;
				}
			});
			MAIN.postDelayed(timeout, 400_000);
			web.loadUrl(ORIGIN + "/?start=" + selection.startMs + "&end=" + selection.endMs
				+ "&size=" + selection.maxSide + "&crop=" + selection.crop + "&bytes=" + source.length()
				+ "&limit=" + MAX_VIDEO_BYTES);
		} catch (IOException | RuntimeException e) {
			finish(ENCODE_FAILED, null);
		}
	}

	private static WebResourceResponse response(String mime, InputStream input) {
		return new WebResourceResponse(mime, null, input);
	}

	@JavascriptInterface
	public synchronized String readSource(long position, int length) {
		if (finished || encoderSource == null || position < 0 || length <= 0) return null;
		int count = Math.min(length, sourceBuffer.length);
		try {
			encoderSource.seek(position);
			encoderSource.readFully(sourceBuffer, 0, count);
			return Base64.encodeToString(sourceBuffer, 0, count, Base64.NO_WRAP);
		} catch (IOException e) {
			Log.w("VoltVideo", "Could not read video for compression", e);
			return null;
		}
	}

	@JavascriptInterface
	public synchronized void append(String chunk) {
		if (finished || outputTooLarge) return;
		byte[] bytes = Base64.decode(chunk, Base64.DEFAULT);
		if (bytes.length > MAX_VIDEO_BYTES - output.size()) outputTooLarge = true;
		else output.write(bytes, 0, bytes.length);
	}

	@JavascriptInterface
	public synchronized void complete(String error) {
		int status;
		switch (error) {
			case "": status = outputTooLarge ? OUTPUT_TOO_LARGE : 0; break;
			case "video_duration_limit": status = TOO_LONG; break;
			case "video_output_limit": status = OUTPUT_TOO_LARGE; break;
			default: status = ENCODE_FAILED;
		}
		final int result = status;
		final byte[] video = status == 0 ? output.toByteArray() : null;
		MAIN.post(new Runnable() {
			public void run() { finish(result, video); }
		});
	}

	void cancel() {
		finish(0, null);
	}

	private void finish(int status, byte[] video) {
		if (finished) return;
		finished = true;
		MAIN.removeCallbacks(timeout);
		if (editor != null) editor.dismiss();
		if (web != null) {
			web.removeJavascriptInterface("VoltVideo");
			web.destroy();
		}
		synchronized (this) {
			if (encoderSource != null) {
				try {
					encoderSource.close();
				} catch (IOException ignored) {}
				encoderSource = null;
			}
		}
		if (source != null) source.delete();
		activity.videoPrepared(request, status, video, circleDuration);
	}

	static void play(final Context context, String path) {
		final Dialog dialog = new Dialog(context);
		final ZoomVideoView player = new ZoomVideoView(context);
		MediaController controls = new MediaController(context);
		player.setMediaController(controls);
		dialog.setContentView(player);
		dialog.setOnDismissListener(new DialogInterface.OnDismissListener() {
			public void onDismiss(DialogInterface dismissed) { player.stopPlayback(); }
		});
		final Context strings = VoltLanguage.resources(context);
		player.setOnErrorListener(new Runnable() {
			public void run() {
				Toast.makeText(context, strings.getText(R.string.video_play_failed),
					Toast.LENGTH_SHORT).show();
				dialog.dismiss();
			}
		});
		player.setVideoPath(path);
		dialog.show();
		dialog.getWindow().setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT);
	}
}
