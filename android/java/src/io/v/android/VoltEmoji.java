// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

package im.volt.android;

import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.RectF;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.text.Spannable;
import android.text.SpannableString;
import android.text.TextUtils;
import android.text.style.ReplacementSpan;
import android.util.LruCache;
import android.view.View;
import android.widget.TextView;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.lang.ref.WeakReference;
import java.net.URL;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashMap;
import java.util.HashSet;
import java.util.Locale;
import java.util.Set;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import javax.net.ssl.HttpsURLConnection;

// Draws emoji with the optional "nice emoji" pack instead of the device font,
// so every Android version shows the same emoji. The pack is a zip of WebP
// images named by code point (1f601.webp, 2764-fe0f.webp), built by
// scripts/build-nice-emoji.sh and downloaded when the setting is turned on.
// Emoji the pack lacks use the system font.
final class VoltEmoji {
	private static final String PACK = "nice-emoji-1";
	private static final String PACK_URL = "https://app.volt.im/static/emoji/" + PACK + ".zip";
	private static final long PACK_SIZE = 9_821_506L;
	private static final String PACK_SHA256 = "132e49ba99d7e9853f7082d1f85d3b791bcfa80cceaaf8a5250ea85fdc8a611a";
	private static final String PREFS = "volt_emoji";
	private static final String PREF_ENABLED = "nice";
	private static final long RETRY_MS = 60_000;

	static final int STATE_OFF = -1;
	static final int STATE_FAILED = -2;
	static final int STATE_READY = 100;

	private static final Handler main = new Handler(Looper.getMainLooper());
	private static final ExecutorService loader = Executors.newFixedThreadPool(2);
	private static final ExecutorService installer = Executors.newSingleThreadExecutor();
	private static final LruCache<String, Bitmap> bitmaps = new LruCache<String, Bitmap>(4 * 1024 * 1024) {
		@Override protected int sizeOf(String key, Bitmap image) {
			return image.getAllocationByteCount();
		}
	};
	private static final HashMap<String, ArrayList<WeakReference<View>>> waiting = new HashMap<>();
	private static final HashMap<String, Long> failed = new HashMap<>();
	private static Set<String> available = Collections.emptySet();
	private static volatile int state = STATE_OFF;
	private static volatile int request;
	private static Context app;
	private static File root;
	private static Runnable onChange;
	private static Runnable onProgress;

	private VoltEmoji() {}

	// Call on the main thread. changed runs when the emoji images change, and
	// progress when the setting's state does.
	static void init(Context context, Runnable changed, Runnable progress) {
		onChange = changed;
		onProgress = progress;
		if (app != null) return;
		app = context.getApplicationContext();
		root = app.getNoBackupFilesDir();
		if (prefs().getBoolean(PREF_ENABLED, false)) start(++request);
	}

	private static android.content.SharedPreferences prefs() {
		return app.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
	}

	static int state() {
		return state;
	}

	// Main thread only.
	static void toggle() {
		if (app == null) return;
		boolean on = !prefs().getBoolean(PREF_ENABLED, false);
		prefs().edit().putBoolean(PREF_ENABLED, on).apply();
		final int id = ++request;
		if (on) {
			start(id);
		} else {
			state = STATE_OFF;
			publish(Collections.<String>emptySet());
			if (onProgress != null) onProgress.run();
			// Free the space; turning the setting on again downloads the pack.
			installer.execute(new Runnable() {
				@Override public void run() { if (id == request) delete(new File(root, PACK)); }
			});
		}
	}

	private static void start(final int id) {
		state = 0;
		if (onProgress != null) onProgress.run();
		installer.execute(new Runnable() {
			@Override public void run() { install(id); }
		});
	}

	private static void install(final int id) {
		if (id != request) return;
		File pack = new File(root, PACK);
		File complete = new File(pack, ".complete");
		try {
			if (!complete.isFile()) {
				File archive = new File(root, PACK + ".zip.part");
				File staging = new File(root, PACK + ".tmp");
				try {
					delete(staging);
					download(archive, id);
					extract(archive, staging, id);
					if (!new File(staging, ".complete").createNewFile()) throw new IOException("Cannot mark pack");
					delete(pack);
					if (!staging.renameTo(pack)) throw new IOException("Cannot install pack");
				} finally {
					archive.delete();
					delete(staging);
				}
			}
			final HashSet<String> names = new HashSet<>();
			String[] files = pack.list();
			if (files != null) {
				for (String file : files) {
					if (file.endsWith(".webp")) names.add(file.substring(0, file.length() - 5));
				}
			}
			if (names.isEmpty()) {
				delete(pack);
				throw new IOException("No emoji images in pack");
			}
			main.post(new Runnable() {
				@Override public void run() {
					if (id != request) return;
					state = STATE_READY;
					publish(names);
					if (onProgress != null) onProgress.run();
				}
			});
		} catch (IOException e) {
			if (id != request) return;
			android.util.Log.w("VoltEmoji", "Nice emoji unavailable", e);
			main.post(new Runnable() {
				@Override public void run() {
					if (id != request) return;
					// Off, so turning the setting on again retries.
					prefs().edit().putBoolean(PREF_ENABLED, false).apply();
					state = STATE_FAILED;
					if (onProgress != null) onProgress.run();
				}
			});
		}
	}

