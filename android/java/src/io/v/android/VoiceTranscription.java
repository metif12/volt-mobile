// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

package im.volt.android;

import android.util.Log;
import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

final class VoiceTranscription {
	private final VActivity activity;
	private final ExecutorService worker = Executors.newSingleThreadExecutor();
	private Job job;

	VoiceTranscription(VActivity activity) {
		this.activity = activity;
	}

	void start(int id, String recording) {
		clear();
		Job next = new Job(id, recording, VoiceModelDownload.model(activity));
		job = next;
		if (!VoiceModelDownload.canRunMedium(activity)) {
			emit(next, "transcript_unsupported", "");
		} else if (VoiceModelDownload.available(next.model)) {
			run(next);
		} else {
			offerModel(next, false);
		}
	}

	void downloadModel(int id) {
		if (job == null || job.id != id || !job.awaitingModel) return;
		job.awaitingModel = false;
		run(job);
	}

	private void offerModel(Job next, boolean failed) {
		next.awaitingModel = true;
		emit(next, failed ? "transcript_model_failed" : "transcript_model_offer", "");
	}

	private void run(final Job next) {
		worker.execute(new Runnable() {
			@Override
			public void run() {
				if (next.cancelled) return;
				if (!VoiceModelDownload.available(next.model)) {
					try {
						VoiceModelDownload.download(activity, next.model, new VoiceModelDownload.Transfer() {
							@Override public boolean cancelled() {
								return next.cancelled;
							}

							@Override public void progress(int percent) {
								postEvent(next, "transcript_model_progress", Integer.toString(percent));
							}
						});
					} catch (IOException | RuntimeException exception) {
						if (!next.cancelled) Log.w("VoltTranscription", "Could not download model", exception);
						activity.runOnUiThread(new Runnable() {
							@Override public void run() {
								if (job == next) offerModel(next, true);
							}
						});
						return;
					}
				}
				if (next.cancelled) return;
				postEvent(next, "transcript_started", "");
				final byte[] text = recognize(next);
				activity.runOnUiThread(new Runnable() {
					@Override public void run() {
						complete(next, text);
					}
				});
			}
		});
	}

	private byte[] recognize(Job next) {
		try {
			System.loadLibrary("volt_transcription");
			return next.transcribe(next.recording, next.model.getAbsolutePath());
		} catch (RuntimeException | LinkageError exception) {
			Log.w("VoltTranscription", "Could not run transcription", exception);
			return null;
		}
	}

	private void postEvent(final Job next, final String kind, final String value) {
		activity.runOnUiThread(new Runnable() {
			@Override public void run() {
				if (job == next) emit(next, kind, value);
			}
		});
	}

	private static void emit(Job next, String kind, String value) {
		VActivity.nativeOnVoiceEvent(next.id, kind, value.getBytes(StandardCharsets.UTF_8));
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
		final String recording;
		final File model;
		boolean awaitingModel;
		volatile boolean cancelled; // Read by the native decoder's abort callback.

		Job(int id, String recording, File model) {
			this.id = id;
			this.recording = recording;
			this.model = model;
		}

		native byte[] transcribe(String recording, String model);
	}
}
