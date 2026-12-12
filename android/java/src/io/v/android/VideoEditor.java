// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

package im.volt.android;

import android.app.AlertDialog;
import android.content.Context;
import android.content.DialogInterface;
import android.graphics.Color;
import android.media.MediaPlayer;
import android.net.Uri;
import android.os.Build;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.ArrayAdapter;
import android.widget.Button;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.SeekBar;
import android.widget.Spinner;
import android.widget.TextView;
import android.widget.VideoView;
import java.io.File;
import java.util.Locale;

final class VideoEditor {
	private static final int MAX_CLIP_MS = 120_000;
	private static final int[] RESOLUTIONS = {0, 720, 480, 320};

	static final class Selection {
		final int startMs;
		final int endMs;
		final int maxSide;
		final String crop;

		Selection(int startMs, int endMs, int maxSide, String crop) {
			this.startMs = startMs;
			this.endMs = endMs;
			this.maxSide = maxSide;
			this.crop = crop;
		}
	}

	interface Listener {
		void closed(Selection selection);
	}

	private final Context strings;
	private final AlertDialog dialog;
	private final VideoView preview;
	private final Button play;
	private final VideoCropView cropView;
	private final Button crop;
	private final LinearLayout cropControls;
	private final SeekBar startSlider;
	private final SeekBar endSlider;
	private final TextView startLabel;
	private final TextView endLabel;
	private final int durationMs;
	private final int minClipMs;
	private int startMs;
	private int endMs;
	private boolean previewing;
	private boolean cropping;
	private MediaPlayer player;
	private Selection selection;

	private final Runnable checkPreviewEnd = new Runnable() {
		@Override public void run() {
			if (endMs > 0 && preview.getCurrentPosition() >= endMs) stopPreview();
			else if (previewing) preview.postDelayed(this, 50);
		}
	};

	VideoEditor(VActivity activity, File source, int durationMs, final Listener listener) {
		strings = VoltLanguage.resources(activity);
		this.durationMs = durationMs;
		minClipMs = Math.min(250, durationMs);
		endMs = Math.min(durationMs, MAX_CLIP_MS);

		ScrollView scroller = new ScrollView(activity);
		LinearLayout content = new LinearLayout(activity);
		content.setOrientation(LinearLayout.VERTICAL);
		content.setPadding(dp(24), dp(8), dp(24), dp(8));
		scroller.addView(content);

		FrameLayout picture = new FrameLayout(activity);
		picture.setBackgroundColor(Color.BLACK);
		content.addView(picture, new LinearLayout.LayoutParams(
			ViewGroup.LayoutParams.MATCH_PARENT, dp(180)));
		preview = new VideoView(activity);
		picture.addView(preview, new FrameLayout.LayoutParams(
			ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT, Gravity.CENTER));
		cropView = new VideoCropView(preview);
		picture.addView(cropView, new FrameLayout.LayoutParams(
			ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

		LinearLayout actions = new LinearLayout(activity);
		play = new Button(activity);
		play.setText(strings.getText(R.string.video_play_selection));
		play.setEnabled(false);
		play.setOnClickListener(new View.OnClickListener() {
			@Override public void onClick(View view) { togglePreview(); }
		});
		actions.addView(play, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 2));
		crop = new Button(activity);
		crop.setText(strings.getText(R.string.video_crop));
		crop.setEnabled(false);
		crop.setOnClickListener(new View.OnClickListener() {
			@Override public void onClick(View view) { setCropping(!cropping); }
		});
		actions.addView(crop, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));
		content.addView(actions);

		cropControls = new LinearLayout(activity);
		cropControls.setOrientation(LinearLayout.VERTICAL);
		TextView cropHint = new TextView(activity);
		cropHint.setText(strings.getText(R.string.video_crop_hint));
		cropControls.addView(cropHint);
		Button reset = new Button(activity);
		reset.setText(strings.getText(R.string.video_crop_reset));
		reset.setOnClickListener(new View.OnClickListener() {
			@Override public void onClick(View view) { cropView.reset(); }
		});
		cropControls.addView(reset);
		cropControls.setVisibility(View.GONE);
		content.addView(cropControls);

		startLabel = new TextView(activity);
		startSlider = trimSlider(activity, true);
		endLabel = new TextView(activity);
		endSlider = trimSlider(activity, false);
		if (durationMs > 0) {
			if (durationMs > MAX_CLIP_MS) {
				TextView limit = new TextView(activity);
				limit.setText(strings.getText(R.string.video_clip_limit));
				content.addView(limit);
			}
			content.addView(startLabel);
			content.addView(startSlider, ViewGroup.LayoutParams.MATCH_PARENT, dp(48));
			content.addView(endLabel);
			content.addView(endSlider, ViewGroup.LayoutParams.MATCH_PARENT, dp(48));
			updateTrimLabels();
		}

		TextView resolutionLabel = new TextView(activity);
		resolutionLabel.setText(strings.getText(R.string.video_resolution));
		content.addView(resolutionLabel);
		final Spinner resolution = new Spinner(activity);
		resolution.setId(View.generateViewId());
		resolutionLabel.setLabelFor(resolution.getId());
		String[] resolutions = new String[RESOLUTIONS.length];
		resolutions[0] = strings.getString(R.string.video_resolution_auto);
		for (int i = 1; i < RESOLUTIONS.length; i++) {
			resolutions[i] = strings.getString(R.string.video_resolution_limit, RESOLUTIONS[i]);
		}
		ArrayAdapter<String> options = new ArrayAdapter<>(activity, android.R.layout.simple_spinner_item, resolutions);
		options.setDropDownViewResource(android.R.layout.simple_spinner_dropdown_item);
		resolution.setAdapter(options);
		resolution.setMinimumHeight(dp(48));
		content.addView(resolution);

		dialog = new AlertDialog.Builder(activity)
			.setTitle(strings.getText(R.string.video_edit))
			.setView(scroller)
			.setNegativeButton(strings.getText(R.string.video_cancel), null)
			.setPositiveButton(strings.getText(R.string.video_continue), new DialogInterface.OnClickListener() {
				@Override public void onClick(DialogInterface dialog, int which) {
					selection = new Selection(startMs, endMs, RESOLUTIONS[resolution.getSelectedItemPosition()],
						cropView.edges());
				}
			})
			.create();
		dialog.setOnDismissListener(new DialogInterface.OnDismissListener() {
			@Override public void onDismiss(DialogInterface dialog) {
				preview.removeCallbacks(checkPreviewEnd);
				preview.stopPlayback();
				listener.closed(selection);
			}
		});

		preview.setOnPreparedListener(new MediaPlayer.OnPreparedListener() {
			@Override public void onPrepared(MediaPlayer prepared) {
				player = prepared;
				stopPreview();
				seekPreview(Math.max(1, startMs));
				play.setEnabled(true);
				crop.setEnabled(prepared.getVideoWidth() > 0 && prepared.getVideoHeight() > 0);
			}
		});
		preview.setOnCompletionListener(new MediaPlayer.OnCompletionListener() {
			@Override public void onCompletion(MediaPlayer completed) { stopPreview(); }
		});
		preview.setOnErrorListener(new MediaPlayer.OnErrorListener() {
			@Override public boolean onError(MediaPlayer failed, int error, int extra) {
				stopPreview();
				player = null;
				play.setText(strings.getText(R.string.video_preview_unavailable));
				play.setEnabled(false);
				setCropping(false);
				crop.setEnabled(false);
				return true;
			}
		});
		preview.setVideoURI(Uri.fromFile(source));
	}