	private static void download(File archive, int id) throws IOException {
		java.security.MessageDigest sha256;
		try {
			sha256 = java.security.MessageDigest.getInstance("SHA-256");
		} catch (java.security.NoSuchAlgorithmException e) {
			throw new IOException(e);
		}
		if (root.getUsableSpace() < PACK_SIZE * 3) throw new IOException("Insufficient space");
		HttpsURLConnection connection = (HttpsURLConnection) new URL(PACK_URL).openConnection();
		try {
			connection.setInstanceFollowRedirects(false);
			connection.setConnectTimeout(15_000);
			connection.setReadTimeout(30_000);
			int status = connection.getResponseCode();
			if (status != 200) throw new IOException("HTTP " + status);
			long received = 0;
			int percent = 0;
			byte[] buffer = new byte[64 * 1024];
			try (InputStream input = connection.getInputStream(); FileOutputStream output = new FileOutputStream(archive)) {
				for (int count; (count = input.read(buffer)) != -1;) {
					if (id != request) throw new IOException("Cancelled");
					received += count;
					if (received > PACK_SIZE) throw new IOException("Pack too large");
					sha256.update(buffer, 0, count);
					output.write(buffer, 0, count);
					// Downloading is most of the work; unpacking takes the last 10%.
					int next = (int)(received * 90 / PACK_SIZE);
					if (next != percent) {
						percent = next;
						progress(id, percent);
					}
				}
			}
			StringBuilder hex = new StringBuilder();
			for (byte b : sha256.digest()) hex.append(String.format(Locale.ROOT, "%02x", b));
			if (received != PACK_SIZE || !hex.toString().equals(PACK_SHA256)) throw new IOException("Pack checksum mismatch");
		} finally {
			connection.disconnect();
		}
	}

	private static void extract(File archive, File staging, int id) throws IOException {
		if (!staging.mkdirs()) throw new IOException("Cannot create " + staging);
		try (java.util.zip.ZipFile zip = new java.util.zip.ZipFile(archive)) {
			int total = Math.max(1, zip.size());
			int done = 0;
			int percent = 90;
			java.util.Enumeration<? extends java.util.zip.ZipEntry> entries = zip.entries();
			byte[] buffer = new byte[64 * 1024];
			while (entries.hasMoreElements()) {
				if (id != request) throw new IOException("Cancelled");
				java.util.zip.ZipEntry entry = entries.nextElement();
				String name = entry.getName();
				done++;
				// Only flat, code point named images; nothing else leaves the archive.
				if (entry.isDirectory() || !name.matches("[0-9a-f]{1,6}(-[0-9a-f]{1,6})*\\.webp")) continue;
				try (InputStream input = zip.getInputStream(entry);
						FileOutputStream output = new FileOutputStream(new File(staging, name))) {
					for (int count; (count = input.read(buffer)) != -1;) output.write(buffer, 0, count);
				}
				int next = 90 + done * 10 / total;
				if (next != percent && next < STATE_READY) {
					percent = next;
					progress(id, percent);
				}
			}
		}
	}

	private static void delete(File file) {
		File[] children = file.listFiles();
		if (children != null) for (File child : children) delete(child);
		file.delete();
	}

	private static void progress(final int id, final int percent) {
		main.post(new Runnable() {
			@Override public void run() {
				if (id != request) return;
				state = percent;
				if (onProgress != null) onProgress.run();
			}
		});
	}

	// Main thread only.
	private static void publish(Set<String> names) {
		if (names.equals(available)) return;
		available = names;
		bitmaps.evictAll();
		waiting.clear();
		failed.clear();
		if (onChange != null) onChange.run();
	}

	// Returns text with its emoji drawn as images, or text itself when nothing changes.
	static CharSequence wrap(CharSequence text, View view) {
		if (available.isEmpty() || text == null || !mayContainEmoji(text)) return text;
		SpannableString result = null;
		for (int i = 0; i < text.length();) {
			int end = sequenceEnd(text, i);
			if (end > i) {
				String name = imageName(text, i, end);
				if (name != null) {
					if (result == null) result = new SpannableString(text);
					result.setSpan(new Span(name, view), i, end, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE);
				}
				i = end;
			} else {
				i += Character.charCount(Character.codePointAt(text, i));
			}
		}
		return result == null ? text : result;
	}

