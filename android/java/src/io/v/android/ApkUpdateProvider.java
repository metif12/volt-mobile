// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

package im.volt.android;

import android.content.ContentProvider;
import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.database.MatrixCursor;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import android.provider.OpenableColumns;
import java.io.File;
import java.io.FileNotFoundException;

// The Android installer gets a temporary read grant for one APK in Volt's cache.
public final class ApkUpdateProvider extends ContentProvider {
	private static final String AUTHORITY = "im.volt.android.apk-update";

	static File directory(Context context) {
		return new File(context.getCacheDir(), "apk-update");
	}

	static Uri uri(File file) {
		return new Uri.Builder().scheme("content").authority(AUTHORITY).appendPath(file.getName()).build();
	}

	@Override public boolean onCreate() { return true; }
	@Override public String getType(Uri uri) { return "application/vnd.android.package-archive"; }

	private File fileFor(Uri uri) {
		String name = uri.getLastPathSegment();
		if (uri.getPathSegments().size() != 1 || name == null || !name.matches("volt-[0-9]+-[0-9]+\\.apk")) {
			throw new IllegalArgumentException("Invalid APK URI");
		}
		return new File(directory(getContext()), name);
	}

	@Override
	public ParcelFileDescriptor openFile(Uri uri, String mode) throws FileNotFoundException {
		if (!"r".equals(mode)) throw new FileNotFoundException("APK is read-only");
		return ParcelFileDescriptor.open(fileFor(uri), ParcelFileDescriptor.MODE_READ_ONLY);
	}

	@Override
	public Cursor query(Uri uri, String[] projection, String selection, String[] args, String sortOrder) {
		File file = fileFor(uri);
		String[] columns = projection == null
			? new String[] {OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE} : projection;
		MatrixCursor cursor = new MatrixCursor(columns, 1);
		MatrixCursor.RowBuilder row = cursor.newRow();
		for (String column : columns) {
			switch (column) {
				case OpenableColumns.DISPLAY_NAME: row.add("volt-release.apk"); break;
				case OpenableColumns.SIZE: row.add(file.length()); break;
				default: row.add(null); break;
			}
		}
		return cursor;
	}

	@Override public Uri insert(Uri uri, ContentValues values) { throw new UnsupportedOperationException(); }
	@Override public int update(Uri uri, ContentValues values, String where, String[] args) { throw new UnsupportedOperationException(); }
	@Override public int delete(Uri uri, String where, String[] args) { throw new UnsupportedOperationException(); }
}
