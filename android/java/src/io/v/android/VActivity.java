// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

// vab copies this over its default activity (the path is vab's; the package
// is Volt's). See mobile/app/platform_android.h for the native side.
package im.volt.android;

import android.Manifest;
import android.app.Activity;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.ActivityNotFoundException;
import android.content.ClipData;
import android.content.ClipDescription;
import android.content.ClipboardManager;
import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.ImageDecoder;
import android.graphics.Matrix;
import android.graphics.Rect;
import android.media.ExifInterface;
import android.media.MediaScannerConnection;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Environment;
import android.os.Handler;
import android.os.Looper;
import android.os.Process;
import android.os.ext.SdkExtensions;
import android.provider.MediaStore;
import android.provider.OpenableColumns;
import android.provider.Settings;
import android.text.TextUtils;
import android.window.OnBackInvokedCallback;
import android.window.OnBackInvokedDispatcher;
import android.widget.Toast;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.HashMap;

public class VActivity extends Activity {
	static {
		System.loadLibrary("v");
	}

	// The upload limit and the largest side of a photo prepared for chat.
	static final int MAX_IMAGE_BYTES = 4 * 1024 * 1024;
	// sticker_upload_limit in mobile/app/sticker_packs.v.
	static final int STICKER_PNG_LIMIT = 512 * 1024;
	static final int MAX_PHOTO_SIDE = 2048;
	static final int PICK_PHOTO = 2;
	static final int PICK_FILE = 10;
	static final int CAPTURE_MEDIA = 12;
	static final int CAMERA_PERMISSION = 13;
	static final int CAPTURE_STORAGE_PERMISSION = 14;
	// The server upload limit for documents (max_document_bytes in attachments.v).
	static final long MAX_DOCUMENT_BYTES = 32L * 1024 * 1024;
	static final int PHOTO_OK = 0;
	static final int PHOTO_PICKER_FAILED = 1;
	static final int PHOTO_READ_FAILED = 2;
	static final int PHOTO_TOO_LARGE = 8;

	static native void nativeStartUi(String filesDir, String versionName, String emoteFiles, byte[] emojiShortcodes);
	static native void nativeRenderUi(double width, double height);
	static native void nativeDrainInbox();
	static native void nativeUiEvent(byte[] action);
	static native void nativeUiTimer(long id);
	static native void nativeInit();
	static native void nativeOnForeground(boolean foreground);
	static native void nativeOnOpenChat(int chatId, int serverId);
	static native void nativeOnPhotoPicked(int request, int status, byte[] bytes, int width, int height, int duration);
	static void photoPicked(int request, int status, byte[] bytes, int width, int height) {
		nativeOnPhotoPicked(request, status, bytes, width, height, 0);
	}
	static native void nativeOnDocumentPicked(int request, int status, String name, byte[] bytes);
	static native void nativeOnGallerySaved(int result);
	static native void nativeOnVoiceEvent(int generation, String kind, byte[] value);
	static native boolean nativeStartConnection(String path, int generation);
	static native void nativeStopConnection();

	static final String CHANNEL_MESSAGES = "messages";
	static final String CHANNEL_CONNECTION = "connection";
	static final String EXTRA_CHAT_ID = "im.volt.android.chat_id";
	static final String EXTRA_SERVER_ID = "im.volt.android.server_id";
	static final String NOTIFICATION_TAG = "chat";
	static final int CONNECTION_NOTIFICATION_ID = 1;
	// Lines a chat's notification shows, newest last.
	static final int NOTIFICATION_LINES = 6;

	// The application context, for calls from native threads that may run
	// while no activity exists.
	static Context appContext;
	// Per chat: the lines its notification shows.
	static final HashMap<Integer, ArrayList<String[]>> notifiedLines = new HashMap<Integer, ArrayList<String[]>>();

	static volatile VActivity activeActivity;
	private VoltViews voltViews;
	private ConnectionClient connectionClient;
	private Object backCallback;
	private boolean backEnabled;
	private ClipboardManager clipboard;
	private int photoRequest;
	private CircleRecorder circle;
	boolean holdingRecorder;
	private float circleX, circleY;

	@Override public boolean dispatchTouchEvent(android.view.MotionEvent e) {
		int action = e.getActionMasked();
		if (action == android.view.MotionEvent.ACTION_DOWN) {
			circleX = e.getRawX();
			circleY = e.getRawY();
		} else if (holdingRecorder) {
			float distance = 68 * getResources().getDisplayMetrics().density;
			if (action == android.view.MotionEvent.ACTION_CANCEL || circleX - e.getRawX() > distance) {
				holdingRecorder = false;
				if (circle != null) circle.close(0, null);
				else voltViews.event("record_cancel");
			} else if (circleY - e.getRawY() > distance) {
				holdingRecorder = false;
			} else if (action == android.view.MotionEvent.ACTION_UP) {
				holdingRecorder = false;
				if (circle != null) circle.releaseHold();
				else voltViews.event("record_release");
			}
		}
		return super.dispatchTouchEvent(e);
	}
	private int photoPngLimit;
	private final ArrayDeque<byte[]> pendingShares = new ArrayDeque<>();
	private boolean workspaceOpened;
	private final VoiceTranscription transcription = new VoiceTranscription(this);
	private VideoAttachment videoAttachment;
	private final VoiceMessageAudio voiceMessages = new VoiceMessageAudio(this);
	private final MusicPicker music = new MusicPicker(this);
	private TelegramMusic telegramMusic;
	private final VoiceCall voiceCall = new VoiceCall(this);
	private final ApkUpdate apkUpdate = new ApkUpdate(this);
	private static final Handler mainHandler = new Handler(Looper.getMainLooper());
	private static volatile ConnectionClient connection;

