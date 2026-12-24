# Native side of the cyplayer HAR — design D1's "ArkTS shell + native kernel + NAPI
# bridge", first exercised by task 1.2's spike.
#
# The toolchain here is the SDK's own (hvigor drives it).  The third-party archives are
# consumed as static libraries produced separately — see design D2 and
# third_party/build/.  They are all built -fPIC for exactly this reason: the
# build-and-package spec requires them "statically linked into the delivered .so".
cmake_minimum_required(VERSION 3.16)
project(cyffmpeg C)

# OHOS_ARCH is exactly arm64-v8a | armeabi-v7a | x86_64 (ohos.toolchain.cmake:97-110) and
# third_party/prebuilt/ is laid out by those same names — so the abi is a path component,
# not a mapping table that can drift.
get_filename_component(REPO "${CMAKE_CURRENT_LIST_DIR}/../../../.." ABSOLUTE)
set(PREBUILT "${REPO}/third_party/prebuilt/${OHOS_ARCH}")
if(NOT IS_DIRECTORY "${PREBUILT}/lib")
  message(FATAL_ERROR
    "no prebuilt tree for OHOS_ARCH='${OHOS_ARCH}' at ${PREBUILT}/lib — run "
    "third_party/build/build-all.sh ${OHOS_ARCH} first")
endif()

include_directories("${PREBUILT}/include")
# The hardware decode package's C API header (cyhwdecode.h) — header only: the library is
# loaded at runtime with dlopen (hw_bridge.c), never linked.  The OH_AVCodec code itself
# lives in the separate @cy/harmonyos-hwdecode package.
include_directories("${REPO}/cyhwdecode/src/main/cpp/include")

# The three archives that own a generated registration table — verified against the
# archive itself, not from memory: libavformat.a carries allformats.o + protocols.o,
# libavcodec.a carries allcodecs.o, libavfilter.a carries allfilters.o.  Those objects
# are otherwise unreferenced, so plain linking drops them and avformat_open_input then
# answers "format not found" at runtime.  These three, and ONLY these, go inside
# --whole-archive.
set(FFMPEG_REGISTERED
  "${PREBUILT}/lib/libavformat.a"
  "${PREBUILT}/lib/libavcodec.a"
  "${PREBUILT}/lib/libavfilter.a")

# Plain function libraries — no registration table, so nothing is lost by letting the
# linker pull only what is referenced.  They must stay OUTSIDE the whole-archive group:
# libswscale.a and libavcodec.a each contain their own half2float.o, and whole-archiving
# both is a duplicate symbol (measured — it is the first thing ld.lld complained about).
# With swscale outside, its copy stays out and both libraries bind to the one definition.
set(FFMPEG_PLAIN
  "${PREBUILT}/lib/libswresample.a"
  "${PREBUILT}/lib/libswscale.a"
  "${PREBUILT}/lib/libavutil.a"
  # Task 2.8: fftools' opt_common.o references libavdevice (the -sinks listing paths),
  # and fftools/ffmpeg.o calls avdevice_register_all — which IS libavdevice's generated
  # alldevices.o, so plain linking pulls the registration through by reference.  Stays
  # outside whole-archive for the half2float rule above
  "${PREBUILT}/lib/libavdevice.a")

# mbedcrypto references everest/p256m; pkgconf does not list them in Requires, but a
# static archive only contributes what is needed, so carrying them is free insurance.
#
# libssh sits FIRST among these on purpose: it imports mbedtls_* (133 of them, measured),
# and static link order is left-to-right — an archive that appears before libmbedcrypto.a
# is the only order in which those references resolve; the reverse order leaves them
# undefined.  libxml2 has no in-tree dependency of its own (DASH's parser).
set(DEP_LIBS
  "${PREBUILT}/lib/libssh.a"
  "${PREBUILT}/lib/libmbedtls.a"
  "${PREBUILT}/lib/libmbedx509.a"
  "${PREBUILT}/lib/libmbedcrypto.a"
  "${PREBUILT}/lib/libeverest.a"
  "${PREBUILT}/lib/libp256m.a"
  "${PREBUILT}/lib/libsmb2.a"
  "${PREBUILT}/lib/libsonic.a"
  "${PREBUILT}/lib/libxml2.a"
  # dav1d-av1: FFmpeg's libdav1d decoder wrapper (inside the whole-archived libavcodec.a)
  # is the only user, so plain linking pulls exactly the objects it needs.  Linking it does
  # not make it reachable to a consumer: --exclude-libs below hides every dav1d_* name.
  "${PREBUILT}/lib/libdav1d.a")

