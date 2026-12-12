// Copyright (c) 2026 Alexander Medvednikov.
// Use of this source code is governed by the GNU General Public License
// version 3, which can be found in the LICENSE file.

#include <jni.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <fstream>
#include <memory>
#include <string>
#include <vector>

#include "whisper.h"

namespace {

constexpr int sample_rate = WHISPER_SAMPLE_RATE;
constexpr uint32_t max_pcm_bytes = 120 * sample_rate * 2;

uint32_t uint32_le(const unsigned char *bytes) {
	return uint32_t(bytes[0]) | uint32_t(bytes[1]) << 8 |
		uint32_t(bytes[2]) << 16 | uint32_t(bytes[3]) << 24;
}

std::vector<float> read_recording(const char *path) {
	std::ifstream wav(path, std::ios::binary);
	// The app already verifies the format and duration. Locate the PCM chunk,
	// allowing metadata chunks before it as in the existing voice format.
	wav.seekg(12);
	bool is_pcm = false;
	unsigned char header[8];
	while (wav.read(reinterpret_cast<char *>(header), sizeof(header))) {
		const uint32_t size = uint32_le(header + 4);
		if (size > max_pcm_bytes) return {};
		const auto next_chunk = wav.tellg() + std::streamoff(size + size % 2);
		if (std::memcmp(header, "fmt ", 4) == 0 && size >= 16) {
			unsigned char format[16];
			if (!wav.read(reinterpret_cast<char *>(format), sizeof(format))) return {};
			is_pcm = uint32_le(format) == 0x00010001 && uint32_le(format + 4) == sample_rate &&
				format[14] == 16 && format[15] == 0;
		} else if (is_pcm && std::memcmp(header, "data", 4) == 0) {
			if (size < sample_rate / 2 || size % 2 != 0) return {};
			std::vector<unsigned char> pcm(size);
			if (!wav.read(reinterpret_cast<char *>(pcm.data()), size)) return {};
			std::vector<float> samples(size / 2);
			for (size_t i = 0; i < samples.size(); ++i) {
				const int sample = pcm[2 * i] | pcm[2 * i + 1] << 8;
				samples[i] = (sample < 32768 ? sample : sample - 65536) / 32768.f;
			}
			return samples;
		}
		wav.seekg(next_chunk);
	}
	return {};
}

struct Cancellation {
	JNIEnv *env;
	jobject job;
	jfieldID field;
};

bool cancelled(void *data) {
	const auto &state = *static_cast<Cancellation *>(data);
	return state.env->GetBooleanField(state.job, state.field);
}

whisper_context *load_model(JNIEnv *env, jstring model_path, Cancellation &cancellation) {
	const auto release_path = [env, model_path](const char *value) {
		env->ReleaseStringUTFChars(model_path, value);
	};
	std::unique_ptr<const char, decltype(release_path)> path(
		env->GetStringUTFChars(model_path, nullptr), release_path);
	if (!path || cancelled(&cancellation)) return nullptr;
	auto config = whisper_context_default_params();
	config.use_gpu = false;
	return whisper_init_from_file_with_params(path.get(), config);
}

jbyteArray transcribe(JNIEnv *env, jobject job, jstring path, jstring model_path) {
	const auto job_class = env->GetObjectClass(job);
	const auto field = env->GetFieldID(job_class, "cancelled", "Z");
	if (!field) return nullptr;
	Cancellation cancellation{env, job, field};
	if (cancelled(&cancellation)) return nullptr;

	const auto release_path = [env, path](const char *value) { env->ReleaseStringUTFChars(path, value); };
	std::unique_ptr<const char, decltype(release_path)> file_path(env->GetStringUTFChars(path, nullptr), release_path);
	if (!file_path) return nullptr;
	const auto samples = read_recording(file_path.get());
	file_path.reset();
	if (samples.empty() || cancelled(&cancellation)) return nullptr;

	const auto first_sound = std::find_if(samples.begin(), samples.end(),
		[](float sample) { return std::abs(sample) > 0.001f; });
	if (first_sound == samples.end()) return env->NewByteArray(0);

	std::unique_ptr<whisper_context, decltype(&whisper_free)> context(
		load_model(env, model_path, cancellation), whisper_free);
	if (!context || cancelled(&cancellation)) return nullptr;

	auto params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
	params.n_threads = 2;
	params.print_progress = false;
	params.print_timestamps = false;
	params.no_context = true;
	params.suppress_nst = true;
	params.abort_callback = cancelled;
	params.abort_callback_user_data = &cancellation;

	const int detection_samples = std::min<int>(samples.end() - first_sound, 30 * sample_rate);
	std::vector<float> languages(whisper_lang_max_id() + 1);
	if (whisper_pcm_to_mel(context.get(), &*first_sound, detection_samples, params.n_threads) != 0 ||
		cancelled(&cancellation) ||
		whisper_lang_auto_detect(context.get(), 0, params.n_threads, languages.data()) < 0 ||
		cancelled(&cancellation)) return nullptr;
	params.language = languages[whisper_lang_id("ru")] > languages[whisper_lang_id("en")] ? "ru" : "en";

	if (whisper_full(context.get(), params, samples.data(), samples.size()) != 0 ||
		cancelled(&cancellation)) return nullptr;
	std::string text;
	for (int i = 0; i < whisper_full_n_segments(context.get()); ++i) {
		text += whisper_full_get_segment_text(context.get(), i);
	}
	const auto first = text.find_first_not_of(" \t\r\n");
	if (first == std::string::npos) return env->NewByteArray(0);
	const auto size = text.find_last_not_of(" \t\r\n") - first + 1;
	auto result = env->NewByteArray(size);
	if (result) env->SetByteArrayRegion(result, 0, size,
		reinterpret_cast<const jbyte *>(text.data() + first));
	return result;
}

} // namespace

extern "C" JNIEXPORT jbyteArray JNICALL
Java_im_volt_android_VoiceTranscription_00024Job_transcribe(
	JNIEnv *env, jobject job, jstring path, jstring model_path) {
	try {
		return transcribe(env, job, path, model_path);
	} catch (...) {
		return nullptr;
	}
}
