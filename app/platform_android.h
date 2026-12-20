// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

// JNI bridge for Volt’s Android activity and foreground connection service.
#ifndef VOLT_PLATFORM_ANDROID_H
#define VOLT_PLATFORM_ANDROID_H

#include <jni.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>

static JavaVM *volt_vm = NULL;
static jclass volt_activity_class = NULL;
static jfieldID volt_activity_field;
static pthread_once_t volt_runtime = PTHREAD_ONCE_INIT;

extern void _vinit(void);

static JNIEnv *volt_static_env(int *attached);
static void volt_static_release(JNIEnv *env, int attached);
static void volt_static_call(const char *name, const char *sig, int value);
static jstring volt_jstring(JNIEnv *env, const char *utf8);

static void volt_wake(void) {
	volt_static_call("requestVoltFrame", "()V", 0);
}

static const char *volt_android_system_language(void) {
	int attached = 0;
	JNIEnv *env = volt_static_env(&attached);
	if (env == NULL) return "en";
	jmethodID method = (*env)->GetStaticMethodID(env, volt_activity_class, "systemLanguage", "()Ljava/lang/String;");
	jstring language = (*env)->CallStaticObjectMethod(env, volt_activity_class, method);
	const char *code = "en";
	if (language != NULL) {
		const char *chars = (*env)->GetStringUTFChars(env, language, NULL);
		if (chars != NULL) {
			if (strcmp(chars, "ja") == 0) code = "ja";
			if (strcmp(chars, "ru") == 0) code = "ru";
			(*env)->ReleaseStringUTFChars(env, language, chars);
		}
		(*env)->DeleteLocalRef(env, language);
	}
	volt_static_release(env, attached);
	return code;
}

static void volt_android_language_changed(void) {
	volt_static_call("refreshVoltLanguage", "()V", 0);
}

static JNIEnv *volt_android_env(jobject *activity, int *attached) {
	JNIEnv *env = volt_static_env(attached);
	if (env == NULL) {
		return NULL;
	}
	*activity = (*env)->GetStaticObjectField(env, volt_activity_class, volt_activity_field);
	if (*activity == NULL) {
		volt_static_release(env, *attached);
		return NULL;
	}
	return env;
}

static void volt_android_release_env(JNIEnv *env, jobject activity, int attached) {
	(*env)->DeleteLocalRef(env, activity);
	volt_static_release(env, attached);
}

// Call a void method of the active activity.
static void volt_android_call_activity(const char *name, const char *signature, const jvalue *args) {
	jobject activity = NULL;
	int attached = 0;
	JNIEnv *env = volt_android_env(&activity, &attached);
	if (env == NULL) {
		return;
	}
	jclass cls = (*env)->GetObjectClass(env, activity);
	jmethodID method = (*env)->GetMethodID(env, cls, name, signature);
	if (method != NULL) {
		(*env)->CallVoidMethodA(env, activity, method, args);
	}
	(*env)->DeleteLocalRef(env, cls);
	volt_android_release_env(env, activity, attached);
}

static int volt_android_open_browser(const char *url, bool workspace) {
	jobject activity = NULL;
	int attached = 0;
	JNIEnv *env = volt_android_env(&activity, &attached);
	if (env == NULL) return 0;
	jclass cls = (*env)->GetObjectClass(env, activity);
	jmethodID method = (*env)->GetMethodID(env, cls, "openBrowser", "(Ljava/lang/String;Z)Z");
	jstring address = volt_jstring(env, url);
	jboolean result = JNI_FALSE;
	if (method != NULL && address != NULL) {
		result = (*env)->CallBooleanMethod(env, activity, method, address, (jboolean)workspace);
	}
	(*env)->DeleteLocalRef(env, address);
	(*env)->DeleteLocalRef(env, cls);
	volt_android_release_env(env, activity, attached);
	return result ? 1 : 0;
}

