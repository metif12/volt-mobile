// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

package im.volt.android;

import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.RectF;
import android.view.MotionEvent;
import android.view.View;

final class VideoCropView extends View {
	private static final float MIN_SPAN = 0.1f;
	private final View video;
	private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
	private final RectF crop = new RectF(0, 0, 1, 1);
	private final RectF initial = new RectF();
	private final RectF frame = new RectF();
	private final RectF outline = new RectF();
	private final float density;
	private boolean editing;
	private float downX;
	private float downY;
	private int horizontalEdge;
	private int verticalEdge;

	VideoCropView(View video) {
		super(video.getContext());
		this.video = video;
		density = getResources().getDisplayMetrics().density;
	}

	void setEditing(boolean editing) {
		this.editing = editing;
		invalidate();
	}

	void reset() {
		crop.set(0, 0, 1, 1);
		invalidate();
	}

	String edges() {
		return Math.round(crop.left * 1000) + "," + Math.round(crop.top * 1000) + ","
			+ Math.round(crop.right * 1000) + "," + Math.round(crop.bottom * 1000);
	}

	private void updateFrame() {
		frame.set(video.getLeft(), video.getTop(), video.getRight(), video.getBottom());
		outline.set(frame.left + frame.width() * crop.left, frame.top + frame.height() * crop.top,
			frame.left + frame.width() * crop.right, frame.top + frame.height() * crop.bottom);
	}

	@Override protected void onDraw(Canvas canvas) {
		updateFrame();
		if (frame.isEmpty()) return;
		paint.setStyle(Paint.Style.FILL);
		paint.setColor(0x99000000);
		canvas.drawRect(frame.left, frame.top, frame.right, outline.top, paint);
		canvas.drawRect(frame.left, outline.bottom, frame.right, frame.bottom, paint);
		canvas.drawRect(frame.left, outline.top, outline.left, outline.bottom, paint);
		canvas.drawRect(outline.right, outline.top, frame.right, outline.bottom, paint);
		if (!editing) return;
		paint.setStyle(Paint.Style.STROKE);
		paint.setColor(Color.WHITE);
		paint.setStrokeWidth(density);
		canvas.drawRect(outline, paint);
		paint.setStrokeWidth(3 * density);
		corner(canvas, outline.left, outline.top, 1, 1);
		corner(canvas, outline.right, outline.top, -1, 1);
		corner(canvas, outline.left, outline.bottom, 1, -1);
		corner(canvas, outline.right, outline.bottom, -1, -1);
	}

	private void corner(Canvas canvas, float x, float y, int dx, int dy) {
		float length = Math.min(12 * density, Math.min(outline.width(), outline.height()) / 2);
		canvas.drawLine(x, y, x + dx * length, y, paint);
		canvas.drawLine(x, y, x, y + dy * length, paint);
	}

	@Override public boolean onTouchEvent(MotionEvent event) {
		if (!editing) return false;
		updateFrame();
		if (frame.isEmpty()) return false;
		float x = event.getX();
		float y = event.getY();
		switch (event.getActionMasked()) {
			case MotionEvent.ACTION_DOWN:
				float hit = 22 * density;
				if (x < outline.left - hit || x > outline.right + hit ||
					y < outline.top - hit || y > outline.bottom + hit) return false;
				horizontalEdge = nearestEdge(x, outline.left, outline.right, hit);
				verticalEdge = nearestEdge(y, outline.top, outline.bottom, hit);
				initial.set(crop);
				downX = x;
				downY = y;
				getParent().requestDisallowInterceptTouchEvent(true);
				return true;
			case MotionEvent.ACTION_MOVE:
			case MotionEvent.ACTION_UP:
				float dx = (x - downX) / frame.width();
				float dy = (y - downY) / frame.height();
				crop.set(initial);
				if (horizontalEdge == 0 && verticalEdge == 0) {
					crop.offset(clamp(dx, -initial.left, 1 - initial.right),
						clamp(dy, -initial.top, 1 - initial.bottom));
				} else {
					if (horizontalEdge < 0) crop.left = clamp(initial.left + dx, 0, initial.right - MIN_SPAN);
					if (horizontalEdge > 0) crop.right = clamp(initial.right + dx, initial.left + MIN_SPAN, 1);
					if (verticalEdge < 0) crop.top = clamp(initial.top + dy, 0, initial.bottom - MIN_SPAN);
					if (verticalEdge > 0) crop.bottom = clamp(initial.bottom + dy, initial.top + MIN_SPAN, 1);
				}
				invalidate();
				if (event.getActionMasked() == MotionEvent.ACTION_UP) {
					getParent().requestDisallowInterceptTouchEvent(false);
				}
				return true;
			case MotionEvent.ACTION_CANCEL:
				getParent().requestDisallowInterceptTouchEvent(false);
				return true;
			default:
				return true;
		}
	}

	private static int nearestEdge(float position, float first, float last, float hit) {
		float a = Math.abs(position - first), b = Math.abs(position - last);
		return Math.min(a, b) > hit ? 0 : a < b ? -1 : 1;
	}

	private static float clamp(float value, float min, float max) {
		return Math.max(min, Math.min(value, max));
	}
}
