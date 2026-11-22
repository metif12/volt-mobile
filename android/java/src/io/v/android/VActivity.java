// vab copies this over its default activity (the path is vab's; the package
// is Volt's). See mobile/app/platform_android.h for the native side.
package im.volt.android;

import android.Manifest;
import android.app.NativeActivity;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.ActivityNotFoundException;
import android.content.ClipData;
import android.content.ClipDescription;
import android.content.ClipboardManager;
import android.content.Context;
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
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.ext.SdkExtensions;
import android.provider.MediaStore;
import android.provider.Settings;
import android.text.InputType;
import android.view.KeyEvent;
import android.view.View;
import android.view.ViewGroup;
import android.view.ViewTreeObserver;
import android.view.WindowInsets;
import android.view.inputmethod.BaseInputConnection;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputConnection;
import android.view.inputmethod.InputMethodManager;
import android.window.OnBackInvokedCallback;
import android.window.OnBackInvokedDispatcher;
import java.io.ByteArrayOutputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.HashMap;

// NativeActivity has no text input of its own: the IME needs a focused view
// with an input connection. VActivity adds an invisible one and forwards what
// the keyboard commits to the native queue. It also hands Back to the app
// (Android 13+) while the app is not on its root screen; sokol would
// otherwise close the activity on any Back press. And it reports how much of
// the window the keyboard covers: the native surface keeps its size under
// adjustResize (sokol ignores content rect changes), so the app has to leave
// that room at the bottom itself. It reads images from the clipboard and
// opens the system photo picker. ConnectionService owns the WebSocket in
// a separate process and forwards live events to this activity.
public class VActivity extends NativeActivity {
	static {
		System.loadLibrary("v");
	}

	static final int KEY_BACKSPACE = 1;
	static final int KEY_ENTER = 2;
	static final int KEY_BACK = 3;
	static final int KEY_PASTE_IMAGE = 4;
	// The upload limit and the largest side of a photo prepared for chat.
	static final int MAX_IMAGE_BYTES = 4 * 1024 * 1024;
	static final int MAX_PHOTO_SIDE = 2048;
	static final int PICK_PHOTO = 2;
	static final int PHOTO_OK = 0;
	static final int PHOTO_PICKER_FAILED = 1;
	static final int PHOTO_READ_FAILED = 2;

	static native void nativeOnText(byte[] text);
	static native void nativeOnKey(int code);
	static native void nativeOnInsets(int topPixels, int bottomPixels);
	static native void nativeInit();
	static native void nativeOnForeground(boolean foreground);
	static native void nativeOnOpenChat(int chatId, int serverId);
	static native void nativeOnPhotoPicked(int request, int status, byte[] bytes, int width, int height);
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
	// Per chat: the newest message notified, so duplicate messages alert once.
	static final HashMap<Integer, Integer> notifiedIds = new HashMap<Integer, Integer>();
	// Per chat: the lines its notification shows.
	static final HashMap<Integer, ArrayList<String[]>> notifiedLines = new HashMap<Integer, ArrayList<String[]>>();

	private InputView inputView;
	private Object backCallback;
	private boolean backEnabled;
	private int keyboardCovered = -1;
	private int statusBarCovered = -1;
	private ClipboardManager clipboard;
	private int photoRequest;
	private final VoiceCall voiceCall = new VoiceCall(this);
	private static final Handler mainHandler = new Handler(Looper.getMainLooper());
	private static volatile ConnectionClient connection;

