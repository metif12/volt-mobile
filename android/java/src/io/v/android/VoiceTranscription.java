package im.volt.android;

import android.graphics.Color;
import android.net.Uri;
import android.view.View;
import android.view.ViewGroup;
import android.webkit.JavascriptInterface;
import android.webkit.RenderProcessGoneDetail;
import android.webkit.WebResourceError;
import android.webkit.WebResourceRequest;
import android.webkit.WebResourceResponse;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import java.io.ByteArrayInputStream;
import java.io.FileInputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.Collections;

// The renderer may read the signed APK's speech model and a single decrypted
// recording. Every request outside its private origin is blocked.
final class VoiceTranscription {
	private static final String HOST = "transcription.volt.invalid";
	private static final String DOCUMENT = "<!doctype html><meta charset=utf-8>"
		+ "<meta http-equiv=Content-Security-Policy content=\"default-src 'none'; "
		+ "script-src 'self' 'wasm-unsafe-eval'; connect-src 'self'\">"
		+ "<script type=module src=\"android.js\"></script>";
	private final VActivity activity;
	private WebView view;
	private int job;

	VoiceTranscription(VActivity activity) {
		this.activity = activity;
	}

	void start(final int id, final String recording) {
		close();
		job = id;
		try {
			view = new WebView(activity);
			view.setBackgroundColor(Color.TRANSPARENT);
			view.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS);
			view.setFocusable(false);
			view.getSettings().setJavaScriptEnabled(true);
			view.getSettings().setAllowFileAccess(false);
			view.getSettings().setAllowContentAccess(false);
			view.addJavascriptInterface(new Result(id), "VoltTranscript");
			view.setWebViewClient(new WebViewClient() {
				@Override
				public WebResourceResponse shouldInterceptRequest(WebView webView, WebResourceRequest request) {
					return resource(request, recording);
				}

				@Override
				public boolean shouldOverrideUrlLoading(WebView webView, WebResourceRequest request) {
					return true;
				}

				@Override
				public void onReceivedError(WebView webView, WebResourceRequest request, WebResourceError error) {
					if (view == webView && (request.isForMainFrame()
						|| "/android.js".equals(request.getUrl().getPath()))) complete(id, null);
				}

				@Override
				public boolean onRenderProcessGone(WebView webView, RenderProcessGoneDetail detail) {
					if (view == webView) complete(id, null);
					return true;
				}
			});
			activity.addContentView(view, new ViewGroup.LayoutParams(1, 1));
			view.loadUrl("https://" + HOST + "/index.html");
		} catch (RuntimeException exception) {
			complete(id, null);
		}
	}

	private WebResourceResponse resource(WebResourceRequest request, String recording) {
		Uri url = request.getUrl();
		String path = url.getPath();
		if ("GET".equals(request.getMethod()) && "https".equals(url.getScheme()) && HOST.equals(url.getHost())
				&& url.getPort() == -1 && path != null) {
			try {
				if (path.equals("/index.html")) {
					return new WebResourceResponse("text/html", "UTF-8",
						new ByteArrayInputStream(DOCUMENT.getBytes(StandardCharsets.UTF_8)));
				}
				if (path.equals("/recording.wav")) {
					return new WebResourceResponse("audio/wav", null, new FileInputStream(recording));
				}
				if (path.equals("/android.js") || path.equals("/engine.js")
						|| (path.startsWith("/generated/") && path.matches("/[a-zA-Z0-9_./-]+") && !path.contains(".."))) {
					String type = path.endsWith(".js") ? "application/javascript"
						: path.endsWith(".json") ? "application/json"
						: path.endsWith(".wasm") ? "application/wasm" : "application/octet-stream";
					return new WebResourceResponse(type, null, activity.getAssets().open(path.substring(1)));
				}
			} catch (IOException exception) {
				// Return a local error response for missing assets too.
			}
		}
		return new WebResourceResponse("text/plain", "UTF-8", 404, "Not found",
			Collections.<String, String>emptyMap(), new ByteArrayInputStream(new byte[0]));
	}

	void cancel(int id) {
		if (job == id) close();
	}

	void interrupt() {
		if (job != 0) complete(job, null);
	}

	private void complete(int id, String text) {
		if (job != id) return;
		close();
		VActivity.nativeOnVoiceEvent(id, text == null ? "transcript_failed" : "transcript_ready",
			text == null ? new byte[0] : text.getBytes(StandardCharsets.UTF_8));
	}

	private void close() {
		job = 0;
		if (view == null) return;
		WebView old = view;
		view = null;
		if (old.getParent() instanceof ViewGroup) {
			((ViewGroup) old.getParent()).removeView(old);
		}
		old.destroy();
	}

	private final class Result {
		private final int id;

		Result(int id) {
			this.id = id;
		}

		@JavascriptInterface
		public void complete(final String text) {
			finish(text);
		}

		@JavascriptInterface
		public void failed() {
			finish(null);
		}

		private void finish(final String text) {
			activity.runOnUiThread(new Runnable() {
				@Override
				public void run() {
					VoiceTranscription.this.complete(id, text);
				}
			});
		}
	}
}
