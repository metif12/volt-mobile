// vab copies this over its default activity (the path is vab's; the package
// is Volt's). See mobile/app/platform_android.h for the native side.
package im.volt.android;

import android.app.NativeActivity;
import android.content.ClipData;
import android.content.ClipDescription;
import android.content.ClipboardManager;
import android.content.Context;
import android.graphics.Rect;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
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
import java.io.FileOutputStream;
import java.io.InputStream;
import java.io.OutputStream;

// NativeActivity has no text input of its own: the IME needs a focused view
// with an input connection. VActivity adds an invisible one and forwards what
// the keyboard commits to the native queue. It also hands Back to the app
// (Android 13+) while the app is not on its root screen; sokol would
// otherwise close the activity on any Back press. And it reports how much of
// the window the keyboard covers: the native surface keeps its size under
// adjustResize (sokol ignores content rect changes), so the app has to leave
// that room at the bottom itself. Finally, it reads images from the clipboard,
// which the app pastes into chats.
public class VActivity extends NativeActivity {
	static {
		System.loadLibrary("v");
	}

	static final int KEY_BACKSPACE = 1;
	static final int KEY_ENTER = 2;
	static final int KEY_BACK = 3;
	static final int KEY_PASTE_IMAGE = 4;
	// The app's upload limit; a larger clipboard image is not copied at all.
	static final int MAX_IMAGE_BYTES = 4 * 1024 * 1024;

	static native void nativeOnText(String text);
	static native void nativeOnKey(int code);
	static native void nativeOnKeyboard(int coveredPixels);

	private InputView inputView;
	private Object backCallback;
	private boolean backEnabled;
	private int keyboardCovered = -1;
	private ClipboardManager clipboard;

	@Override
	protected void onCreate(Bundle savedInstanceState) {
		super.onCreate(savedInstanceState);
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

	// reportKeyboard sends the height, in surface pixels, of the part of the
	// window below what is still visible: the keyboard, when it is up.
	void reportKeyboard() {
		View decor = getWindow().getDecorView();
		Rect visible = new Rect();
		decor.getWindowVisibleDisplayFrame(visible);
		int[] origin = new int[2];
		decor.getLocationOnScreen(origin);
		int covered = Math.max(0, origin[1] + decor.getHeight() - visible.bottom);
		if (covered != keyboardCovered) {
			keyboardCovered = covered;
			nativeOnKeyboard(covered);
		}
	}

	// Called from the render thread through JNI.
	public void showKeyboard(final boolean show) {
		runOnUiThread(new Runnable() {
			public void run() {
				InputMethodManager imm = (InputMethodManager) getSystemService(Context.INPUT_METHOD_SERVICE);
				if (show) {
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

	// Sends text one code point at a time: JNI's modified UTF-8 would split
	// characters outside the BMP (emoji) into surrogate halves otherwise.
	static void sendText(CharSequence text) {
		String s = text.toString();
		int i = 0;
		while (i < s.length()) {
			int cp = s.codePointAt(i);
			int n = Character.charCount(cp);
			if (cp == '\n') {
				nativeOnKey(KEY_ENTER);
			} else if (cp >= 0x20) {
				nativeOnText(new String(Character.toChars(cp)));
			}
			i += n;
		}
	}

	static class InputView extends View {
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
			outAttrs.imeOptions = EditorInfo.IME_FLAG_NO_EXTRACT_UI | EditorInfo.IME_ACTION_SEND
				| EditorInfo.IME_FLAG_NO_FULLSCREEN;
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
