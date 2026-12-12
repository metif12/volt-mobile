// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

package im.volt.android;

import android.Manifest;
import android.content.pm.PackageManager;
import android.media.AudioAttributes;
import android.media.AudioFormat;
import android.media.AudioRecord;
import android.media.MediaPlayer;
import android.media.MediaRecorder;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

final class VoiceMessageAudio {
	static final int MIC_PERMISSION = 4;
	private static final int RATE = 16000;
	private static final int AUDIO_BYTES = 120 * RATE * 2;
	private static final int HEADER_BYTES = 44;
	private static final int OPENING = 1, RECORDING = 2, READY = 3;
	private static final int FAILED = -1, DENIED = -2, TOO_SHORT = -3;

	private final VActivity activity;
	private final ExecutorService worker = Executors.newSingleThreadExecutor();
	private Capture capture;
	private MediaPlayer player;

	VoiceMessageAudio(VActivity activity) {
		this.activity = activity;
	}

	int command(int id, String action, String path) {
		switch (action) {
			case "start":
				close();
				capture = new Capture(id, new File(path));
				if (hasPermission()) start(capture);
				else activity.requestPermissions(new String[] {Manifest.permission.RECORD_AUDIO}, MIC_PERMISSION);
				break;
			case "finish":
				if (capture != null && capture.id == id) capture.stop = true;
				break;
			case "cancel":
				if (capture != null && capture.id == id) cancel();
				break;
			case "take":
				if (capture != null && capture.id == id && capture.status == READY) capture = null;
				break;
			case "status":
				return capture != null && capture.id == id ? capture.status : 0;
			case "play":
				return play(path) ? 1 : 0;
			case "playing":
				return player != null && player.isPlaying() ? 1 : 0;
			case "stop_playing":
				stopPlaying();
				break;
		}
		return 0;
	}

	private boolean hasPermission() {
		return activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED;
	}

	void permissionResult() {
		if (capture == null || capture.status != OPENING || capture.started) return;
		if (hasPermission()) start(capture);
		else capture.status = DENIED;
	}

	private void start(final Capture take) {
		take.started = true;
		worker.execute(new Runnable() {
			@Override
			public void run() {
				final int status = record(take);
				activity.runOnUiThread(new Runnable() {
					@Override
					public void run() {
						if (capture == take) take.status = status;
						else take.file.delete();
					}
				});
			}
		});
	}

	private static int record(Capture take) {
		AudioRecord recorder = null;
		try {
			if (take.stop) return FAILED;
			int minimum = AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT);
			if (minimum <= 0) return FAILED;
			recorder = new AudioRecord(MediaRecorder.AudioSource.MIC, RATE, AudioFormat.CHANNEL_IN_MONO,
				AudioFormat.ENCODING_PCM_16BIT, Math.max(minimum, 1280));
			if (recorder.getState() != AudioRecord.STATE_INITIALIZED) return FAILED;
			recorder.startRecording();
			if (recorder.getRecordingState() != AudioRecord.RECORDSTATE_RECORDING) return FAILED;
			take.status = RECORDING;
			byte[] wav = new byte[HEADER_BYTES + AUDIO_BYTES];
			int end = HEADER_BYTES;
			while (!take.stop && end < wav.length) {
				int read = recorder.read(wav, end, Math.min(640, wav.length - end));
				if (read <= 0) return FAILED;
				end += read;
			}
			recorder.stop();
			if (take.cancelled) return FAILED;
			int size = end - HEADER_BYTES;
			if (size < RATE / 2) return TOO_SHORT;
			ByteBuffer header = ByteBuffer.wrap(wav).order(ByteOrder.LITTLE_ENDIAN);
			header.putInt(0x46464952).putInt(end - 8).putInt(0x45564157); // RIFF, WAVE
			header.putInt(0x20746d66).putInt(16).putShort((short) 1).putShort((short) 1);
			header.putInt(RATE).putInt(RATE * 2).putShort((short) 2).putShort((short) 16);
			header.putInt(0x61746164).putInt(size); // data
			try (FileOutputStream out = new FileOutputStream(take.file)) {
				out.write(wav, 0, end);
			}
			return READY;
		} catch (IOException | RuntimeException exception) {
			return FAILED;
		} finally {
			if (recorder != null) recorder.release();
		}
	}

	private void cancel() {
		if (capture == null) return;
		capture.cancelled = true;
		capture.stop = true;
		capture.file.delete();
		capture = null;
	}

	private boolean play(String path) {
		stopPlaying();
		MediaPlayer next = new MediaPlayer();
		try {
			next.setAudioAttributes(new AudioAttributes.Builder()
				.setUsage(AudioAttributes.USAGE_MEDIA)
				.setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
				.build());
			next.setDataSource(path);
			next.setOnCompletionListener(new MediaPlayer.OnCompletionListener() {
				@Override
				public void onCompletion(MediaPlayer done) {
					if (player == done) stopPlaying();
				}
			});
			next.setOnErrorListener(new MediaPlayer.OnErrorListener() {
				@Override
				public boolean onError(MediaPlayer failed, int what, int extra) {
					if (player == failed) stopPlaying();
					return true;
				}
			});
			next.prepare();
			next.start();
			player = next;
			return true;
		} catch (IOException | RuntimeException exception) {
			next.release();
			return false;
		}
	}

	private void stopPlaying() {
		if (player == null) return;
		player.release();
		player = null;
	}

	void close() {
		cancel();
		stopPlaying();
	}

	void destroy() {
		close();
		worker.shutdown();
	}

	private static final class Capture {
		final int id;
		final File file;
		boolean started;
		volatile int status = OPENING;
		volatile boolean stop;
		volatile boolean cancelled;

		Capture(int id, File file) {
			this.id = id;
			this.file = file;
		}
	}
}
