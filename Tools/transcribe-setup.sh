#!/bin/bash
# Build the local ASR executable and fetch its English weights only.
# Requires CMake, Git, ffmpeg, Python 3, and Apple's command-line tools.
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build/speech/words
cd .build/speech
if [ ! -d whisper.cpp/.git ]; then
  git clone --depth 1 --branch v1.7.6 https://github.com/ggml-org/whisper.cpp whisper.cpp
fi
test "$(git -C whisper.cpp rev-parse HEAD)" = a8d002cfd879315632a579e73f0148d06959de36
if [ ! -f ggml-base.en.bin ]; then
  curl -L --fail https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin -o ggml-base.en.bin.download
  echo 'a03779c86df3323075f5e796cb2ce5029f00ec8869eee3fdfb897afe36c6d002  ggml-base.en.bin.download' | shasum -a 256 -c -
  mv ggml-base.en.bin.download ggml-base.en.bin
fi
echo 'a03779c86df3323075f5e796cb2ce5029f00ec8869eee3fdfb897afe36c6d002  ggml-base.en.bin' | shasum -a 256 -c -
cmake -S whisper.cpp -B build -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON -DGGML_NATIVE=OFF -DWHISPER_BUILD_TESTS=OFF -DCMAKE_BUILD_TYPE=Release
cmake --build build --config Release --target whisper-cli -j6
# Optional higher-accuracy English model for isolated singing and DTW alignment.
if [ "${1:-}" = "--precise" ]; then
  expected=c6138d6d58ecc8322097e0f987c32f1be8bb0a18532a3f88f734d1bbf9c41e5d
  if [ ! -f ggml-small.en.bin ]; then
    curl -L --fail https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.en.bin -o ggml-small.en.bin.download
    echo "$expected  ggml-small.en.bin.download" | shasum -a 256 -c -
    mv ggml-small.en.bin.download ggml-small.en.bin
  fi
  echo "$expected  ggml-small.en.bin" | shasum -a 256 -c -
fi