	// Refreshes the emoji images of editable text in place.
	static void apply(Spannable text, View view) {
		for (Span span : text.getSpans(0, text.length(), Span.class)) text.removeSpan(span);
		if (available.isEmpty() || !mayContainEmoji(text)) return;
		for (int i = 0; i < text.length();) {
			int end = sequenceEnd(text, i);
			if (end > i) {
				String name = imageName(text, i, end);
				if (name != null) text.setSpan(new Span(name, view), i, end, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE);
				i = end;
			} else {
				i += Character.charCount(Character.codePointAt(text, i));
			}
		}
	}

	private static boolean mayContainEmoji(CharSequence text) {
		for (int i = 0; i < text.length(); i++) {
			char c = text.charAt(i);
			if (Character.isSurrogate(c) || (c >= 0x2000 && c < 0x3300) || c == 0xa9 || c == 0xae
					|| c == '#' || c == '*' || (c >= '0' && c <= '9')) return true;
		}
		return false;
	}

	// The pack's name for an emoji, matching sequences typed with or without FE0F.
	private static String imageName(CharSequence text, int start, int end) {
		ArrayList<String> points = new ArrayList<>();
		ArrayList<String> bare = new ArrayList<>();
		for (int i = start; i < end;) {
			int cp = Character.codePointAt(text, i);
			i += Character.charCount(cp);
			String hex = String.format(Locale.ROOT, "%04x", cp);
			points.add(hex);
			if (cp != 0xfe0f) bare.add(hex);
		}
		Set<String> names = available;
		String full = TextUtils.join("-", points);
		if (names.contains(full)) return full;
		String stripped = TextUtils.join("-", bare);
		if (names.contains(stripped)) return stripped;
		bare.add(1, "fe0f");
		String presented = TextUtils.join("-", bare);
		return names.contains(presented) ? presented : null;
	}

	// The end of the emoji sequence starting at start, or start when there is none.
	static int sequenceEnd(CharSequence text, int start) {
		int length = text.length();
		int cp = Character.codePointAt(text, start);
		int i = start + Character.charCount(cp);
		if (isRegionalIndicator(cp)) {
			if (i < length && isRegionalIndicator(Character.codePointAt(text, i))) return i + 2;
			return start;
		}
		if (cp == '#' || cp == '*' || (cp >= '0' && cp <= '9')) {
			int j = i;
			if (j < length && text.charAt(j) == 0xfe0f) j++;
			return j < length && text.charAt(j) == 0x20e3 ? j + 1 : start;
		}
		if (!isEmoji(cp)) return start;
		boolean presented = defaultPresentation(cp);
		while (true) {
			if (i < length && text.charAt(i) == 0xfe0f) {
				presented = true;
				i++;
			}
			if (i < length) {
				int next = Character.codePointAt(text, i);
				if (next >= 0x1f3fb && next <= 0x1f3ff) {
					presented = true;
					i += 2;
				} else if (next == 0x20e3) {
					i++;
				}
			}
			while (i < length) {
				int tag = Character.codePointAt(text, i);
				if (tag < 0xe0020 || tag > 0xe007f) break;
				i += 2;
			}
			if (i + 1 < length && text.charAt(i) == 0x200d) {
				int next = Character.codePointAt(text, i + 1);
				if (isEmoji(next)) {
					i += 1 + Character.charCount(next);
					continue;
				}
			}
			break;
		}
		return presented ? i : start;
	}

	private static boolean isRegionalIndicator(int cp) {
		return cp >= 0x1f1e6 && cp <= 0x1f1ff;
	}

	private static boolean isEmoji(int cp) {
		return (cp >= 0x1f000 && cp <= 0x1faff) || (cp >= 0x2600 && cp <= 0x27bf)
			|| (cp >= 0x2190 && cp <= 0x21ff) || (cp >= 0x2300 && cp <= 0x23ff)
			|| (cp >= 0x2b00 && cp <= 0x2bff) || (cp >= 0x2900 && cp <= 0x297f)
			|| (cp >= 0x25aa && cp <= 0x25fe) || cp == 0xa9 || cp == 0xae || cp == 0x203c
			|| cp == 0x2049 || cp == 0x2122 || cp == 0x2139 || cp == 0x24c2 || cp == 0x3030
			|| cp == 0x303d || cp == 0x3297 || cp == 0x3299;
	}

