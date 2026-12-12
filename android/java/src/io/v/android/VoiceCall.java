// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

package im.volt.android;

import android.Manifest;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.ServiceConnection;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.media.AudioDeviceInfo;
import android.media.AudioManager;
import android.net.Uri;
import android.os.Build;
import android.os.IBinder;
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
	private VoiceCallService.CallBinder captureService;
	private boolean serviceBound;
	private int generation;
	private boolean speakerOverride;
	private final ServiceConnection captureConnection = new ServiceConnection() {
		@Override
		public void onServiceConnected(ComponentName name, IBinder binder) {
			captureService = (VoiceCallService.CallBinder) binder;
			if (hasPermission(Manifest.permission.RECORD_AUDIO)) grantMicrophone();
		}

		@Override
		public void onServiceDisconnected(ComponentName name) {
			stop();
		}
	};

	VoiceCall(VActivity activity) {
		this.activity = activity;
	}

	void start(final int id, String html, final String action, final String argument) {
		close();
		generation = id;
		try {
			serviceBound = activity.bindService(new Intent(activity, VoiceCallService.class),
				captureConnection, Context.BIND_AUTO_CREATE);
			if (!serviceBound) {
				failCapture();
				return;
			}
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
					webView.evaluateJavascript("volt_start_call(" + JSONObject.quote(action)
						+ "," + JSONObject.quote(argument) + ")", null);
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
						microphone = request;
						if (hasPermission(Manifest.permission.RECORD_AUDIO)) {
							grantMicrophone();
						} else {
							activity.requestPermissions(new String[] {Manifest.permission.RECORD_AUDIO}, MIC_PERMISSION);
						}
					} else if (VIDEO.equals(resource) && camera == null) {
						camera = request;
						if (hasPermission(Manifest.permission.CAMERA)) {
							cameraPermissionResult();
						} else {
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
			view.loadDataWithBaseURL(ORIGIN + "/", html, "text/html", "UTF-8", null);
		} catch (RuntimeException ex) {
			close();
			report(id, "error", "Android System WebView could not start call audio");
		}
	}

	private boolean hasPermission(String permission) {
		return activity.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED;
	}

	void permissionResult() {
		if (microphone == null) return;
		if (hasPermission(Manifest.permission.RECORD_AUDIO)) {
			grantMicrophone();
		} else {
			microphone.deny();
			microphone = null;
		}
	}

	private void grantMicrophone() {
		if (microphone == null || captureService == null) return;
		// Promote from the visible activity before handing capture to WebRTC.
		if (!captureService.keepCaptureRunning(false)) {
			failCapture();
			return;
		}
		PermissionRequest request = microphone;
		microphone = null;
		request.grant(new String[] {AUDIO});
	}

	void cameraPermissionResult() {
		PermissionRequest request = camera;
		camera = null;
		if (request == null) return;
		if (hasPermission(Manifest.permission.CAMERA) && captureService != null
				&& captureService.keepCaptureRunning(true)) {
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
			case "video_frame":
				placeVideo(argument);
				break;
			case "speaker":
				boolean enabled = Boolean.parseBoolean(argument);
				report(id, "speaker_done", setSpeaker(enabled) ? argument : "");
				break;
			case "close":
				close();
				break;
			default:
				view.evaluateJavascript("volt_call_command(" + JSONObject.quote(action)
					+ "," + JSONObject.quote(argument) + ")", null);
				break;
		}
	}

	private boolean setSpeaker(boolean enabled) {
		AudioManager audio = activity.getSystemService(AudioManager.class);
		if (audio == null) return false;
		try {
			if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
				if (enabled) {
					AudioDeviceInfo speaker = null;
					for (AudioDeviceInfo device : audio.getAvailableCommunicationDevices()) {
						if (device.getType() == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER) {
							speaker = device;
							break;
						}
					}
					if (speaker == null || !audio.setCommunicationDevice(speaker)) return false;
				} else {
					audio.clearCommunicationDevice();
				}
			} else {
				audio.setSpeakerphoneOn(enabled);
			}
			speakerOverride = enabled;
			return true;
		} catch (RuntimeException ex) {
			return false;
		}
	}

	boolean stop() {
		if (view == null) return false;
		int id = generation;
		close();
		report(id, "error", "Call ended");
		return true;
	}

	private void failCapture() {
		int id = generation;
		close();
		report(id, "error", "Could not start background call audio");
	}

	private void close() {
		generation = 0;
		if (speakerOverride) {
			setSpeaker(false);
			speakerOverride = false;
		}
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
		if (serviceBound) {
			if (captureService != null) captureService.releaseCapture();
			activity.unbindService(captureConnection);
			serviceBound = false;
			captureService = null;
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