	@Override
	protected void onCreate(Bundle savedInstanceState) {
		super.onCreate(savedInstanceState);
		apkUpdate.restore(savedInstanceState);
		appContext = getApplicationContext();
		connectionClient = new ConnectionClient(this);
		connection = connectionClient;
		nativeInit();
		io.v.ui.AudioPlayer.init(this);
		createChannels(this);
		if (Build.VERSION.SDK_INT >= 33
				&& checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
			requestPermissions(new String[] {Manifest.permission.POST_NOTIFICATIONS}, 1);
		}
		openChatFrom(getIntent());
		clipboard = (ClipboardManager) getSystemService(Context.CLIPBOARD_SERVICE);
		voltViews = new VoltViews(this);
		activeActivity = this;
		setContentView(voltViews.root);
		nativeStartUi(getFilesDir().getAbsolutePath(), installedVersionName(), bundledEmotes(), bundledEmojiShortcodes());
		if (savedInstanceState == null) receiveShare(getIntent());
	}

	private String bundledEmotes() {
		try {
			String[] files = getAssets().list("emotes");
			return files == null ? "" : TextUtils.join("\n", files);
		} catch (IOException e) {
			return "";
		}
	}

	// Raw UTF-8: JNI's modified UTF-8 strings would mangle emoji outside the BMP.
	private byte[] bundledEmojiShortcodes() {
		try (InputStream in = getAssets().open("emoji_shortcodes.txt")) {
			ByteArrayOutputStream out = new ByteArrayOutputStream();
			byte[] buffer = new byte[65536];
			for (int n; (n = in.read(buffer)) > 0;) out.write(buffer, 0, n);
			return out.toByteArray();
		} catch (IOException e) {
			return new byte[0];
		}
	}

	private String installedVersionName() {
		try {
			String name = getPackageManager().getPackageInfo(getPackageName(), 0).versionName;
			if (name != null && !name.isEmpty()) return name;
		} catch (PackageManager.NameNotFoundException ignored) {
		}
		return "—";
	}

	@Override
	protected void onNewIntent(Intent intent) {
		super.onNewIntent(intent);
		setIntent(intent);
		openChatFrom(intent);
		receiveShare(intent);
	}

	private void receiveShare(Intent intent) {
		if (intent == null || !Intent.ACTION_SEND.equals(intent.getAction())) return;
		String payload = null;
		try {
			ClipData clip = intent.getClipData();
			ClipData.Item item = clip != null && clip.getItemCount() > 0 ? clip.getItemAt(0) : null;
			String type = intent.getType();
			if ("text/plain".equals(type)) {
				CharSequence value = intent.getCharSequenceExtra(Intent.EXTRA_TEXT);
				if (value == null && item != null) value = item.getText();
				if (value != null && !value.toString().trim().isEmpty()) payload = "text:" + value;
			} else if (type != null) {
				String kind = type.startsWith("image/") ? "photo" : type.startsWith("video/") ? "video"
					: type.startsWith("audio/") ? "music" : null;
				Object stream = intent.getParcelableExtra(Intent.EXTRA_STREAM);
				Uri uri = stream instanceof Uri ? (Uri) stream : item == null ? null : item.getUri();
				if (kind != null && canReadSharedUri(uri)) payload = kind + ":" + uri;
			}
		} catch (RuntimeException ignored) {
			// An exported activity can receive malformed extras.
		}
		if (payload == null) {
			Toast.makeText(this, VoltLanguage.resources(this).getText(R.string.share_open_failed),
				Toast.LENGTH_SHORT).show();
			return;
		}
		pendingShares.addLast(payload.getBytes(StandardCharsets.UTF_8));
		voltViews.requestFrame();
	}

	public byte[] takeShare() {
		return pendingShares.pollFirst();
	}

	private boolean canReadSharedUri(Uri uri) {
		return uri != null && "content".equals(uri.getScheme())
			&& checkUriPermission(uri, Process.myPid(), Process.myUid(),
				Intent.FLAG_GRANT_READ_URI_PERMISSION) == PackageManager.PERMISSION_GRANTED;
	}

	@Override
	protected void onResume() {
		super.onResume();
		ConnectionService.start(this);
		connectionClient.setForeground(true);
		voltViews.setResumed(true);
		nativeOnForeground(true);
		if (workspaceOpened) {
			workspaceOpened = false;
			voltViews.event("web_workspace_return");
		}
		apkUpdate.resume();
	}

	// A browser tab supplies the full web features, including WebRTC and
	// its own cookies and permissions. No credentials are in the intent.
	public boolean openBrowser(String url, boolean workspace) {
		Intent intent = new Intent(Intent.ACTION_VIEW, Uri.parse(url));
		Bundle customTab = new Bundle();
		customTab.putBinder("android.support.customtabs.extra.SESSION", null);
		intent.putExtras(customTab);
		intent.putExtra("android.support.customtabs.extra.TOOLBAR_COLOR", 0xff16181f);
		try {
			startActivity(intent);
			workspaceOpened |= workspace;
			return true;
		} catch (ActivityNotFoundException | SecurityException e) {
			return false;
		}
	}

	@Override
	protected void onPause() {
		apkUpdate.pause();
		connectionClient.setForeground(false);
		voltViews.setResumed(false);
		nativeOnForeground(false);
		super.onPause();
	}

	@Override
	protected void onStop() {
		if (circle != null) circle.close(0, null);
		transcription.interrupt();
		voiceMessages.close();
		super.onStop();
	}

	@Override
	protected void onSaveInstanceState(Bundle state) {
		super.onSaveInstanceState(state);
		apkUpdate.save(state);
	}

	public void startVoice(final int id, final String script, final String action, final String argument) {
		runOnUiThread(new Runnable() {
			public void run() {
				voiceCall.start(id, script, action, argument);
			}
		});
	}

	public void voiceCommand(final int id, final String action, final String argument) {
		runOnUiThread(new Runnable() {
			public void run() {
				voiceCall.command(id, action, argument);
			}
		});
	}

	public void voiceTranscription(int id, String path) {
		if (path.isEmpty()) transcription.cancel(id);
		else transcription.start(id, path);
	}

	public void downloadVoiceTranscriptionModel(int id) {
		transcription.downloadModel(id);
	}

	public boolean importMusic(String path, String source) {
		if (source.isEmpty()) return music.pick(path);
		Uri uri = Uri.parse(source);
		if (!canReadSharedUri(uri)) return false;
		music.importTrack(uri, path);
		return true;
	}

	public boolean openTelegramMusic(String directory) {
		if (isFinishing() || isDestroyed() || telegramMusic != null) return false;
		TelegramMusic importer = new TelegramMusic(this, directory);
		if (!importer.open()) return false;
		telegramMusic = importer;
		return true;
	}

