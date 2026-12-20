// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

package im.volt.android;

import android.content.Context;
import android.content.res.ColorStateList;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Canvas;
import android.graphics.ColorFilter;
import android.graphics.LinearGradient;
import android.graphics.Outline;
import android.graphics.Paint;
import android.graphics.PixelFormat;
import android.graphics.Rect;
import android.graphics.RectF;
import android.graphics.Shader;
import android.graphics.Typeface;
import android.graphics.drawable.Drawable;
import android.graphics.drawable.RippleDrawable;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.text.Editable;
import android.text.InputType;
import android.text.TextUtils;
import android.text.TextWatcher;
import android.util.Log;
import android.util.LruCache;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.HapticFeedbackConstants;
import android.view.KeyEvent;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewConfiguration;
import android.view.ViewGroup;
import android.view.ViewGroup.LayoutParams;
import android.view.ViewParent;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputMethodManager;
import android.widget.Button;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.ScrollView;
import android.widget.SeekBar;
import android.widget.Switch;
import android.widget.TextView;
import java.io.IOException;
import java.io.InputStream;
import java.lang.ref.WeakReference;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.Iterator;
import java.util.Map;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

// Mounts Volt's visible ui tree as Android views. Keep matching controls
// across frames so Android retains focus, selection, IME composition and flings.
final class VoltViews {
	private static final int ACCESSIBILITY_AUTO = View.IMPORTANT_FOR_ACCESSIBILITY_AUTO;
	private static final int ACCESSIBILITY_HIDDEN = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS;
	private static final int RIPPLE_COLOR = 0x227f9dc7;
	private static final int SCROLL_MOUNT_STEP_DP = 24;
	private static final int PULL_REFRESH_DP = 64;
	private static final int IMAGE_CACHE_BYTES = 12 * 1024 * 1024;

	final FrameLayout root;
	private final VActivity activity;
	private final float density;
	private final Handler main = new Handler(Looper.getMainLooper());
	private final AtomicBoolean framePending = new AtomicBoolean();
	private final AtomicBoolean inboxDrainPending = new AtomicBoolean();
	private volatile boolean resumed;
	private volatile boolean closed;
	private final Paint measure = new Paint(Paint.ANTI_ALIAS_FLAG);
	private final HashMap<String, Typeface> fonts = new HashMap<>();
	private final HashMap<String, Mounted> mounted = new HashMap<>();
	private final HashMap<String, EditText> fields = new HashMap<>();
	private boolean settingText;
	private final HashMap<String, NativeScroll> scrolls = new HashMap<>();
	private final HashMap<String, Double> scrollTargets = new HashMap<>();
	private String focusTarget;
	private int generation;
	private final LruCache<String, Bitmap> images = new LruCache<String, Bitmap>(IMAGE_CACHE_BYTES) {
		@Override protected int sizeOf(String key, Bitmap image) {
			return image.getAllocationByteCount();
		}
	};
	private final ThreadPoolExecutor decoder = new ThreadPoolExecutor(1, 1, 0, TimeUnit.MILLISECONDS,
		new ArrayBlockingQueue<Runnable>(16));

	VoltViews(VActivity activity) {
		this.activity = activity;
		density = activity.getResources().getDisplayMetrics().density;
		root = new FrameLayout(activity);
		root.setFocusableInTouchMode(true);
		root.requestFocus();
		root.addOnLayoutChangeListener(new View.OnLayoutChangeListener() {
			@Override public void onLayoutChange(View v, int l, int t, int r, int b,
					int oldL, int oldT, int oldR, int oldB) {
				if (r - l != oldR - oldL || b - t != oldB - oldT) requestFrame();
			}
		});
		VoltEmoji.init(activity, new Runnable() {
			@Override public void run() { refreshEmoji(); }
		}, new Runnable() {
			@Override public void run() { requestFrame(); }
		});
	}

	// The emoji images changed: configure every text view again.
	private void refreshEmoji() {
		for (Mounted item : mounted.values()) {
			item.signature = "";
			if (item.view instanceof NativeField) ((NativeField)item.view).applyEmoji();
		}
		requestFrame();
	}

	void setResumed(boolean resumed) {
		this.resumed = resumed;
		for (Mounted item : mounted.values()) {
			if (item.view instanceof CirclePlayer) {
				if (resumed) ((CirclePlayer)item.view).resumePreview();
				else ((CirclePlayer)item.view).release();
			}
		}
		requestFrame();
	}

	void close() {
		closed = true;
		resumed = false;
		main.removeCallbacksAndMessages(null);
		decoder.shutdownNow();
		images.evictAll();
	}

	// May be called by JNI from any worker.
	void requestFrame() {
		if (closed) return;
		if (!resumed) {
			requestInboxDrain();
			return;
		}
		if (!framePending.compareAndSet(false, true)) return;
		root.postOnAnimation(new Runnable() {
			@Override public void run() {
				framePending.set(false);
				if (resumed && root.getWidth() > 0 && root.getHeight() > 0) {
					VActivity.nativeRenderUi(root.getWidth() / (double)density, root.getHeight() / (double)density);
				}
			}
		});
	}

