// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

package im.volt.android;

import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;

final class ImagePreview {
	private static final int MAX_PREVIEW_SIDE = 1280;
	private static final int MAX_SOURCE_SIDE = 16384;
	private static final long MAX_SOURCE_PIXELS = 32L * 1024 * 1024;

	// Even small compressed attachments can expand into a large bitmap.
	// Sample during decoding and prepare only one preview at a time.
	static synchronized String write(String source, File cacheDir) {
		File directory = new File(cacheDir, "volt-image-previews-v1");
		File output = new File(directory, new File(source).getName() + ".png");
		if (output.isFile()) {
			return output.getAbsolutePath();
		}
		if (!directory.isDirectory() && !directory.mkdirs()) {
			return null;
		}
		BitmapFactory.Options options = new BitmapFactory.Options();
		options.inJustDecodeBounds = true;
		BitmapFactory.decodeFile(source, options);
		int width = options.outWidth;
		int height = options.outHeight;
		int longest = Math.max(width, height);
		if (width <= 0 || height <= 0 || longest > MAX_SOURCE_SIDE
				|| (long) width * height > MAX_SOURCE_PIXELS) {
			return null;
		}
		options.inJustDecodeBounds = false;
		options.inPreferredConfig = Bitmap.Config.ARGB_8888;
		options.inSampleSize = 1;
		while (longest > MAX_PREVIEW_SIDE * options.inSampleSize) {
			options.inSampleSize *= 2;
		}
		Bitmap bitmap = BitmapFactory.decodeFile(source, options);
		if (bitmap == null) {
			return null;
		}
		File temporary = null;
		try {
			if (Math.max(bitmap.getWidth(), bitmap.getHeight()) > MAX_PREVIEW_SIDE) {
				return null;
			}
			temporary = File.createTempFile("volt-preview-", ".tmp", directory);
			try (FileOutputStream out = new FileOutputStream(temporary)) {
				if (!bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)) {
					return null;
				}
			}
			return temporary.renameTo(output) ? output.getAbsolutePath() : null;
		} catch (IOException | RuntimeException e) {
			return null;
		} finally {
			bitmap.recycle();
			if (temporary != null) {
				temporary.delete();
			}
		}
	}
}
