// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

package im.volt.android;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.os.Binder;
import android.os.Build;
import android.os.IBinder;
import android.os.PowerManager;
import android.util.Log;

// Same process as the call WebView. The call's binding owns the service lifetime.
public final class VoiceCallService extends Service {
	private static final String CHANNEL = "ongoing_call";
	private static final int NOTIFICATION_ID = 2;
	private final CallBinder binder = new CallBinder();
	private PowerManager.WakeLock wakeLock;
	private boolean withCamera;

	final class CallBinder extends Binder {
		boolean keepCaptureRunning(boolean camera) {
			return VoiceCallService.this.keepCaptureRunning(camera);
		}

		void releaseCapture() {
			VoiceCallService.this.releaseCapture();
		}
	}

	static void createChannel(NotificationManager manager, CharSequence label) {
		if (Build.VERSION.SDK_INT < 26) return;
		NotificationChannel channel = new NotificationChannel(CHANNEL, label, NotificationManager.IMPORTANCE_LOW);
		channel.setShowBadge(false);
		manager.createNotificationChannel(channel);
	}

	@Override
	public IBinder onBind(Intent intent) {
		return binder;
	}

	private boolean keepCaptureRunning(boolean camera) {
		if (wakeLock != null && (!camera || withCamera)) return true;
		Context strings = VoltLanguage.resources(this);
		Notification notification = VActivity.builder(this, CHANNEL)
			.setSmallIcon(R.drawable.volt_call)
			.setContentTitle(strings.getText(R.string.ongoing_call))
			.setContentIntent(VActivity.openIntent(this, 0, 0))
			.setCategory(Notification.CATEGORY_CALL)
			.setPriority(Notification.PRIORITY_LOW)
			.setOngoing(true)
			.setOnlyAlertOnce(true)
			.build();
		try {
			if (Build.VERSION.SDK_INT >= 30) {
				int types = ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE;
				if (camera) types |= ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA;
				startForeground(NOTIFICATION_ID, notification, types);
			} else {
				startForeground(NOTIFICATION_ID, notification);
			}
		} catch (IllegalStateException | SecurityException e) {
			Log.w("Volt", "Could not start foreground call service", e);
			return false;
		}
		withCamera = camera;
		if (wakeLock == null) {
			PowerManager power = getSystemService(PowerManager.class);
			wakeLock = power.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Volt:Call");
			wakeLock.acquire();
		}
		return true;
	}

	@Override
	public void onDestroy() {
		releaseCapture();
		super.onDestroy();
	}

	private void releaseCapture() {
		if (wakeLock == null) return;
		wakeLock.release();
		wakeLock = null;
		withCamera = false;
		stopForeground(STOP_FOREGROUND_REMOVE);
	}
}