	// The connection can still deliver updates while the window is hidden.
	// Apply them on the main looper so they don't accumulate until resume.
	private void requestInboxDrain() {
		if (!inboxDrainPending.compareAndSet(false, true)) return;
		main.post(new Runnable() {
			@Override public void run() {
				inboxDrainPending.set(false);
				if (!closed && !resumed) VActivity.nativeDrainInbox();
			}
		});
	}

	void event(final String action) {
		if (action.isEmpty()) return;
		main.post(new Runnable() {
			@Override public void run() {
				if (resumed) VActivity.nativeUiEvent(action.getBytes(StandardCharsets.UTF_8));
			}
		});
	}

	byte[] text(String id) {
		EditText field = fields.get(id);
		return field == null ? null : field.getText().toString().getBytes(StandardCharsets.UTF_8);
	}

	void setText(String id, String text) {
		EditText field = fields.get(id);
		if (field != null && !TextUtils.equals(field.getText(), text)) {
			settingText = true;
			try {
				field.setText(text);
				field.setSelection(field.length());
			} finally {
				settingText = false;
			}
		}
	}

	void focus(String id) {
		InputMethodManager ime = (InputMethodManager) activity.getSystemService(Context.INPUT_METHOD_SERVICE);
		if (id.isEmpty()) {
			focusTarget = null;
			root.requestFocus();
			ime.hideSoftInputFromWindow(root.getWindowToken(), 0);
			return;
		}
		EditText field = fields.get(id);
		if (field == null) {
			focusTarget = id;
		} else {
			focusTarget = null;
			field.requestFocus();
			ime.showSoftInput(field, InputMethodManager.SHOW_IMPLICIT);
		}
	}

	double scrollOffset(String id) {
		Double target = scrollTargets.get(id);
		if (target != null) return target;
		NativeScroll scroll = scrolls.get(id);
		return scroll == null ? 0 : scroll.getScrollY() / (double)density;
	}

	void scrollTo(String id, double offset) {
		scrollTargets.put(id, offset);
	}

	double measure(String text, double size, String family, int flags) {
		measure.setTypeface(typeface(family, flags));
		measure.setTextSize((float)(size * density));
		return measure.measureText(text) / density;
	}

	private Typeface typeface(String family, int flags) {
		int style = flags & 3;
		String key = family + ":" + style;
		Typeface font = fonts.get(key);
		if (font == null) {
			font = Typeface.create(family.isEmpty() ? "sans-serif" : family, style);
			fonts.put(key, font);
		}
		return font;
	}

	void render(byte[] bytes) {
		try {
			mount(new JSONArray(new String(bytes, StandardCharsets.UTF_8)));
		} catch (JSONException error) {
			Log.e("VoltViews", "Invalid view tree", error);
		}
	}

	private void mount(JSONArray nodes) throws JSONException {
		generation++;
		fields.clear();
		scrolls.clear();
		ArrayList<Mounted> order = new ArrayList<>(nodes.length());
		for (int i = 0; i < nodes.length(); i++) {
			JSONObject node = nodes.getJSONObject(i);
			int parentIndex = node.getInt("parent");
			Mounted parent = parentIndex < 0 ? null : order.get(parentIndex);
			String kind = node.getString("kind");
			String key = parent == null ? "" : parent.key + "/" + kind + ":" + node.getString("key");
			Mounted item = mounted.get(key);
			if (item == null) {
				View view = parent == null ? root : create(kind, node);
				item = new Mounted(key, view);
				mounted.put(key, item);
				if (parent != null) parent.container().addView(view);
			}
			item.generation = generation;
			order.add(item);
			// Only sibling ordering affects which control draws and receives input on top.
			if (parent != null) {
				item.place(node);
				if (item.view instanceof EditText) fields.put(node.getString("id"), (EditText)item.view);
				if (item.view instanceof NativeScroll) {
					NativeScroll scroll = (NativeScroll)item.view;
					scrolls.put(node.getString("id"), scroll);
					scroll.setPullRefresh(node.optString("refresh"), node.optBoolean("refreshing"));
				}
			}
			String signature = node.toString();
			if (!signature.equals(item.signature)) {
				configure(item, kind, node);
				item.signature = signature;
			}
			if (item.view instanceof ImageView) {
				setImage((ImageView)item.view, node.getString("path"), isAvatar(node));
			}
		}

		Iterator<Mounted> stale = mounted.values().iterator();
		while (stale.hasNext()) {
			Mounted item = stale.next();
			if (item.generation == generation) continue;
			ViewGroup parent = (ViewGroup)item.view.getParent();
			if (parent != null) parent.removeView(item.view);
			stale.remove();
		}
		orderChildren(order, nodes);
		for (Map.Entry<String, Double> target : scrollTargets.entrySet()) {
			NativeScroll scroll = scrolls.get(target.getKey());
			if (scroll != null) scroll.applyOffset(px(target.getValue()));
		}
		scrollTargets.clear();
		for (NativeScroll scroll : scrolls.values()) scroll.renderedY = scroll.getScrollY();
		if (focusTarget != null && fields.containsKey(focusTarget)) focus(focusTarget);
	}

