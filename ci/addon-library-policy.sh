#!/data/data/com.termux/files/usr/bin/bash

# Runtime resolution rules for the shared objects a native addon needs.
#
# The pinned Termux nodejs-lts headers set "OS": "android" in
# usr/include/node/config.gypi. Node's own common.gypi therefore evaluates
#
#   ['OS=="android"', { 'target_conditions': [
#       ['_toolset=="target"', { 'libraries': [ '-llog' ] }] ] }]
#
# for every target that includes it, which includes every addon built with
# node-gyp. The addon link line consequently contains "-llog" and the built
# addon records liblog.so as a dynamic dependency, even though the addon
# sources themselves never call a logging function.
#
# Termux ships no liblog package: the live Termux index offers liblog4c,
# liblog4c-static and liblog4cxx only. liblog.so is an Android platform
# library. It lives in /system/lib64 on the device and is part of the public
# platform API. The pinned container mirrors that layout: the image installs
# the aosp-libs package and symlinks /system to its tree, so the platform
# library directory has the same path in the container as on the device.
#
# The Bionic core libraries belong to the same class: the Termux prefix ships
# neither libc.so, libm.so nor libdl.so. Termux binaries such as bash carry a
# runpath of $PREFIX/lib and resolve the core libraries from /system/lib64.
#
# Only public platform libraries are accepted here. Private platform
# libraries are not reachable for an application process; Termux ships its own
# shims for the private ones it needs (libandroid-support, libandroid-glob,
# libandroid-posix-semaphore, libandroid-selinux, libandroid-stub).

# Android platform libraries an application process may link against. A new
# entry requires the same evidence: the library must be part of the public
# platform API and must exist in the platform library directory.
ANDROID_PLATFORM_LIBRARIES="liblog.so"

# Prints the directory that holds the Android platform libraries.
#
# On the device this is /system/lib64. The pinned container reaches the same
# tree through the image symlink /system -> $PREFIX/opt/aosp, and the
# aosp-libs package itself lives in $PREFIX/opt/aosp. Exit code 1 means that
# no platform library directory was found at all.
bionic_android_system_lib_dir() {
  local prefix="$1"
  if [[ -d /system/lib64 ]]; then
    printf '/system/lib64\n'
    return 0
  fi
  if [[ -d "$prefix/opt/aosp/lib64" ]]; then
    printf '%s\n' "$prefix/opt/aosp/lib64"
    return 0
  fi
  return 1
}

# Prints whether a library appears in the dynamic dependency list of an
# addon. The list is read from "readelf -d" and therefore contains one entry
# per line; the comparison must not depend on that separator.
bionic_library_is_needed() {
  local library="$1" needed="$2" candidate
  for candidate in $needed; do
    [[ "$candidate" == "$library" ]] && return 0
  done
  return 1
}

# Prints where a required shared object is resolved from:
#
#   bionic-core        the Bionic core libraries of the platform
#   android-platform   a public platform library from the platform directory
#   termux-prefix      a shared object provided by the Termux prefix
#
# Exit code 0 means the library resolves. Exit code 2 means the library is a
# known platform library that is missing from the platform directory. Exit
# code 1 means the library is unknown and resolves nowhere.
bionic_library_origin() {
  local library="$1" prefix_lib_dir="$2" platform_lib_dir="$3"
  case "$library" in
    libc.so|libm.so|libdl.so)
      printf 'bionic-core\n'
      return 0
      ;;
  esac
  if [[ -e "$prefix_lib_dir/$library" ]]; then
    printf 'termux-prefix\n'
    return 0
  fi
  case " $ANDROID_PLATFORM_LIBRARIES " in
    *" $library "*)
      if [[ -e "$platform_lib_dir/$library" ]]; then
        printf 'android-platform\n'
        return 0
      fi
      return 2
      ;;
  esac
  return 1
}