static void volt_android_voice_transcription(int id, const char *path) {
	jobject activity = NULL;
	int attached = 0;
	JNIEnv *env = volt_android_env(&activity, &attached);
	if (env == NULL) return;
	jclass cls = (*env)->GetObjectClass(env, activity);
	jmethodID method = (*env)->GetMethodID(env, cls, "voiceTranscription", "(ILjava/lang/String;)V");
	jstring jpath = (*env)->NewStringUTF(env, path);
	(*env)->CallVoidMethod(env, activity, method, id, jpath);
	(*env)->DeleteLocalRef(env, jpath);
	(*env)->DeleteLocalRef(env, cls);
	volt_android_release_env(env, activity, attached);
}

static void volt_android_download_transcript_model(int id) {
	jobject activity = NULL;
	int attached = 0;
	JNIEnv *env = volt_android_env(&activity, &attached);
	if (env == NULL) return;
	jclass cls = (*env)->GetObjectClass(env, activity);
	jmethodID method = (*env)->GetMethodID(env, cls, "downloadVoiceTranscriptionModel", "(I)V");
	(*env)->CallVoidMethod(env, activity, method, id);
	(*env)->DeleteLocalRef(env, cls);
	volt_android_release_env(env, activity, attached);
}

static int volt_android_voice_message(int id, const char *action, const char *path) {
	jobject activity = NULL;
	int attached = 0;
	JNIEnv *env = volt_android_env(&activity, &attached);
	if (env == NULL) return 0;
	jclass cls = (*env)->GetObjectClass(env, activity);
	jmethodID method = (*env)->GetMethodID(env, cls, "voiceMessageCommand",
		"(ILjava/lang/String;Ljava/lang/String;)I");
	jstring jaction = (*env)->NewStringUTF(env, action);
	jstring jpath = (*env)->NewStringUTF(env, path);
	int result = (*env)->CallIntMethod(env, activity, method, id, jaction, jpath);
	(*env)->DeleteLocalRef(env, jpath);
	(*env)->DeleteLocalRef(env, jaction);
	(*env)->DeleteLocalRef(env, cls);
	volt_android_release_env(env, activity, attached);
	return result;
}

static bool volt_android_import_music(const char *path, const char *source) {
	jobject activity = NULL;
	int attached = 0;
	JNIEnv *env = volt_android_env(&activity, &attached);
	if (env == NULL) return false;
	jclass cls = (*env)->GetObjectClass(env, activity);
	jmethodID method = (*env)->GetMethodID(env, cls, "importMusic",
		"(Ljava/lang/String;Ljava/lang/String;)Z");
	jstring jpath = volt_jstring(env, path);
	jstring jsource = volt_jstring(env, source);
	jboolean result = JNI_FALSE;
	if (method != NULL && jpath != NULL && jsource != NULL) {
		result = (*env)->CallBooleanMethod(env, activity, method, jpath, jsource);
	}
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		result = JNI_FALSE;
	}
	(*env)->DeleteLocalRef(env, jsource);
	(*env)->DeleteLocalRef(env, jpath);
	(*env)->DeleteLocalRef(env, cls);
	volt_android_release_env(env, activity, attached);
	return result == JNI_TRUE;
}

static bool volt_android_telegram_music(const char *directory) {
	jobject activity = NULL;
	int attached = 0;
	JNIEnv *env = volt_android_env(&activity, &attached);
	if (env == NULL) return false;
	jclass cls = (*env)->GetObjectClass(env, activity);
	jmethodID method = (*env)->GetMethodID(env, cls, "openTelegramMusic", "(Ljava/lang/String;)Z");
	jstring path = volt_jstring(env, directory);
	jboolean result = method != NULL && path != NULL
		? (*env)->CallBooleanMethod(env, activity, method, path) : JNI_FALSE;
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		result = JNI_FALSE;
	}
	(*env)->DeleteLocalRef(env, path);
	(*env)->DeleteLocalRef(env, cls);
	volt_android_release_env(env, activity, attached);
	return result == JNI_TRUE;
}

