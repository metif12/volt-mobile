// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

#ifndef VOLT_NATIVE_UI_ANDROID_H
#define VOLT_NATIVE_UI_ANDROID_H

#include "platform_android.h"

extern void volt_ui_start(char *dir, char *version, char *emote_files, char *emoji_json, int emoji_len);
extern void volt_ui_render(double width, double height);
extern void volt_ui_drain_inbox(void);
extern void volt_ui_event(unsigned char *data, int len);
extern void volt_ui_fire_timer(uint64_t id);

// Each call into V from this activity runs on the Java main thread. The
// synchronous view queries made in that call share its JNI environment.
static JNIEnv *volt_ui_env;
static struct {
	jmethodID tree;
	jmethodID text;
	jmethodID take_share;
	jmethodID set_text;
	jmethodID focus;
	jmethodID scroll_offset;
	jmethodID scroll_to;
	jmethodID measure;
	jmethodID timer;
} volt_ui_methods;

JNIEXPORT void JNICALL Java_im_volt_android_VActivity_nativeStartUi(JNIEnv *env, jclass cls,
		jstring dir, jstring version_name, jstring emote_files, jbyteArray emoji_shortcodes) {
	pthread_once(&volt_runtime, _vinit);
	volt_ui_methods.tree = (*env)->GetStaticMethodID(env, cls, "renderVoltTree", "([B)V");
	volt_ui_methods.text = (*env)->GetStaticMethodID(env, cls, "voltText", "(Ljava/lang/String;)[B");
	volt_ui_methods.take_share = (*env)->GetMethodID(env, cls, "takeShare", "()[B");
	volt_ui_methods.set_text = (*env)->GetStaticMethodID(env, cls, "setVoltText",
		"(Ljava/lang/String;Ljava/lang/String;)V");
	volt_ui_methods.focus = (*env)->GetStaticMethodID(env, cls, "focusVoltField", "(Ljava/lang/String;)V");
	volt_ui_methods.scroll_offset = (*env)->GetStaticMethodID(env, cls, "voltScrollOffset",
		"(Ljava/lang/String;)D");
	volt_ui_methods.scroll_to = (*env)->GetStaticMethodID(env, cls, "scrollVoltTo", "(Ljava/lang/String;D)V");
	volt_ui_methods.measure = (*env)->GetStaticMethodID(env, cls, "measureVoltText",
		"(Ljava/lang/String;DLjava/lang/String;I)D");
	volt_ui_methods.timer = (*env)->GetStaticMethodID(env, cls, "scheduleVoltTimer", "(JJ)V");
	const char *path = (*env)->GetStringUTFChars(env, dir, NULL);
	const char *version = (*env)->GetStringUTFChars(env, version_name, NULL);
	const char *emotes = (*env)->GetStringUTFChars(env, emote_files, NULL);
	jsize emoji_len = emoji_shortcodes != NULL ? (*env)->GetArrayLength(env, emoji_shortcodes) : 0;
	jbyte *emoji = emoji_len > 0 ? (*env)->GetByteArrayElements(env, emoji_shortcodes, NULL) : NULL;
	if (path != NULL && version != NULL && emotes != NULL) {
		volt_ui_start((char *)path, (char *)version, (char *)emotes, (char *)emoji, emoji == NULL ? 0 : (int)emoji_len);
	}
	if (emoji != NULL) (*env)->ReleaseByteArrayElements(env, emoji_shortcodes, emoji, JNI_ABORT);
	if (emotes != NULL) (*env)->ReleaseStringUTFChars(env, emote_files, emotes);
	if (version != NULL) (*env)->ReleaseStringUTFChars(env, version_name, version);
	if (path != NULL) (*env)->ReleaseStringUTFChars(env, dir, path);
}

JNIEXPORT void JNICALL Java_im_volt_android_VActivity_nativeRenderUi(JNIEnv *env, jclass cls,
		jdouble width, jdouble height) {
	(void)cls;
	volt_ui_env = env;
	volt_ui_render(width, height);
	volt_ui_env = NULL;
}

JNIEXPORT void JNICALL Java_im_volt_android_VActivity_nativeDrainInbox(JNIEnv *env, jclass cls) {
	(void)cls;
	volt_ui_env = env;
	volt_ui_drain_inbox();
	volt_ui_env = NULL;
}

JNIEXPORT void JNICALL Java_im_volt_android_VActivity_nativeUiEvent(JNIEnv *env, jclass cls,
		jbyteArray action) {
	(void)cls;
	int len = (*env)->GetArrayLength(env, action);
	unsigned char *data = malloc((size_t)len + 1);
	if (data == NULL) return;
	(*env)->GetByteArrayRegion(env, action, 0, len, (jbyte *)data);
	data[len] = '\0';
	volt_ui_env = env;
	volt_ui_event(data, len);
	volt_ui_env = NULL;
	free(data);
}

