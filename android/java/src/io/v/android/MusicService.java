package im.volt.android;

import android.app.Notification;
import android.app.Service;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.os.Build;
import android.os.IBinder;

// Keeps music playing while Volt is in the background and routes the media
// notification's buttons back to the player.
public final class MusicService extends Service {
	@Override
	public int onStartCommand(Intent intent, int flags, int startId) {
		Notification notification = MusicPlayer.currentNotification();
		if (notification == null) {
			stopSelf();
			return START_NOT_STICKY;
		}
		if (Build.VERSION.SDK_INT >= 29) {
			startForeground(VActivity.MUSIC_NOTIFICATION_ID, notification,
				ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK);
		} else {
			startForeground(VActivity.MUSIC_NOTIFICATION_ID, notification);
		}
		String action = intent != null ? intent.getAction() : null;
		if (action != null) MusicPlayer.dispatch(action);
		return START_NOT_STICKY;
	}

	@Override
	public void onTaskRemoved(Intent rootIntent) {
		MusicPlayer.dispatch(MusicPlayer.ACTION_STOP);
		stopSelf();
	}

	@Override
	public IBinder onBind(Intent intent) {
		return null;
	}
}
