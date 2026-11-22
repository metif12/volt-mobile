// Soft keyboard bridge for Volt's NativeActivity (mobile/android/java).
// VActivity hosts an invisible view with an input connection; the IME's text
// arrives here on the Java UI thread and waits in a queue. A pipe registered
// on the render thread's looper wakes that thread, which asks ui2 for a build
// that takes the queue. Byte 1 is backspace, byte 2 is enter,
// byte 3 is Back (Android 13+, while the app has asked to handle it) and
// byte 4 is Ctrl+V with an image on the clipboard.
//
// It also carries notifications: VActivity's static methods post them, called
// from the socket process through a class reference kept since nativeInit.
#ifndef VOLT_PLATFORM_ANDROID_H
#define VOLT_PLATFORM_ANDROID_H

#include <fcntl.h>
#include <jni.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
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

// Surface pixels covered by the status bar and by the keyboard.
static volatile int volt_status_bar_px = 0;
static volatile int volt_keyboard_px = 0;

static int volt_android_status_bar_px(void) {
	return volt_status_bar_px;
}

static int volt_android_keyboard_px(void) {
	return volt_keyboard_px;
}

JNIEXPORT void JNICALL Java_im_volt_android_VActivity_nativeOnInsets(JNIEnv *env, jclass cls,
		jint top, jint bottom) {
	(void)env;
	(void)cls;
	volt_status_bar_px = (int)top;
	volt_keyboard_px = (int)bottom;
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
		jbyteArray text) {
	(void)cls;
	jsize len = (*env)->GetArrayLength(env, text);
	unsigned char utf[4];
	if (len > 0 && len <= sizeof(utf)) {
		(*env)->GetByteArrayRegion(env, text, 0, len, (jbyte *)utf);
		volt_input_push(utf, len);
	}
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

// Call a void method of VActivity from the render thread.
static void volt_android_call_activity(const char *name, const char *signature, const jvalue *args) {
	const ANativeActivity *activity = NULL;
	int attached = 0;
	JNIEnv *env = volt_android_env(&activity, &attached);
	if (env == NULL) {
		return;
	}
	jclass cls = (*env)->GetObjectClass(env, activity->clazz);
	jmethodID method = (*env)->GetMethodID(env, cls, name, signature);
	if (method != NULL) {
		(*env)->CallVoidMethodA(env, activity->clazz, method, args);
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

// The picker returns once, from the UI thread on cancellation or from a
// worker after reading a photo. Only the latest request can publish a result.
struct VoltPhotoResult {
	int request;
	int status;
	int width;
	int height;
	int len;
	unsigned char *data;
};

static pthread_mutex_t volt_photo_mutex = PTHREAD_MUTEX_INITIALIZER;
static int volt_photo_request = 0;
static struct VoltPhotoResult volt_photo_result;

static int volt_android_pick_photo(void) {
	const ANativeActivity *activity = NULL;
	int attached = 0;
	JNIEnv *env = volt_android_env(&activity, &attached);
	if (env == NULL) {
		return 0;
	}
	int request = 0;
	jclass cls = (*env)->GetObjectClass(env, activity->clazz);
	jmethodID method = (*env)->GetMethodID(env, cls, "pickPhoto", "(I)V");
	if (method != NULL) {
		pthread_mutex_lock(&volt_photo_mutex);
		request = ++volt_photo_request;
		free(volt_photo_result.data);
		volt_photo_result = (struct VoltPhotoResult){0};
		pthread_mutex_unlock(&volt_photo_mutex);
		(*env)->CallVoidMethod(env, activity->clazz, method, (jint)request);
	}
	if ((*env)->ExceptionCheck(env)) {
		request = 0;
	}
	(*env)->DeleteLocalRef(env, cls);
	volt_android_release_env(env, activity, attached);
	return request;
}

JNIEXPORT void JNICALL Java_im_volt_android_VActivity_nativeOnPhotoPicked(JNIEnv *env, jclass cls,
		jint request, jint status, jbyteArray bytes, jint width, jint height) {
	(void)cls;
	struct VoltPhotoResult result = {.request = request, .status = status, .width = width, .height = height};
	if (bytes != NULL) {
		result.len = (*env)->GetArrayLength(env, bytes);
		result.data = (unsigned char *)malloc((size_t)result.len);
		if (result.data != NULL) {
			(*env)->GetByteArrayRegion(env, bytes, 0, result.len, (jbyte *)result.data);
		} else {
			result.len = 0;
			result.status = 2;
		}
	}
	pthread_mutex_lock(&volt_photo_mutex);
	if (request == volt_photo_request) {
		free(volt_photo_result.data);
		volt_photo_result = result;
	} else {
		free(result.data);
	}
	pthread_mutex_unlock(&volt_photo_mutex);
	volt_wake();
}

static int volt_android_take_photo(struct VoltPhotoResult *result) {
	pthread_mutex_lock(&volt_photo_mutex);
	*result = volt_photo_result;
	volt_photo_result = (struct VoltPhotoResult){0};
	pthread_mutex_unlock(&volt_photo_mutex);
	return result->request != 0;
}

static void volt_android_free_photo(unsigned char *data) {
	free(data);
}

// ── Notifications ─────────────────────────────────────────────────

static JavaVM *volt_vm = NULL;
static jclass volt_activity_class = NULL;
static volatile int volt_foreground = 0;
static pthread_mutex_t volt_open_mutex = PTHREAD_MUTEX_INITIALIZER;
static int volt_open_chat_id = 0;
static int volt_open_server_id = 0;
static _Atomic int volt_connection_generation = 0;

JNIEXPORT void JNICALL Java_im_volt_android_VActivity_nativeInit(JNIEnv *env, jclass cls) {
	if (volt_activity_class == NULL) {
		(*env)->GetJavaVM(env, &volt_vm);
		volt_activity_class = (jclass)(*env)->NewGlobalRef(env, cls);
	}
}

JNIEXPORT void JNICALL Java_im_volt_android_VActivity_nativeOnForeground(JNIEnv *env, jclass cls,
		jboolean foreground) {
	(void)env;
	(void)cls;
	volt_foreground = foreground ? 1 : 0;
	volt_wake();
}

JNIEXPORT void JNICALL Java_im_volt_android_VActivity_nativeOnOpenChat(JNIEnv *env, jclass cls,
		jint chat_id, jint server_id) {
	(void)env;
	(void)cls;
	pthread_mutex_lock(&volt_open_mutex);
	volt_open_chat_id = (int)chat_id;
	volt_open_server_id = (int)server_id;
	pthread_mutex_unlock(&volt_open_mutex);
	volt_wake();
}

static int volt_android_is_foreground(void) {
	return volt_foreground;
}

// volt_android_take_open_chat returns the chat of a tapped notification, once,
// or 0.
static int volt_android_take_open_chat(int *server_id) {
	pthread_mutex_lock(&volt_open_mutex);
	int chat_id = volt_open_chat_id;
	*server_id = volt_open_server_id;
	volt_open_chat_id = 0;
	volt_open_server_id = 0;
	pthread_mutex_unlock(&volt_open_mutex);
	return chat_id;
}

// volt_static_env returns a JNI environment for the calling thread, attaching
// it if needed; *attached says whether to detach afterwards.
static JNIEnv *volt_static_env(int *attached) {
	*attached = 0;
	if (volt_vm == NULL || volt_activity_class == NULL) {
		return NULL;
	}
	JNIEnv *env = NULL;
	if ((*volt_vm)->GetEnv(volt_vm, (void **)&env, JNI_VERSION_1_6) != JNI_OK) {
		if ((*volt_vm)->AttachCurrentThread(volt_vm, &env, NULL) != JNI_OK) {
			return NULL;
		}
		*attached = 1;
	}
	return env;
}

static void volt_static_release(JNIEnv *env, int attached) {
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
	}
	if (attached) {
		(*volt_vm)->DetachCurrentThread(volt_vm);
	}
}

// volt_jstring makes a Java string from UTF-8 through UTF-16: NewStringUTF
// takes modified UTF-8, which has no four-byte sequences (emoji).
static jstring volt_jstring(JNIEnv *env, const char *utf8) {
	const unsigned char *s = (const unsigned char *)utf8;
	size_t len = strlen(utf8);
	jchar *buf = (jchar *)malloc((len + 1) * sizeof(jchar));
	if (buf == NULL) {
		return NULL;
	}
	size_t n = 0;
	size_t i = 0;
	while (i < len) {
		unsigned int c = s[i];
		unsigned int cp = 0xfffd;
		size_t extra = 0;
		if (c < 0x80) {
			cp = c;
		} else if ((c & 0xe0) == 0xc0) {
			cp = c & 0x1f;
			extra = 1;
		} else if ((c & 0xf0) == 0xe0) {
			cp = c & 0x0f;
			extra = 2;
		} else if ((c & 0xf8) == 0xf0) {
			cp = c & 0x07;
			extra = 3;
		}
		i++;
		size_t k = 0;
		while (k < extra && i < len && (s[i] & 0xc0) == 0x80) {
			cp = (cp << 6) | (s[i] & 0x3f);
			i++;
			k++;
		}
		if (k < extra || cp > 0x10ffff || (cp >= 0xd800 && cp <= 0xdfff)) {
			cp = 0xfffd;
		}
		if (cp >= 0x10000) {
			cp -= 0x10000;
			buf[n++] = (jchar)(0xd800 + (cp >> 10));
			buf[n++] = (jchar)(0xdc00 + (cp & 0x3ff));
		} else {
			buf[n++] = (jchar)cp;
		}
	}
	jstring out = (*env)->NewString(env, buf, (jsize)n);
	free(buf);
	return out;
}

static void volt_android_notify(int generation, int chat_id, int server_id, int msg_id, const char *sender,
		const char *conversation, const char *text, long long time_ms) {
	int attached = 0;
	JNIEnv *env = volt_static_env(&attached);
	if (env == NULL) {
		return;
	}
	jmethodID method = (*env)->GetStaticMethodID(env, volt_activity_class, "notifyMessage",
		"(IIIILjava/lang/String;Ljava/lang/String;Ljava/lang/String;J)V");
	jstring jsender = volt_jstring(env, sender);
	jstring jconversation = volt_jstring(env, conversation);
	jstring jtext = volt_jstring(env, text);
	if (method != NULL && jsender != NULL && jconversation != NULL && jtext != NULL) {
		(*env)->CallStaticVoidMethod(env, volt_activity_class, method, (jint)generation, (jint)chat_id,
			(jint)server_id, (jint)msg_id, jsender, jconversation, jtext, (jlong)time_ms);
	}
	if (jsender != NULL) {
		(*env)->DeleteLocalRef(env, jsender);
	}
	if (jconversation != NULL) {
		(*env)->DeleteLocalRef(env, jconversation);
	}
	if (jtext != NULL) {
		(*env)->DeleteLocalRef(env, jtext);
	}
	volt_static_release(env, attached);
}

// volt_static_call calls a static VActivity method taking one int ("(I)V"),
// one boolean ("(Z)V") or nothing ("()V").
static void volt_static_call(const char *name, const char *sig, int value) {
	int attached = 0;
	JNIEnv *env = volt_static_env(&attached);
	if (env == NULL) {
		return;
	}
	jmethodID method = (*env)->GetStaticMethodID(env, volt_activity_class, name, sig);
	if (method != NULL) {
		if (strcmp(sig, "(I)V") == 0) {
			(*env)->CallStaticVoidMethod(env, volt_activity_class, method, (jint)value);
		} else if (strcmp(sig, "(Z)V") == 0) {
			(*env)->CallStaticVoidMethod(env, volt_activity_class, method,
				value ? JNI_TRUE : JNI_FALSE);
		} else {
			(*env)->CallStaticVoidMethod(env, volt_activity_class, method);
		}
	}
	volt_static_release(env, attached);
}

static void volt_android_cancel_chat_notification(int chat_id) {
	volt_static_call("cancelChatNotification", "(I)V", chat_id);
}

static void volt_android_cancel_all_notifications(void) {
	volt_static_call("cancelAllNotifications", "()V", 0);
}

static void volt_android_set_connection_service(int run, int session) {
	int attached = 0;
	JNIEnv *env = volt_static_env(&attached);
	if (env == NULL) {
		return;
	}
	jmethodID method = (*env)->GetStaticMethodID(env, volt_activity_class, "setConnectionService", "(ZI)V");
	if (method != NULL) {
		(*env)->CallStaticVoidMethod(env, volt_activity_class, method, run ? JNI_TRUE : JNI_FALSE, (jint)session);
	}
	volt_static_release(env, attached);
}

static void volt_android_set_viewing(int viewing) {
	volt_static_call("setViewing", "(I)V", viewing);
}

static void volt_android_clear_call_ring(const char *id) {
	int attached = 0;
	JNIEnv *env = volt_static_env(&attached);
	if (env == NULL) {
		return;
	}
	jmethodID method = (*env)->GetStaticMethodID(env, volt_activity_class, "clearCallRing", "(Ljava/lang/String;)V");
	jstring call_id = volt_jstring(env, id);
	if (method != NULL && call_id != NULL) {
		(*env)->CallStaticVoidMethod(env, volt_activity_class, method, call_id);
	}
	if (call_id != NULL) {
		(*env)->DeleteLocalRef(env, call_id);
	}
	volt_static_release(env, attached);
}

// The service's process has no NativeActivity to initialize the V runtime.
// Its main looper calls this before any of the V workers are spawned.
extern void _vinit(void);
extern int volt_connection_start(char *path, int generation);

JNIEXPORT jboolean JNICALL Java_im_volt_android_VActivity_nativeStartConnection(JNIEnv *env, jclass cls,
		jstring path, jint generation) {
	static pthread_once_t runtime = PTHREAD_ONCE_INIT;
	pthread_once(&runtime, _vinit);
	char *filename = (char *)(*env)->GetStringUTFChars(env, path, NULL);
	if (filename == NULL) {
		return JNI_FALSE;
	}
	atomic_store(&volt_connection_generation, generation);
	int started = volt_connection_start(filename, generation);
	(*env)->ReleaseStringUTFChars(env, path, filename);
	return started ? JNI_TRUE : JNI_FALSE;
}

JNIEXPORT void JNICALL Java_im_volt_android_VActivity_nativeStopConnection(JNIEnv *env, jclass cls) {
	atomic_store(&volt_connection_generation, 0);
}

static int volt_android_connection_alive(int generation) {
	return atomic_load(&volt_connection_generation) == generation;
}

static int volt_android_service_viewing(void) {
	int attached = 0;
	JNIEnv *env = volt_static_env(&attached);
	if (env == NULL) {
		return 0;
	}
	jmethodID method = (*env)->GetStaticMethodID(env, volt_activity_class, "serviceViewing", "()I");
	jint viewing = method != NULL ? (*env)->CallStaticIntMethod(env, volt_activity_class, method) : 0;
	volt_static_release(env, attached);
	return viewing;
}

static void volt_android_deliver_socket_frame(int generation, const unsigned char *frame, int size,
		const char *call_id, const char *caller, int kind, long long expires_at) {
	int attached = 0;
	JNIEnv *env = volt_static_env(&attached);
	if (env == NULL) {
		return;
	}
	jmethodID method = (*env)->GetStaticMethodID(env, volt_activity_class, "deliverSocketFrame",
		"(I[BLjava/lang/String;Ljava/lang/String;IJ)V");
	jbyteArray bytes = (*env)->NewByteArray(env, (jsize)size);
	jstring id = volt_jstring(env, call_id);
	jstring name = volt_jstring(env, caller);
	if (method != NULL && bytes != NULL && id != NULL && name != NULL) {
		if (size != 0) {
			(*env)->SetByteArrayRegion(env, bytes, 0, (jsize)size, (const jbyte *)frame);
		}
		(*env)->CallStaticVoidMethod(env, volt_activity_class, method, (jint)generation, bytes, id, name,
			(jint)kind, (jlong)expires_at);
	}
	if (bytes != NULL) {
		(*env)->DeleteLocalRef(env, bytes);
	}
	if (id != NULL) {
		(*env)->DeleteLocalRef(env, id);
	}
	if (name != NULL) {
		(*env)->DeleteLocalRef(env, name);
	}
	volt_static_release(env, attached);
}

static char *volt_android_next_socket_frame(int session, int *size) {
	int attached = 0;
	JNIEnv *env = volt_static_env(&attached);
	if (env == NULL) {
		return NULL;
	}
	jmethodID method = (*env)->GetStaticMethodID(env, volt_activity_class, "nextSocketFrame", "(I)[B");
	jbyteArray bytes = method != NULL
		? (jbyteArray)(*env)->CallStaticObjectMethod(env, volt_activity_class, method, (jint)session) : NULL;
	char *frame = NULL;
	if (bytes != NULL) {
		*size = (*env)->GetArrayLength(env, bytes);
		frame = malloc((size_t)*size + 1);
		if (frame != NULL) {
			(*env)->GetByteArrayRegion(env, bytes, 0, (jsize)*size, (jbyte *)frame);
			frame[*size] = '\0';
		}
		(*env)->DeleteLocalRef(env, bytes);
	}
	volt_static_release(env, attached);
	return frame;
}

static void volt_android_open_notification_settings(void) {
	volt_static_call("openNotificationSettings", "()V", 0);
}

static void volt_android_open_battery_settings(void) {
	volt_static_call("openBatterySettings", "()V", 0);
}

static void volt_android_show_keyboard(int show, int multiline) {
	jvalue args[] = {{.z = show != 0}, {.z = multiline != 0}};
	volt_android_call_activity("showKeyboard", "(ZZ)V", args);
}

static void volt_android_reset_composer_input(void) {
	volt_android_call_activity("resetComposerInput", "()V", NULL);
}

static void volt_android_set_back_enabled(int enabled) {
	jvalue args[] = {{.z = enabled != 0}};
	volt_android_call_activity("setBackEnabled", "(Z)V", args);
}

// WebView events are sent from a Java thread and consumed at the next build.
struct VoltVoiceEvent {
	int generation;
	char *kind;
	char *value;
	struct VoltVoiceEvent *next;
};

static pthread_mutex_t volt_voice_mutex = PTHREAD_MUTEX_INITIALIZER;
static struct VoltVoiceEvent *volt_voice_head;
static struct VoltVoiceEvent *volt_voice_tail;

JNIEXPORT void JNICALL Java_im_volt_android_VActivity_nativeOnVoiceEvent(JNIEnv *env, jclass cls,
		jint generation, jstring kind, jbyteArray value) {
	(void)cls;
	jsize len = (*env)->GetArrayLength(env, value);
	struct VoltVoiceEvent *event = calloc(1, sizeof(*event));
	if (event == NULL) return;
	const char *event_kind = (*env)->GetStringUTFChars(env, kind, NULL);
	event->kind = event_kind != NULL ? strdup(event_kind) : NULL;
	if (event_kind != NULL) (*env)->ReleaseStringUTFChars(env, kind, event_kind);
	event->value = malloc((size_t)len + 1);
	if (event->kind == NULL || event->value == NULL) {
		free(event->kind);
		free(event->value);
		free(event);
		return;
	}
	(*env)->GetByteArrayRegion(env, value, 0, len, (jbyte *)event->value);
	event->value[len] = '\0';
	event->generation = generation;
	pthread_mutex_lock(&volt_voice_mutex);
	if (volt_voice_tail != NULL) {
		volt_voice_tail->next = event;
	} else {
		volt_voice_head = event;
	}
	volt_voice_tail = event;
	pthread_mutex_unlock(&volt_voice_mutex);
	volt_wake();
}

static char *volt_android_take_voice_event(int *generation, char **kind) {
	pthread_mutex_lock(&volt_voice_mutex);
	struct VoltVoiceEvent *event = volt_voice_head;
	if (event != NULL) {
		volt_voice_head = event->next;
		if (volt_voice_head == NULL) volt_voice_tail = NULL;
	}
	pthread_mutex_unlock(&volt_voice_mutex);
	if (event == NULL) return NULL;
	*generation = event->generation;
	*kind = event->kind;
	char *value = event->value;
	free(event);
	return value;
}

static void volt_android_call_voice(int generation, const char *script, const char *action,
		const char *argument) {
	const ANativeActivity *activity = NULL;
	int attached = 0;
	JNIEnv *env = volt_android_env(&activity, &attached);
	if (env == NULL) return;
	jclass cls = (*env)->GetObjectClass(env, activity->clazz);
	jmethodID method = script != NULL
		? (*env)->GetMethodID(env, cls, "startVoice", "(ILjava/lang/String;Ljava/lang/String;Ljava/lang/String;)V")
		: (*env)->GetMethodID(env, cls, "voiceCommand", "(ILjava/lang/String;Ljava/lang/String;)V");
	if (method != NULL) {
		jstring jaction = volt_jstring(env, action);
		jstring jargument = volt_jstring(env, argument);
		if (script != NULL) {
			jstring jscript = volt_jstring(env, script);
			(*env)->CallVoidMethod(env, activity->clazz, method, generation, jscript, jaction, jargument);
			(*env)->DeleteLocalRef(env, jscript);
		} else {
			(*env)->CallVoidMethod(env, activity->clazz, method, generation, jaction, jargument);
		}
		(*env)->DeleteLocalRef(env, jargument);
		(*env)->DeleteLocalRef(env, jaction);
	}
	(*env)->DeleteLocalRef(env, cls);
	volt_android_release_env(env, activity, attached);
}

static void volt_android_start_voice(int generation, const char *script, const char *action, const char *argument) {
	volt_android_call_voice(generation, script, action, argument);
}

static void volt_android_voice_command(int generation, const char *action, const char *argument) {
	volt_android_call_voice(generation, NULL, action, argument);
}

#endif
