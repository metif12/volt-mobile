// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

package im.volt.android;

import android.Manifest;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.pm.ServiceInfo;
import android.media.AudioAttributes;
import android.media.RingtoneManager;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.Message;
import android.os.Messenger;
import android.os.ParcelFileDescriptor;
import android.os.PowerManager;
import android.os.RemoteException;

import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;

// Sokol exits the activity process when its window is destroyed. This service
// owns the authenticated socket in a separate process and works without a window.
public final class ConnectionService extends Service {
	static final int CLIENT_STATE = 1;
	static final int FRAME = 2;
	static final int SEEN_CHAT = 3;
	static final int CALL_RING_STATE = 4;
	static final String CHANNEL_CALLS = "calls";
	static final String CALL_TAG = "incoming_call";
	static final int CALL_NOTIFICATION_ID = 1;
	private static final int INLINE_LIMIT = 32 * 1024;

	private static int nextGeneration;
	private static volatile ConnectionService instance;

	private final Handler handler = new Handler(Looper.getMainLooper());
	private final Messenger control = new Messenger(new Handler(Looper.getMainLooper(), new Handler.Callback() {
		@Override
		public boolean handleMessage(Message message) {
			return onClientMessage(message);
		}
	}));
	private Messenger client;
	private final IBinder.DeathRecipient clientDeath = new IBinder.DeathRecipient() {
		@Override
		public void binderDied() {
			handler.post(new Runnable() {
				public void run() {
					if (client != null && !client.getBinder().isBinderAlive()) detachClient();
				}
			});
		}
	};
	private boolean foreground;
	private volatile int viewing;
	private int generation;
	private boolean connected;
	private Ring ring;
	private PowerManager.WakeLock wakeLock;

	private static final class Ring {
		final byte[] frame;
		final String id;
		final String caller;
		final long expiresAt;
		Messenger deliveredTo;
		boolean shownInApp;
		boolean notified;

		Ring(byte[] frame, String id, String caller, long expiresAt) {
			this.frame = frame;
			this.id = id;
			this.caller = caller;
			this.expiresAt = expiresAt;
		}
	}

	private static File sessionFile(Context context) {
		return new File(context.getFilesDir(), "session.json");
	}

	static void start(Context context) {
		if (!sessionFile(context).isFile()) return;
		Intent intent = new Intent(context, ConnectionService.class);
		try {
			if (Build.VERSION.SDK_INT >= 26) {
				context.startForegroundService(intent);
			} else {
				context.startService(intent);
			}
		} catch (IllegalStateException | SecurityException e) {
			// A foreground activity can retry a start Android deferred.
		}
	}

	public static final class RestoreConnection extends BroadcastReceiver {
		@Override
		public void onReceive(Context context, Intent intent) {
			start(context);
		}
	}

	@Override
	public int onStartCommand(Intent intent, int flags, int startId) {
		if (generation != 0) {
			updateWakeLock();
			if (!startForegroundNotification()) {
				stopSelf();
				return START_NOT_STICKY;
			}
			return START_STICKY;
		}
		VActivity.appContext = getApplicationContext();
		VActivity.nativeInit();
		VActivity.createChannels(this);
		notifications().cancel(CALL_TAG, CALL_NOTIFICATION_ID);
		if (!startForegroundNotification()) {
			stopSelf();
			return START_NOT_STICKY;
		}
		generation = ++nextGeneration;
		instance = this;
		if (!VActivity.nativeStartConnection(sessionFile(this).getAbsolutePath(), generation)) {
			instance = null;
			generation = 0;
			stopSelf();
			return START_NOT_STICKY;
		}
		updateWakeLock();
		return START_STICKY;
	}

	// startForegroundNotification shows the connection notification. Every
	// startForegroundService call has to reach startForeground, even when the
	// service already runs, or Android stops the service for not going
	// foreground in time.
	private boolean startForegroundNotification() {
		try {
			Notification notification = connectionNotification();
			if (Build.VERSION.SDK_INT >= 34) {
				startForeground(VActivity.CONNECTION_NOTIFICATION_ID, notification,
					ServiceInfo.FOREGROUND_SERVICE_TYPE_REMOTE_MESSAGING);
			} else {
				startForeground(VActivity.CONNECTION_NOTIFICATION_ID, notification);
			}
			return true;
		} catch (RuntimeException e) {
			return false;
		}
	}