	void telegramMusicClosed(TelegramMusic importer) {
		if (telegramMusic == importer) telegramMusic = null;
	}

	public int voiceMessageCommand(int id, String action, String path) {
		return voiceMessages.command(id, action, path);
	}

	@Override
	public void onRequestPermissionsResult(int requestCode, String[] permissions, int[] results) {
		super.onRequestPermissionsResult(requestCode, permissions, results);
		if (requestCode == CircleRecorder.PERMISSION && circle != null) circle.show();
		if (requestCode == VoiceCall.MIC_PERMISSION) voiceCall.permissionResult();
		if (requestCode == VoiceCall.CAMERA_PERMISSION) voiceCall.cameraPermissionResult();
		if (requestCode == VoiceMessageAudio.MIC_PERMISSION) voiceMessages.permissionResult();
		if (requestCode == GALLERY_PERMISSION) {
			String path = pendingGalleryPath;
			boolean video = pendingGalleryVideo;
			pendingGalleryPath = null;
			if (path == null) return;
			if (results.length > 0 && results[0] == PackageManager.PERMISSION_GRANTED) {
				saveToGalleryInBackground(path, video);
			} else {
				nativeOnGallerySaved(GALLERY_NO_PERMISSION);
			}
		}
		if (requestCode == CAMERA_PERMISSION) {
			if (results.length > 0 && results[0] == PackageManager.PERMISSION_GRANTED) {
				openCamera(pendingCaptureVideo);
			} else if (photoRequest != 0) {
				int request = photoRequest;
				photoRequest = 0;
				photoPicked(request, PHOTO_PICKER_FAILED, null, 0, 0);
			}
		}
		if (requestCode == CAPTURE_STORAGE_PERMISSION) {
			if (results.length > 0 && results[0] == PackageManager.PERMISSION_GRANTED) {
				openCamera(false);
			} else if (photoRequest != 0) {
				int request = photoRequest;
				photoRequest = 0;
				photoPicked(request, PHOTO_PICKER_FAILED, null, 0, 0);
			}
		}
	}

	@Override
	protected void onDestroy() {
		if (circle != null) circle.close(0, null);
		if (voiceCall.stop()) nativeDrainInbox();
		if (telegramMusic != null) telegramMusic.close();
		apkUpdate.close();
		transcription.destroy();
		voiceMessages.destroy();
		io.v.ui.AudioPlayer.release();
		music.picked(RESULT_CANCELED, null);
		if (videoAttachment != null) videoAttachment.cancel();
		if (activeActivity == this) activeActivity = null;
		voltViews.close();
		connectionClient.detach();
		if (connection == connectionClient) connection = null;
		if (photoRequest != 0) {
			photoPicked(photoRequest, PHOTO_OK, null, 0, 0);
		}
		super.onDestroy();
	}

	// openChatFrom hands a tapped notification's chat to the app.
	void openChatFrom(Intent intent) {
		if (intent == null) {
			return;
		}
		int chatId = intent.getIntExtra(EXTRA_CHAT_ID, 0);
		if (chatId > 0) {
			nativeOnOpenChat(chatId, intent.getIntExtra(EXTRA_SERVER_ID, 0));
			// Handled once, not again when the activity is recreated.
			intent.removeExtra(EXTRA_CHAT_ID);
		}
	}

	static String systemLanguage() {
		return VoltLanguage.systemLanguage();
	}

	static void refreshVoltLanguage() {
		Context context = appContext;
		if (context != null) {
			createChannels(context);
			ConnectionService.start(context);
		}
	}

	static void createChannels(Context ctx) {
		if (Build.VERSION.SDK_INT < 26) {
			return;
		}
		NotificationManager nm = (NotificationManager) ctx.getSystemService(Context.NOTIFICATION_SERVICE);
		Context strings = VoltLanguage.resources(ctx);
		NotificationChannel messages = new NotificationChannel(CHANNEL_MESSAGES, strings.getText(R.string.messages_channel),
			NotificationManager.IMPORTANCE_HIGH);
		messages.setDescription(strings.getString(R.string.messages_channel_description));
		nm.createNotificationChannel(messages);
		ConnectionService.createCallChannel(nm, strings.getText(R.string.call_channel));
		VoiceCallService.createChannel(nm, strings.getText(R.string.ongoing_call_channel));
		NotificationChannel connection = new NotificationChannel(CHANNEL_CONNECTION, strings.getText(R.string.connection_channel),
			NotificationManager.IMPORTANCE_MIN);
		connection.setDescription(strings.getString(R.string.connection_channel_description));
		connection.setShowBadge(false);
		nm.createNotificationChannel(connection);
	}

	static Notification.Builder builder(Context ctx, String channel) {
		if (Build.VERSION.SDK_INT >= 26) {
			return new Notification.Builder(ctx, channel);
		}
		return new Notification.Builder(ctx);
	}

