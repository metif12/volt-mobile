// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

package im.volt.android;

import android.app.AlertDialog;
import android.content.ActivityNotFoundException;
import android.content.Context;
import android.content.DialogInterface;
import android.content.Intent;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.content.pm.Signature;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.SystemClock;
import android.provider.Settings;
import android.text.format.Formatter;
import android.util.Log;
import android.view.View;
import android.widget.ProgressBar;
import android.widget.TextView;
import android.widget.Toast;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.HashSet;
import java.util.concurrent.TimeUnit;
import javax.net.ssl.HttpsURLConnection;

final class ApkUpdate {
	private static final String RELEASE_ORIGIN = "https://app.volt.im";
	private static final int ALLOW_INSTALL = 301;
	private static final int INSTALL_APK = 302;
	private static final long CHECK_INTERVAL = TimeUnit.MINUTES.toMillis(30);
	private static final long PROGRESS_INTERVAL_MS = 200;
	private static final long MAX_APK_BYTES = 256L * 1024 * 1024;
	private static final String STATE_APK = "update_apk";
	private static final String STATE_REQUEST = "update_request";
	private static final String STATE_VERSION = "update_version";

	private final VActivity activity;
	private AlertDialog prompt;
	private AlertDialog downloadDialog;
	private boolean resumed;
	private boolean closed;
	private long nextCheck;
	private int availableVersion;
	private int offeredVersion;
	private Thread download;
	private File apk;
	private int externalRequest;

	private interface DownloadProgress {
		void update(long downloaded, long length);
	}

	ApkUpdate(VActivity activity) {
		this.activity = activity;
	}

	void restore(Bundle state) {
		if (state == null || !state.containsKey(STATE_APK)) return;
		apk = new File(ApkUpdateProvider.directory(activity), state.getString(STATE_APK));
		externalRequest = state.getInt(STATE_REQUEST);
		offeredVersion = state.getInt(STATE_VERSION);
	}

	void save(Bundle state) {
		if (apk == null) return;
		state.putString(STATE_APK, apk.getName());
		state.putInt(STATE_REQUEST, externalRequest);
		state.putInt(STATE_VERSION, offeredVersion);
	}

	void resume() {
		resumed = true;
		present();
		long now = SystemClock.elapsedRealtime();
		if (now < nextCheck || download != null || apk != null) return;
		nextCheck = now + CHECK_INTERVAL;
		new Thread(new Runnable() {
			@Override public void run() {
				checkForUpdate();
			}
		}, "Volt update check").start();
	}

	private void checkForUpdate() {
		try {
			final long installed = versionCode(activity.getPackageManager().getPackageInfo(activity.getPackageName(), 0));
			pruneDownloads(installed);
			final int latest = fetchVersion();
			activity.runOnUiThread(new Runnable() {
				@Override public void run() {
					availableVersion = latest > installed ? latest : 0;
					present();
				}
			});
		} catch (IOException | PackageManager.NameNotFoundException e) {
			Log.d("VoltUpdate", "Update check failed", e);
		}
	}

	void pause() {
		resumed = false;
	}

	void close() {
		closed = true;
		if (prompt != null) prompt.dismiss();
		dismissDownloadProgress();
		if (download != null) download.interrupt();
		// Keep a prepared APK across recreation and while the installer may be reading it.
		if (activity.isFinishing() && externalRequest != INSTALL_APK) discardApk();
	}

	private void present() {
		if (!resumed || closed || activity.isFinishing() || download != null || externalRequest != 0) return;
		if (apk != null) {
			startInstaller();
		} else if (availableVersion > offeredVersion && (prompt == null || !prompt.isShowing())) {
			final int version = availableVersion;
			offeredVersion = version;
			Context strings = VoltLanguage.resources(activity);
			prompt = new AlertDialog.Builder(activity)
				.setTitle(strings.getText(R.string.apk_update_title))
				.setMessage(strings.getText(R.string.apk_update_message))
				.setNegativeButton(strings.getText(R.string.apk_update_later), null)
				.setPositiveButton(strings.getText(R.string.apk_update_install), new DialogInterface.OnClickListener() {
					@Override public void onClick(DialogInterface dialog, int which) {
						startDownload(version);
					}
				})
				.show();
		}
	}

	private void startDownload(final int version) {
		final DownloadProgress progress = showDownloadProgress();
		download = new Thread(new Runnable() {
			@Override public void run() {
				File result = null;
				try {
					result = downloadApk(version, progress);
				} catch (IOException | PackageManager.NameNotFoundException e) {
					Log.w("VoltUpdate", "APK download failed", e);
				}
				final File downloaded = result;
				activity.runOnUiThread(new Runnable() {
					@Override public void run() {
						downloadFinished(downloaded);
					}
				});
			}
		}, "Volt APK download");
		download.start();
	}