// volt_android_clipboard_has_image asks VActivity whether the clipboard
// holds an image.
static int volt_android_clipboard_has_image(void) {
	jobject activity = NULL;
	int attached = 0;
	JNIEnv *env = volt_android_env(&activity, &attached);
	if (env == NULL) {
		return 0;
	}
	jboolean result = JNI_FALSE;
	jclass cls = (*env)->GetObjectClass(env, activity);
	jmethodID method = (*env)->GetMethodID(env, cls, "clipboardHasImage", "()Z");
	if (method != NULL) {
		result = (*env)->CallBooleanMethod(env, activity, method);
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
	jobject activity = NULL;
	int attached = 0;
	JNIEnv *env = volt_android_env(&activity, &attached);
	if (env == NULL) {
		return 0;
	}
	jboolean result = JNI_FALSE;
	jclass cls = (*env)->GetObjectClass(env, activity);
	jmethodID method = (*env)->GetMethodID(env, cls, "saveClipboardImage", "(Ljava/lang/String;)Z");
	jstring jpath = (*env)->NewStringUTF(env, path);
	if (method != NULL && jpath != NULL) {
		result = (*env)->CallBooleanMethod(env, activity, method, jpath);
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
	int duration_ms;
	int len;
	unsigned char *data;
	char *name;
};

static pthread_mutex_t volt_photo_mutex = PTHREAD_MUTEX_INITIALIZER;
static int volt_photo_request = 0;
static struct VoltPhotoResult volt_photo_result;

static int volt_android_pick_photo(int png_limit, const char *shared_uri, bool video, bool circle) {
	jobject activity = NULL;
	int attached = 0;
	JNIEnv *env = volt_android_env(&activity, &attached);
	if (env == NULL) {
		return 0;
	}
	int request = 0;
	jclass cls = (*env)->GetObjectClass(env, activity);
	jmethodID method = circle
		? (*env)->GetMethodID(env, cls, "recordCircle", "(ILjava/lang/String;)V")
		: shared_uri == NULL
		? (*env)->GetMethodID(env, cls, "pickPhoto", "(II)V")
		: (*env)->GetMethodID(env, cls, "prepareSharedMedia", "(ILjava/lang/String;Z)V");
	jstring uri = shared_uri == NULL ? NULL : volt_jstring(env, shared_uri);
	if (method != NULL && (shared_uri == NULL || uri != NULL)) {
		pthread_mutex_lock(&volt_photo_mutex);
		request = ++volt_photo_request;
		free(volt_photo_result.data);
		free(volt_photo_result.name);
		volt_photo_result = (struct VoltPhotoResult){0};
		pthread_mutex_unlock(&volt_photo_mutex);
		if (circle) {
			(*env)->CallVoidMethod(env, activity, method, (jint)request, uri);
		} else if (uri == NULL) {
			(*env)->CallVoidMethod(env, activity, method, (jint)request, (jint)png_limit);
		} else {
			(*env)->CallVoidMethod(env, activity, method, (jint)request, uri, (jboolean)video);
		}
	}
	if ((*env)->ExceptionCheck(env)) {
		request = 0;
	}
	(*env)->DeleteLocalRef(env, uri);
	(*env)->DeleteLocalRef(env, cls);
	volt_android_release_env(env, activity, attached);
	return request;
}

static void volt_photo_copy_bytes(JNIEnv *env, struct VoltPhotoResult *result, jbyteArray bytes) {
	if (bytes == NULL) return;
	result->len = (*env)->GetArrayLength(env, bytes);
	result->data = (unsigned char *)malloc((size_t)result->len);
	if (result->data != NULL) {
		(*env)->GetByteArrayRegion(env, bytes, 0, result->len, (jbyte *)result->data);
	} else {
		result->len = 0;
		result->status = 2;
	}
}

// Takes ownership of the result's buffers, whichever way the request went.
static void volt_photo_publish(struct VoltPhotoResult result, int request) {
	pthread_mutex_lock(&volt_photo_mutex);
	if (request == volt_photo_request) {
		free(volt_photo_result.data);
		free(volt_photo_result.name);
		volt_photo_result = result;
	} else {
		free(result.data);
		free(result.name);
	}
	pthread_mutex_unlock(&volt_photo_mutex);
	volt_wake();
}

JNIEXPORT void JNICALL Java_im_volt_android_VActivity_nativeOnPhotoPicked(JNIEnv *env, jclass cls,
		jint request, jint status, jbyteArray bytes, jint width, jint height, jint duration) {
	(void)cls;
	struct VoltPhotoResult result = {.request = request, .status = status, .width = width, .height = height, .duration_ms = duration};
	volt_photo_copy_bytes(env, &result, bytes);
	volt_photo_publish(result, request);
}

JNIEXPORT void JNICALL Java_im_volt_android_VActivity_nativeOnDocumentPicked(JNIEnv *env, jclass cls,
		jint request, jint status, jstring name, jbyteArray bytes) {
	(void)cls;
	struct VoltPhotoResult result = {.request = request, .status = status};
	if (name != NULL) {
		const char *chars = (*env)->GetStringUTFChars(env, name, NULL);
		if (chars != NULL) {
			result.name = strdup(chars);
			(*env)->ReleaseStringUTFChars(env, name, chars);
		}
	}
	volt_photo_copy_bytes(env, &result, bytes);
	volt_photo_publish(result, request);
}

static int volt_android_pick_file(void) {
	jobject activity = NULL;
	int attached = 0;
	JNIEnv *env = volt_android_env(&activity, &attached);
	if (env == NULL) {
		return 0;
	}
	int request = 0;
	jclass cls = (*env)->GetObjectClass(env, activity);
	jmethodID method = (*env)->GetMethodID(env, cls, "pickFile", "(I)V");
	if (method != NULL) {
		pthread_mutex_lock(&volt_photo_mutex);
		request = ++volt_photo_request;
		free(volt_photo_result.data);
		free(volt_photo_result.name);
		volt_photo_result = (struct VoltPhotoResult){0};
		pthread_mutex_unlock(&volt_photo_mutex);
		(*env)->CallVoidMethod(env, activity, method, (jint)request);
	}
	if ((*env)->ExceptionCheck(env)) {
		request = 0;
	}
	(*env)->DeleteLocalRef(env, cls);
	volt_android_release_env(env, activity, attached);
	return request;
}

static int volt_android_start_camera(bool video) {
	jobject activity = NULL;
	int attached = 0;
	JNIEnv *env = volt_android_env(&activity, &attached);
	if (env == NULL) {
		return 0;
	}
	int request = 0;
	jclass cls = (*env)->GetObjectClass(env, activity);
	jmethodID method = (*env)->GetMethodID(env, cls, "captureMedia", "(IZ)V");
	if (method != NULL) {
		pthread_mutex_lock(&volt_photo_mutex);
		request = ++volt_photo_request;
		free(volt_photo_result.data);
		free(volt_photo_result.name);
		volt_photo_result = (struct VoltPhotoResult){0};
		pthread_mutex_unlock(&volt_photo_mutex);
		(*env)->CallVoidMethod(env, activity, method, (jint)request, video ? JNI_TRUE : JNI_FALSE);
	}
	if ((*env)->ExceptionCheck(env)) {
		request = 0;
	}
	(*env)->DeleteLocalRef(env, cls);
	volt_android_release_env(env, activity, attached);
	return request;
}

static int volt_android_take_photo(struct VoltPhotoResult *result) {
	pthread_mutex_lock(&volt_photo_mutex);
	*result = volt_photo_result;
	volt_photo_result = (struct VoltPhotoResult){0};
	pthread_mutex_unlock(&volt_photo_mutex);
	return result->request != 0;
}

static void volt_android_play_video(const char *path) {
	jobject activity = NULL;
	int attached = 0;
	JNIEnv *env = volt_android_env(&activity, &attached);
	if (env == NULL) return;
	jclass cls = (*env)->GetObjectClass(env, activity);
	jmethodID method = (*env)->GetMethodID(env, cls, "playVideo", "(Ljava/lang/String;)V");
	jstring file = (*env)->NewStringUTF(env, path);
	if (file != NULL && method != NULL) (*env)->CallVoidMethod(env, activity, method, file);
	(*env)->DeleteLocalRef(env, file);
	(*env)->DeleteLocalRef(env, cls);
	volt_android_release_env(env, activity, attached);
}

// Outcome of the last gallery save, -1 while none is waiting for V.
static pthread_mutex_t volt_gallery_mutex = PTHREAD_MUTEX_INITIALIZER;
static int volt_gallery_result = -1;

JNIEXPORT void JNICALL Java_im_volt_android_VActivity_nativeOnGallerySaved(JNIEnv *env, jclass cls, jint result) {
	(void)env;
	(void)cls;
	pthread_mutex_lock(&volt_gallery_mutex);
	volt_gallery_result = (int)result;
	pthread_mutex_unlock(&volt_gallery_mutex);
	volt_wake();
}

static int volt_android_take_gallery_result(void) {
	pthread_mutex_lock(&volt_gallery_mutex);
	int result = volt_gallery_result;
	volt_gallery_result = -1;
	pthread_mutex_unlock(&volt_gallery_mutex);
	return result;
}

// Starts saving a downloaded image or video to the gallery. Returns 3 while
// the outcome is pending (see nativeOnGallerySaved) or 2 if Java was not reached.
static int volt_android_save_to_gallery(const char *path, int video) {
	jobject activity = NULL;
	int attached = 0;
	JNIEnv *env = volt_android_env(&activity, &attached);
	if (env == NULL) return 2;
	jclass cls = (*env)->GetObjectClass(env, activity);
	jmethodID method = (*env)->GetMethodID(env, cls, "saveToGallery", "(Ljava/lang/String;Z)I");
	int result = 2;
	if (method != NULL) {
		jstring file = (*env)->NewStringUTF(env, path);
		if (file != NULL) {
			result = (int)(*env)->CallIntMethod(env, activity, method, file, video ? JNI_TRUE : JNI_FALSE);
			if ((*env)->ExceptionCheck(env)) {
				(*env)->ExceptionClear(env);
				result = 2;
			}
			(*env)->DeleteLocalRef(env, file);
		}
	}
	(*env)->DeleteLocalRef(env, cls);
	volt_android_release_env(env, activity, attached);
	return result;
}

static void volt_android_free_buffer(void *data) {
	free(data);
}

// ── Notifications ─────────────────────────────────────────────────

static _Atomic int volt_foreground = 0;
static pthread_mutex_t volt_open_mutex = PTHREAD_MUTEX_INITIALIZER;
static int volt_open_chat_id = 0;
static int volt_open_server_id = 0;
static _Atomic int volt_connection_generation = 0;

JNIEXPORT void JNICALL Java_im_volt_android_VActivity_nativeInit(JNIEnv *env, jclass cls) {
	if (volt_activity_class == NULL) {
		(*env)->GetJavaVM(env, &volt_vm);
		volt_activity_class = (jclass)(*env)->NewGlobalRef(env, cls);
		volt_activity_field = (*env)->GetStaticFieldID(env, cls, "activeActivity", "Lim/volt/android/VActivity;");
	}
}

JNIEXPORT void JNICALL Java_im_volt_android_VActivity_nativeOnForeground(JNIEnv *env, jclass cls,
		jboolean foreground) {
	(void)env;
	(void)cls;
	atomic_store(&volt_foreground, foreground ? 1 : 0);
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
	return atomic_load(&volt_foreground);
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

static int volt_android_notify(int generation, int user_id, int chat_id, int server_id, int msg_id, const char *sender,
		const char *conversation, const char *text, long long time_ms) {
	int attached = 0;
	JNIEnv *env = volt_static_env(&attached);
	if (env == NULL) {
		return 0;
	}
	jmethodID method = (*env)->GetStaticMethodID(env, volt_activity_class, "notifyMessage",
		"(IIIIILjava/lang/String;Ljava/lang/String;Ljava/lang/String;J)Z");
	jboolean posted = JNI_FALSE;
	jstring jsender = volt_jstring(env, sender);
	jstring jconversation = volt_jstring(env, conversation);
	jstring jtext = volt_jstring(env, text);
	if (method != NULL && jsender != NULL && jconversation != NULL && jtext != NULL) {
		posted = (*env)->CallStaticBooleanMethod(env, volt_activity_class, method, (jint)generation, (jint)user_id, (jint)chat_id,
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
	return posted == JNI_TRUE;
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

static void volt_android_toggle_nice_emoji(void) {
	volt_static_call("toggleNiceEmoji", "()V", 0);
}

// The "Use nice emoji" state: -1 off, -2 failed, 0-99 percent prepared, 100 ready.
static int volt_android_nice_emoji_state(void) {
	int attached = 0;
	JNIEnv *env = volt_static_env(&attached);
	if (env == NULL) {
		return -1;
	}
	int state = -1;
	jmethodID method = (*env)->GetStaticMethodID(env, volt_activity_class, "niceEmojiState", "()I");
	if (method != NULL) {
		state = (*env)->CallStaticIntMethod(env, volt_activity_class, method);
	}
	volt_static_release(env, attached);
	return state;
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

static void volt_android_set_call_ring(const char *id, int ringing) {
	int attached = 0;
	JNIEnv *env = volt_static_env(&attached);
	if (env == NULL) {
		return;
	}
	jmethodID method = (*env)->GetStaticMethodID(env, volt_activity_class, "setCallRing", "(Ljava/lang/String;Z)V");
	jstring call_id = volt_jstring(env, id);
	if (method != NULL && call_id != NULL) {
		(*env)->CallStaticVoidMethod(env, volt_activity_class, method, call_id, ringing ? JNI_TRUE : JNI_FALSE);
	}
	if (call_id != NULL) {
		(*env)->DeleteLocalRef(env, call_id);
	}
	volt_static_release(env, attached);
}

// Initialize the service process on its main looper before spawning workers.
extern int volt_connection_start(char *path, int generation);

JNIEXPORT jboolean JNICALL Java_im_volt_android_VActivity_nativeStartConnection(JNIEnv *env, jclass cls,
		jstring path, jint generation) {
	pthread_once(&volt_runtime, _vinit);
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
	jobject activity = NULL;
	int attached = 0;
	JNIEnv *env = volt_android_env(&activity, &attached);
	if (env == NULL) return;
	jclass cls = (*env)->GetObjectClass(env, activity);
	jmethodID method = script != NULL
		? (*env)->GetMethodID(env, cls, "startVoice", "(ILjava/lang/String;Ljava/lang/String;Ljava/lang/String;)V")
		: (*env)->GetMethodID(env, cls, "voiceCommand", "(ILjava/lang/String;Ljava/lang/String;)V");
	if (method != NULL) {
		jstring jaction = volt_jstring(env, action);
		jstring jargument = volt_jstring(env, argument);
		if (script != NULL) {
			jstring jscript = volt_jstring(env, script);
			(*env)->CallVoidMethod(env, activity, method, generation, jscript, jaction, jargument);
			(*env)->DeleteLocalRef(env, jscript);
		} else {
			(*env)->CallVoidMethod(env, activity, method, generation, jaction, jargument);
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