	static PendingIntent openIntent(Context ctx, int chatId, int serverId) {
		Intent intent = new Intent(ctx, VActivity.class);
		intent.setAction(Intent.ACTION_MAIN);
		intent.addCategory(Intent.CATEGORY_LAUNCHER);
		intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
		if (chatId > 0) {
			// A distinct action per chat keeps their PendingIntents apart.
			intent.setAction("im.volt.android.OPEN_CHAT." + chatId);
			intent.putExtra(EXTRA_CHAT_ID, chatId);
			intent.putExtra(EXTRA_SERVER_ID, serverId);
		}
		return PendingIntent.getActivity(ctx, chatId, intent,
			PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
	}

	// Called on the service's single notification worker. Only acknowledge
	// a message after Android accepts it, so a failed post can be retried.
	static boolean notifyMessage(int generation, int userId, int chatId, int serverId, int msgId,
			String sender, String conversation, String text, long timeMs) {
		Context ctx = appContext;
		if (ctx == null || !ConnectionService.isRunning(generation)) return false;
		try {
			android.content.SharedPreferences delivered =
				ctx.getSharedPreferences("message-alerts-" + userId, Context.MODE_PRIVATE);
			String key = Integer.toString(chatId);
			if (delivered.getInt(key, 0) >= msgId) return true;
			NotificationManager nm = ctx.getSystemService(NotificationManager.class);
			if (!nm.areNotificationsEnabled()) return false;
			if (Build.VERSION.SDK_INT >= 26) {
				NotificationChannel channel = nm.getNotificationChannel(CHANNEL_MESSAGES);
				if (channel == null || channel.getImportance() == NotificationManager.IMPORTANCE_NONE) return false;
			}
			ArrayList<String[]> lines;
			synchronized (notifiedLines) {
				ArrayList<String[]> previous = notifiedLines.get(chatId);
				lines = previous == null ? new ArrayList<String[]>() : new ArrayList<String[]>(previous);
			}
			lines.add(new String[] {sender, text, Long.toString(timeMs)});
			while (lines.size() > NOTIFICATION_LINES) lines.remove(0);
			Notification.MessagingStyle style = new Notification.MessagingStyle(
				VoltLanguage.resources(ctx).getText(R.string.notification_you));
			if (!conversation.isEmpty()) {
				style.setConversationTitle(conversation);
				if (Build.VERSION.SDK_INT >= 28) {
					style.setGroupConversation(true);
				}
			}
			for (String[] line : lines) {
				style.addMessage(line[1], Long.parseLong(line[2]), line[0]);
			}
			Notification.Builder b = builder(ctx, CHANNEL_MESSAGES)
				.setSmallIcon(R.drawable.ic_notification)
				.setColor(0xff06a7ff)
				.setContentTitle(conversation.isEmpty() ? sender : conversation)
				.setContentText(conversation.isEmpty() ? text : sender + ": " + text)
				.setStyle(style)
				.setWhen(timeMs)
				.setShowWhen(true)
				.setAutoCancel(true)
				.setCategory(Notification.CATEGORY_MESSAGE)
				.setContentIntent(openIntent(ctx, chatId, serverId));
			if (Build.VERSION.SDK_INT < 26) {
				b.setPriority(Notification.PRIORITY_HIGH).setDefaults(Notification.DEFAULT_ALL);
			}
			synchronized (notifiedLines) {
				if (!ConnectionService.isRunning(generation)) return false;
				if (ConnectionService.currentViewing() != chatId) {
					nm.notify(NOTIFICATION_TAG, chatId, b.build());
					notifiedLines.put(chatId, lines);
				}
				delivered.edit().putInt(key, msgId).apply();
			}
			return true;
		} catch (RuntimeException e) {
			android.util.Log.w("Volt", "Could not post message notification", e);
			return false;
		}
	}

	// Called from V through JNI when a chat is opened: its
	// messages have been seen.
	static void cancelChatNotification(final int chatId) {
		Context ctx = appContext;
		if (ctx == null) {
			return;
		}
		final ConnectionClient client = connection;
		if (client != null) mainHandler.post(new Runnable() {
			public void run() { client.seenChat(chatId); }
		});
		synchronized (notifiedLines) {
			notifiedLines.remove(chatId);
		}
		NotificationManager nm = (NotificationManager) ctx.getSystemService(Context.NOTIFICATION_SERVICE);
		nm.cancel(NOTIFICATION_TAG, chatId);
	}

	// Called from V through JNI by the "Use nice emoji" setting.
	static void toggleNiceEmoji() {
		new Handler(Looper.getMainLooper()).post(new Runnable() {
			@Override public void run() { VoltEmoji.toggle(); }
		});
	}

	// The setting's state for V: VoltEmoji.STATE_OFF, STATE_FAILED, a download
	// percentage, or STATE_READY.
	static int niceEmojiState() {
		return VoltEmoji.state();
	}

	// Called from V through JNI on sign out: no notification
	// of the old account stays behind.
	static void cancelAllNotifications() {
		Context ctx = appContext;
		if (ctx == null) {
			return;
		}
		clearMessageNotificationHistory();
		NotificationManager nm = (NotificationManager) ctx.getSystemService(Context.NOTIFICATION_SERVICE);
		nm.cancelAll();
	}

	static void clearMessageNotificationHistory() {
		synchronized (notifiedLines) {
			notifiedLines.clear();
		}
	}

	static void setConnectionService(final boolean run, int session) {
		final ConnectionClient client = connection;
		if (client != null) {
			client.setEnabled(run, session);
			mainHandler.post(new Runnable() {
				public void run() { client.connect(run); }
			});
		}
	}

	static void setViewing(final int viewing) {
		final ConnectionClient client = connection;
		if (client != null) mainHandler.post(new Runnable() {
			public void run() { client.setViewing(viewing); }
		});
	}

	static void setCallRing(final String id, final boolean ringing) {
		final ConnectionClient client = connection;
		if (client != null) mainHandler.post(new Runnable() {
			public void run() { client.setCallRing(id, ringing); }
		});
	}

	static byte[] nextSocketFrame(int session) {
		ConnectionClient client = connection;
		return client == null ? null : client.nextFrame(session);
	}

	static int serviceViewing() {
		return ConnectionService.currentViewing();
	}

	static void deliverSocketFrame(int generation, byte[] frame, String id, String caller, int kind, long expiresAt) {
		ConnectionService.deliver(generation, frame, id, caller, kind, expiresAt);
	}

	// Called from V through JNI.
	static void openNotificationSettings() {
		Context ctx = appContext;
		if (ctx == null) {
			return;
		}
		Intent intent;
		if (Build.VERSION.SDK_INT >= 26) {
			intent = new Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS);
			intent.putExtra(Settings.EXTRA_APP_PACKAGE, ctx.getPackageName());
		} else {
			intent = new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
				Uri.parse("package:" + ctx.getPackageName()));
		}
		intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
		try {
			ctx.startActivity(intent);
		} catch (Exception e) {
		}
	}

	static void openBatterySettings() {
		Context ctx = appContext;
		if (ctx == null) return;
		Intent intent = new Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
			.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
		try {
			ctx.startActivity(intent);
		} catch (ActivityNotFoundException e) {
		}
	}

	static void requestVoltFrame() {
		VActivity activity = activeActivity;
		if (activity != null) activity.voltViews.requestFrame();
	}

	static void renderVoltTree(byte[] data) {
		activeActivity.voltViews.render(data);
	}

	static byte[] voltText(String id) {
		return activeActivity == null ? null : activeActivity.voltViews.text(id);
	}

	static void setVoltText(String id, String text) {
		if (activeActivity != null) activeActivity.voltViews.setText(id, text);
	}

	static void focusVoltField(String id) {
		if (activeActivity != null) activeActivity.voltViews.focus(id);
	}

	static double voltScrollOffset(String id) {
		return activeActivity.voltViews.scrollOffset(id);
	}

	static void scrollVoltTo(String id, double offset) {
		activeActivity.voltViews.scrollTo(id, offset);
	}

	static double measureVoltText(String text, double size, String family, int flags) {
		return activeActivity.voltViews.measure(text, size, family, flags);
	}

	static void scheduleVoltTimer(final long id, long delay) {
		mainHandler.postDelayed(new Runnable() {
			public void run() {
				nativeUiTimer(id);
			}
		}, delay);
	}

	public void setBackEnabled(boolean enabled) {
		if (enabled == backEnabled) return;
		backEnabled = enabled;
		if (Build.VERSION.SDK_INT >= 33) {
			OnBackInvokedDispatcher dispatcher = getOnBackInvokedDispatcher();
			if (backCallback == null) {
				backCallback = new OnBackInvokedCallback() {
					public void onBackInvoked() {
						if (circle != null) circle.close(0, null);
						else voltViews.event("back");
					}
				};
			}
			if (enabled) {
				dispatcher.registerOnBackInvokedCallback(OnBackInvokedDispatcher.PRIORITY_DEFAULT,
					(OnBackInvokedCallback) backCallback);
			} else {
				dispatcher.unregisterOnBackInvokedCallback((OnBackInvokedCallback) backCallback);
			}
		}
	}

	@Override
	public void onBackPressed() {
		if (backEnabled) {
			if (circle != null) circle.close(0, null);
			else voltViews.event("back");
		} else {
			super.onBackPressed();
		}
	}

	// Called from V through JNI. Android 10+ lets only the
	// focused app read the clipboard, which the app is while it asks.
	public boolean clipboardHasImage() {
		ClipDescription description = clipboard == null ? null : clipboard.getPrimaryClipDescription();
		if (description == null) {
			return false;
		}
		for (int i = 0; i < description.getMimeTypeCount(); i++) {
			if (description.getMimeType(i).startsWith("image/")) {
				return true;
			}
		}
		return false;
	}

	// Called from V through JNI: copies the first image on the
	// clipboard, as it was encoded, to path. Copying stops soon after the
	// size limit; the app reports a file over it as too large.
	public boolean saveClipboardImage(String path) {
		ClipData clip = clipboard == null ? null : clipboard.getPrimaryClip();
		if (clip == null) {
			return false;
		}
		for (int i = 0; i < clip.getItemCount(); i++) {
			Uri uri = clip.getItemAt(i).getUri();
			if (uri == null) {
				continue;
			}
			String type = getContentResolver().getType(uri);
			if (type == null || !type.startsWith("image/")) {
				continue;
			}
			try (InputStream in = getContentResolver().openInputStream(uri);
					OutputStream out = new FileOutputStream(path)) {
				if (in == null) {
					continue;
				}
				byte[] buf = new byte[64 * 1024];
				int total = 0;
				int n;
				while (total <= MAX_IMAGE_BYTES && (n = in.read(buf)) > 0) {
					out.write(buf, 0, n);
					total += n;
				}
				return total > 0;
			} catch (Exception e) {
				return false;
			}
		}
		return false;
	}

	// Called from V. Both pickers grant read access to the
	// selected URI without requesting library-wide access.
	public void pickPhoto(final int request, final int pngLimit) {
		runOnUiThread(new Runnable() {
			public void run() {
				if (isFinishing() || isDestroyed() || photoRequest != 0 || videoAttachment != null) {
					photoPicked(request, PHOTO_PICKER_FAILED, null, 0, 0);
					return;
				}
				photoRequest = request;
				photoPngLimit = pngLimit;
				try {
					openPhotoPicker();
				} catch (ActivityNotFoundException | SecurityException e) {
					photoRequest = 0;
					photoPicked(request, PHOTO_PICKER_FAILED, null, 0, 0);
				}
			}
		});
	}

	private void openPhotoPicker() {
		if (Build.VERSION.SDK_INT >= 33 || (Build.VERSION.SDK_INT >= 30
				&& SdkExtensions.getExtensionVersion(Build.VERSION_CODES.R) >= 2)) {
			try {
				Intent photos = new Intent(MediaStore.ACTION_PICK_IMAGES);
				if (photoPngLimit > 0) photos.setType("image/*");
				startActivityForResult(photos, PICK_PHOTO);
				return;
			} catch (ActivityNotFoundException e) {
				// The device may not have the system Photo Picker installed.
			}
		}
		Intent documents = new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE);
		if (photoPngLimit > 0) documents.setType("image/*");
		else documents.setType("*/*").putExtra(Intent.EXTRA_MIME_TYPES, new String[] {"image/*", "video/*"});
		startActivityForResult(documents, PICK_PHOTO);
	}

	// Called from V: the system document picker, for attachment uploads.
	public void pickFile(final int request) {
		runOnUiThread(new Runnable() {
			public void run() {
				if (isFinishing() || isDestroyed() || photoRequest != 0 || videoAttachment != null) {
					photoPicked(request, PHOTO_PICKER_FAILED, null, 0, 0);
					return;
				}
				photoRequest = request;
				try {
					Intent intent = new Intent(Intent.ACTION_OPEN_DOCUMENT);
					intent.addCategory(Intent.CATEGORY_OPENABLE);
					intent.setType("*/*");
					startActivityForResult(intent, PICK_FILE);
				} catch (ActivityNotFoundException | SecurityException e) {
					photoRequest = 0;
					photoPicked(request, PHOTO_PICKER_FAILED, null, 0, 0);
				}
			}
		});
	}

	private void publishDocument(final int request, final Uri uri) {
		String name = documentName(uri);
		byte[] bytes = null;
		int status = PHOTO_READ_FAILED;
		try (InputStream in = getContentResolver().openInputStream(uri)) {
			if (in != null) {
				ByteArrayOutputStream out = new ByteArrayOutputStream();
				byte[] buffer = new byte[64 * 1024];
				long total = 0;
				int read;
				while ((read = in.read(buffer)) > 0) {
					total += read;
					if (total > MAX_DOCUMENT_BYTES) {
						out = null;
						status = PHOTO_TOO_LARGE;
						break;
					}
					out.write(buffer, 0, read);
				}
				if (out != null) {
					bytes = out.toByteArray();
					status = PHOTO_OK;
				}
			}
		} catch (IOException | RuntimeException e) {
			bytes = null;
			status = PHOTO_READ_FAILED;
		}
		nativeOnDocumentPicked(request, status, name, bytes);
	}

	private String documentName(Uri uri) {
		try (Cursor cursor = getContentResolver().query(uri, null, null, null, null)) {
			if (cursor != null && cursor.moveToFirst()) {
				int column = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME);
				if (column >= 0) {
					String name = cursor.getString(column);
					if (name != null && !name.isEmpty()) return name;
				}
			}
		} catch (RuntimeException e) {
			// Fall back to the URI's last segment.
		}
		String fallback = uri.getLastPathSegment();
		return fallback == null ? "file" : fallback;
	}

	private boolean pendingCaptureVideo;
	private Uri pendingCaptureUri;

	// Called from V: the device camera, for a photo or a video.
	public void captureMedia(final int request, final boolean video) {
		runOnUiThread(new Runnable() {
			public void run() {
				if (isFinishing() || isDestroyed() || photoRequest != 0 || videoAttachment != null) {
					photoPicked(request, PHOTO_PICKER_FAILED, null, 0, 0);
					return;
				}
				photoRequest = request;
				pendingCaptureVideo = video;
				if (checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
					requestPermissions(new String[] {Manifest.permission.CAMERA}, CAMERA_PERMISSION);
					return;
				}
				openCamera(video);
			}
		});
	}

	private void openCamera(boolean video) {
		int request = photoRequest;
		if (request == 0) return;
		if (!video && Build.VERSION.SDK_INT < 29
				&& checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) != PackageManager.PERMISSION_GRANTED) {
			requestPermissions(new String[] {Manifest.permission.WRITE_EXTERNAL_STORAGE}, CAPTURE_STORAGE_PERMISSION);
			return;
		}
		try {
			Intent intent;
			if (video) {
				intent = new Intent(MediaStore.ACTION_VIDEO_CAPTURE);
				intent.putExtra(MediaStore.EXTRA_DURATION_LIMIT, 120);
				intent.putExtra(MediaStore.EXTRA_SIZE_LIMIT, 128L * 1024 * 1024);
			} else {
				intent = new Intent(MediaStore.ACTION_IMAGE_CAPTURE);
				ContentValues values = new ContentValues();
				values.put(MediaStore.MediaColumns.DISPLAY_NAME, "photo-" + System.currentTimeMillis() + ".jpg");
				values.put(MediaStore.MediaColumns.MIME_TYPE, "image/jpeg");
				pendingCaptureUri = getContentResolver().insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values);
				if (pendingCaptureUri == null) {
					photoRequest = 0;
					photoPicked(request, PHOTO_READ_FAILED, null, 0, 0);
					return;
				}
				intent.putExtra(MediaStore.EXTRA_OUTPUT, pendingCaptureUri);
			}
			startActivityForResult(intent, CAPTURE_MEDIA);
		} catch (ActivityNotFoundException | SecurityException e) {
			photoRequest = 0;
			pendingCaptureUri = null;
			photoPicked(request, PHOTO_PICKER_FAILED, null, 0, 0);
		}
	}

	@Override
	protected void onActivityResult(int requestCode, int resultCode, Intent data) {
		super.onActivityResult(requestCode, resultCode, data);
		if (apkUpdate.activityResult(requestCode)) return;
		if (requestCode == MusicPicker.PICK_MUSIC) {
			music.picked(resultCode, data);
			return;
		}
		if (requestCode == CAPTURE_MEDIA) {
			final int request = photoRequest;
			photoRequest = 0;
			if (request == 0) return;
			final boolean video = pendingCaptureVideo;
			Uri uri = pendingCaptureUri;
			pendingCaptureUri = null;
			if (resultCode != RESULT_OK) {
				if (uri != null) getContentResolver().delete(uri, null, null);
				photoPicked(request, PHOTO_OK, null, 0, 0);
				return;
			}
			if (uri == null && data != null) uri = data.getData();
			if (uri == null) {
				photoPicked(request, PHOTO_READ_FAILED, null, 0, 0);
				return;
			}
			prepareMedia(request, uri, 0, video);
			return;
		}
		if (requestCode == PICK_FILE) {
			final int request = photoRequest;
			photoRequest = 0;
			if (request == 0) return;
			final Uri uri = resultCode == RESULT_OK && data != null ? data.getData() : null;
			if (uri == null) {
				photoPicked(request, PHOTO_OK, null, 0, 0);
				return;
			}
			new Thread(new Runnable() {
				public void run() {
					publishDocument(request, uri);
				}
			}, "Volt file picker").start();
			return;
		}
		if (requestCode != PICK_PHOTO || photoRequest == 0) {
			return;
		}
		final int request = photoRequest;
		final int pngLimit = photoPngLimit;
		photoRequest = 0;
		if (resultCode != RESULT_OK) {
			photoPicked(request, PHOTO_OK, null, 0, 0);
			return;
		}
		final Uri uri = data == null ? null : data.getData();
		if (uri == null) {
			photoPicked(request, PHOTO_READ_FAILED, null, 0, 0);
			return;
		}
		String mime = getContentResolver().getType(uri);
		prepareMedia(request, uri, pngLimit, pngLimit == 0 && mime != null && mime.startsWith("video/"));
	}

	public void prepareSharedMedia(final int request, String source, boolean video) {
		Uri uri = Uri.parse(source);
		if (isFinishing() || isDestroyed() || photoRequest != 0 || videoAttachment != null || !canReadSharedUri(uri)) {
			photoPicked(request, PHOTO_READ_FAILED, null, 0, 0);
			return;
		}
		prepareMedia(request, uri, 0, video);
	}

	private void prepareMedia(final int request, final Uri uri, final int pngLimit, boolean video) {
		if (video) {
			videoAttachment = new VideoAttachment(this, request);
			videoAttachment.prepare(uri);
			return;
		}
		// Decoding a photo can involve downloading it from a cloud provider.
		new Thread(new Runnable() {
			public void run() {
				preparePhoto(request, uri, pngLimit);
			}
		}, "Volt photo picker").start();
	}

	public void recordCircle(final int request, final String page) {
		runOnUiThread(new Runnable() {
			public void run() {
				if (isFinishing() || isDestroyed() || circle != null || videoAttachment != null) {
					photoPicked(request, 7, null, 0, 0);
					return;
				}
				CirclePlayer.silence();
				circle = new CircleRecorder(VActivity.this, request, page);
				circle.start();
			}
		});
	}

	void circleFinished(int request, int duration, byte[] data) {
		circle = null;
		holdingRecorder = false;
		if (duration > 0 && data != null && data.length > 4 && data[0] == 0x1a) {
			// Older WebViews only record WebM. Normalize it with the attachment encoder.
			videoAttachment = new VideoAttachment(this, request);
			videoAttachment.convertCircle(data, duration);
			return;
		}
		int status = duration == -1 ? 7 : duration < 0 ? 5 : 0;
		nativeOnPhotoPicked(request, status, data, 0, 0, duration);
	}

	void videoPrepared(int request, int status, byte[] video, int duration) {
		videoAttachment = null;
		nativeOnPhotoPicked(request, status, video, 0, 0, duration);
	}

	public void playVideo(final String path) {
		runOnUiThread(new Runnable() {
			public void run() { VideoAttachment.play(VActivity.this, path); }
		});
	}

	// Distinct from VoiceCall's and VoiceMessageAudio's permission requests.
	private static final int GALLERY_PERMISSION = 6;
	static final int GALLERY_SAVED = 0;
	static final int GALLERY_NO_PERMISSION = 1;
	static final int GALLERY_FAILED = 2;
	static final int GALLERY_PENDING = 3;
	private String pendingGalleryPath;
	private boolean pendingGalleryVideo;

	// Called from V: copies a downloaded attachment into the photo gallery.
	// The copy runs off the native thread, so this returns GALLERY_PENDING
	// and the outcome arrives through nativeOnGallerySaved.
	public int saveToGallery(final String path, final boolean video) {
		runOnUiThread(new Runnable() {
			public void run() {
				if (Build.VERSION.SDK_INT < 29
						&& checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) != PackageManager.PERMISSION_GRANTED) {
					if (pendingGalleryPath != null) {
						// A permission request is already showing and will report.
						nativeOnGallerySaved(GALLERY_NO_PERMISSION);
						return;
					}
					pendingGalleryPath = path;
					pendingGalleryVideo = video;
					requestPermissions(new String[] {Manifest.permission.WRITE_EXTERNAL_STORAGE}, GALLERY_PERMISSION);
					return;
				}
				saveToGalleryInBackground(path, video);
			}
		});
		return GALLERY_PENDING;
	}

	private void saveToGalleryInBackground(final String path, final boolean video) {
		new Thread(new Runnable() {
			public void run() {
				nativeOnGallerySaved(saveMediaToGallery(path, video) ? GALLERY_SAVED : GALLERY_FAILED);
			}
		}, "Volt gallery save").start();
	}

	private boolean saveMediaToGallery(String path, boolean video) {
		File source = new File(path);
		if (!source.isFile()) return false;
		String name = source.getName();
		String mime = video ? "video/mp4"
			: name.endsWith(".png") ? "image/png"
			: name.endsWith(".webp") ? "image/webp"
			: name.endsWith(".gif") ? "image/gif" : "image/jpeg";
		try {
			if (Build.VERSION.SDK_INT < 29) {
				File dir = new File(Environment.getExternalStoragePublicDirectory(
					video ? Environment.DIRECTORY_MOVIES : Environment.DIRECTORY_PICTURES), "Volt");
				if (!dir.isDirectory() && !dir.mkdirs()) return false;
				File target = new File(dir, name);
				try (InputStream in = new FileInputStream(source);
						OutputStream out = new FileOutputStream(target)) {
					copyStream(in, out);
				} catch (IOException | RuntimeException e) {
					target.delete();
					throw e;
				}
				MediaScannerConnection.scanFile(this, new String[] {target.getAbsolutePath()}, null, null);
				return true;
			}
			ContentValues values = new ContentValues();
			values.put(MediaStore.MediaColumns.DISPLAY_NAME, name);
			values.put(MediaStore.MediaColumns.MIME_TYPE, mime);
			values.put(MediaStore.MediaColumns.RELATIVE_PATH,
				(video ? Environment.DIRECTORY_MOVIES : Environment.DIRECTORY_PICTURES) + "/Volt");
			values.put(MediaStore.MediaColumns.IS_PENDING, 1);
			Uri target = getContentResolver().insert(video
				? MediaStore.Video.Media.EXTERNAL_CONTENT_URI : MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
				values);
			if (target == null) return false;
			try {
				try (InputStream in = new FileInputStream(source);
						OutputStream out = getContentResolver().openOutputStream(target)) {
					if (out == null) throw new IOException("No gallery stream");
					copyStream(in, out);
				}
				values.clear();
				values.put(MediaStore.MediaColumns.IS_PENDING, 0);
				getContentResolver().update(target, values, null, null);
				return true;
			} catch (IOException | RuntimeException e) {
				// Drop the hidden, partly written gallery entry.
				try {
					getContentResolver().delete(target, null, null);
				} catch (RuntimeException ignored) {
				}
				return false;
			}
		} catch (IOException | RuntimeException e) {
			return false;
		}
	}

	private static void copyStream(InputStream in, OutputStream out) throws IOException {
		byte[] buffer = new byte[64 * 1024];
		int read;
		while ((read = in.read(buffer)) > 0) out.write(buffer, 0, read);
	}

	// Called from the native attachment worker.
	public static String prepareImagePreview(String source) {
		Context ctx = appContext;
		return ctx == null ? null : ImagePreview.write(source, ctx.getCacheDir());
	}

	private void preparePhoto(int request, Uri uri, int pngLimit) {
		Bitmap photo = null;
		try {
			photo = decodePhoto(uri, pngLimit > 0 ? 1024 : MAX_PHOTO_SIDE);
			if (photo == null) {
				throw new IOException("Invalid photo");
			}
			if (pngLimit > 0) {
				prepareWallpaper(request, photo, pngLimit);
				return;
			}
			int width = photo.getWidth();
			int height = photo.getHeight();
			if (photo.hasAlpha()) {
				Bitmap opaque = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888);
				Canvas canvas = new Canvas(opaque);
				canvas.drawColor(Color.WHITE);
				canvas.drawBitmap(photo, 0, 0, null);
				photo.recycle();
				photo = opaque;
			}
			ByteArrayOutputStream out = new ByteArrayOutputStream();
			for (int quality = 88; quality >= 64; quality -= 12) {
				out.reset();
				if (photo.compress(Bitmap.CompressFormat.JPEG, quality, out)
						&& out.size() > 0 && out.size() <= MAX_IMAGE_BYTES) {
					photoPicked(request, PHOTO_OK, out.toByteArray(), width, height);
					return;
				}
			}
			photoPicked(request, PHOTO_READ_FAILED, null, 0, 0);
		} catch (IOException | RuntimeException e) {
			photoPicked(request, PHOTO_READ_FAILED, null, 0, 0);
		} finally {
			if (photo != null) {
				photo.recycle();
			}
		}
	}

	private void prepareWallpaper(int request, Bitmap photo, int limit) {
		ByteArrayOutputStream out = new ByteArrayOutputStream();
		int longest = Math.max(photo.getWidth(), photo.getHeight());
		// Stickers (a 512 KB limit) only show small, so they stay at most 512 px.
		int[] sides = limit <= STICKER_PNG_LIMIT ? new int[] {512, 384, 256} : new int[] {1024, 768, 512, 320};
		for (int maxSide : sides) {
			double scale = Math.min(1.0, (double)maxSide / longest);
			int width = Math.max(1, (int)Math.round(photo.getWidth() * scale));
			int height = Math.max(1, (int)Math.round(photo.getHeight() * scale));
			Bitmap scaled = Bitmap.createScaledBitmap(photo, width, height, true);
			boolean encoded;
			try {
				out.reset();
				encoded = scaled.compress(Bitmap.CompressFormat.PNG, 100, out);
			} finally {
				if (scaled != photo) scaled.recycle();
			}
			if (encoded && out.size() > 0 && out.size() <= limit) {
				photoPicked(request, PHOTO_OK, out.toByteArray(), width, height);
				return;
			}
		}
		photoPicked(request, PHOTO_READ_FAILED, null, 0, 0);
	}

	private Bitmap decodePhoto(Uri uri, final int maxSide) throws IOException {
		if (Build.VERSION.SDK_INT >= 28) {
			ImageDecoder.Source source = ImageDecoder.createSource(getContentResolver(), uri);
			return ImageDecoder.decodeBitmap(source, new ImageDecoder.OnHeaderDecodedListener() {
				public void onHeaderDecoded(ImageDecoder decoder, ImageDecoder.ImageInfo info, ImageDecoder.Source source) {
					int width = info.getSize().getWidth();
					int height = info.getSize().getHeight();
					int longest = Math.max(width, height);
					if (longest > maxSide) {
						double scale = (double)maxSide / longest;
						decoder.setTargetSize(Math.max(1, (int) Math.round(width * scale)),
							Math.max(1, (int) Math.round(height * scale)));
					}
					decoder.setAllocator(ImageDecoder.ALLOCATOR_SOFTWARE);
				}
			});
		}
		BitmapFactory.Options options = new BitmapFactory.Options();
		options.inJustDecodeBounds = true;
		try (InputStream in = getContentResolver().openInputStream(uri)) {
			BitmapFactory.decodeStream(in, null, options);
		}
		options.inJustDecodeBounds = false;
		options.inSampleSize = 1;
		int longest = Math.max(options.outWidth, options.outHeight);
		while (longest / options.inSampleSize > maxSide) {
			options.inSampleSize *= 2;
		}
		Matrix orientation = new Matrix();
		if ("image/jpeg".equals(options.outMimeType)) {
			try (InputStream in = getContentResolver().openInputStream(uri)) {
				if (in != null) {
					ExifInterface exif = new ExifInterface(in);
					orientPhoto(orientation, exif.getAttributeInt(ExifInterface.TAG_ORIENTATION,
						ExifInterface.ORIENTATION_NORMAL));
				}
			}
		}
		try (InputStream in = getContentResolver().openInputStream(uri)) {
			Bitmap bitmap = BitmapFactory.decodeStream(in, null, options);
			if (bitmap == null || orientation.isIdentity()) {
				return bitmap;
			}
			Bitmap rotated = Bitmap.createBitmap(bitmap, 0, 0, bitmap.getWidth(), bitmap.getHeight(), orientation, true);
			bitmap.recycle();
			return rotated;
		}
	}

	private static void orientPhoto(Matrix matrix, int orientation) {
		switch (orientation) {
			case ExifInterface.ORIENTATION_FLIP_HORIZONTAL:
				matrix.setScale(-1, 1);
				break;
			case ExifInterface.ORIENTATION_ROTATE_180:
				matrix.setRotate(180);
				break;
			case ExifInterface.ORIENTATION_FLIP_VERTICAL:
				matrix.setScale(1, -1);
				break;
			case ExifInterface.ORIENTATION_TRANSPOSE:
				matrix.setRotate(90);
				matrix.postScale(-1, 1);
				break;
			case ExifInterface.ORIENTATION_ROTATE_90:
				matrix.setRotate(90);
				break;
			case ExifInterface.ORIENTATION_TRANSVERSE:
				matrix.setRotate(-90);
				matrix.postScale(-1, 1);
				break;
			case ExifInterface.ORIENTATION_ROTATE_270:
				matrix.setRotate(-90);
				break;
		}
	}

}
