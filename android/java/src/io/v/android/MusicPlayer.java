package im.volt.android;

import android.app.Activity;
import android.app.Notification;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;
import android.database.Cursor;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.drawable.Icon;
import android.media.AudioAttributes;
import android.media.AudioFocusRequest;
import android.media.AudioManager;
import android.media.MediaMetadataRetriever;
import android.media.MediaMetadata;
import android.media.MediaPlayer;
import android.media.session.MediaSession;
import android.media.session.PlaybackState;
import android.net.Uri;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.provider.OpenableColumns;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;
import org.json.JSONObject;

final class MusicPlayer {
	static final int PICK_MUSIC = 43;
	static final int REPEAT_ALL = 1;
	static final int REPEAT_ONE = 2;
	static final String ACTION_TOGGLE = "im.volt.android.music.TOGGLE";
	static final String ACTION_PLAY = "im.volt.android.music.PLAY";
	static final String ACTION_PAUSE = "im.volt.android.music.PAUSE";
	static final String ACTION_NEXT = "im.volt.android.music.NEXT";
	static final String ACTION_PREVIOUS = "im.volt.android.music.PREVIOUS";
	static final String ACTION_STOP = "im.volt.android.music.STOP";
	private static final int LIMIT = 20 * 1024 * 1024;
	private static final AudioAttributes ATTRIBUTES = new AudioAttributes.Builder()
		.setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build();

	private final VActivity activity;
	private MediaPlayer player;
	private final AudioManager.OnAudioFocusChangeListener focusListener = new AudioManager.OnAudioFocusChangeListener() {
		@Override
		public void onAudioFocusChange(int change) {
			synchronized (MusicPlayer.this) {
				if (change < 0 && player != null && player.isPlaying()) {
					player.pause();
					refreshControls();
				}
			}
		}
	};
	private AudioFocusRequest focusRequest;
	private String pickPath;
	private final List<String[]> queue = new ArrayList<>();
	private int index = -1;
	private int mode;
	private String current;
	private MediaSession session;
	private volatile Notification notification;
	private boolean serviceStarted;
	private String coverPath;
	private Bitmap cover;
	private static final Handler mainHandler = new Handler(Looper.getMainLooper());
	private static volatile MusicPlayer active;

	MusicPlayer(VActivity activity) {
		this.activity = activity;
	}

	boolean pick(String path) {
		if (pickPath != null) return false;
		Intent intent = new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
			.setType("audio/*");
		try {
			activity.startActivityForResult(intent, PICK_MUSIC);
			pickPath = path;
			return true;
		} catch (RuntimeException exception) {
			return false;
		}
	}

	void picked(int result, Intent data) {
		final String path = pickPath;
		pickPath = null;
		if (path == null) return;
		final Uri uri = data != null ? data.getData() : null;
		if (result != Activity.RESULT_OK || uri == null) {
			finishPick(path, result == Activity.RESULT_OK ? "error" : "cancelled");
			return;
		}
		new Thread(new Runnable() {
			@Override
			public void run() {
				copyPick(uri, path);
			}
		}, "Volt MP3 import").start();
	}

	private void copyPick(Uri uri, String path) {
		String name = "Track.mp3";
		try (Cursor cursor = activity.getContentResolver().query(uri,
				new String[] {OpenableColumns.DISPLAY_NAME}, null, null, null)) {
			if (cursor != null && cursor.moveToFirst() && cursor.getString(0) != null) {
				name = cursor.getString(0);
			}
		} catch (RuntimeException ignored) {
			// Some document providers do not supply a display name.
		}
		String outcome = "error";
		try (InputStream in = activity.getContentResolver().openInputStream(uri);
				FileOutputStream out = new FileOutputStream(path)) {
			byte[] buffer = new byte[64 * 1024];
			int total = 0;
			if (in == null) throw new IOException("Missing audio");
			for (int read; (read = in.read(buffer)) != -1;) {
				total += read;
				if (total > LIMIT) {
					outcome = "too-large";
					break;
				}
				out.write(buffer, 0, read);
			}
			if (total > 0 && total <= LIMIT) outcome = "name:" + name;
		} catch (IOException | RuntimeException ignored) {
			outcome = "error";
		}
		finishPick(path, outcome);
	}

