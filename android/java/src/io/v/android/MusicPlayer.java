package im.volt.android;

import android.app.Activity;
import android.content.Intent;
import android.database.Cursor;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.media.AudioAttributes;
import android.media.AudioFocusRequest;
import android.media.AudioManager;
import android.media.MediaMetadataRetriever;
import android.media.MediaPlayer;
import android.net.Uri;
import android.os.Build;
import android.provider.OpenableColumns;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import org.json.JSONObject;

final class MusicPlayer {
	static final int PICK_MUSIC = 43;
	private static final int LIMIT = 20 * 1024 * 1024;
	private static final AudioAttributes ATTRIBUTES = new AudioAttributes.Builder()
		.setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build();

	private final VActivity activity;
	private MediaPlayer player;
	private final AudioManager.OnAudioFocusChangeListener focusListener = new AudioManager.OnAudioFocusChangeListener() {
		@Override
		public void onAudioFocusChange(int change) {
			if (change < 0 && player != null && player.isPlaying()) player.pause();
		}
	};
	private AudioFocusRequest focusRequest;
	private String pickPath;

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

	int command(String action, String path, int position) {
		if ("play".equals(action)) {
			stop();
			if (!focus()) return 0;
			player = new MediaPlayer();
			try {
				player.setAudioAttributes(ATTRIBUTES);
				player.setDataSource(path);
				player.setOnCompletionListener(new MediaPlayer.OnCompletionListener() {
					@Override
					public void onCompletion(MediaPlayer done) {
						if (player == done) stop();
					}
				});
				player.setOnErrorListener(new MediaPlayer.OnErrorListener() {
					@Override
					public boolean onError(MediaPlayer failed, int what, int extra) {
						if (player == failed) stop();
						return true;
					}
				});
				player.prepare();
				player.start();
				return 1;
			} catch (IOException | RuntimeException error) {
				stop();
				return 0;
			}
		}
		if (player == null) return 0;
		switch (action) {
			case "state": return player.isPlaying() ? 2 : 1;
			case "position": return player.getCurrentPosition();
			case "seek": player.seekTo(position); break;
			case "pause": player.pause(); abandonFocus(); break;
			case "resume":
				if (!focus()) break;
				player.start();
				return 1;
			case "stop": stop(); break;
		}
		return 0;
	}

	private void abandonFocus() {
		AudioManager audio = activity.getSystemService(AudioManager.class);
		if (Build.VERSION.SDK_INT >= 26) {
			if (focusRequest != null) audio.abandonAudioFocusRequest(focusRequest);
		} else {
			audio.abandonAudioFocus(focusListener);
		}
	}

	void stop() {
		if (player == null) return;
		player.release();
		player = null;
		abandonFocus();
	}
}