	private void orderChildren(ArrayList<Mounted> order, JSONArray nodes) throws JSONException {
		int[] nextChild = new int[order.size()];
		boolean[] reorder = new boolean[order.size()];
		View modal = null;
		for (int i = 1; i < order.size(); i++) {
			int parent = nodes.getJSONObject(i).getInt("parent");
			ViewGroup container = order.get(parent).container();
			View view = order.get(i).view;
			if (reorder[parent] || container.getChildAt(nextChild[parent]++) != view) {
				reorder[parent] = true;
				// Reordering in place preserves the active editor and its input connection.
				view.bringToFront();
			}
			if (parent == 0 && isModal(nodes.getJSONObject(i).getString("id"))) modal = view;
		}
		for (int i = 0; i < root.getChildCount(); i++) {
			View child = root.getChildAt(i);
			int importance = modal != null && modal != child ? ACCESSIBILITY_HIDDEN : ACCESSIBILITY_AUTO;
			if (child.getImportantForAccessibility() != importance) child.setImportantForAccessibility(importance);
		}
	}

	private static boolean isModal(String id) {
		return id.equals("image_viewer") || id.equals("reaction_picker") || id.equals("send_image_dialog")
			|| id.equals("voice_call") || id.equals("media_gallery") || id.equals("voice_message_dialog") || id.equals("camera_choice")
			|| id.equals("history_search") || id.equals("voice_transcript_dialog")
			|| id.equals("message_actions_dialog");
	}

	private View create(String kind, JSONObject node) throws JSONException {
		switch (kind) {
			case "view":
				return node.optBoolean("swipe") ? new NativeSwipe(activity) : new FrameLayout(activity);
			case "scroll":
				return new NativeScroll(activity);
			case "label":
				return new TextView(activity);
			case "button":
				Button button = new Button(activity);
				button.setAllCaps(false);
				button.setMinWidth(0);
				button.setMinHeight(0);
				button.setMinimumWidth(0);
				button.setMinimumHeight(0);
				button.setStateListAnimator(null);
				button.setPadding(0, 0, 0, 0);
				return button;
			case "text_field":
			case "text_area":
				return new NativeField(node.getString("id"), kind.equals("text_area"), node);
			case "switch_control":
				return new Switch(activity);
			case "slider":
				return new NativeSlider();
			case "image":
				if (node.getString("id").equals("full_image")) {
					// The full-screen viewer image zooms and pans itself.
					return new ZoomImageView(activity, new ZoomImageView.ActionListener() {
						@Override public void onAction(String action) { event(action); }
					});
				}
				String path = node.getString("path");
				if (path.startsWith("circle:")) return new CirclePlayer(activity, path.substring(7));
				return new ImageView(activity);
			default:
				throw new JSONException("Unknown Volt control " + kind);
		}
	}

