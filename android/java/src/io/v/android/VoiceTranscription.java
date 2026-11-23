package im.volt.android;

import android.content.res.AssetManager;
import android.util.Log;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

final class VoiceTranscription {
	private final VActivity activity;
	private final ExecutorService worker = Executors.newSingleThreadExecutor();
	private Job job;

	VoiceTranscription(VActivity activity) {
		this.activity = activity;
	}

	void start(int id, final String recording) {
		clear();
		final Job next = new Job(id);
		job = next;
		worker.execute(new Runnable() {
			@Override
			public void run() {
				if (next.cancelled) return;
				final byte[] text = recognize(next, recording);
				activity.runOnUiThread(new Runnable() {
					@Override
					public void run() {
						complete(next, text);
					}
				});
			}
		});
	}

	private byte[] recognize(Job job, String recording) {
		try {
			System.loadLibrary("volt_transcription");
			return job.transcribe(activity.getAssets(), recording);
		} catch (RuntimeException | LinkageError exception) {
			Log.w("VoltTranscription", "Could not run transcription", exception);
			return null;
		}
	}

	void cancel(int id) {
		if (job != null && job.id == id) clear();
	}

	void interrupt() {
		if (job != null) complete(job, null);
	}

	void destroy() {
		interrupt();
		worker.shutdownNow();
	}

	private void clear() {
		if (job != null) job.cancelled = true;
		job = null;
	}

	private void complete(Job completed, byte[] text) {
		if (job != completed) return;
		clear();
		VActivity.nativeOnVoiceEvent(completed.id, text == null ? "transcript_failed" : "transcript_ready",
			text == null ? new byte[0] : text);
	}

	private static final class Job {
		final int id;
		volatile boolean cancelled; // Read by the native decoder's abort callback.

		Job(int id) {
			this.id = id;
		}

		native byte[] transcribe(AssetManager assets, String recording);
	}
}