	@Override
	protected void onCreate(Bundle savedInstanceState) {
		super.onCreate(savedInstanceState);
		appContext = getApplicationContext();
		connection = new ConnectionClient(this);
		nativeInit();
		createChannels(this);
		if (Build.VERSION.SDK_INT >= 33
				&& checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
			requestPermissions(new String[] {Manifest.permission.POST_NOTIFICATIONS}, 1);
		}
		openChatFrom(getIntent());
		// Got on the UI thread: the render thread has no Java looper.
		clipboard = (ClipboardManager) getSystemService(Context.CLIPBOARD_SERVICE);
		inputView = new InputView(this);
		addContentView(inputView, new ViewGroup.LayoutParams(1, 1));
		final View decor = getWindow().getDecorView();
		decor.getViewTreeObserver().addOnGlobalLayoutListener(new ViewTreeObserver.OnGlobalLayoutListener() {
			public void onGlobalLayout() {
				reportKeyboard();
			}
		});
		decor.setOnApplyWindowInsetsListener(new View.OnApplyWindowInsetsListener() {
			public WindowInsets onApplyWindowInsets(View v, WindowInsets insets) {
				// The visible frame follows the insets once they are laid out.
				v.post(new Runnable() {
					public void run() {
						reportKeyboard();
					}
				});
				return v.onApplyWindowInsets(insets);
			}
		});
	}

	@Override
	protected void onNewIntent(Intent intent) {
		super.onNewIntent(intent);
		setIntent(intent);
		openChatFrom(intent);
	}

	@Override
	protected void onResume() {
		super.onResume();
		ConnectionService.start(this);
		connection.setForeground(true);
		nativeOnForeground(true);
	}

	@Override
	protected void onPause() {
		connection.setForeground(false);
		nativeOnForeground(false);
		super.onPause();
	}

