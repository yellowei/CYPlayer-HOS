# Cross toolchain for the CYPlayer-HOS third-party CMake builds.
# Linux-host OHOS clang 15.0.4 — see paths.sh for why this and not the SDK's
# Windows-host clang (short version: no WSL interop on the critical path).
#
# Paths come from the environment when it provides them (paths.sh exports TCROOT/SYSROOT),
# falling back to what this box was verified with.  They cannot be derived from
# CMAKE_CURRENT_SOURCE_DIR — CMake re-reads this file from inside its own check-build,
# where $HOME does not survive every layer — so the environment is the seam.
if(DEFINED ENV{TCROOT} AND NOT "$ENV{TCROOT}" STREQUAL "")
  set(TC "$ENV{TCROOT}")
else()
  set(TC "/home/yellowei/cybuild/clang15/clang_linux-x86_64-57fd63-0530_sp3")
endif()
if(DEFINED ENV{SYSROOT} AND NOT "$ENV{SYSROOT}" STREQUAL "")
  set(SR "$ENV{SYSROOT}")
else()
  set(SR "/home/yellowei/cybuild/sysroot")
endif()

# ABI comes from the environment (paths.sh exports TARGET).  The default is exactly
# what this file was verified with, so an unset environment changes nothing.
if(DEFINED ENV{TARGET} AND NOT "$ENV{TARGET}" STREQUAL "")
  set(TGT "$ENV{TARGET}")
else()
  set(TGT "aarch64-linux-ohos")
endif()
if(TGT STREQUAL "x86_64-linux-ohos")
  set(CMAKE_SYSTEM_PROCESSOR x86_64)
else()
  set(CMAKE_SYSTEM_PROCESSOR aarch64)
endif()

# Linux, not Generic: OHOS is the Linux kernel + musl, and mbedtls gates real
# features on CMAKE_SYSTEM_NAME MATCHES "Linux". Generic would cost us the
# Threads module, which mbedtls wants.
set(CMAKE_SYSTEM_NAME Linux)
# CMAKE_SYSTEM_PROCESSOR is set above, from the ABI.

set(CMAKE_C_COMPILER        "${TC}/bin/clang")
set(CMAKE_CXX_COMPILER      "${TC}/bin/clang++")
set(CMAKE_SYSROOT           "${SR}")
set(CMAKE_C_COMPILER_TARGET   "${TGT}")
set(CMAKE_CXX_COMPILER_TARGET "${TGT}")

# REQUIRED. Without it clang falls back to /usr/bin/ld, which has no aarch64
# emulation and dies with "unrecognised emulation mode: aarch64linux".
set(CMAKE_EXE_LINKER_FLAGS_INIT    "-fuse-ld=lld")
set(CMAKE_SHARED_LINKER_FLAGS_INIT "-fuse-ld=lld")
set(CMAKE_MODULE_LINKER_FLAGS_INIT "-fuse-ld=lld")

set(CMAKE_C_FLAGS_INIT   "-fPIC -O2 -D_FORTIFY_SOURCE=2")
set(CMAKE_CXX_FLAGS_INIT "-fPIC -O2 -D_FORTIFY_SOURCE=2")

# Cross-compiling: search target paths for libs/headers, host paths for programs.
set(CMAKE_FIND_ROOT_PATH "${SR}")
# ...and the staging prefix too, when paths.sh exported it.  A component that CONSUMES
# another prebuilt component (libssh -> mbedTLS) finds it ONLY inside this root list,
# because MODE ONLY below forbids host paths; leaving $OUT out made libssh's find_package
# miss mbedTLS and quietly plan an OpenSSL build instead.
if(DEFINED ENV{OUT} AND NOT "$ENV{OUT}" STREQUAL "")
  list(APPEND CMAKE_FIND_ROOT_PATH "$ENV{OUT}")
endif()
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