	private void configure(Mounted item, String kind, JSONObject node) throws JSONException {
		View view = item.view;
		final String action = node.getString("action");
		if (view instanceof NativeSwipe) ((NativeSwipe)view).action = action;
		String name = node.getString("name");
		boolean enabled = node.getBoolean("enabled");
		if (view.isEnabled() != enabled) view.setEnabled(enabled);
		view.setContentDescription(name.isEmpty() ? null : name);
		if (view instanceof TextView && !(view instanceof Switch)) {
			TextView text = (TextView)view;
			int flags = node.getInt("flags");
			text.setTextColor(rgb(node.getInt("color"), 1));
			text.setTextSize(TypedValue.COMPLEX_UNIT_DIP, (float)node.getDouble("size"));
			text.setTypeface(typeface(node.getString("font"), flags));
			text.setIncludeFontPadding(false);
			text.setPaintFlags((text.getPaintFlags() & ~(Paint.UNDERLINE_TEXT_FLAG | Paint.STRIKE_THRU_TEXT_FLAG))
				| ((flags & 4) != 0 ? Paint.UNDERLINE_TEXT_FLAG : 0)
				| ((flags & 8) != 0 ? Paint.STRIKE_THRU_TEXT_FLAG : 0));
			int align = node.getInt("align");
			int valign = node.getInt("valign");
			text.setGravity((align == 0 ? Gravity.LEFT : align == 1 ? Gravity.CENTER_HORIZONTAL : Gravity.RIGHT)
				| (valign == 0 ? Gravity.TOP : valign == 1 ? Gravity.CENTER_VERTICAL : Gravity.BOTTOM));
			if (text instanceof EditText) {
				text.setHintTextColor(rgb(node.getInt("hint_color"), 1));
				text.setHint(node.getString("hint"));
			} else {
				int lines = node.getInt("lines");
				text.setMaxLines(lines > 0 ? lines : Integer.MAX_VALUE);
				text.setEllipsize(TextUtils.TruncateAt.END);
				String value = node.getString("text");
				if (!TextUtils.equals(text.getText(), value) || item.signature.isEmpty()) {
					text.setText(VoltEmoji.wrap(value, text));
				}
			}
		}

		if (view instanceof ImageView) {
			ImageView image = (ImageView)view;
			boolean icon = node.getString("path").startsWith("drawable:");
			boolean avatar = isAvatar(node);
			// ZoomImageView keeps its own matrix scale type.
			if (!(image instanceof ZoomImageView)) {
				image.setScaleType(avatar ? ImageView.ScaleType.CENTER_CROP : ImageView.ScaleType.FIT_CENTER);
			}
			image.setImageTintList(icon ? ColorStateList.valueOf(rgb(node.getInt("color"), 1)) : null);
			image.setImportantForAccessibility((icon || avatar) ? View.IMPORTANT_FOR_ACCESSIBILITY_NO : ACCESSIBILITY_AUTO);
			boolean rounded = node.getDouble("radius") > 0;
			image.setBackground(rounded ? new JSONBackground(node) : null);
			image.setClipToOutline(rounded);
		}

		boolean press = kind.equals("button") || kind.equals("switch_control") || node.getBoolean("press");
		if (kind.equals("slider")) {
			((NativeSlider)view).configure(action, node.getJSONObject("slider"), node.getDouble("padding"));
		} else if (kind.equals("switch_control")) {
			Switch toggle = (Switch)view;
			toggle.setChecked(node.getBoolean("checked"));
			int tint = rgb(node.getInt("tint"), 1);
			toggle.setTrackTintList(new ColorStateList(
				new int[][] {new int[] {android.R.attr.state_checked}, new int[0]},
				new int[] {tint, 0xff565a63}));
		} else if (!kind.equals("image") && !kind.equals("label")) {
			JSONBackground background = new JSONBackground(node);
			view.setBackground(press && enabled
				? new RippleDrawable(ColorStateList.valueOf(RIPPLE_COLOR), background, background.mask())
				: background);
			if (view instanceof EditText) {
				int padding = px(node.getDouble("padding"));
				((EditText)view).setPadding(padding, px(6), padding, px(6));
			}
		}

		if (press && !action.isEmpty()) {
			view.setOnClickListener(new View.OnClickListener() {
				@Override public void onClick(View v) { event(action); }
			});
		} else if (isModal(node.getString("id"))) {
			view.setClickable(true);
		}
		final String longAction = node.getString("long_action");
		if (!longAction.isEmpty()) {
			view.setOnLongClickListener(new View.OnLongClickListener() {
				@Override public boolean onLongClick(View v) {
					event("long:" + longAction);
					return true;
				}
			});
		} else if (item.hadLongAction) {
			view.setOnLongClickListener(null);
			view.setLongClickable(false);
		}
		item.hadLongAction = !longAction.isEmpty();
		if (action.equals("record_message")) {
			view.setOnLongClickListener(new View.OnLongClickListener() {
				@Override public boolean onLongClick(View v) {
					activity.holdingRecorder = true;
					// Start before the corresponding UP or CANCEL can arrive.
					VActivity.nativeUiEvent("record_hold".getBytes(StandardCharsets.UTF_8));
					return true;
				}
			});
		}

	}

	private final class NativeSlider extends SeekBar implements SeekBar.OnSeekBarChangeListener {
		private String action;
		private double minimum;
		private double maximum;
		private double step;
		private boolean dragging;

		NativeSlider() {
			super(activity);
			setOnSeekBarChangeListener(this);
		}

		void configure(String action, JSONObject options, double inset) throws JSONException {
			this.action = action;
			minimum = options.getDouble("min");
			maximum = Math.max(minimum, options.getDouble("max"));
			step = options.getDouble("step");
			if (step <= 0) step = maximum == minimum ? 1 : (maximum - minimum) / 1000;
			setMax((int)Math.ceil((maximum - minimum) / step));
			if (!dragging) setProgress((int)Math.round((options.getDouble("value") - minimum) / step));
			int padding = px(inset);
			setPadding(padding, 0, padding, 0);
			setProgressBackgroundTintList(ColorStateList.valueOf(rgb(options.getInt("track"), 1)));
			setProgressTintList(ColorStateList.valueOf(rgb(options.getInt("fill"), 1)));
			setThumbTintList(ColorStateList.valueOf(rgb(options.getInt("thumb"), 1)));
		}

		@Override public void onProgressChanged(SeekBar slider, int progress, boolean fromUser) {
			if (fromUser && action != null && !action.isEmpty()) {
				event("slider:" + action + ":" + Math.min(maximum, minimum + progress * step));
			}
		}

		@Override public void onStartTrackingTouch(SeekBar slider) { dragging = true; }
		@Override public void onStopTrackingTouch(SeekBar slider) { dragging = false; }
	}

	private static boolean isAvatar(JSONObject node) {
		return node.optString("id").equals("profile_avatar");
	}