	private DownloadProgress showDownloadProgress() {
		final Context strings = VoltLanguage.resources(activity);
		View content = activity.getLayoutInflater().inflate(R.layout.apk_update_progress, null);
		final ProgressBar bar = content.findViewById(R.id.apk_update_progress_bar);
		final TextView size = content.findViewById(R.id.apk_update_progress_size);
		downloadDialog = new AlertDialog.Builder(activity)
			.setTitle(strings.getText(R.string.apk_update_downloading))
			.setView(content)
			.setCancelable(false)
			.show();
		DownloadProgress progress = new DownloadProgress() {
			@Override public void update(final long downloaded, final long length) {
				activity.runOnUiThread(new Runnable() {
					@Override public void run() {
						if (downloadDialog == null) return;
						bar.setIndeterminate(length <= 0);
						String amount = Formatter.formatFileSize(strings, downloaded);
						if (length > 0) {
							bar.setMax((int) length);
							bar.setProgress((int) downloaded);
							size.setText(strings.getString(R.string.apk_update_progress_known_size, amount,
								Formatter.formatFileSize(strings, length)));
						} else {
							size.setText(strings.getString(R.string.apk_update_progress_unknown_size, amount));
						}
					}
				});
			}
		};
		progress.update(0, -1);
		return progress;
	}

	private void dismissDownloadProgress() {
		if (downloadDialog == null) return;
		downloadDialog.dismiss();
		downloadDialog = null;
	}

	private void downloadFinished(File downloaded) {
		download = null;
		dismissDownloadProgress();
		if (closed || activity.isFinishing()) {
			if (downloaded != null) downloaded.delete();
			return;
		}
		apk = downloaded;
		if (apk == null) updateFailed();
		else present();
	}

