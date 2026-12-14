// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

package im.volt.android;

import android.Manifest;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.util.Base64;
import android.view.ViewGroup;
import android.webkit.JavascriptInterface;
import android.webkit.PermissionRequest;
import android.webkit.RenderProcessGoneDetail;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceRequest;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import java.io.ByteArrayOutputStream;

final class CircleRecorder {
	static final int PERMISSION = 29;
	private static final String ORIGIN = "https://circle.volt.invalid/";
	private final VActivity activity;
	private final int request;
	private final String page;
	private final ByteArrayOutputStream bytes = new ByteArrayOutputStream();
	private WebView web;
	private boolean closed;
	private boolean loaded;

	CircleRecorder(VActivity activity, int request, String page) {
		this.activity = activity;
		this.request = request;
		this.page = page;
	}

	private boolean allowed() {
		return activity.checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
			&& activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED;
	}

	void start() {
		if (allowed()) show();
		else activity.requestPermissions(new String[]{Manifest.permission.CAMERA, Manifest.permission.RECORD_AUDIO}, PERMISSION);
	}

	void releaseHold() {
		if (web == null || !loaded) {
			close(0, null);
			return;
		}
		web.evaluateJavascript("releaseHold()", null);
	}

	void show() {
		if (closed || web != null) return;
		if (!allowed()) { close(-1, null); return; }
		try {
			web = new WebView(activity);
			web.setBackgroundColor(Color.TRANSPARENT);
			web.getSettings().setAllowFileAccess(false);
			web.getSettings().setAllowContentAccess(false);
			web.getSettings().setJavaScriptEnabled(true);
			web.getSettings().setMediaPlaybackRequiresUserGesture(false);
			web.setWebViewClient(new WebViewClient() {
				@Override public void onPageFinished(WebView view, String url) {
					loaded = ORIGIN.equals(url);
				}
				@Override public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest req) {
					return true;
				}
				@Override public boolean onRenderProcessGone(WebView view, RenderProcessGoneDetail detail) {
					close(-1, null);
					return true;
				}
			});
			web.setWebChromeClient(new WebChromeClient() {
				@Override public void onPermissionRequest(PermissionRequest req) {
					if (closed || !"https".equals(req.getOrigin().getScheme()) || !"circle.volt.invalid".equals(req.getOrigin().getAuthority()) || !allowed()) {
						req.deny();
						return;
					}
					for (String resource : req.getResources()) {
						if (!PermissionRequest.RESOURCE_VIDEO_CAPTURE.equals(resource)
								&& !PermissionRequest.RESOURCE_AUDIO_CAPTURE.equals(resource)) {
							req.deny();
							return;
						}
					}
					req.grant(req.getResources());
				}
			});
			web.addJavascriptInterface(this, "VoltCircle");
			activity.addContentView(web, new ViewGroup.LayoutParams(-1, -1));
			web.loadDataWithBaseURL(ORIGIN, page, "text/html", "UTF-8", null);
		} catch (RuntimeException e) {
			close(-1, null);
		}
	}

	@JavascriptInterface public void append(String chunk) {
		byte[] data = Base64.decode(chunk, Base64.DEFAULT);
		if (bytes.size() + data.length > 20 * 1024 * 1024) { finish(-2); return; }
		bytes.write(data, 0, data.length);
	}

	@JavascriptInterface public void finish(final int duration) {
		final byte[] data = duration > 0 ? bytes.toByteArray() : null;
		activity.runOnUiThread(new Runnable() {
			public void run() { close(duration, data); }
		});
	}

	void close(int duration, byte[] data) {
		if (closed) return;
		closed = true;
		if (web != null) {
			if (web.getParent() != null) ((ViewGroup)web.getParent()).removeView(web);
			web.removeJavascriptInterface("VoltCircle");
			web.destroy();
			web = null;
		}
		activity.circleFinished(request, duration, data);
	}
}