	private void setImage(ImageView view, String path, boolean avatar) {
		if (path.isEmpty() || path.equals(view.getTag())) return;
		view.setTag(path);
		if (path.startsWith("drawable:")) {
			int id = activity.getResources().getIdentifier(path.substring("drawable:".length()),
				"drawable", activity.getPackageName());
			view.setImageResource(id);
			return;
		}
		view.setImageDrawable(null);
		Bitmap cached = images.get(path);
		if (cached != null) {
			view.setImageBitmap(cached);
			return;
		}
		WeakReference<ImageView> target = new WeakReference<>(view);
		// Drop an offscreen decode before admitting a new one when scrolling quickly.
		if (decoder.getQueue().remainingCapacity() == 0) {
			Runnable oldest = decoder.getQueue().poll();
			if (oldest instanceof ImageDecode) ((ImageDecode)oldest).discard();
		}
		if (!decoder.isShutdown()) decoder.execute(new ImageDecode(path, target, avatar));
	}

	private final class ImageDecode implements Runnable {
		private final String path;
		private final WeakReference<ImageView> target;
		private final boolean avatar;

		ImageDecode(String path, WeakReference<ImageView> target, boolean avatar) {
			this.path = path;
			this.target = target;
			this.avatar = avatar;
		}

		void discard() {
			ImageView view = target.get();
			if (view != null && path.equals(view.getTag())) view.setTag(null);
		}

		@Override public void run() {
			if (target.get() == null || Thread.currentThread().isInterrupted()) return;
			BitmapFactory.Options options = null;
			if (avatar) {
				options = new BitmapFactory.Options();
				options.inJustDecodeBounds = true;
				BitmapFactory.decodeFile(path, options);
				int longestSide = Math.max(options.outWidth, options.outHeight);
				int targetSize = Math.max(1, px(44));
				options.inSampleSize = 1;
				while (longestSide / options.inSampleSize / 2 >= targetSize) {
					options.inSampleSize *= 2;
				}
				options.inJustDecodeBounds = false;
			}
			final Bitmap bitmap = path.startsWith("asset:")
				? decodeAsset(path.substring("asset:".length()))
				: BitmapFactory.decodeFile(path, options);
			if (bitmap == null || Thread.currentThread().isInterrupted()) return;
			images.put(path, bitmap);
			main.post(new Runnable() {
				@Override public void run() {
					ImageView image = target.get();
					if (image != null && image.isAttachedToWindow() && path.equals(image.getTag())) {
						image.setImageBitmap(bitmap);
					}
				}
			});
		}
	}

	private Bitmap decodeAsset(String path) {
		try (InputStream input = activity.getAssets().open(path)) {
			return BitmapFactory.decodeStream(input);
		} catch (IOException e) {
			return null;
		}
	}

	private int px(double value) { return (int)Math.round(value * density); }

	private static int rgb(int value, double opacity) {
		return (value & 0xffffff) | ((int)Math.round(255 * opacity) << 24);
	}

	private final class Mounted {
		final String key;
		final View view;
		int generation;
		boolean hadLongAction;
		String signature = "";

		Mounted(String key, View view) {
			this.key = key;
			this.view = view;
		}

		FrameLayout container() {
			return view instanceof NativeScroll ? ((NativeScroll)view).content : (FrameLayout)view;
		}

		void place(JSONObject node) throws JSONException {
			if (view instanceof ZoomImageView) {
				// Span the viewer so a panned or zoomed image keeps receiving
				// touches instead of letting them reach the backdrop beneath.
				ViewGroup.LayoutParams current = view.getLayoutParams();
				if (current instanceof FrameLayout.LayoutParams
						&& current.width == LayoutParams.MATCH_PARENT
						&& current.height == LayoutParams.MATCH_PARENT) return;
				view.setLayoutParams(new FrameLayout.LayoutParams(
					LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT));
				return;
			}
			int left = px(node.getDouble("x"));
			int top = px(node.getDouble("y"));
			int width = Math.max(0, px(node.getDouble("x") + node.getDouble("width")) - left);
			int height = Math.max(0, px(node.getDouble("y") + node.getDouble("height")) - top);
			ViewGroup.LayoutParams current = view.getLayoutParams();
			if (current instanceof FrameLayout.LayoutParams) {
				FrameLayout.LayoutParams p = (FrameLayout.LayoutParams)current;
				if (p.width == width && p.height == height && p.leftMargin == left && p.topMargin == top) return;
			}
			FrameLayout.LayoutParams p = new FrameLayout.LayoutParams(width, height, Gravity.TOP | Gravity.LEFT);
			p.leftMargin = left;
			p.topMargin = top;
			view.setLayoutParams(p);
		}
	}

