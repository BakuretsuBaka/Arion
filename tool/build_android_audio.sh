#!/bin/bash -e
# Builds media_kit's Android libmpv with the filters Arion needs added, and FLAC
# output for saving remixes.
# Linux only; needs ANDROID_HOME. The jars end up in the folder given.
out=$(mkdir -p "$1" && cd "$1" && pwd)
work=$(mktemp -d)
git clone --depth 1 --branch v1.1.8 https://github.com/media-kit/libmpv-android-audio-build "$work/build"
cd "$work/build/buildscripts"
sed -i 's/^\(\s*\)--enable-filter=equalizer \\$/&\n\1--enable-filter=aresample \\\n\1--enable-filter=loudnorm \\\n\1--enable-filter=ebur128 \\\n\1--enable-filter=asetpts \\\n\1--enable-filter=asetrate \\\n\1--enable-filter=atempo \\\n\1--enable-filter=aecho \\\n\1--enable-filter=afade \\\n\1--enable-encoder=flac \\\n\1--enable-muxer=flac \\/' scripts/ffmpeg.sh
grep -q 'enable-muxer=flac' scripts/ffmpeg.sh
mkdir -p sdk
ln -s "$ANDROID_HOME" sdk/android-sdk-linux
chmod +x ./*.sh include/*.sh
./bundle.sh
cp deps/media-kit-android-helper/app/build/outputs/apk/release/default-*.jar "$out/"
