package im.volt.android;

import android.Manifest;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.net.Uri;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.webkit.JavascriptInterface;
import android.webkit.PermissionRequest;
import android.webkit.RenderProcessGoneDetail;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceRequest;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.FrameLayout;
import org.json.JSONObject;

import java.nio.charset.StandardCharsets;

// The native screens and socket handle call controls and signaling. This
// WebView runs only the bundled WebRTC code and receives no account data. It
// stays 1 px in size until the native call screen places it over the video area.
final class VoiceCall {
	static final int MIC_PERMISSION = 3;
	static final int CAMERA_PERMISSION = 5;
	private static final String ORIGIN = "https://voice.volt.invalid";
	private static final String AUDIO = PermissionRequest.RESOURCE_AUDIO_CAPTURE;
	private static final String VIDEO = PermissionRequest.RESOURCE_VIDEO_CAPTURE;

	private final VActivity activity;
	private WebView view;
	private PermissionRequest microphone;
	private PermissionRequest camera;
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
						+ " options.ice_servers, { prefer_earpiece: true, video: true });"
						+ "document.body.append(call.remote_video, call.local_video);"
						+ ("offer".equals(action) ? "call.offer({ camera: options.camera === true })" : "call.answer(options.sdp)")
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
						camera = null;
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
					// The call code asks for the microphone and camera separately.
					String resource = generation == id && "https".equals(origin.getScheme())
						&& "voice.volt.invalid".equals(origin.getHost()) && origin.getPort() == -1
						&& resources.length == 1 ? resources[0] : "";
					if (AUDIO.equals(resource) && microphone == null) {
						if (hasPermission(Manifest.permission.RECORD_AUDIO)) {
							request.grant(new String[] {AUDIO});
						} else {
							microphone = request;
							activity.requestPermissions(new String[] {Manifest.permission.RECORD_AUDIO}, MIC_PERMISSION);
						}
					} else if (VIDEO.equals(resource) && camera == null) {
						if (hasPermission(Manifest.permission.CAMERA)) {
							request.grant(new String[] {VIDEO});
						} else {
							camera = request;
							activity.requestPermissions(new String[] {Manifest.permission.CAMERA}, CAMERA_PERMISSION);
						}
					} else {
						request.deny();
					}
				}

				@Override
				public void onPermissionRequestCanceled(PermissionRequest request) {
					if (microphone == request) microphone = null;
					if (camera == request) camera = null;
				}
			});
			activity.addContentView(view, new ViewGroup.LayoutParams(1, 1));
			view.loadDataWithBaseURL(ORIGIN + "/", "<!doctype html><meta charset=utf-8>"
				+ "<meta http-equiv=Content-Security-Policy content=\"default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'\">"
				+ "<style>html,body{margin:0;overflow:hidden}video{position:fixed;inset:0;width:100%;height:100%;"
				+ "object-fit:contain;background:#000}video[hidden]{display:none}video.local{transform:scaleX(-1)}</style>"
				+ "<body><script>" + script
				+ "\n</script>", "text/html", "UTF-8", null);
		} catch (RuntimeException ex) {
			close();
			report(id, "error", "Android System WebView could not start call audio");
		}
	}

	private boolean hasPermission(String permission) {
		return activity.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED;
	}

	void permissionResult() {
		PermissionRequest request = microphone;
		microphone = null;
		if (request == null) return;
		if (hasPermission(Manifest.permission.RECORD_AUDIO)) {
			request.grant(new String[] {AUDIO});
		} else {
			request.deny();
		}
	}

	void cameraPermissionResult() {
		PermissionRequest request = camera;
		camera = null;
		if (request == null) return;
		if (hasPermission(Manifest.permission.CAMERA)) {
			request.grant(new String[] {VIDEO});
		} else {
			request.deny();
		}
	}

	// `x,y,width,height` in the native UI's dp, or empty to hide the video.
	private void placeVideo(String frame) {
		FrameLayout.LayoutParams params = new FrameLayout.LayoutParams(1, 1, Gravity.TOP | Gravity.LEFT);
		String[] parts = frame.split(",");
		if (parts.length == 4) {
			float density = activity.getResources().getDisplayMetrics().density;
			try {
				params.leftMargin = Math.round(Float.parseFloat(parts[0]) * density);
				params.topMargin = Math.round(Float.parseFloat(parts[1]) * density);
				params.width = Math.max(1, Math.round(Float.parseFloat(parts[2]) * density));
				params.height = Math.max(1, Math.round(Float.parseFloat(parts[3]) * density));
			} catch (NumberFormatException ex) {
				params = new FrameLayout.LayoutParams(1, 1, Gravity.TOP | Gravity.LEFT);
			}
		}
		view.setLayoutParams(params);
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
			case "camera":
				view.evaluateJavascript("call.set_camera(" + ("true".equals(argument) ? "true" : "false")
					+ ").catch(err => VoltVoice.emit('notice', err.message))", null);
				break;
			case "video_frame":
				placeVideo(argument);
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
		if (camera != null) {
			camera.deny();
			camera = null;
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
