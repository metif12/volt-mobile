// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

package im.volt.android;

import android.content.Context;
import android.graphics.Matrix;
import android.graphics.RectF;
import android.graphics.drawable.Drawable;
import android.view.GestureDetector;
import android.view.MotionEvent;
import android.view.ScaleGestureDetector;
import android.view.ViewParent;
import android.view.accessibility.AccessibilityManager;
import android.widget.ImageView;

// The full-screen image: pinch to zoom, drag to pan, double tap to toggle the
// zoom and a single tap to close. At rest the image is fitted into the view
// exactly like the plain ImageView it replaces.
final class ZoomImageView extends ImageView {
	interface ActionListener {
		void onAction(String action);
	}

	private static final float MAX_SCALE = 4.0f;
	private static final float DOUBLE_TAP_SCALE = 2.5f;

	private final Matrix base = new Matrix();
	private final Matrix matrix = new Matrix();
	private final RectF image = new RectF();
	private final RectF bounds = new RectF();
	private final ScaleGestureDetector scaleDetector;
	private final GestureDetector gestureDetector;
	private final ActionListener listener;
	private float scale = 1.0f;

	ZoomImageView(Context context, final ActionListener listener) {
		super(context);
		this.listener = listener;
		setScaleType(ScaleType.MATRIX);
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
				listener.onAction("close_image");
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
	}

	@Override public void setImageDrawable(Drawable drawable) {
		super.setImageDrawable(drawable);
		updateBase();
	}

	@Override protected void onSizeChanged(int width, int height, int oldWidth, int oldHeight) {
		super.onSizeChanged(width, height, oldWidth, oldHeight);
		updateBase();
	}

	@Override public boolean onTouchEvent(MotionEvent event) {
		if (touchExploration()) {
			// TalkBack is on: leave the tap to the backdrop and close button.
			return super.onTouchEvent(event);
		}
		if (event.getActionMasked() == MotionEvent.ACTION_DOWN) {
			ViewParent parent = getParent();
			if (parent != null) parent.requestDisallowInterceptTouchEvent(true);
		}
		scaleDetector.onTouchEvent(event);
		gestureDetector.onTouchEvent(event);
		return true;
	}

	private boolean touchExploration() {
		AccessibilityManager manager = (AccessibilityManager)getContext()
			.getSystemService(Context.ACCESSIBILITY_SERVICE);
		return manager != null && manager.isTouchExplorationEnabled();
	}

	// base is the fit-center matrix of the untouched image.
	private void updateBase() {
		Drawable drawable = getDrawable();
		if (drawable == null || getWidth() <= 0 || getHeight() <= 0) {
			base.reset();
			return;
		}
		float width = drawable.getIntrinsicWidth();
		float height = drawable.getIntrinsicHeight();
		if (width <= 0 || height <= 0) return;
		float fit = Math.min(getWidth() / width, getHeight() / height);
		base.reset();
		base.postScale(fit, fit);
		base.postTranslate((getWidth() - width * fit) / 2f, (getHeight() - height * fit) / 2f);
		resetZoom();
	}

	private void resetZoom() {
		matrix.set(base);
		scale = 1.0f;
		setImageMatrix(matrix);
	}

	private void zoomBy(float factor, float focusX, float focusY) {
		float target = Math.max(1.0f, Math.min(MAX_SCALE, scale * factor));
		if (target == scale) return;
		matrix.postScale(target / scale, target / scale, focusX, focusY);
		scale = target;
		clamp();
		setImageMatrix(matrix);
	}

	private void panBy(float dx, float dy) {
		if (scale <= 1.0f) return;
		matrix.postTranslate(dx, dy);
		clamp();
		setImageMatrix(matrix);
	}

	// Keeps the image centered while it is smaller than the view and covering
	// the view once it is larger, so a drag never pulls it off screen.
	private void clamp() {
		Drawable drawable = getDrawable();
		if (drawable == null || getWidth() <= 0 || getHeight() <= 0) return;
		bounds.set(0, 0, drawable.getIntrinsicWidth(), drawable.getIntrinsicHeight());
		image.set(bounds);
		matrix.mapRect(image);
		float dx = 0f;
		float dy = 0f;
		if (image.width() <= getWidth()) {
			dx = getWidth() / 2f - image.centerX();
		} else if (image.left > 0) {
			dx = -image.left;
		} else if (image.right < getWidth()) {
			dx = getWidth() - image.right;
		}
		if (image.height() <= getHeight()) {
			dy = getHeight() / 2f - image.centerY();
		} else if (image.top > 0) {
			dy = -image.top;
		} else if (image.bottom < getHeight()) {
			dy = getHeight() - image.bottom;
		}
		if (dx != 0f || dy != 0f) matrix.postTranslate(dx, dy);
	}
}