	@Override
	protected void onStop() {
		voiceCall.stop();
		super.onStop();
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

	@Override
	public void onRequestPermissionsResult(int requestCode, String[] permissions, int[] results) {
		super.onRequestPermissionsResult(requestCode, permissions, results);
		if (requestCode == VoiceCall.MIC_PERMISSION) voiceCall.permissionResult();
	}

	@Override
	protected void onDestroy() {
		connection.detach();
		if (photoRequest != 0) {
			nativeOnPhotoPicked(photoRequest, PHOTO_OK, null, 0, 0);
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

	static void createChannels(Context ctx) {
		if (Build.VERSION.SDK_INT < 26) {
			return;
		}
		NotificationManager nm = (NotificationManager) ctx.getSystemService(Context.NOTIFICATION_SERVICE);
		NotificationChannel messages = new NotificationChannel(CHANNEL_MESSAGES, "Messages",
			NotificationManager.IMPORTANCE_HIGH);
		messages.setDescription("New direct messages, group chat messages and mentions");
		nm.createNotificationChannel(messages);
		ConnectionService.createCallChannel(nm);
		NotificationChannel connection = new NotificationChannel(CHANNEL_CONNECTION, "Background connection",
			NotificationManager.IMPORTANCE_MIN);
		connection.setDescription("Shown while Volt stays connected for calls and messages.");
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

	// Called from the app's socket thread through JNI: adds a message to its
	// chat's notification. conversation is empty for direct messages and
	// names the group or channel otherwise.
	static void notifyMessage(final int generation, final int chatId, final int serverId, final int msgId,
			final String sender, final String conversation, final String text, final long timeMs) {
		mainHandler.post(new Runnable() {
			public void run() {
				if (ConnectionService.isRunning(generation)) {
					showMessageNotification(chatId, serverId, msgId, sender, conversation, text, timeMs);
				}
			}
		});
	}

	private static void showMessageNotification(int chatId, int serverId, int msgId, String sender, String conversation,
			String text, long timeMs) {
		Context ctx = appContext;
		if (ctx == null) {
			return;
		}
		ArrayList<String[]> lines;
		synchronized (notifiedIds) {
			Integer last = notifiedIds.get(chatId);
			if (last != null && last >= msgId) {
				return;
			}
			notifiedIds.put(chatId, msgId);
			lines = notifiedLines.get(chatId);
			if (lines == null) {
				lines = new ArrayList<String[]>();
				notifiedLines.put(chatId, lines);
			}
			lines.add(new String[] {sender, text, Long.toString(timeMs)});
			while (lines.size() > NOTIFICATION_LINES) {
				lines.remove(0);
			}
			lines = new ArrayList<String[]>(lines);
		}
		try {
			Notification.MessagingStyle style = new Notification.MessagingStyle("You");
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
			NotificationManager nm = (NotificationManager) ctx.getSystemService(Context.NOTIFICATION_SERVICE);
			nm.notify(NOTIFICATION_TAG, chatId, b.build());
		} catch (Exception e) {
			// No permission, or the system refused: the message is still in the app.
		}
	}

	// Called from the render thread through JNI when a chat is opened: its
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
		synchronized (notifiedIds) {
			notifiedLines.remove(chatId);
		}
		NotificationManager nm = (NotificationManager) ctx.getSystemService(Context.NOTIFICATION_SERVICE);
		nm.cancel(NOTIFICATION_TAG, chatId);
	}

	// Called from the render thread through JNI on sign out: no notification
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
		synchronized (notifiedIds) {
			notifiedIds.clear();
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

	static void clearCallRing(final String id) {
		final ConnectionClient client = connection;
		if (client != null) mainHandler.post(new Runnable() {
			public void run() { client.clearRing(id); }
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

	// Called from the render thread through JNI.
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

	// Report where the status bar and keyboard overlap the native surface.
	void reportKeyboard() {
		View decor = getWindow().getDecorView();
		Rect visible = new Rect();
		decor.getWindowVisibleDisplayFrame(visible);
		int[] origin = new int[2];
		decor.getLocationOnScreen(origin);
		int top = Math.max(0, visible.top - origin[1]);
		int covered = Math.max(0, origin[1] + decor.getHeight() - visible.bottom);
		if (top != statusBarCovered || covered != keyboardCovered) {
			statusBarCovered = top;
			keyboardCovered = covered;
			nativeOnInsets(top, covered);
		}
	}

	// Called from the render thread through JNI.
	public void showKeyboard(final boolean show, final boolean multiline) {
		runOnUiThread(new Runnable() {
			public void run() {
				InputMethodManager imm = (InputMethodManager) getSystemService(Context.INPUT_METHOD_SERVICE);
				if (show) {
					inputView.multiline = multiline;
					inputView.setFocusableInTouchMode(true);
					inputView.requestFocus();
					imm.restartInput(inputView);
					imm.showSoftInput(inputView, InputMethodManager.SHOW_IMPLICIT);
				} else {
					imm.hideSoftInputFromWindow(inputView.getWindowToken(), 0);
				}
			}
		});
	}

	public void resetComposerInput() {
		runOnUiThread(new Runnable() {
			public void run() {
				if (inputView.multiline && inputView.hasFocus()) {
					InputMethodManager imm = (InputMethodManager) getSystemService(Context.INPUT_METHOD_SERVICE);
					imm.restartInput(inputView);
				}
			}
		});
	}

	// Called from the render thread through JNI.
	public void setBackEnabled(final boolean enabled) {
		if (Build.VERSION.SDK_INT < 33) {
			return;
		}
		runOnUiThread(new Runnable() {
			public void run() {
				if (enabled == backEnabled) {
					return;
				}
				backEnabled = enabled;
				OnBackInvokedDispatcher dispatcher = getOnBackInvokedDispatcher();
				if (backCallback == null) {
					backCallback = new OnBackInvokedCallback() {
						public void onBackInvoked() {
							nativeOnKey(KEY_BACK);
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
		});
	}

	// Called from the render thread through JNI. Android 10+ lets only the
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

	// Called from the render thread through JNI: copies the first image on the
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

	// Called from the render thread. Both pickers grant read access to the
	// selected URI without requesting library-wide access.
	public void pickPhoto(final int request) {
		runOnUiThread(new Runnable() {
			public void run() {
				if (isFinishing() || isDestroyed() || photoRequest != 0) {
					nativeOnPhotoPicked(request, PHOTO_PICKER_FAILED, null, 0, 0);
					return;
				}
				photoRequest = request;
				try {
					openPhotoPicker();
				} catch (ActivityNotFoundException | SecurityException e) {
					photoRequest = 0;
					nativeOnPhotoPicked(request, PHOTO_PICKER_FAILED, null, 0, 0);
				}
			}
		});
	}

	private void openPhotoPicker() {
		if (Build.VERSION.SDK_INT >= 33 || (Build.VERSION.SDK_INT >= 30
				&& SdkExtensions.getExtensionVersion(Build.VERSION_CODES.R) >= 2)) {
			try {
				startActivityForResult(new Intent(MediaStore.ACTION_PICK_IMAGES).setType("image/*"), PICK_PHOTO);
				return;
			} catch (ActivityNotFoundException e) {
				// The device may not have the system Photo Picker installed.
			}
		}
		Intent documents = new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE);
		startActivityForResult(documents.setType("image/*"), PICK_PHOTO);
	}

	@Override
	protected void onActivityResult(int requestCode, int resultCode, Intent data) {
		super.onActivityResult(requestCode, resultCode, data);
		if (requestCode != PICK_PHOTO || photoRequest == 0) {
			return;
		}
		final int request = photoRequest;
		photoRequest = 0;
		if (resultCode != RESULT_OK) {
			nativeOnPhotoPicked(request, PHOTO_OK, null, 0, 0);
			return;
		}
		final Uri uri = data == null ? null : data.getData();
		if (uri == null) {
			nativeOnPhotoPicked(request, PHOTO_READ_FAILED, null, 0, 0);
			return;
		}
		// Decoding a photo can involve downloading it from a cloud provider.
		new Thread(new Runnable() {
			public void run() {
				preparePhoto(request, uri);
			}
		}, "Volt photo picker").start();
	}

	// Called from the native attachment worker.
	public static String prepareImagePreview(String source) {
		Context ctx = appContext;
		return ctx == null ? null : ImagePreview.write(source, ctx.getCacheDir());
	}

	private void preparePhoto(int request, Uri uri) {
		Bitmap photo = null;
		try {
			photo = decodePhoto(uri);
			if (photo == null) {
				throw new IOException("Invalid photo");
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
					nativeOnPhotoPicked(request, PHOTO_OK, out.toByteArray(), width, height);
					return;
				}
			}
			nativeOnPhotoPicked(request, PHOTO_READ_FAILED, null, 0, 0);
		} catch (IOException | RuntimeException e) {
			nativeOnPhotoPicked(request, PHOTO_READ_FAILED, null, 0, 0);
		} finally {
			if (photo != null) {
				photo.recycle();
			}
		}
	}

	private Bitmap decodePhoto(Uri uri) throws IOException {
		if (Build.VERSION.SDK_INT >= 28) {
			ImageDecoder.Source source = ImageDecoder.createSource(getContentResolver(), uri);
			return ImageDecoder.decodeBitmap(source, new ImageDecoder.OnHeaderDecodedListener() {
				public void onHeaderDecoded(ImageDecoder decoder, ImageDecoder.ImageInfo info, ImageDecoder.Source source) {
					int width = info.getSize().getWidth();
					int height = info.getSize().getHeight();
					int longest = Math.max(width, height);
					if (longest > MAX_PHOTO_SIDE) {
						double scale = (double) MAX_PHOTO_SIDE / longest;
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
		while (longest / options.inSampleSize > MAX_PHOTO_SIDE) {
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

	// Queue UTF-8 a code point at a time so the native input queue can keep
	// supplementary characters (such as emoji) whole.
	static void sendText(CharSequence text) {
		String s = text.toString();
		int i = 0;
		while (i < s.length()) {
			int cp = s.codePointAt(i);
			int n = Character.charCount(cp);
			if (cp == '\n') {
				nativeOnKey(KEY_ENTER);
			} else if (cp >= 0x20) {
				nativeOnText(new String(Character.toChars(cp)).getBytes(StandardCharsets.UTF_8));
			}
			i += n;
		}
	}

	static class InputView extends View {
		boolean multiline;

		InputView(Context context) {
			super(context);
			setFocusable(true);
			setFocusableInTouchMode(true);
		}

		@Override
		public boolean onCheckIsTextEditor() {
			return true;
		}

		@Override
		public InputConnection onCreateInputConnection(EditorInfo outAttrs) {
			outAttrs.inputType = InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_AUTO_CORRECT
				| InputType.TYPE_TEXT_FLAG_CAP_SENTENCES;
			outAttrs.imeOptions = EditorInfo.IME_FLAG_NO_EXTRACT_UI | EditorInfo.IME_FLAG_NO_FULLSCREEN;
			if (multiline) {
				outAttrs.inputType |= InputType.TYPE_TEXT_FLAG_MULTI_LINE;
				outAttrs.imeOptions |= EditorInfo.IME_FLAG_NO_ENTER_ACTION | EditorInfo.IME_ACTION_NONE;
			} else {
				outAttrs.imeOptions |= EditorInfo.IME_ACTION_SEND;
			}
			return new BaseInputConnection(this, false) {
				// Keyboards with suggestions type into composing text and commit
				// it at the end of a word. The field shows it as it is typed:
				// each change erases the previous composing text and sends the
				// new one.
				private String composing = "";

				private void replaceComposing(String text) {
					int n = composing.codePointCount(0, composing.length());
					for (int i = 0; i < n; i++) {
						nativeOnKey(KEY_BACKSPACE);
					}
					composing = text;
				}

				@Override
				public boolean setComposingText(CharSequence text, int newCursorPosition) {
					String next = text.toString();
					if (!next.equals(composing)) {
						replaceComposing(next);
						sendText(next);
					}
					return true;
				}

				@Override
				public boolean finishComposingText() {
					composing = "";
					return true;
				}

				@Override
				public boolean commitText(CharSequence text, int newCursorPosition) {
					replaceComposing("");
					sendText(text);
					return true;
				}

				@Override
				public boolean deleteSurroundingText(int beforeLength, int afterLength) {
					composing = "";
					for (int i = 0; i < beforeLength; i++) {
						nativeOnKey(KEY_BACKSPACE);
					}
					return true;
				}

				@Override
				public boolean deleteSurroundingTextInCodePoints(int beforeLength, int afterLength) {
					return deleteSurroundingText(beforeLength, afterLength);
				}

				@Override
				public boolean performEditorAction(int action) {
					composing = "";
					nativeOnKey(KEY_ENTER);
					return true;
				}

				@Override
				public boolean sendKeyEvent(KeyEvent event) {
					if (event.getAction() == KeyEvent.ACTION_DOWN) {
						composing = "";
						handleKey(event);
					}
					return true;
				}
			};
		}

		// Hardware keyboards, and IMEs that fall back to key events.
		@Override
		public boolean onKeyDown(int keyCode, KeyEvent event) {
			return handleKey(event) || super.onKeyDown(keyCode, event);
		}

		boolean handleKey(KeyEvent event) {
			if (event.getKeyCode() == KeyEvent.KEYCODE_V && event.isCtrlPressed()
					&& ((VActivity) getContext()).clipboardHasImage()) {
				nativeOnKey(KEY_PASTE_IMAGE);
				return true;
			}
			switch (event.getKeyCode()) {
				case KeyEvent.KEYCODE_DEL:
					nativeOnKey(KEY_BACKSPACE);
					return true;
				case KeyEvent.KEYCODE_ENTER:
				case KeyEvent.KEYCODE_NUMPAD_ENTER:
					nativeOnKey(KEY_ENTER);
					return true;
				default:
					int cp = event.getUnicodeChar();
					if (cp > 0) {
						sendText(new String(Character.toChars(cp)));
						return true;
					}
					return false;
			}
		}
	}
}