	private final class NativeScroll extends ScrollView {
		// How long the spinner runs at least, so a quick or ignored reload still shows it.
		private static final long PULL_MIN_SPIN_MS = 600;
		final FrameLayout content;
		private final Paint pullPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
		private final RectF pullArc = new RectF();
		private Integer requestedOffset;
		int renderedY;
		// The app opts a scroll in by sending a refresh action in its node (see
		// volt_pull_refresh), and reports the reload with "refreshing".
		private String refreshAction = "";
		private boolean appRefreshing;
		private float pullStartY;
		private float pullDistance;
		private boolean pulling;
		private boolean pullArmed;
		private long refreshStart = -1;

		NativeScroll(Context context) {
			super(context);
			setFillViewport(true);
			setDescendantFocusability(FOCUS_AFTER_DESCENDANTS);
			content = new FrameLayout(context);
			addView(content, new ScrollView.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT));
		}

		void setPullRefresh(String action, boolean refreshing) {
			refreshAction = action;
			if (refreshing == appRefreshing) return;
			appRefreshing = refreshing;
			if (refreshing && refreshStart < 0) refreshStart = SystemClock.uptimeMillis();
			postInvalidateOnAnimation();
		}

		private boolean spinning() {
			return refreshStart >= 0;
		}

		// Pulling down at the top of a list reloads it. The drag is tracked
		// here rather than read from the scroll offset, so the gesture does
		// not depend on how the platform draws overscroll.
		@Override public boolean dispatchTouchEvent(MotionEvent event) {
			if (!refreshAction.isEmpty()) trackPull(event);
			return super.dispatchTouchEvent(event);
		}

		private void cancelPull() {
			pulling = false;
			pullArmed = false;
			pullDistance = 0;
			invalidate();
		}

