# Copyright (c) 2026 Alexander Medvednikov.
# Use of this source code is governed by the GNU General Public License
# version 3, which can be found in the LICENSE file.

cmake_minimum_required(VERSION 3.14)
project(volt_transcription LANGUAGES C CXX)

set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(CMAKE_C_VISIBILITY_PRESET hidden)
set(CMAKE_CXX_VISIBILITY_PRESET hidden)
set(BUILD_SHARED_LIBS OFF CACHE BOOL "Link Whisper and ggml statically")
set(WHISPER_BUILD_TESTS OFF CACHE BOOL "Build Whisper tests")
set(WHISPER_BUILD_EXAMPLES OFF CACHE BOOL "Build Whisper examples")
set(WHISPER_BUILD_SERVER OFF CACHE BOOL "Build Whisper server")
set(GGML_NATIVE OFF CACHE BOOL "Optimize for the build host")
set(GGML_OPENMP OFF CACHE BOOL "Use OpenMP in ggml")

add_subdirectory("${WHISPER_SOURCE}" whisper)
add_library(volt_transcription SHARED transcription.cpp)
target_compile_features(volt_transcription PRIVATE cxx_std_17)
target_link_libraries(volt_transcription PRIVATE whisper)
target_link_options(volt_transcription PRIVATE "LINKER:--exclude-libs,ALL" "LINKER:--strip-all")
