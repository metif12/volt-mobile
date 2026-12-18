// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

package im.volt.android;

import android.content.Context;
import android.graphics.Matrix;
import android.media.AudioManager;
import android.graphics.SurfaceTexture;
import android.media.MediaPlayer;
import android.view.GestureDetector;
import android.view.MotionEvent;
import android.view.ScaleGestureDetector;
import android.view.Surface;
import android.view.TextureView;
import android.view.ViewParent;
import android.widget.FrameLayout;
import android.widget.MediaController;
import java.io.IOException;

// Plays a video with pinch zoom, drag to pan when zoomed, a double tap zoom
// toggle and a single tap that shows or hides the controls. It uses a
// TextureView instead of VideoView's SurfaceView because a SurfaceView's
// surface is not scaled by view transforms.
final class ZoomVideoView extends FrameLayout implements TextureView.SurfaceTextureListener,
	MediaController.MediaPlayerControl {
	private static final float MAX_SCALE = 4.0f;
	private static final float DOUBLE_TAP_SCALE = 2.5f;

	private final TextureView texture;
	private final MediaPlayer player = new MediaPlayer();
	private final Matrix matrix = new Matrix();
	private final ScaleGestureDetector scaleDetector;
	private final GestureDetector gestureDetector;
	private MediaController controls;
	private Runnable onError;
	private final AudioManager audio;
	private final AudioManager.OnAudioFocusChangeListener focusListener =
		new AudioManager.OnAudioFocusChangeListener() {
			@Override public void onAudioFocusChange(int change) {}
		};
	private boolean hasFocus;
	private Surface surface;
	private String path = "";
	private int videoWidth;
	private int videoHeight;
	private int bufferPercent;
	private float scale = 1.0f;
	private float offsetX;
	private float offsetY;
	private boolean opened;
	private boolean prepared;
	private boolean released;

	ZoomVideoView(Context context) {
		super(context);
		audio = (AudioManager)context.getSystemService(Context.AUDIO_SERVICE);
		texture = new TextureView(context);
		texture.setSurfaceTextureListener(this);
		addView(texture, new FrameLayout.LayoutParams(LayoutParams.MATCH_PARENT,
			LayoutParams.MATCH_PARENT));
		scaleDetector = new ScaleGestureDetector(context, new ScaleGestureDetector.SimpleOnScaleGestureListener() {
			@Override public boolean onScale(ScaleGestureDetector detector) {
				zoomBy(detector.getScaleFactor(), detector.getFocusX(), detector.getFocusY());
				return true;
			}
		});
		gestureDetector = new GestureDetector(context, new GestureDetector.SimpleOnGestureListener() {
			@Override public boolean onDown(MotionEvent event) {
				return true;
			}

			@Override public boolean onScroll(MotionEvent first, MotionEvent current, float dx, float dy) {
				if (scaleDetector.isInProgress()) return false;
				panBy(-dx, -dy);
				return true;
			}

			@Override public boolean onSingleTapConfirmed(MotionEvent event) {
				if (controls == null) return true;
				if (controls.isShowing()) controls.hide();
				else controls.show();
				return true;
			}

			@Override public boolean onDoubleTap(MotionEvent event) {
				if (scale > 1.01f) {
					resetZoom();
				} else {
					zoomBy(DOUBLE_TAP_SCALE / scale, event.getX(), event.getY());
				}
				return true;
			}
		});
		player.setOnPreparedListener(new MediaPlayer.OnPreparedListener() {
			@Override public void onPrepared(MediaPlayer ready) {
				prepared = true;
				videoWidth = ready.getVideoWidth();
				videoHeight = ready.getVideoHeight();
				clamp();
				applyTransform();
				requestAudioFocus();
				ready.start();
				if (controls != null) {
					controls.setEnabled(true);
					controls.show();
				}
			}
		});
		player.setOnVideoSizeChangedListener(new MediaPlayer.OnVideoSizeChangedListener() {
			@Override public void onVideoSizeChanged(MediaPlayer changed, int width, int height) {
				videoWidth = width;
				videoHeight = height;
				clamp();
				applyTransform();
			}
		});
		player.setOnBufferingUpdateListener(new MediaPlayer.OnBufferingUpdateListener() {
			@Override public void onBufferingUpdate(MediaPlayer buffered, int percent) {
				bufferPercent = percent;
			}
		});
		player.setOnErrorListener(new MediaPlayer.OnErrorListener() {
			@Override public boolean onError(MediaPlayer failed, int what, int extra) {
				// The player is now in its Error state; stop touching it.
				prepared = false;
				fail();
				return true;
			}
		});
		player.setOnCompletionListener(new MediaPlayer.OnCompletionListener() {
			@Override public void onCompletion(MediaPlayer done) {
				if (controls != null) controls.show();
			}
		});
	}

	void setVideoPath(String path) {
		this.path = path;
		if (texture.isAvailable()) open();
	}

	// Runs on the main thread when the video cannot be opened or played.
	void setOnErrorListener(Runnable listener) {
		onError = listener;
	}

	void setMediaController(MediaController controller) {
		if (controls != null) controls.hide();
		controls = controller;
		if (controls != null) {
			controls.setMediaPlayer(this);
			controls.setAnchorView(this);
			controls.setEnabled(prepared);
		}
	}

	@Override public boolean dispatchTouchEvent(MotionEvent event) {
		if (event.getActionMasked() == MotionEvent.ACTION_DOWN) {
			ViewParent parent = getParent();
			if (parent != null) parent.requestDisallowInterceptTouchEvent(true);
		}
		scaleDetector.onTouchEvent(event);
		gestureDetector.onTouchEvent(event);
		return true;
	}

	// ── TextureView ───────────────────────────────────────────────

	@Override public void onSurfaceTextureAvailable(SurfaceTexture texture, int width, int height) {
		if (released) return;
		surface = new Surface(texture);
		player.setSurface(surface);
		open();
	}

	@Override public void onSurfaceTextureSizeChanged(SurfaceTexture texture, int width, int height) {
		clamp();
		applyTransform();
	}

	@Override public boolean onSurfaceTextureDestroyed(SurfaceTexture texture) {
		if (!released) player.setSurface(null);
		if (surface != null) {
			surface.release();
			surface = null;
		}
		return true;
	}

	@Override public void onSurfaceTextureUpdated(SurfaceTexture texture) {}

	// ── Playback ──────────────────────────────────────────────────

	private void open() {
		if (opened || released || path.isEmpty()) return;
		try {
			player.setDataSource(path);
			opened = true;
			player.prepareAsync();
		} catch (IOException | RuntimeException error) {
			fail();
		}
	}

	private void fail() {
		if (released) return;
		if (controls != null) controls.hide();
		if (onError != null) onError.run();
	}

	@SuppressWarnings("deprecation")
	private void requestAudioFocus() {
		if (hasFocus || audio == null) return;
		hasFocus = audio.requestAudioFocus(focusListener, AudioManager.STREAM_MUSIC,
			AudioManager.AUDIOFOCUS_GAIN_TRANSIENT) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED;
	}

	@SuppressWarnings("deprecation")
	private void abandonAudioFocus() {
		if (!hasFocus || audio == null) return;
		audio.abandonAudioFocus(focusListener);
		hasFocus = false;
	}

	// Called when the dialog is dismissed.
	void stopPlayback() {
		if (released) return;
		released = true;
		// release() is valid in every state, including Error; stop() is not.
		prepared = false;
		player.release();
		abandonAudioFocus();
		if (surface != null) {
			surface.release();
			surface = null;
		}
	}

	@Override protected void onDetachedFromWindow() {
		stopPlayback();
		super.onDetachedFromWindow();
	}

	@Override public void start() {
		if (!prepared) return;
		requestAudioFocus();
		player.start();
	}

	@Override public void pause() {
		if (prepared) player.pause();
	}

	@Override public int getDuration() {
		return prepared ? player.getDuration() : 0;
	}

	@Override public int getCurrentPosition() {
		return prepared ? player.getCurrentPosition() : 0;
	}

	@Override public void seekTo(int position) {
		if (prepared) player.seekTo(position);
	}

	@Override public boolean isPlaying() {
		return prepared && player.isPlaying();
	}

	@Override public int getBufferPercentage() {
		return bufferPercent;
	}

	@Override public boolean canPause() {
		return true;
	}

	@Override public boolean canSeekBackward() {
		return true;
	}

	@Override public boolean canSeekForward() {
		return true;
	}

	@Override public int getAudioSessionId() {
		return player.getAudioSessionId();
	}

	// ── Zoom ──────────────────────────────────────────────────────

	// TextureView stretches the video over the whole view, so the transform
	// both restores the video's aspect ratio and applies the zoom and pan.
	private void applyTransform() {
		if (!measured()) return;
		float fit = Math.min((float)getWidth() / videoWidth, (float)getHeight() / videoHeight);
		float width = videoWidth * fit * scale;
		float height = videoHeight * fit * scale;
		matrix.reset();
		matrix.postScale(width / getWidth(), height / getHeight(), getWidth() / 2f,
			getHeight() / 2f);
		matrix.postTranslate(offsetX, offsetY);
		texture.setTransform(matrix);
	}

	private boolean measured() {
		return videoWidth > 0 && videoHeight > 0 && getWidth() > 0 && getHeight() > 0;
	}

	private void zoomBy(float factor, float focusX, float focusY) {
		if (!measured()) return;
		float target = Math.max(1.0f, Math.min(MAX_SCALE, scale * factor));
		if (target == scale) return;
		float applied = target / scale;
		float centerX = getWidth() / 2f;
		float centerY = getHeight() / 2f;
		// Keep the content under the focus point in place while scaling.
		offsetX = focusX - centerX - applied * (focusX - centerX - offsetX);
		offsetY = focusY - centerY - applied * (focusY - centerY - offsetY);
		scale = target;
		clamp();
		applyTransform();
	}

	private void panBy(float dx, float dy) {
		if (scale <= 1.0f || !measured()) return;
		offsetX += dx;
		offsetY += dy;
		clamp();
		applyTransform();
	}

	private void resetZoom() {
		scale = 1.0f;
		offsetX = 0;
		offsetY = 0;
		applyTransform();
	}

	private void clamp() {
		if (!measured()) return;
		float fit = Math.min((float)getWidth() / videoWidth, (float)getHeight() / videoHeight);
		float maxX = Math.max(0, (videoWidth * fit * scale - getWidth()) / 2);
		float maxY = Math.max(0, (videoHeight * fit * scale - getHeight()) / 2);
		offsetX = Math.max(-maxX, Math.min(maxX, offsetX));
		offsetY = Math.max(-maxY, Math.min(maxY, offsetY));
	}
}