		private void trackPull(MotionEvent event) {
			switch (event.getActionMasked()) {
				case MotionEvent.ACTION_DOWN:
					pullStartY = event.getY();
					pullDistance = 0;
					pullArmed = false;
					pulling = !spinning() && getScrollY() <= 0;
					break;
				case MotionEvent.ACTION_POINTER_DOWN:
					// A second finger makes getY() jump between pointers: not a pull.
					if (pulling) cancelPull();
					break;
				case MotionEvent.ACTION_MOVE:
					if (!pulling) break;
					if (getScrollY() > 0) {
						// The drag scrolled the list instead: not a pull.
						cancelPull();
						break;
					}
					pullDistance = Math.max(0, (event.getY() - pullStartY) / density);
					boolean armed = pullDistance >= PULL_REFRESH_DP;
					if (armed != pullArmed) {
						pullArmed = armed;
						if (armed) performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK);
					}
					invalidate();
					break;
				case MotionEvent.ACTION_UP:
				case MotionEvent.ACTION_CANCEL:
					boolean fire = event.getActionMasked() == MotionEvent.ACTION_UP && pulling && pullArmed;
					cancelPull();
					if (fire) startPullRefresh();
					break;
			}
		}

		private void startPullRefresh() {
			refreshStart = SystemClock.uptimeMillis();
			event(refreshAction);
			postInvalidateOnAnimation();
		}

		@Override protected void dispatchDraw(Canvas canvas) {
			super.dispatchDraw(canvas);
			if (refreshAction.isEmpty() && !spinning()) return;
			if (spinning()) {
				long elapsed = SystemClock.uptimeMillis() - refreshStart;
				// Spin until the app reports the reload done, or briefly when it ignores the pull.
				if (appRefreshing || elapsed < PULL_MIN_SPIN_MS) {
					drawPullIndicator(canvas, 1, elapsed * 0.36f);
					postInvalidateOnAnimation();
					return;
				}
				refreshStart = -1;
			}
			if (pullDistance > 0) {
				drawPullIndicator(canvas, Math.min(1, pullDistance / PULL_REFRESH_DP), pullDistance * 3);
			}
		}

		private void drawPullIndicator(Canvas canvas, float progress, float angle) {
			float radius = 9 * density;
			float cx = getWidth() / 2f;
			// dispatchDraw draws in scrolled coordinates; keep the indicator at the top edge.
			float cy = getScrollY() + 22 * density;
			int alpha = (int)Math.min(255, 255 * progress);
			// A disc behind the arc keeps it readable over the rows it overlaps.
			pullPaint.setStyle(Paint.Style.FILL);
			pullPaint.setColor(0xff262a35);
			pullPaint.setAlpha(alpha);
			canvas.drawCircle(cx, cy, radius + 7 * density, pullPaint);
			pullPaint.setStyle(Paint.Style.STROKE);
			pullPaint.setStrokeWidth(2 * density);
			pullPaint.setStrokeCap(Paint.Cap.ROUND);
			pullPaint.setColor(pullArmed || spinning() ? 0xff96a3ff : 0xff9298ac);
			pullPaint.setAlpha(alpha);
			pullArc.set(cx - radius, cy - radius, cx + radius, cy + radius);
			canvas.drawArc(pullArc, angle, 270, false, pullPaint);
		}

		void applyOffset(int offset) {
			requestedOffset = offset;
			if (!isLayoutRequested()) {
				scrollTo(0, offset);
				requestedOffset = null;
			}
		}

		@Override protected void onLayout(boolean changed, int left, int top, int right, int bottom) {
			super.onLayout(changed, left, top, right, bottom);
			if (requestedOffset != null) {
				scrollTo(0, requestedOffset);
				requestedOffset = null;
			}
		}

		@Override protected void onScrollChanged(int x, int y, int oldX, int oldY) {
			super.onScrollChanged(x, y, oldX, oldY);
			// The overscan rows cover small shifts while the native list scrolls.
			int step = Math.max(1, Math.min(px(SCROLL_MOUNT_STEP_DP), getHeight() / 8));
			if (Math.abs(y - renderedY) >= step) requestFrame();
		}
	}

	// A message bubble that can be swiped: right replies, left goes back.
	// It mirrors the ui framework's swipe_left convention and adds the right
	// direction, which the framework does not have.
	private final class NativeSwipe extends FrameLayout {
		private static final float SWIPE_THRESHOLD = 72;
		private static final float SWIPE_MAX = 140;
		private final Paint swipePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
		private final int slop;
		String action = "";
		private float startX;
		private float startY;
		private float shift;
		private boolean tracking;
		private boolean horizontal;

		NativeSwipe(Context context) {
			super(context);
			slop = ViewConfiguration.get(context).getScaledTouchSlop();
		}

		@Override public boolean dispatchTouchEvent(MotionEvent event) {
			switch (event.getActionMasked()) {
				case MotionEvent.ACTION_DOWN:
					startX = event.getX();
					startY = event.getY();
					tracking = true;
					horizontal = false;
					shift = 0;
					break;
				case MotionEvent.ACTION_MOVE:
					if (!tracking) break;
					float dx = event.getX() - startX;
					float dy = event.getY() - startY;
					if (!horizontal) {
						if (Math.abs(dx) < slop) break;
						if (Math.abs(dx) <= Math.abs(dy)) {
							tracking = false;
							break;
						}
						horizontal = true;
						ViewParent parent = getParent();
						if (parent != null) parent.requestDisallowInterceptTouchEvent(true);
					}
					shift = Math.max(-SWIPE_MAX, Math.min(SWIPE_MAX, dx));
					setTranslationX(shift / 2);
					invalidate();
					break;
				case MotionEvent.ACTION_UP:
				case MotionEvent.ACTION_CANCEL:
					if (tracking && horizontal) {
						if (shift >= SWIPE_THRESHOLD) event("swipe_right:" + action);
						else if (shift <= -SWIPE_THRESHOLD) event("swipe_left:" + action);
					}
					animate().translationX(0).setDuration(120).start();
					tracking = false;
					horizontal = false;
					shift = 0;
					invalidate();
					break;
			}
			return super.dispatchTouchEvent(event);
		}

		@Override protected void dispatchDraw(Canvas canvas) {
			super.dispatchDraw(canvas);
			if (!horizontal || Math.abs(shift) < slop) return;
			float progress = Math.min(1, Math.abs(shift) / SWIPE_THRESHOLD);
			float radius = 16 * density;
			float cx = shift > 0 ? radius + 8 * density : getWidth() - radius - 8 * density;
			float cy = getHeight() / 2f;
			swipePaint.setStyle(Paint.Style.FILL);
			swipePaint.setColor(0xff262a35);
			swipePaint.setAlpha((int)(200 * progress));
			canvas.drawCircle(cx, cy, radius, swipePaint);
			swipePaint.setColor(shift > 0 ? 0xff96a3ff : 0xff9298ac);
			swipePaint.setAlpha((int)(255 * progress));
			swipePaint.setTextSize(14 * density);
			swipePaint.setTextAlign(Paint.Align.CENTER);
			canvas.drawText(shift > 0 ? "↩" : "‹", cx, cy + 5 * density, swipePaint);
		}
	}

	private final class NativeField extends EditText {
		private final boolean composer;
		private final boolean secure;

		NativeField(String id, boolean multiline, JSONObject node) throws JSONException {
			super(activity);
			composer = id.equals("composer");
			secure = node.getBoolean("secure");
			setSingleLine(!multiline);
			setInputType(InputType.TYPE_CLASS_TEXT
				| (secure ? InputType.TYPE_TEXT_VARIATION_PASSWORD : 0)
				| (multiline ? InputType.TYPE_TEXT_FLAG_MULTI_LINE : 0)
				| (node.getBoolean("autocorrect") && !secure
					? InputType.TYPE_TEXT_FLAG_AUTO_CORRECT : InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS));
			setHorizontallyScrolling(!multiline);
			setImeOptions(multiline ? EditorInfo.IME_FLAG_NO_ENTER_ACTION
				: id.equals("login_user") ? EditorInfo.IME_ACTION_NEXT : EditorInfo.IME_ACTION_DONE);
			setText(node.getString("text"));
			applyEmoji();
			addTextChangedListener(new TextWatcher() {
				@Override public void beforeTextChanged(CharSequence s, int start, int count, int after) {}
				@Override public void onTextChanged(CharSequence s, int start, int before, int count) {}
				@Override public void afterTextChanged(Editable text) { applyEmoji(); }
			});
			final String submit = node.getString("submit");
			if (!submit.isEmpty()) {
				setOnEditorActionListener(new TextView.OnEditorActionListener() {
					@Override public boolean onEditorAction(TextView v, int action, KeyEvent key) {
						if (key == null || key.getAction() == KeyEvent.ACTION_DOWN) event(submit);
						return true;
					}
				});
			}
			if (composer) {
				addTextChangedListener(new TextWatcher() {
					@Override public void beforeTextChanged(CharSequence s, int start, int count, int after) {}
					@Override public void onTextChanged(CharSequence s, int start, int before, int count) {}
					@Override public void afterTextChanged(Editable text) {
						if (settingText) requestFrame();
						else event("composer_changed");
					}
				});
			}
		}

		void applyEmoji() {
			// Passwords show their masking characters only.
			if (!secure) VoltEmoji.apply(getText(), this);
		}

		@Override public boolean onTextContextMenuItem(int action) {
			if (composer && (action == android.R.id.paste || action == android.R.id.pasteAsPlainText)
					&& activity.clipboardHasImage()) {
				event("paste_image");
				return true;
			}
			return super.onTextContextMenuItem(action);
		}
	}

	private final class JSONBackground extends Drawable {
		private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
		private final RectF shape = new RectF();
		private final int fill;
		private final int border;
		private final float radius;
		private final int[] edges = new int[4];
		private final int[] colors;
		private final float[] stops;
		private final double angle;

		JSONBackground(JSONObject node) throws JSONException {
			fill = node.getBoolean("transparent") ? 0 : rgb(node.getInt("bg"), node.getDouble("opacity"));
			border = rgb(node.getInt("border"), 1);
			radius = px(node.getDouble("radius"));
			JSONArray widths = node.getJSONArray("edges");
			for (int i = 0; i < edges.length; i++) edges[i] = px(widths.getDouble(i));
			JSONArray gradient = node.getJSONArray("stops");
			colors = new int[gradient.length()];
			stops = new float[gradient.length()];
			for (int i = 0; i < colors.length; i++) {
				JSONObject stop = gradient.getJSONObject(i);
				colors[i] = rgb(stop.getInt("color"), stop.getDouble("opacity"));
				stops[i] = (float)stop.getDouble("position");
			}
			angle = Math.toRadians(node.getDouble("angle"));
		}

		Drawable mask() {
			android.graphics.drawable.GradientDrawable mask = new android.graphics.drawable.GradientDrawable();
			mask.setColor(0xffffffff);
			mask.setCornerRadius(radius);
			return mask;
		}

		@Override public void getOutline(Outline outline) {
			outline.setRoundRect(getBounds(), radius);
		}

		@Override protected void onBoundsChange(Rect bounds) {
			shape.set(bounds);
			if (colors.length < 2) return;
			final double x = Math.cos(angle);
			final double y = Math.sin(angle);
			final double half = (Math.abs(x) * shape.width() + Math.abs(y) * shape.height()) / 2;
			if (half > 0) {
				paint.setShader(new LinearGradient((float)(shape.centerX() - x * half),
					(float)(shape.centerY() - y * half), (float)(shape.centerX() + x * half),
					(float)(shape.centerY() + y * half), colors, stops, Shader.TileMode.CLAMP));
			}
		}

		@Override public void draw(Canvas canvas) {
			Shader gradient = paint.getShader();
			if (fill != 0 || gradient != null) {
				paint.setColor(gradient == null ? fill : 0xffffffff);
				canvas.drawRoundRect(shape, radius, radius, paint);
			}
			if (edges[0] + edges[1] + edges[2] + edges[3] == 0) return;
			paint.setShader(null);
			paint.setColor(border);
			if (edges[0] == edges[1] && edges[0] == edges[2] && edges[0] == edges[3]) {
				paint.setStyle(Paint.Style.STROKE);
				paint.setStrokeWidth(edges[0]);
				float half = edges[0] / 2f;
				canvas.drawRoundRect(shape.left + half, shape.top + half, shape.right - half,
					shape.bottom - half, Math.max(0, radius - half), Math.max(0, radius - half), paint);
				paint.setStyle(Paint.Style.FILL);
			} else {
				canvas.drawRect(shape.left, shape.top, shape.left + edges[0], shape.bottom, paint);
				canvas.drawRect(shape.left, shape.top, shape.right, shape.top + edges[1], paint);
				canvas.drawRect(shape.right - edges[2], shape.top, shape.right, shape.bottom, paint);
				canvas.drawRect(shape.left, shape.bottom - edges[3], shape.right, shape.bottom, paint);
			}
			paint.setShader(gradient);
		}

		@Override public void setAlpha(int alpha) { paint.setAlpha(alpha); }
		@Override public void setColorFilter(ColorFilter filter) { paint.setColorFilter(filter); }
		@Override public int getOpacity() { return PixelFormat.TRANSLUCENT; }
	}
}
