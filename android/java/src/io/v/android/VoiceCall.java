package im.volt.android;

import android.Manifest;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.net.Uri;
import android.view.View;
import android.view.ViewGroup;
import android.webkit.JavascriptInterface;
import android.webkit.PermissionRequest;
import android.webkit.RenderProcessGoneDetail;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceRequest;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import org.json.JSONObject;

import java.nio.charset.StandardCharsets;

// The native screens and socket handle call controls and signaling. This
// WebView runs only the bundled WebRTC audio code and receives no account data.
final class VoiceCall {
	static final int MIC_PERMISSION = 3;
	private static final String ORIGIN = "https://voice.volt.invalid";
	private static final String AUDIO = PermissionRequest.RESOURCE_AUDIO_CAPTURE;

	private final VActivity activity;
	private WebView view;
	private PermissionRequest microphone;
	private int generation;

	VoiceCall(VActivity activity) {
		this.activity = activity;
	}

	void start(final int id, String script, final String action, final String argument) {
		close();
		generation = id;
		try {
			view = new WebView(activity);
			view.setBackgroundColor(Color.TRANSPARENT);
			view.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
			view.setFocusable(false);
			view.getSettings().setJavaScriptEnabled(true);
			view.getSettings().setAllowFileAccess(false);
			view.getSettings().setAllowContentAccess(false);
			view.getSettings().setBlockNetworkLoads(true);
			view.getSettings().setMediaPlaybackRequiresUserGesture(false);
			view.addJavascriptInterface(new Events(id), "VoltVoice");
			view.setWebViewClient(new WebViewClient() {
				private boolean started;

				@Override
				public void onPageFinished(WebView webView, String url) {
					if (started || view != webView || generation != id) return;
					started = true;
					webView.evaluateJavascript("const options = JSON.parse(" + JSONObject.quote(argument) + ");"
						+ "window.call = create_volt_voice_call((kind, value = '') => VoltVoice.emit(kind, value),"
						+ " options.ice_servers, { prefer_earpiece: true });"
						+ "call." + action + "(options.sdp)"
						+ ".then(sdp => VoltVoice.emit('description', sdp))"
						+ ".catch(err => VoltVoice.emit('error', err.message || 'Could not open call audio'));", null);
				}

				@Override
				public boolean shouldOverrideUrlLoading(WebView webView, WebResourceRequest request) {
					return true;
				}

				@Override
				public boolean onRenderProcessGone(WebView webView, RenderProcessGoneDetail detail) {
					if (view == webView) {
						microphone = null;
						close();
						report(id, "error", "Voice call audio stopped");
					}
					return true;
				}
			});
			view.setWebChromeClient(new WebChromeClient() {
				@Override
				public void onPermissionRequest(PermissionRequest request) {
					String[] resources = request.getResources();
					Uri origin = request.getOrigin();
					if (generation != id || !"https".equals(origin.getScheme())
							|| !"voice.volt.invalid".equals(origin.getHost()) || origin.getPort() != -1
							|| resources.length != 1 || !AUDIO.equals(resources[0]) || microphone != null) {
						request.deny();
					} else if (hasMicrophone()) {
						request.grant(new String[] {AUDIO});
					} else {
						microphone = request;
						activity.requestPermissions(new String[] {Manifest.permission.RECORD_AUDIO}, MIC_PERMISSION);
					}
				}

				@Override
				public void onPermissionRequestCanceled(PermissionRequest request) {
					if (microphone == request) microphone = null;
				}
			});
			activity.addContentView(view, new ViewGroup.LayoutParams(1, 1));
			view.loadDataWithBaseURL(ORIGIN + "/", "<!doctype html><meta charset=utf-8>"
				+ "<meta http-equiv=Content-Security-Policy content=\"default-src 'none'; script-src 'unsafe-inline'\">"
				+ "<body><script>" + script
				+ "\n</script>", "text/html", "UTF-8", null);
		} catch (RuntimeException ex) {
			close();
			report(id, "error", "Android System WebView could not start call audio");
		}
	}

	private boolean hasMicrophone() {
		return activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED;
	}

	void permissionResult() {
		PermissionRequest request = microphone;
		microphone = null;
		if (request == null) return;
		if (hasMicrophone()) {
			request.grant(new String[] {AUDIO});
		} else {
			request.deny();
		}
	}

	void command(int id, String action, String argument) {
		if (view == null || generation != id) return;
		switch (action) {
			case "apply_answer":
				view.evaluateJavascript("call.apply_answer(" + JSONObject.quote(argument)
					+ ").catch(() => VoltVoice.emit('error', 'Could not connect the call'))", null);
				break;
			case "mute":
				view.evaluateJavascript("call.set_muted(" + ("true".equals(argument) ? "true" : "false") + ")", null);
				break;
			case "close":
				close();
				break;
		}
	}

	void stop() {
		if (view == null) return;
		int id = generation;
		close();
		report(id, "error", "Call ended when Volt left the foreground");
	}

	private void close() {
		generation = 0;
		if (microphone != null) {
			microphone.deny();
			microphone = null;
		}
		if (view != null) {
			if (view.getParent() instanceof ViewGroup) {
				((ViewGroup) view.getParent()).removeView(view);
			}
			view.destroy();
			view = null;
		}
	}

	private static void report(int id, String kind, String value) {
		VActivity.nativeOnVoiceEvent(id, kind, value.getBytes(StandardCharsets.UTF_8));
	}

	private static final class Events {
		private final int id;

		Events(int id) {
			this.id = id;
		}

		@JavascriptInterface
		public void emit(String kind, String value) {
			report(id, kind, value);
		}
	}
}
