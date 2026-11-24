package im.volt.android;

import android.app.Dialog;
import android.content.Context;
import android.content.DialogInterface;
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
import android.widget.VideoView;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.Collections;

// The synthetic origin serves the verified encoder and its input from local files.
public final class VideoAttachment {
	static final int INPUT_TOO_LARGE = 3;
	static final int TOO_LONG = 4;
	static final int ENCODE_FAILED = 5;
	static final int OUTPUT_TOO_LARGE = 6;
	private static final int INPUT_LIMIT = 128 * 1024 * 1024;
	private static final String ORIGIN = "https://volt-video.invalid";
	private static final String CODEC = VideoCodec.PATH;
	private static final String ENCODER_PAGE = "<!doctype html>"
		+ "<meta http-equiv='Content-Security-Policy' content=\"default-src 'none'; connect-src 'self'; "
		+ "script-src 'self' 'unsafe-inline' 'wasm-unsafe-eval'\">"
		+ "<script src='" + CODEC + "js'></script><script src='/video-encoder.js'></script>"
		+ "<script>(async () => {"
		+ " const res = await fetch('/source');"
		+ " if (!res.ok) throw new Error('Video is unavailable');"
		+ " const result = await voltEncodeVideo(await res.blob());"
		+ " if (result.error) { VoltVideo.complete(result.error); return; }"
		+ " for (let i=0; i<result.bytes.length; i+=16384)"
		+ "   VoltVideo.append(btoa(String.fromCharCode(...result.bytes.subarray(i, i+16384))));"
		+ " VoltVideo.complete('');"
		+ "})().catch(() => VoltVideo.complete('video_encode_failed'));</script>";
	private static final Handler MAIN = new Handler(Looper.getMainLooper());
	private final VActivity activity;
	private final int request;
	private final ByteArrayOutputStream output = new ByteArrayOutputStream();
	private final Runnable timeout = new Runnable() {
		public void run() { finish(ENCODE_FAILED, null); }
	};
	private File source;
	private File wasm;
	private WebView web;
	private volatile boolean finished;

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
		File codec = null;
		int failure = 0;
		try {
			file = File.createTempFile("volt-video-", ".source", activity.getCacheDir());
			try (InputStream in = activity.getContentResolver().openInputStream(uri);
					FileOutputStream out = new FileOutputStream(file)) {
				if (in == null) throw new IOException("Video is unavailable");
				byte[] buffer = new byte[64 * 1024];
				int total = 0;
				for (int read; !finished && (read = in.read(buffer)) != -1;) {
					total += read;
					if (total > INPUT_LIMIT) {
						failure = INPUT_TOO_LARGE;
						break;
					}
					out.write(buffer, 0, read);
				}
				if (total == 0) failure = INPUT_TOO_LARGE;
			}
			if (!finished && failure == 0) {
				codec = VideoCodec.prepare(activity, new VideoCodec.Cancellation() {
					@Override public boolean cancelled() { return finished; }
				});
			}
		} catch (IOException | RuntimeException e) {
			if (!finished) Log.w("VoltVideo", "Could not prepare video encoder input", e);
			failure = ENCODE_FAILED;
		}
		final File prepared = file;
		final File preparedCodec = codec;
		final int status = failure;
		MAIN.post(new Runnable() {
			public void run() {
				if (finished) {
					if (prepared != null) prepared.delete();
					return;
				}
				source = prepared;
				wasm = preparedCodec;
				if (status == 0) startEncoder();
				else finish(status, null);
			}
		});
	}

	private void startEncoder() {
		MAIN.removeCallbacks(timeout);
		try {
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
							if ("/source".equals(path)) {
								return response("application/octet-stream", new FileInputStream(source));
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
			web.loadUrl(ORIGIN + "/");
		} catch (RuntimeException e) {
			finish(ENCODE_FAILED, null);
		}
	}

	private static WebResourceResponse response(String mime, InputStream input) {
		return new WebResourceResponse(mime, null, input);
	}

	@JavascriptInterface
	public synchronized void append(String chunk) {
		byte[] bytes = Base64.decode(chunk, Base64.DEFAULT);
		if (output.size() + bytes.length <= VActivity.MAX_IMAGE_BYTES) output.write(bytes, 0, bytes.length);
	}

	@JavascriptInterface
	public synchronized void complete(String error) {
		int status;
		switch (error) {
			case "": status = 0; break;
			case "video_input_limit": status = INPUT_TOO_LARGE; break;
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
		if (web != null) {
			web.removeJavascriptInterface("VoltVideo");
			web.destroy();
		}
		if (source != null) source.delete();
		activity.videoPrepared(request, status, video);
	}

	static void play(Context context, String path) {
		Dialog dialog = new Dialog(context);
		final VideoView player = new VideoView(context);
		MediaController controls = new MediaController(context);
		controls.setAnchorView(player);
		player.setMediaController(controls);
		dialog.setContentView(player);
		dialog.setOnDismissListener(new DialogInterface.OnDismissListener() {
			public void onDismiss(DialogInterface dismissed) { player.stopPlayback(); }
		});
		player.setVideoPath(path);
		dialog.show();
		dialog.getWindow().setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT);
		player.start();
	}
}
