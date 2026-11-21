// Soft keyboard bridge for Volt's NativeActivity (mobile/android/java).
// VActivity hosts an invisible view with an input connection; the IME's text
// arrives here on the Java UI thread and waits in a queue. A pipe registered
// on the render thread's looper wakes that thread, which asks ui2 for a build
// that takes the queue. Byte 1 is backspace, byte 2 is enter,
// byte 3 is Back (Android 13+, while the app has asked to handle it) and
// byte 4 is Ctrl+V with an image on the clipboard.
#ifndef VOLT_PLATFORM_ANDROID_H
#define VOLT_PLATFORM_ANDROID_H

#include <fcntl.h>
#include <jni.h>
#include <pthread.h>
#include <string.h>
#include <unistd.h>
#include <android/looper.h>
#include <android/native_activity.h>

const void *sapp_android_get_native_activity(void);

#define VOLT_INPUT_CAP 16384

static pthread_mutex_t volt_input_mutex = PTHREAD_MUTEX_INITIALIZER;
static unsigned char volt_input_buf[VOLT_INPUT_CAP];
static int volt_input_len = 0;

static int volt_wake_fds[2] = {-1, -1};
static void (*volt_wake_cb)(void) = NULL;

static int volt_looper_cb(int fd, int events, void *data) {
	(void)events;
	(void)data;
	char drain[64];
	while (read(fd, drain, sizeof(drain)) > 0) {
	}
	if (volt_wake_cb != NULL) {
		volt_wake_cb();
	}
	return 1;
}

// volt_android_install_wake must run on the render thread: it registers the
// wake pipe with that thread's looper, which then runs cb there.
static void volt_android_install_wake(void (*cb)(void)) {
	if (volt_wake_fds[0] >= 0) {
		return;
	}
	ALooper *looper = ALooper_forThread();
	if (looper == NULL || pipe(volt_wake_fds) != 0) {
		return;
	}
	fcntl(volt_wake_fds[0], F_SETFL, O_NONBLOCK);
	fcntl(volt_wake_fds[1], F_SETFL, O_NONBLOCK);
	volt_wake_cb = cb;
	ALooper_addFd(looper, volt_wake_fds[0], ALOOPER_POLL_CALLBACK, ALOOPER_EVENT_INPUT,
		volt_looper_cb, NULL);
}

static void volt_wake(void) {
	if (volt_wake_fds[1] >= 0) {
		unsigned char one = 1;
		ssize_t ignored = write(volt_wake_fds[1], &one, 1);
		(void)ignored;
	}
}

static void volt_input_push(const unsigned char *bytes, int len) {
	pthread_mutex_lock(&volt_input_mutex);
	if (volt_input_len + len <= VOLT_INPUT_CAP) {
		memcpy(volt_input_buf + volt_input_len, bytes, (size_t)len);
		volt_input_len += len;
	}
	pthread_mutex_unlock(&volt_input_mutex);
	volt_wake();
}

// Surface pixels at the bottom of the window the keyboard covers.
static volatile int volt_keyboard_px = 0;

static int volt_android_keyboard_px(void) {
	return volt_keyboard_px;
}

JNIEXPORT void JNICALL Java_im_volt_android_VActivity_nativeOnKeyboard(JNIEnv *env, jclass cls,
		jint covered) {
	(void)env;
	(void)cls;
	volt_keyboard_px = covered > 0 ? (int)covered : 0;
	volt_wake();
}

// volt_android_take_input moves up to cap queued bytes into buf, keeping
// UTF-8 sequences whole, and returns how many it moved.
static int volt_android_take_input(unsigned char *buf, int cap) {
	pthread_mutex_lock(&volt_input_mutex);
	int n = volt_input_len < cap ? volt_input_len : cap;
	while (n > 0 && n < volt_input_len && (volt_input_buf[n] & 0xc0) == 0x80) {
		n--;
	}
	if (n > 0) {
		memcpy(buf, volt_input_buf, (size_t)n);
		memmove(volt_input_buf, volt_input_buf + n, (size_t)(volt_input_len - n));
		volt_input_len -= n;
	}
	pthread_mutex_unlock(&volt_input_mutex);
	return n;
}

JNIEXPORT void JNICALL Java_im_volt_android_VActivity_nativeOnText(JNIEnv *env, jclass cls,
		jstring text) {
	(void)cls;
	if (text == NULL) {
		return;
	}
	const char *utf = (*env)->GetStringUTFChars(env, text, NULL);
	if (utf == NULL) {
		return;
	}
	// Modified UTF-8 only differs for NUL and supplementary characters; the
	// latter are fixed up on the Java side by sending them one at a time.
	int len = (int)strlen(utf);
	unsigned char clean[1024];
	int out = 0;
	for (int i = 0; i < len; i++) {
		unsigned char c = (unsigned char)utf[i];
		if (c >= 1 && c <= 4) {
			continue;
		}
		clean[out++] = c;
		if (out == (int)sizeof(clean)) {
			volt_input_push(clean, out);
			out = 0;
		}
	}
	if (out > 0) {
		volt_input_push(clean, out);
	}
	(*env)->ReleaseStringUTFChars(env, text, utf);
}