JNIEXPORT void JNICALL Java_im_volt_android_VActivity_nativeUiTimer(JNIEnv *env, jclass cls,
		jlong id) {
	(void)cls;
	volt_ui_env = env;
	volt_ui_fire_timer((uint64_t)id);
	volt_ui_env = NULL;
}

static void volt_ui_tree(const unsigned char *data, int len) {
	JNIEnv *env = volt_ui_env;
	jbyteArray tree = (*env)->NewByteArray(env, len);
	if (tree == NULL) return;
	(*env)->SetByteArrayRegion(env, tree, 0, len, (const jbyte *)data);
	(*env)->CallStaticVoidMethod(env, volt_activity_class, volt_ui_methods.tree, tree);
	(*env)->DeleteLocalRef(env, tree);
}

static unsigned char *volt_ui_copy_text(JNIEnv *env, jbyteArray value, int *len) {
	if (value == NULL) return NULL;
	*len = (*env)->GetArrayLength(env, value);
	unsigned char *result = malloc((size_t)*len + 1);
	if (result != NULL) {
		(*env)->GetByteArrayRegion(env, value, 0, *len, (jbyte *)result);
		result[*len] = '\0';
	}
	(*env)->DeleteLocalRef(env, value);
	return result;
}

static unsigned char *volt_ui_text(const char *id, int *len) {
	JNIEnv *env = volt_ui_env;
	jstring field = volt_jstring(env, id);
	if (field == NULL) return NULL;
	jbyteArray value = (*env)->CallStaticObjectMethod(env, volt_activity_class, volt_ui_methods.text, field);
	(*env)->DeleteLocalRef(env, field);
	return volt_ui_copy_text(env, value, len);
}

static unsigned char *volt_ui_take_share(int *len) {
	JNIEnv *env = volt_ui_env;
	jobject activity = (*env)->GetStaticObjectField(env, volt_activity_class, volt_activity_field);
	if (activity == NULL) return NULL;
	jbyteArray value = (*env)->CallObjectMethod(env, activity, volt_ui_methods.take_share);
	(*env)->DeleteLocalRef(env, activity);
	return volt_ui_copy_text(env, value, len);
}

static void volt_ui_set_text(const char *id, const char *text) {
	JNIEnv *env = volt_ui_env;
	jstring field = volt_jstring(env, id);
	jstring value = volt_jstring(env, text);
	if (field != NULL && value != NULL) {
		(*env)->CallStaticVoidMethod(env, volt_activity_class, volt_ui_methods.set_text, field, value);
	}
	(*env)->DeleteLocalRef(env, field);
	(*env)->DeleteLocalRef(env, value);
}

static void volt_ui_focus(const char *id) {
	JNIEnv *env = volt_ui_env;
	jstring field = volt_jstring(env, id);
	if (field == NULL) return;
	(*env)->CallStaticVoidMethod(env, volt_activity_class, volt_ui_methods.focus, field);
	(*env)->DeleteLocalRef(env, field);
}

static double volt_ui_scroll_offset(const char *id) {
	JNIEnv *env = volt_ui_env;
	jstring field = volt_jstring(env, id);
	if (field == NULL) return 0;
	double offset = (*env)->CallStaticDoubleMethod(env, volt_activity_class, volt_ui_methods.scroll_offset, field);
	(*env)->DeleteLocalRef(env, field);
	return offset;
}

static void volt_ui_scroll_to(const char *id, double offset) {
	JNIEnv *env = volt_ui_env;
	jstring field = volt_jstring(env, id);
	if (field == NULL) return;
	(*env)->CallStaticVoidMethod(env, volt_activity_class, volt_ui_methods.scroll_to, field, offset);
	(*env)->DeleteLocalRef(env, field);
}

static double volt_ui_measure(const char *text, double size, const char *family, int flags) {
	JNIEnv *env = volt_ui_env;
	jstring value = volt_jstring(env, text);
	jstring font = volt_jstring(env, family);
	double width = 0;
	if (value != NULL && font != NULL) {
		width = (*env)->CallStaticDoubleMethod(env, volt_activity_class, volt_ui_methods.measure,
			value, (jdouble)size, font, (jint)flags);
	}
	(*env)->DeleteLocalRef(env, value);
	(*env)->DeleteLocalRef(env, font);
	return width;
}

static void volt_ui_timer(uint64_t id, int64_t delay) {
	JNIEnv *env = volt_ui_env;
	(*env)->CallStaticVoidMethod(env, volt_activity_class, volt_ui_methods.timer, (jlong)id, (jlong)delay);
}

#endif
