// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

// Runs on an image worker with no dependency on a live activity.
static int volt_android_prepare_image_preview(const char *source, char *preview, int capacity) {
	int attached = 0;
	JNIEnv *env = volt_static_env(&attached);
	if (env == NULL) {
		return 0;
	}
	jmethodID method = (*env)->GetStaticMethodID(env, volt_activity_class, "prepareImagePreview",
		"(Ljava/lang/String;)Ljava/lang/String;");
	jstring input = NULL;
	jstring output = NULL;
	int result = 0;
	if (method != NULL) {
		input = volt_jstring(env, source);
		if (input != NULL) {
			output = (*env)->CallStaticObjectMethod(env, volt_activity_class, method, input);
		}
	}
	if (output != NULL) {
		jsize length = (*env)->GetStringUTFLength(env, output);
		if (length < capacity) {
			const char *path = (*env)->GetStringUTFChars(env, output, NULL);
			if (path != NULL) {
				memcpy(preview, path, (size_t)length);
				preview[length] = '\0';
				(*env)->ReleaseStringUTFChars(env, output, path);
				result = 1;
			}
		}
	}
	(*env)->DeleteLocalRef(env, input);
	(*env)->DeleteLocalRef(env, output);
	volt_static_release(env, attached);
	return result;
}