JNIEXPORT void JNICALL Java_im_volt_android_VActivity_nativeOnKey(JNIEnv *env, jclass cls,
		jint code) {
	(void)env;
	(void)cls;
	unsigned char c = (unsigned char)code;
	if (c >= 1 && c <= 4) {
		volt_input_push(&c, 1);
	}
}

// volt_android_env returns a JNI environment for the calling thread (the
// render thread), attaching it to the VM if needed; pass the activity and
// `attached` to volt_android_release_env afterwards.
static JNIEnv *volt_android_env(const ANativeActivity **activity_out, int *attached) {
	const ANativeActivity *activity = (const ANativeActivity *)sapp_android_get_native_activity();
	*attached = 0;
	if (activity == NULL || activity->vm == NULL) {
		return NULL;
	}
	JavaVM *vm = activity->vm;
	JNIEnv *env = NULL;
	if ((*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6) != JNI_OK) {
		if ((*vm)->AttachCurrentThread(vm, &env, NULL) != JNI_OK) {
			return NULL;
		}
		*attached = 1;
	}
	*activity_out = activity;
	return env;
}

static void volt_android_release_env(JNIEnv *env, const ANativeActivity *activity, int attached) {
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
	}
	if (attached) {
		(*activity->vm)->DetachCurrentThread(activity->vm);
	}
}

// volt_android_call_bool calls a `void name(boolean)` method of VActivity
// from the render thread.
static void volt_android_call_bool(const char *name, int value) {
	const ANativeActivity *activity = NULL;
	int attached = 0;
	JNIEnv *env = volt_android_env(&activity, &attached);
	if (env == NULL) {
		return;
	}
	jclass cls = (*env)->GetObjectClass(env, activity->clazz);
	jmethodID method = (*env)->GetMethodID(env, cls, name, "(Z)V");
	if (method != NULL) {
		(*env)->CallVoidMethod(env, activity->clazz, method, value ? JNI_TRUE : JNI_FALSE);
	}
	(*env)->DeleteLocalRef(env, cls);
	volt_android_release_env(env, activity, attached);
}

// volt_android_clipboard_has_image asks VActivity whether the clipboard
// holds an image.
static int volt_android_clipboard_has_image(void) {
	const ANativeActivity *activity = NULL;
	int attached = 0;
	JNIEnv *env = volt_android_env(&activity, &attached);
	if (env == NULL) {
		return 0;
	}
	jboolean result = JNI_FALSE;
	jclass cls = (*env)->GetObjectClass(env, activity->clazz);
	jmethodID method = (*env)->GetMethodID(env, cls, "clipboardHasImage", "()Z");
	if (method != NULL) {
		result = (*env)->CallBooleanMethod(env, activity->clazz, method);
	}
	if ((*env)->ExceptionCheck(env)) {
		result = JNI_FALSE;
	}
	(*env)->DeleteLocalRef(env, cls);
	volt_android_release_env(env, activity, attached);
	return result ? 1 : 0;
}

// volt_android_save_clipboard_image has VActivity copy the clipboard's
// image, as it was encoded, to path.
static int volt_android_save_clipboard_image(const char *path) {
	const ANativeActivity *activity = NULL;
	int attached = 0;
	JNIEnv *env = volt_android_env(&activity, &attached);
	if (env == NULL) {
		return 0;
	}
	jboolean result = JNI_FALSE;
	jclass cls = (*env)->GetObjectClass(env, activity->clazz);
	jmethodID method = (*env)->GetMethodID(env, cls, "saveClipboardImage", "(Ljava/lang/String;)Z");
	jstring jpath = (*env)->NewStringUTF(env, path);
	if (method != NULL && jpath != NULL) {
		result = (*env)->CallBooleanMethod(env, activity->clazz, method, jpath);
	}
	if ((*env)->ExceptionCheck(env)) {
		result = JNI_FALSE;
	}
	if (jpath != NULL) {
		(*env)->DeleteLocalRef(env, jpath);
	}
	(*env)->DeleteLocalRef(env, cls);
	volt_android_release_env(env, activity, attached);
	return result ? 1 : 0;
}

static void volt_android_show_keyboard(int show) {
	volt_android_call_bool("showKeyboard", show);
}

static void volt_android_set_back_enabled(int enabled) {
	volt_android_call_bool("setBackEnabled", enabled);
}

#endif