	@SuppressWarnings("deprecation")
	private void startInstaller() {
		try {
			if (Build.VERSION.SDK_INT >= 26 && !activity.getPackageManager().canRequestPackageInstalls()) {
				externalRequest = ALLOW_INSTALL;
				Intent settings = new Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
					Uri.fromParts("package", activity.getPackageName(), null));
				activity.startActivityForResult(settings, ALLOW_INSTALL);
			} else {
				externalRequest = INSTALL_APK;
				Intent install = new Intent(Intent.ACTION_INSTALL_PACKAGE, ApkUpdateProvider.uri(apk))
					.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
					.putExtra(Intent.EXTRA_RETURN_RESULT, true);
				activity.startActivityForResult(install, INSTALL_APK);
			}
		} catch (ActivityNotFoundException | SecurityException e) {
			externalRequest = 0;
			Log.w("VoltUpdate", "Cannot open Android installer", e);
			updateFailed();
		}
	}

	boolean activityResult(int request) {
		if (request != ALLOW_INSTALL && request != INSTALL_APK) return false;
		externalRequest = 0;
		if (request == ALLOW_INSTALL && Build.VERSION.SDK_INT >= 26
				&& activity.getPackageManager().canRequestPackageInstalls()) {
			present();
		} else {
			discardApk();
		}
		return true;
	}

	private void updateFailed() {
		discardApk();
		availableVersion = 0;
		offeredVersion = 0;
		nextCheck = 0;
		Toast.makeText(activity, VoltLanguage.resources(activity).getText(R.string.apk_update_failed),
			Toast.LENGTH_LONG).show();
	}

	private void discardApk() {
		if (apk == null) return;
		activity.revokeUriPermission(ApkUpdateProvider.uri(apk), Intent.FLAG_GRANT_READ_URI_PERMISSION);
		apk.delete();
		apk = null;
	}

	private void pruneDownloads(long installed) {
		File[] files = ApkUpdateProvider.directory(activity).listFiles();
		if (files == null) return;
		long expired = System.currentTimeMillis() - TimeUnit.DAYS.toMillis(1);
		String installedPrefix = "volt-" + installed + "-";
		for (File file : files) {
			if (file.getName().startsWith(installedPrefix) || file.lastModified() < expired) file.delete();
		}
	}

	private static int fetchVersion() throws IOException {
		HttpsURLConnection connection = openRelease("/apk-version");
		try (InputStream in = connection.getInputStream()) {
			ByteArrayOutputStream body = new ByteArrayOutputStream();
			byte[] bytes = new byte[32];
			int count;
			while ((count = in.read(bytes)) != -1) {
				if (body.size() + count > bytes.length) throw new IOException("APK version response is too large");
				body.write(bytes, 0, count);
			}
			String version = new String(body.toByteArray(), StandardCharsets.US_ASCII).trim();
			if (!version.matches("[1-9][0-9]{0,9}")) throw new IOException("Invalid APK version");
			try {
				return Integer.parseInt(version);
			} catch (NumberFormatException e) {
				throw new IOException("Invalid APK version", e);
			}
		} finally {
			connection.disconnect();
		}
	}

	private File downloadApk(int version, DownloadProgress progress) throws IOException, PackageManager.NameNotFoundException {
		File directory = ApkUpdateProvider.directory(activity);
		if (!directory.mkdirs() && !directory.isDirectory()) throw new IOException("Cannot create APK cache");
		File file = File.createTempFile("volt-" + version + "-", ".apk", directory);
		boolean valid = false;
		try {
			HttpsURLConnection connection = openRelease(downloadPath(Build.SUPPORTED_ABIS));
			try (InputStream in = connection.getInputStream(); FileOutputStream out = new FileOutputStream(file)) {
				long length = connection.getContentLengthLong();
				if (length > MAX_APK_BYTES) throw new IOException("APK is too large");
				progress.update(0, length);
				long nextProgress = SystemClock.elapsedRealtime() + PROGRESS_INTERVAL_MS;
				byte[] buffer = new byte[64 * 1024];
				long total = 0;
				int count;
				while ((count = in.read(buffer)) != -1) {
					total += count;
					if (total > MAX_APK_BYTES) throw new IOException("APK is too large");
					if (Thread.currentThread().isInterrupted()) throw new IOException("APK download interrupted");
					out.write(buffer, 0, count);
					long now = SystemClock.elapsedRealtime();
					if (now >= nextProgress) {
						progress.update(total, length);
						nextProgress = now + PROGRESS_INTERVAL_MS;
					}
				}
				if (length >= 0 && total != length) throw new IOException("Incomplete APK download");
				progress.update(total, total);
			} finally {
				connection.disconnect();
			}
			validateApk(file, version);
			valid = true;
			return file;
		} finally {
			if (!valid) file.delete();
		}
	}

	private static String downloadPath(String[] abis) {
		String preferred = abis.length == 0 ? "" : abis[0];
		return "arm64-v8a".equals(preferred) || "armeabi-v7a".equals(preferred)
			? "/apk?abi=arm" : "/apk-universal";
	}

	@SuppressWarnings("deprecation")
	private void validateApk(File file, int expectedVersion) throws IOException, PackageManager.NameNotFoundException {
		PackageManager packages = activity.getPackageManager();
		String packageName = activity.getPackageName();
		int flags = Build.VERSION.SDK_INT >= 28 ? PackageManager.GET_SIGNING_CERTIFICATES : PackageManager.GET_SIGNATURES;
		PackageInfo installed = packages.getPackageInfo(packageName, flags);
		PackageInfo update = packages.getPackageArchiveInfo(file.getAbsolutePath(), flags);
		if (update == null || !packageName.equals(update.packageName) || versionCode(update) != expectedVersion
				|| expectedVersion <= versionCode(installed)) {
			throw new IOException("Downloaded APK does not match the update");
		}
		Signature[] currentSigners = signers(installed);
		Signature[] updateSigners = signers(update);
		if (currentSigners == null || currentSigners.length == 0 || updateSigners == null
				|| !new HashSet<>(Arrays.asList(currentSigners)).equals(new HashSet<>(Arrays.asList(updateSigners)))) {
			throw new IOException("Downloaded APK has a different signing certificate");
		}
	}

	@SuppressWarnings("deprecation")
	private static long versionCode(PackageInfo info) {
		return Build.VERSION.SDK_INT >= 28 ? info.getLongVersionCode() : info.versionCode;
	}

	@SuppressWarnings("deprecation")
	private static Signature[] signers(PackageInfo info) {
		if (Build.VERSION.SDK_INT < 28) return info.signatures;
		return info.signingInfo == null ? null : info.signingInfo.getApkContentsSigners();
	}

	private static HttpsURLConnection openRelease(String path) throws IOException {
		URL url = new URL(RELEASE_ORIGIN + path);
		for (int hop = 0; hop < 5; hop++) {
			if (!"https".equals(url.getProtocol())) throw new IOException("Insecure APK release redirect");
			HttpsURLConnection connection = (HttpsURLConnection) url.openConnection();
			boolean accepted = false;
			try {
				connection.setInstanceFollowRedirects(false);
				connection.setUseCaches(false);
				connection.setRequestProperty("Cache-Control", "no-cache");
				connection.setConnectTimeout(15_000);
				connection.setReadTimeout(20_000);
				int status = connection.getResponseCode();
				if (status == 200) {
					accepted = true;
					return connection;
				}
				String redirect = connection.getHeaderField("Location");
				if (status < 300 || status >= 400 || redirect == null) throw new IOException("HTTP " + status);
				url = new URL(url, redirect);
			} finally {
				if (!accepted) connection.disconnect();
			}
		}
		throw new IOException("Too many APK release redirects");
	}
}
