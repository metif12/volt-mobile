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
import android.text.style.ReplacementSpan;
import android.util.LruCache;
import android.view.View;
import android.widget.TextView;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.lang.ref.WeakReference;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashMap;
import java.util.HashSet;
import java.util.Locale;
import java.util.Set;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import javax.net.ssl.HttpsURLConnection;

// Draws emoji with the image set published at /static/img/emoji/ instead of the
// device font, so every Android version shows the same emoji. index.txt lists
// the available images by their code points (e.g. 1f601, 2764-fe0f). Without
// it, or for an emoji the set lacks, the system font draws the emoji.
final class VoltEmoji {
	private static final String ORIGIN = "https://app.volt.im/static/img/emoji/";
	private static final long MANIFEST_MAX_AGE_MS = 24L * 60 * 60 * 1000;
	private static final long RETRY_MS = 60_000;
	private static final int MAX_MANIFEST_BYTES = 1024 * 1024;
	private static final int MAX_IMAGE_BYTES = 256 * 1024;

	private static final Handler main = new Handler(Looper.getMainLooper());
	private static final ExecutorService loader = Executors.newFixedThreadPool(2);
	private static final LruCache<String, Bitmap> bitmaps = new LruCache<String, Bitmap>(4 * 1024 * 1024) {
		@Override protected int sizeOf(String key, Bitmap image) {
			return image.getAllocationByteCount();
		}
	};
	private static final HashMap<String, ArrayList<WeakReference<View>>> waiting = new HashMap<>();
	private static final HashMap<String, Long> failed = new HashMap<>();
	private static volatile Set<String> available = Collections.emptySet();
	private static File dir;
	private static Runnable onChange;

	private VoltEmoji() {}

	// Call on the main thread. changed runs when a new image set becomes available.
	static void init(Context context, Runnable changed) {
		onChange = changed;
		if (dir != null) return;
		dir = new File(context.getFilesDir(), "emoji");
		dir.mkdirs();
		loader.execute(new Runnable() {
			@Override public void run() { loadManifest(); }
		});
	}

	private static void loadManifest() {
		File index = new File(dir, "index.txt");
		byte[] cached = read(index);
		if (cached != null) publish(parse(cached));
		if (cached != null && System.currentTimeMillis() - index.lastModified() < MANIFEST_MAX_AGE_MS) return;
		byte[] fresh;
		try {
			fresh = download("index.txt", MAX_MANIFEST_BYTES);
		} catch (IOException e) {
			return;
		}
		if (fresh == null) {
			// The server no longer publishes a set.
			deleteImages();
			index.delete();
			publish(Collections.<String>emptySet());
			return;
		}
		if (cached != null && java.util.Arrays.equals(cached, fresh)) {
			index.setLastModified(System.currentTimeMillis());
			return;
		}
		deleteImages();
		write(index, fresh);
		publish(parse(fresh));
	}

	private static Set<String> parse(byte[] manifest) {
		HashSet<String> names = new HashSet<>();
		for (String line : new String(manifest, StandardCharsets.UTF_8).split("\n")) {
			String name = line.trim().toLowerCase(Locale.ROOT);
			if (name.endsWith(".png")) name = name.substring(0, name.length() - 4);
			if (name.matches("[0-9a-f]{1,6}(-[0-9a-f]{1,6})*")) names.add(name);
		}
		return names;
	}

	private static void publish(final Set<String> names) {
		main.post(new Runnable() {
			@Override public void run() {
				if (names.equals(available)) return;
				available = names;
				bitmaps.evictAll();
				failed.clear();
				if (onChange != null) onChange.run();
			}
		});
	}

	private static void deleteImages() {
		File[] files = dir.listFiles();
		if (files == null) return;
		for (File file : files) if (file.getName().endsWith(".png")) file.delete();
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

	// Image names keep FE0F as written; sets that drop it are matched too.
	private static String imageName(CharSequence text, int start, int end) {
		StringBuilder full = new StringBuilder();
		StringBuilder bare = new StringBuilder();
		for (int i = start; i < end;) {
			int cp = Character.codePointAt(text, i);
			i += Character.charCount(cp);
			String hex = Integer.toHexString(cp);
			if (full.length() > 0) full.append('-');
			full.append(hex);
			if (cp != 0xfe0f) {
				if (bare.length() > 0) bare.append('-');
				bare.append(hex);
			}
		}
		Set<String> names = available;
		if (names.contains(full.toString())) return full.toString();
		if (names.contains(bare.toString())) return bare.toString();
		String padded = full.toString().replaceAll("(^|-)([0-9a-f]{2})(?=-|$)", "$100$2");
		return names.contains(padded) ? padded : null;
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
		File file = new File(dir, name + ".png");
		byte[] data = read(file);
		if (data == null) {
			try {
				data = download(name + ".png", MAX_IMAGE_BYTES);
			} catch (IOException e) {
				data = null;
			}
			if (data != null && set == available) write(file, data);
		}
		final Bitmap image = data == null ? null : BitmapFactory.decodeByteArray(data, 0, data.length);
		main.post(new Runnable() {
			@Override public void run() {
				ArrayList<WeakReference<View>> views = waiting.remove(name);
				if (set != available) return;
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

	private static byte[] download(String path, int limit) throws IOException {
		HttpsURLConnection connection = (HttpsURLConnection) new URL(ORIGIN + path).openConnection();
		try {
			connection.setInstanceFollowRedirects(false);
			connection.setConnectTimeout(15_000);
			connection.setReadTimeout(30_000);
			int status = connection.getResponseCode();
			if (status == 404) return null;
			if (status != 200) throw new IOException("HTTP " + status);
			try (InputStream input = connection.getInputStream()) {
				return readLimited(input, limit);
			}
		} finally {
			connection.disconnect();
		}
	}

	private static byte[] readLimited(InputStream input, int limit) throws IOException {
		ByteArrayOutputStream output = new ByteArrayOutputStream();
		byte[] buffer = new byte[16 * 1024];
		for (int count; (count = input.read(buffer)) != -1;) {
			if (output.size() + count > limit) throw new IOException("Too large");
			output.write(buffer, 0, count);
		}
		return output.toByteArray();
	}

	private static byte[] read(File file) {
		if (!file.isFile()) return null;
		try (InputStream input = new FileInputStream(file)) {
			return readLimited(input, MAX_MANIFEST_BYTES);
		} catch (IOException e) {
			return null;
		}
	}

	private static void write(File file, byte[] data) {
		File partial = new File(file.getPath() + ".part");
		try (FileOutputStream output = new FileOutputStream(partial)) {
			output.write(data);
		} catch (IOException e) {
			partial.delete();
			return;
		}
		if (!partial.renameTo(file)) partial.delete();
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