	private void updateWakeLock() {
		PowerManager power = getSystemService(PowerManager.class);
		// Users who exempt Volt from battery optimization allow its socket
		// and short presence heartbeats to run even with the screen off.
		if (instance == this && !foreground && power.isIgnoringBatteryOptimizations(getPackageName())) {
			if (wakeLock == null) {
				wakeLock = power.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Volt:Connection");
				wakeLock.acquire();
			}
		} else {
			releaseWakeLock();
		}
	}

	private void releaseWakeLock() {
		if (wakeLock != null) {
			try {
				wakeLock.release();
			} catch (RuntimeException e) {
				// Already released, for example by a failed acquire.
			}
			wakeLock = null;
		}
	}

	@Override
	public IBinder onBind(Intent intent) {
		return control.getBinder();
	}

	@Override
	public boolean onUnbind(Intent intent) {
		detachClient();
		return false;
	}

	@Override
	public void onDestroy() {
		instance = null;
		releaseWakeLock();
		VActivity.nativeStopConnection();
		clearRing();
		detachClient();
		VActivity.clearMessageNotificationHistory();
		stopForeground(STOP_FOREGROUND_REMOVE);
		super.onDestroy();
	}

	static boolean isRunning(int generation) {
		ConnectionService service = instance;
		return service != null && service.generation == generation;
	}

	static int currentViewing() {
		ConnectionService service = instance;
		return service == null ? 0 : service.viewing;
	}

	static void deliver(final int generation, final byte[] frame, final String id, final String caller,
			final int kind, final long expiresAt) {
		final ConnectionService service = instance;
		if (service != null) {
			service.handler.post(new Runnable() {
				public void run() {
					if (instance == service && service.generation == generation) {
						service.onFrame(frame, id, caller, kind, expiresAt);
					}
				}
			});
		}
	}

	private void onFrame(byte[] frame, String id, String caller, int kind, long expiresAt) {
		if (frame.length == 0) connected = true;
		if (kind == 1) { // ring
			long now = System.currentTimeMillis();
			if (ring != null && ring.expiresAt <= now) clearRing();
			if (expiresAt <= now) return;
			if (ring != null) {
				if (foreground && !ring.id.equals(id)) sendFrame(frame);
				return;
			}
			final Ring incoming = new Ring(frame, id, caller, expiresAt);
			ring = incoming;
			handler.postDelayed(new Runnable() {
				public void run() {
					if (ring == incoming) clearRing();
				}
			}, expiresAt - now);
			updateRing();
			return;
		}
		if (kind == 2 && ring != null && ring.id.equals(id)) clearRing();
		sendFrame(frame);
	}

	private boolean onClientMessage(Message message) {
		switch (message.what) {
			case CLIENT_STATE:
				if (message.replyTo == null) return true;
				if (!message.replyTo.equals(client)) {
					detachClient();
					client = message.replyTo;
					try {
						client.getBinder().linkToDeath(clientDeath, 0);
					} catch (RemoteException e) {
						client = null;
						return true;
					}
					if (connected) sendFrame(new byte[0]);
				}
				foreground = client != null && message.arg1 != 0;
				viewing = foreground ? message.arg2 : 0;
				updateWakeLock();
				updateRing();
				return true;
			case SEEN_CHAT:
				VActivity.cancelChatNotification(message.arg1);
				return true;
			case CALL_RING_STATE:
				if (ring != null && ring.id.equals(message.getData().getString("call"))) {
					if (message.arg1 != 0) {
						ring.shownInApp = true;
						updateRing();
					} else {
						clearRing();
					}
				}
				return true;
			default:
				return false;
		}
	}

	private void detachClient() {
		if (client != null && client.getBinder().isBinderAlive()) {
			client.getBinder().unlinkToDeath(clientDeath, 0);
		}
		client = null;
		foreground = false;
		viewing = 0;
		updateWakeLock();
		updateRing();
	}

