#!/bin/sh
# Cross-compile the Rust extension runtime for Android and copy the .so files
# into the Flutter project.
#
# Prerequisites:
#   rustup target add aarch64-linux-android (and/or armv7, x86_64)
#   cargo install cargo-ndk
#   Android NDK installed (ANDROID_NDK_HOME set)
set -e
cd "$(dirname "$0")/../backend"

cargo ndk -t arm64-v8a -t armeabi-v7a -t x86_64 \
    -o ../app/android/app/src/main/jniLibs \
    build --release

echo "Native libraries copied to app/android/app/src/main/jniLibs"