	private static void finishPick(String path, String result) {
		try (FileOutputStream out = new FileOutputStream(path + ".result-tmp")) {
			out.write(result.getBytes(StandardCharsets.UTF_8));
		} catch (IOException ignored) {
			return;
		}
		new File(path + ".result-tmp").renameTo(new File(path + ".result"));
	}

	static boolean describe(String path) {
		MediaMetadataRetriever reader = new MediaMetadataRetriever();
		try {
			reader.setDataSource(path);
			String mime = reader.extractMetadata(MediaMetadataRetriever.METADATA_KEY_MIMETYPE);
			if (!"audio/mpeg".equals(mime) && !"audio/mp3".equals(mime)) return false;
			long duration = Long.parseLong(reader.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION));
			if (duration <= 0 || duration > Integer.MAX_VALUE) return false;
			JSONObject tags = new JSONObject()
				.put("title", reader.extractMetadata(MediaMetadataRetriever.METADATA_KEY_TITLE))
				.put("artist", reader.extractMetadata(MediaMetadataRetriever.METADATA_KEY_ARTIST))
				.put("duration_ms", duration);
			saveCover(path, reader.getEmbeddedPicture());
			try (FileOutputStream out = new FileOutputStream(path + ".tags")) {
				out.write(tags.toString().getBytes(StandardCharsets.UTF_8));
			}
			return true;
		} catch (Exception exception) {
			return false;
		} finally {
			try { reader.release(); } catch (IOException ignored) {}
		}
	}

	private static void saveCover(String path, byte[] data) {
		if (data == null) return;
		BitmapFactory.Options options = new BitmapFactory.Options();
		options.inJustDecodeBounds = true;
		BitmapFactory.decodeByteArray(data, 0, data.length, options);
		int longest = Math.max(options.outWidth, options.outHeight);
		if (longest <= 0) return;
		options.inSampleSize = 1;
		while (longest / options.inSampleSize > 320) options.inSampleSize *= 2;
		options.inJustDecodeBounds = false;
		Bitmap cover = BitmapFactory.decodeByteArray(data, 0, data.length, options);
		if (cover == null) return;
		try (FileOutputStream out = new FileOutputStream(path + ".jpg")) {
			cover.compress(Bitmap.CompressFormat.JPEG, 75, out);
		} catch (IOException ignored) {
			new File(path + ".jpg").delete();
		} finally {
			cover.recycle();
		}
	}

	private boolean focus() {
		AudioManager audio = activity.getSystemService(AudioManager.class);
		if (Build.VERSION.SDK_INT >= 26) {
			if (focusRequest == null) {
				focusRequest = new AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
					.setAudioAttributes(ATTRIBUTES).setOnAudioFocusChangeListener(focusListener).build();
			}
			return audio.requestAudioFocus(focusRequest) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED;
		}
		return audio.requestAudioFocus(focusListener, AudioManager.STREAM_MUSIC, AudioManager.AUDIOFOCUS_GAIN)
			== AudioManager.AUDIOFOCUS_REQUEST_GRANTED;
	}

	synchronized int command(String action, String path, int position) {
		switch (action) {
			case "queue":
				queue.clear();
				for (String line : path.split("\n")) {
					String[] fields = line.split("\t", -1);
					if (fields.length == 3 && !fields[0].isEmpty()) queue.add(fields);
				}
				mode = position;
				index = indexOf(current);
				refreshControls();
				return queue.size();
			case "mode":
				mode = position;
				return 1;
			case "play":
				index = indexOf(path);
				return start(path) ? 1 : 0;
		}
		if (player == null) return action.equals("index") ? -1 : 0;
		switch (action) {
			case "state": return player.isPlaying() ? 2 : 1;
			case "position": return player.getCurrentPosition();
			case "index": return index;
			case "seek": player.seekTo(position); break;
			case "pause": pause(); break;
			case "resume": return resume() ? 1 : 0;
			case "next": return skip(1) ? 1 : 0;
			case "previous": return skip(-1) ? 1 : 0;
			case "stop": stop(); break;
		}
		refreshControls();
		return 0;
	}

	// Media controls from the notification, lock screen and headset arrive on
	// the main thread.
	synchronized void control(String action) {
		if (player == null) return;
		switch (action) {
			case ACTION_TOGGLE:
				if (player.isPlaying()) pause(); else resume();
				break;
			case ACTION_PLAY: resume(); break;
			case ACTION_PAUSE: pause(); break;
			case ACTION_NEXT: skip(1); break;
			case ACTION_PREVIOUS: skip(-1); break;
			case ACTION_STOP: stop(); return;
		}
		refreshControls();
	}

	synchronized void seekTo(long position) {
		if (player == null) return;
		player.seekTo((int) position);
		refreshControls();
	}

	private int indexOf(String path) {
		if (path == null) return -1;
		for (int i = 0; i < queue.size(); i++) {
			if (queue.get(i)[0].equals(path)) return i;
		}
		return -1;
	}

	private boolean start(String path) {
		release();
		if (!focus()) {
			stop();
			return false;
		}
		player = new MediaPlayer();
		try {
			player.setAudioAttributes(ATTRIBUTES);
			player.setDataSource(path);
			player.setOnCompletionListener(new MediaPlayer.OnCompletionListener() {
				@Override
				public void onCompletion(MediaPlayer done) {
					finished(done);
				}
			});
			player.setOnErrorListener(new MediaPlayer.OnErrorListener() {
				@Override
				public boolean onError(MediaPlayer failed, int what, int extra) {
					synchronized (MusicPlayer.this) {
						if (player == failed) stop();
					}
					return true;
				}
			});
			player.prepare();
			player.start();
			current = path;
			active = this;
			refreshControls();
			return true;
		} catch (IOException | RuntimeException error) {
			stop();
			return false;
		}
	}

	private synchronized void finished(MediaPlayer done) {
		if (player != done) return;
		if (mode == REPEAT_ONE) {
			player.seekTo(0);
			player.start();
			refreshControls();
			return;
		}
		int next = index + 1;
		if (index < 0 || next >= queue.size()) {
			if (mode != REPEAT_ALL || queue.isEmpty()) {
				stop();
				return;
			}
			next = 0;
		}
		index = next;
		start(queue.get(next)[0]);
	}

	private boolean skip(int delta) {
		if (player == null) return false;
		if (delta < 0 && player.getCurrentPosition() > 3000 || queue.size() < 2 || index < 0) {
			player.seekTo(0);
			if (!player.isPlaying()) resume();
			refreshControls();
			return true;
		}
		index = (index + delta + queue.size()) % queue.size();
		return start(queue.get(index)[0]);
	}

	private void pause() {
		if (player == null) return;
		player.pause();
		abandonFocus();
		refreshControls();
	}

	private boolean resume() {
		if (player == null || !focus()) return false;
		player.start();
		refreshControls();
		return true;
	}

	private void abandonFocus() {
		AudioManager audio = activity.getSystemService(AudioManager.class);
		if (Build.VERSION.SDK_INT >= 26) {
			if (focusRequest != null) audio.abandonAudioFocusRequest(focusRequest);
		} else {
			audio.abandonAudioFocus(focusListener);
		}
	}

	private void release() {
		if (player == null) return;
		player.release();
		player = null;
	}

	synchronized void stop() {
		boolean had = player != null;
		release();
		current = null;
		index = -1;
		if (had) abandonFocus();
		refreshControls();
	}

	// Rebuilds the media session and notification on the main thread from the
	// current playback state.
	private void refreshControls() {
		mainHandler.removeCallbacks(refresher);
		mainHandler.post(refresher);
	}

	private final Runnable refresher = new Runnable() {
		@Override
		public void run() {
			publishControls();
		}
	};

	private synchronized void publishControls() {
		NotificationManager manager = activity.getSystemService(NotificationManager.class);
		if (player == null) {
			if (session != null) {
				session.setActive(false);
				session.release();
				session = null;
			}
			if (serviceStarted) {
				serviceStarted = false;
				activity.stopService(new Intent(activity, MusicService.class));
			}
			manager.cancel(VActivity.MUSIC_NOTIFICATION_ID);
			if (active == this) active = null;
			return;
		}
		if (session == null) {
			session = new MediaSession(activity, "Volt music");
			session.setCallback(new MediaSession.Callback() {
				@Override public void onPlay() { control(ACTION_PLAY); }
				@Override public void onPause() { control(ACTION_PAUSE); }
				@Override public void onSkipToNext() { control(ACTION_NEXT); }
				@Override public void onSkipToPrevious() { control(ACTION_PREVIOUS); }
				@Override public void onStop() { control(ACTION_STOP); }
				@Override public void onSeekTo(long position) { seekTo(position); }
			});
			session.setSessionActivity(VActivity.openIntent(activity, 0, 0));
		}
		String[] track = index >= 0 && index < queue.size() ? queue.get(index) : null;
		String title = track != null && !track[1].isEmpty() ? track[1] : new File(current).getName();
		String artist = track != null ? track[2] : "";
		if (!current.equals(coverPath)) {
			coverPath = current;
			cover = BitmapFactory.decodeFile(current + ".jpg");
		}
		MediaMetadata.Builder metadata = new MediaMetadata.Builder()
			.putString(MediaMetadata.METADATA_KEY_TITLE, title)
			.putString(MediaMetadata.METADATA_KEY_ARTIST, artist)
			.putLong(MediaMetadata.METADATA_KEY_DURATION, player.getDuration());
		if (cover != null) metadata.putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, cover);
		session.setMetadata(metadata.build());
		boolean playing = player.isPlaying();
		session.setPlaybackState(new PlaybackState.Builder()
			.setActions(PlaybackState.ACTION_PLAY | PlaybackState.ACTION_PAUSE | PlaybackState.ACTION_PLAY_PAUSE
				| PlaybackState.ACTION_SKIP_TO_NEXT | PlaybackState.ACTION_SKIP_TO_PREVIOUS
				| PlaybackState.ACTION_STOP | PlaybackState.ACTION_SEEK_TO)
			.setState(playing ? PlaybackState.STATE_PLAYING : PlaybackState.STATE_PAUSED,
				player.getCurrentPosition(), playing ? 1f : 0f)
			.build());
		session.setActive(true);

		Context strings = VoltLanguage.resources(activity);
		Notification.Builder builder = VActivity.builder(activity, VActivity.CHANNEL_MUSIC)
			.setSmallIcon(R.drawable.ic_notification)
			.setContentTitle(title)
			.setContentText(artist)
			.setLargeIcon(cover)
			.setContentIntent(VActivity.openIntent(activity, 0, 0))
			.setDeleteIntent(controlIntent(ACTION_STOP))
			.setVisibility(Notification.VISIBILITY_PUBLIC)
			.setShowWhen(false)
			.setOngoing(playing)
			.addAction(action(R.drawable.volt_previous, strings.getString(R.string.music_previous), ACTION_PREVIOUS))
			.addAction(playing
				? action(R.drawable.volt_pause, strings.getString(R.string.music_pause), ACTION_TOGGLE)
				: action(R.drawable.volt_play, strings.getString(R.string.music_play), ACTION_TOGGLE))
			.addAction(action(R.drawable.volt_next, strings.getString(R.string.music_next), ACTION_NEXT))
			.addAction(action(R.drawable.volt_close, strings.getString(R.string.music_close), ACTION_STOP))
			.setStyle(new Notification.MediaStyle().setMediaSession(session.getSessionToken())
				.setShowActionsInCompactView(0, 1, 2));
		notification = builder.build();
		if (!serviceStarted) {
			serviceStarted = true;
			try {
				activity.startService(new Intent(activity, MusicService.class));
			} catch (RuntimeException exception) {
				serviceStarted = false;
			}
		}
		manager.notify(VActivity.MUSIC_NOTIFICATION_ID, notification);
	}

	private Notification.Action action(int icon, String title, String control) {
		return new Notification.Action.Builder(Icon.createWithResource(activity, icon), title,
			controlIntent(control)).build();
	}

	private PendingIntent controlIntent(String control) {
		Intent intent = new Intent(activity, MusicService.class).setAction(control);
		return PendingIntent.getService(activity, control.hashCode(), intent,
			PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
	}

	static Notification currentNotification() {
		MusicPlayer player = active;
		return player != null ? player.notification : null;
	}

	static void dispatch(String action) {
		MusicPlayer player = active;
		if (player != null) player.control(action);
	}
}
