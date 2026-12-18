// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

package im.volt.android;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Outline;
import android.graphics.Paint;
import android.graphics.SurfaceTexture;
import android.media.MediaPlayer;
import android.view.Surface;
import android.view.TextureView;
import android.view.View;
import android.view.ViewOutlineProvider;
import android.widget.FrameLayout;
import java.io.IOException;

// Only visible transcript rows mount a decoder. A tap restarts with sound.
final class CirclePlayer extends FrameLayout implements TextureView.SurfaceTextureListener {
	private static CirclePlayer audible;
	private final TextureView texture;
	private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
	private final String path;
	private MediaPlayer player;
	private boolean ready;
	private boolean failed;

	CirclePlayer(final VActivity activity, final String path) {
		super(activity);
		this.path = path;
		setOutlineProvider(new ViewOutlineProvider() {
			@Override public void getOutline(View v, Outline out) {
				out.setOval(0, 0, v.getWidth(), v.getHeight());
			}
		});
		setClipToOutline(true);
		setBackgroundColor(0xff192638);
		texture = new TextureView(activity);
		texture.setSurfaceTextureListener(this);
		addView(texture, new LayoutParams(-1, -1));
		setOnClickListener(new OnClickListener() {
			public void onClick(View view) {
				if (failed) { activity.playVideo(path); return; }
				if (!ready) return;
				if (audible == CirclePlayer.this) {
					if (player.isPlaying()) player.pause();
					else player.start();
				} else {
					if (audible != null) audible.mute();
					audible = CirclePlayer.this;
					player.setLooping(false);
					player.seekTo(0);
					player.setVolume(1, 1);
					player.start();
				}
				invalidate();
			}
		});
	}

	static void silence() {
		if (audible != null) audible.mute();
	}

	private void mute() {
		audible = null;
		player.setVolume(0, 0);
		player.setLooping(true);
		player.start();
		invalidate();
	}

	@Override protected void dispatchDraw(Canvas canvas) {
		super.dispatchDraw(canvas);
		float side = getWidth();
		paint.setColor(0xff99d3ff);
		if (ready && audible == this && player.isPlaying()) {
			paint.setStyle(Paint.Style.STROKE);
			paint.setStrokeWidth(side / 55);
			float pad = side / 80;
			canvas.drawArc(pad, pad, side-pad, side-pad, -90,
				360f * player.getCurrentPosition() / Math.max(1, player.getDuration()), false, paint);
			postInvalidateDelayed(50);
		} else {
			paint.setStyle(Paint.Style.FILL);
			paint.setTextAlign(Paint.Align.CENTER);
			paint.setTextSize(side / 13);
			paint.setColor(0xaa000000);
			canvas.drawCircle(side/2, side*.86f, side*.082f, paint);
			paint.setColor(0xffffffff);
			canvas.drawText(ready && audible != this ? "🔇" : "▶",side/2,side*.885f,paint);
		}
	}

	void release() {
		if (audible == this) audible = null;
		ready = false;
		if (player != null) player.release();
		player = null;
	}

	void resumePreview() {
		if (player != null || !texture.isAvailable() || !hasWindowFocus()) return;
		Surface surface = new Surface(texture.getSurfaceTexture());
		try {
			failed = false;
			player = new MediaPlayer();
			player.setSurface(surface);
			player.setDataSource(path);
			player.setVolume(0, 0);
			player.setLooping(true);
			player.setOnPreparedListener(new MediaPlayer.OnPreparedListener() {
				public void onPrepared(MediaPlayer mp) {
					if (mp != player) return;
					ready = true;
					mp.start();
					invalidate();
				}
			});
			player.setOnCompletionListener(new MediaPlayer.OnCompletionListener() {
				public void onCompletion(MediaPlayer mp) {
					if (mp == player && audible == CirclePlayer.this) mute();
				}
			});
			player.setOnErrorListener(new MediaPlayer.OnErrorListener() {
				public boolean onError(MediaPlayer mp, int what, int extra) {
					if (mp == player) { release(); failed = true; invalidate(); }
					return true;
				}
			});
			player.prepareAsync();
		} catch (IOException | RuntimeException e) {
			release();
			failed = true;
		} finally { surface.release(); }
	}

	@Override public void onWindowFocusChanged(boolean focused) {
		super.onWindowFocusChanged(focused);
		if (focused) resumePreview();
		else release();
	}
	public void onSurfaceTextureAvailable(SurfaceTexture surface, int w, int h) { resumePreview(); }
	public void onSurfaceTextureSizeChanged(SurfaceTexture surface, int w, int h) {}
	public void onSurfaceTextureUpdated(SurfaceTexture surface) {}
	public boolean onSurfaceTextureDestroyed(SurfaceTexture surface) { release(); return true; }
}