	void show() {
		dialog.show();
	}

	void dismiss() {
		dialog.dismiss();
	}

	private void setCropping(boolean editing) {
		cropping = editing;
		cropView.setEditing(editing);
		crop.setText(strings.getText(editing ? R.string.video_crop_done : R.string.video_crop));
		cropControls.setVisibility(editing ? View.VISIBLE : View.GONE);
	}

	private SeekBar trimSlider(Context context, final boolean start) {
		SeekBar slider = new SeekBar(context);
		slider.setMax(durationMs);
		slider.setProgress(start ? startMs : endMs);
		slider.setOnSeekBarChangeListener(new SeekBar.OnSeekBarChangeListener() {
			@Override public void onProgressChanged(SeekBar bar, int position, boolean fromUser) {
				if (!fromUser) return;
				if (start) {
					startMs = Math.min(position, durationMs - minClipMs);
					endMs = startMs + Math.max(minClipMs, Math.min(endMs - startMs, MAX_CLIP_MS));
				} else {
					endMs = Math.max(position, minClipMs);
					startMs = Math.min(endMs - minClipMs, Math.max(startMs, endMs - MAX_CLIP_MS));
				}
				updateTrimLabels();
				if (player != null) {
					stopPreview();
					seekPreview(start ? startMs : Math.max(0, endMs - 1));
				}
			}

			@Override public void onStartTrackingTouch(SeekBar bar) {}
			@Override public void onStopTrackingTouch(SeekBar bar) {}
		});
		return slider;
	}

	private void updateTrimLabels() {
		startSlider.setProgress(startMs);
		endSlider.setProgress(endMs);
		CharSequence start = strings.getString(R.string.video_start, time(startMs));
		CharSequence end = strings.getString(R.string.video_end, time(endMs));
		startLabel.setText(start);
		startSlider.setContentDescription(start);
		endLabel.setText(end);
		endSlider.setContentDescription(end);
	}

	private void seekPreview(int position) {
		if (Build.VERSION.SDK_INT >= 26) player.seekTo(position, MediaPlayer.SEEK_CLOSEST);
		else preview.seekTo(position);
	}

	private void togglePreview() {
		if (player == null) return;
		if (previewing) {
			stopPreview();
		} else {
			previewing = true;
			seekPreview(startMs);
			preview.start();
			play.setText(strings.getText(R.string.video_pause));
			preview.postDelayed(checkPreviewEnd, 100);
		}
	}

	private void stopPreview() {
		previewing = false;
		preview.removeCallbacks(checkPreviewEnd);
		preview.pause();
		play.setText(strings.getText(R.string.video_play_selection));
	}

	private int dp(int dp) {
		return Math.round(dp * strings.getResources().getDisplayMetrics().density);
	}

	private static String time(int ms) {
		return String.format(Locale.ROOT, "%d:%02d.%02d", ms / 60000, ms / 1000 % 60, ms / 10 % 100);
	}
}