	private boolean sendFrame(byte[] frame) {
		if (client == null) return false;
		Message message = Message.obtain(null, FRAME);
		Bundle data = new Bundle();
		ParcelFileDescriptor file = null;
		try {
			// A full-size Volt message can exceed Android's Binder buffer.
			if (frame.length > INLINE_LIMIT) {
				File temp = File.createTempFile("live-", ".frame", getCacheDir());
				try {
					try (FileOutputStream out = new FileOutputStream(temp)) {
						out.write(frame);
					}
					file = ParcelFileDescriptor.open(temp, ParcelFileDescriptor.MODE_READ_ONLY);
				} finally {
					temp.delete();
				}
				data.putParcelable("file", file);
			} else {
				data.putByteArray("frame", frame);
			}
			message.setData(data);
			client.send(message);
			return true;
		} catch (RemoteException e) {
			detachClient();
		} catch (IOException e) {
			android.util.Log.w("Volt", "Could not forward live message", e);
		} finally {
			if (file != null) {
				try { file.close(); } catch (IOException ignored) {}
			}
		}
		return false;
	}

	private NotificationManager notifications() {
		return getSystemService(NotificationManager.class);
	}

	private void updateRing() {
		Ring incoming = ring;
		if (incoming == null) return;
		long remaining = incoming.expiresAt - System.currentTimeMillis();
		if (remaining <= 0) {
			clearRing();
			return;
		}
		if (foreground && client != null) {
			if (incoming.deliveredTo == null || !incoming.deliveredTo.equals(client)) {
				Messenger target = client;
				if (!sendFrame(incoming.frame)) return;
				incoming.deliveredTo = target;
			}
			// The activity can decline a new call while it is already busy.
			if (!incoming.shownInApp) return;
		}
		if (incoming.notified || (Build.VERSION.SDK_INT >= 33
				&& checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED)) {
			return;
		}
		Intent open = new Intent(this, VActivity.class)
			.setAction("im.volt.android.OPEN_CALL." + incoming.id)
			.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
		PendingIntent tap = PendingIntent.getActivity(this, 0, open,
			PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
		Context strings = VoltLanguage.resources(this);
		Notification.Builder builder = VActivity.builder(this, CHANNEL_CALLS)
			.setSmallIcon(R.drawable.ic_notification)
			.setContentTitle(strings.getText(R.string.incoming_call))
			.setContentText(incoming.caller)
			.setCategory(Notification.CATEGORY_CALL)
			.setVisibility(Notification.VISIBILITY_PRIVATE)
			.setPriority(Notification.PRIORITY_HIGH)
			.setContentIntent(tap)
			.addAction(new Notification.Action.Builder(null, strings.getText(R.string.open_call), tap).build());
		if (Build.VERSION.SDK_INT >= 26) {
			builder.setTimeoutAfter(remaining);
		} else {
			builder.setSound(RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE));
			builder.setDefaults(Notification.DEFAULT_VIBRATE);
		}
		try {
			Notification notification = builder.build();
			notification.flags |= Notification.FLAG_INSISTENT;
			notifications().notify(CALL_TAG, CALL_NOTIFICATION_ID, notification);
			incoming.notified = true;
		} catch (RuntimeException e) {
			// Without notification permission the call still rings in the app.
		}
	}

	private void clearRing() {
		if (ring == null) return;
		ring = null;
		notifications().cancel(CALL_TAG, CALL_NOTIFICATION_ID);
	}

	private Notification connectionNotification() {
		return VActivity.builder(this, VActivity.CHANNEL_CONNECTION)
			.setSmallIcon(R.drawable.ic_notification)
			.setContentTitle("Volt")
			.setContentText(VoltLanguage.resources(this).getText(R.string.connection_active))
			.setOngoing(true)
			.setOnlyAlertOnce(true)
			.setShowWhen(false)
			.setPriority(Notification.PRIORITY_MIN)
			.setContentIntent(VActivity.openIntent(this, 0, 0))
			.build();
	}

	static void createCallChannel(NotificationManager manager, CharSequence name) {
		NotificationChannel calls = new NotificationChannel(CHANNEL_CALLS, name,
			NotificationManager.IMPORTANCE_HIGH);
		calls.setSound(RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE),
			new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE).build());
		calls.enableVibration(true);
		manager.createNotificationChannel(calls);
	}
}