	// Characters shown as emoji without a following FE0F.
	private static boolean defaultPresentation(int cp) {
		if (cp >= 0x1f000) return true;
		switch (cp) {
			case 0x231a: case 0x231b: case 0x23e9: case 0x23ea: case 0x23eb: case 0x23ec: case 0x23f0:
			case 0x23f3: case 0x25fd: case 0x25fe: case 0x2614: case 0x2615: case 0x267f: case 0x2693:
			case 0x26a1: case 0x26aa: case 0x26ab: case 0x26bd: case 0x26be: case 0x26c4: case 0x26c5:
			case 0x26ce: case 0x26d4: case 0x26ea: case 0x26f2: case 0x26f3: case 0x26f5: case 0x26fa:
			case 0x26fd: case 0x2705: case 0x270a: case 0x270b: case 0x2728: case 0x274c: case 0x274e:
			case 0x2753: case 0x2754: case 0x2755: case 0x2757: case 0x2795: case 0x2796: case 0x2797:
			case 0x27b0: case 0x27bf: case 0x2b1b: case 0x2b1c: case 0x2b50: case 0x2b55:
				return true;
			default:
				return cp >= 0x2648 && cp <= 0x2653;
		}
	}

	// Main thread only. Returns null and schedules a load when the image isn't ready.
	private static Bitmap bitmap(final String name, View view) {
		if (!available.contains(name)) return null;
		Bitmap cached = bitmaps.get(name);
		if (cached != null) return cached;
		Long failure = failed.get(name);
		if (failure != null && SystemClock.uptimeMillis() - failure < RETRY_MS) return null;
		ArrayList<WeakReference<View>> views = waiting.get(name);
		boolean start = views == null;
		if (start) {
			views = new ArrayList<>();
			waiting.put(name, views);
		}
		if (view != null) views.add(new WeakReference<>(view));
		if (start) {
			final Set<String> set = available;
			loader.execute(new Runnable() {
				@Override public void run() { load(name, set); }
			});
		}
		return null;
	}

	private static void load(final String name, final Set<String> set) {
		final Bitmap image = BitmapFactory.decodeFile(new File(new File(root, PACK), name + ".webp").getPath());
		main.post(new Runnable() {
			@Override public void run() {
				if (set != available) return;
				ArrayList<WeakReference<View>> views = waiting.remove(name);
				if (image == null) {
					failed.put(name, SystemClock.uptimeMillis());
					return;
				}
				bitmaps.put(name, image);
				if (views == null) return;
				for (WeakReference<View> ref : views) {
					View view = ref.get();
					if (view != null) refresh(view, name);
				}
			}
		});
	}

	private static void refresh(View view, String name) {
		if (view instanceof TextView && ((TextView)view).getText() instanceof Spannable) {
			// Editors cache drawn text blocks until a span changes.
			Spannable text = (Spannable)((TextView)view).getText();
			for (Span span : text.getSpans(0, text.length(), Span.class)) {
				if (!span.name.equals(name)) continue;
				int start = text.getSpanStart(span);
				int end = text.getSpanEnd(span);
				text.removeSpan(span);
				text.setSpan(span, start, end, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE);
			}
		}
		view.invalidate();
	}

	// Keeps the system glyph's advance so text measured by the app lays out unchanged.
	static final class Span extends ReplacementSpan {
		final String name;
		private final WeakReference<View> view;
		private final Paint imagePaint = new Paint(Paint.FILTER_BITMAP_FLAG | Paint.ANTI_ALIAS_FLAG);
		private final RectF frame = new RectF();

		Span(String name, View view) {
			this.name = name;
			this.view = new WeakReference<>(view);
		}

		@Override public int getSize(Paint paint, CharSequence text, int start, int end, Paint.FontMetricsInt fm) {
			if (fm != null) paint.getFontMetricsInt(fm);
			return Math.round(paint.measureText(text, start, end));
		}

		@Override public void draw(Canvas canvas, CharSequence text, int start, int end, float x, int top, int y,
				int bottom, Paint paint) {
			Bitmap image = bitmap(name, view.get());
			if (image == null) {
				canvas.drawText(text, start, end, x, y, paint);
				return;
			}
			float advance = paint.measureText(text, start, end);
			float size = Math.min(Math.max(advance, paint.getTextSize()), paint.getTextSize() * 1.2f);
			Paint.FontMetrics metrics = paint.getFontMetrics();
			float centerY = y + (metrics.ascent + metrics.descent) / 2;
			float left = x + (advance - size) / 2;
			frame.set(left, centerY - size / 2, left + size, centerY + size / 2);
			imagePaint.setAlpha(paint.getAlpha());
			canvas.drawBitmap(image, null, frame, imagePaint);
		}
	}
}
