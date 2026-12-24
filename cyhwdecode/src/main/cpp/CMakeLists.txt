# Builds libcyhwdecode.so — the OH_AVCodec hardware decode package.
#
# Deliberately has NO FFmpeg include/link dependency: this package only wraps the platform
# decoder (libnative_media_vdec + core + codecbase) behind cyhwdecode.h.  The FFmpeg engine
# loads it at runtime with dlopen; the two packages stay independent.
cmake_minimum_required(VERSION 3.16)
project(cyhwdecode C)

add_library(cyhwdecode SHARED
  cyhw_codec.c
  cyhw_probe.c
  cyhw_napi.c)

target_include_directories(cyhwdecode PUBLIC "${CMAKE_CURRENT_LIST_DIR}/include")

target_link_libraries(cyhwdecode
  PRIVATE
    libace_napi.z.so
    libhilog_ndk.z.so
    # The platform codec NDK: vdec (video decoder), core (OH_AVFormat), codecbase (shared
    # types, buffer attributes, error codes).
    libnative_media_vdec.so
    libnative_media_core.so
    libnative_media_codecbase.so
    "-lm" "-lpthread" "-ldl")

target_compile_options(cyhwdecode PRIVATE
  -Wall -Wextra -Wshadow -Wstrict-prototypes -Wmissing-prototypes)

# Only the C API declared CYHW_API (visibility default) leaves this .so; everything else is
# internal.  The FFmpeg engine resolves those entries with dlsym.
target_compile_options(cyhwdecode PRIVATE -fvisibility=hidden)
target_link_options(cyhwdecode PRIVATE "-Wl,--exclude-libs,ALL")