add_library(cyffmpeg SHARED
  cyffmpeg_napi.c
  avio_smbp.c
  demux.c
  decode.c
  decode_internal.c
  hw_bridge.c
  hw_backend.c
  renderprobe.c
  audiospike.c
  audio.c
  render_gles.c
  xcomp.c
  playback.c
  ffmain.c
  subtitles.c)

target_link_libraries(cyffmpeg
  PRIVATE
    "-Wl,--whole-archive"
      ${FFMPEG_REGISTERED}
    "-Wl,--no-whole-archive"
    ${FFMPEG_PLAIN}
    # Task 2.8's command entry — ffmain.c calls fftools' main(); the archive is built by
    # third_party/build/ffmpeg.sh from the fftools objects that --enable-ffmpeg makes make
    # compile.  Plain, NOT whole-archive: the reference to main pulls ffmpeg.o, which
    # pulls the rest of fftools through its own call graph, and no generated registration
    # table lives in fftools (the three that do are already handled above).
    "${PREBUILT}/lib/libfftools.a"
    ${DEP_LIBS}
    libace_napi.z.so
    libz.so                 # the sysroot ships zlib but has no pkgconfig dir — see D2
    libhilog_ndk.z.so
    # No OH_AVCodec libraries here on purpose: hardware decoding lives in the separate
    # @cy/harmonyos-hwdecode package and is reached only through dlopen at runtime
    # (hw_bridge.c).  libcyffmpeg.so itself contains no platform decoder code.
    # Task 2.4's render layer.  EGL links normally — its runtime lib is real (the probe walked
    # it end-to-end to a green pixel); libnative_window.so carries the OHNativeWindow type the
    # XComponent callback hands over, libace_ndk.z.so the native XComponent callbacks.
    # libGLESv2 is deliberately NOT linked: the sysroot stub resolves at link time and lies at
    # run time here (measured 2026-10-23, pinned in RenderProbe.test.ets), so every GL entry
    # point comes from eglGetProcAddress instead — the canonical ES2 path.
    libEGL.so
    libnative_window.so
    libace_ndk.z.so
    # Task 2.6's audio layer (audiospike.c first) — the ohaudio NDK, sysroot lib for both abis.
    libohaudio.so
    # libm/libpthread/libdl are folded into musl's libc here; there is no libm.so file,
    # so they must be passed as driver flags, not as library names CMake would search.
    "-lm" "-lpthread" "-ldl")

# The bridge is the part most likely to be wrong, and it is the part D3 flagged:
# "seek 语义要做对".  Warnings on, and no silent conversion failures.
target_compile_options(cyffmpeg PRIVATE
  -Wall -Wextra -Wshadow -Wstrict-prototypes -Wmissing-prototypes)

# Task 2.1 — the dynamic table is the consumer-facing surface, and by default every global in
# every archive we link lands in it.  Measured 2026-12-04 before this flag, on the arm64 build:
# 2788 defined functions (ff_* 1144, mbedtls_* 986, psa_* 152, smb2_* 291, bundled
# SHA/MD/AES/MD4 213).  Two hosts using two versions of the HAR would have their C runtimes
# stomping each other's FFmpeg through the global scope; hiding them is not tidiness, it is
# what makes the package composable.  Consumers reach the player through NAPI only — the
# module registers itself in a constructor, no C entry point is part of the contract.
target_link_options(cyffmpeg PRIVATE "-Wl,--exclude-libs,ALL")

# ...and the same for our own .o files: with --exclude-libs the vendored 1144 ff_* names were
# gone but 89 of ours stayed (audio_*, decode_*, playback_*).  A consumer has no C-level entry
# point into this library — NAPI binds it through the module constructor — so nothing of ours
# needs a dynamic name either.  2788 -> 89 -> 6 (the two crt stubs and four toolchain globals).
target_compile_options(cyffmpeg PRIVATE -fvisibility=hidden)
