# LoreFlow

LoreFlow is an Android audiobook player with offline playback, a local notebook, and on-demand story help. Ask by voice or text, or request a recap. The development build sends text to a local answer service and cites only complete passages reached in the current edition.

## Scripted setup and demo

The Makefile uses Gemini 3.5 Flash-Lite by default. Set `GEMINI_API_KEY` in
your shell or git-ignored `.env` and run these commands from the repository root.

```sh
# One-time: Python deps, audiobook media, content packages, BGE vectors,
# Kokoro model, wake-word model, and debug APK.
make setup

# Every demo run: Kokoro, FastAPI, and Flutter on a USB-connected Android device.
make demo
```

`make backend` runs only FastAPI. For local Qwen, run `make setup MODEL=qwen`
once, then use `make demo MODEL=qwen` or `make backend MODEL=qwen`. The
backend-only Qwen command expects Ollama to be running.

Enable USB debugging and authorize the computer on one connected Android device.
The demo waits for Kokoro on `127.0.0.1:8002`, starts FastAPI on
`127.0.0.1:8000`, forwards both ports over ADB, and runs Flutter on the device.
The Qwen demo also starts the pinned Ollama model.
Service logs go to `.loreflow/logs/`. Direct script invocations default to Qwen.

Stop the demo with **Ctrl-C** or by quitting `flutter run`. On exit it stops the services it started and removes the demo lock. An Ollama server that was already running is left alone. If a run was interrupted or a stale demo lock remains, clean up with `./scripts/stop-demo.sh` (or `make stop`).

Useful variants:

```sh
./scripts/setup.sh --skip-ollama     # skip the model pull when it is already installed
./scripts/setup.sh --offline         # reuse the cached BGE encoder
./scripts/build.sh                   # rebuild content packages and the APK only
./scripts/demo.sh --build            # rebuild, then start the emulator demo
./scripts/demo.sh --device           # start the demo on a connected Android device
./scripts/demo.sh --no-kokoro        # use the Android fallback voice only
./scripts/demo.sh --keep-emulator    # leave the emulator running on exit
./scripts/stop-demo.sh               # stop services and close the emulator
./scripts/backend.sh                 # run only FastAPI in the foreground
./scripts/kokoro.sh                  # run only Kokoro in the foreground
make help                            # list the same entry points
```

Copy `.env.example` to `.env` to override the AVD, Kokoro directory, model pins, or encoder revision. The detailed manual commands, including USB-phone mode, remain below.

If the app shows **Connect to the demo computer to use story help**, the emulator has no route to `10.0.2.2`. `demo.sh` now disables airplane mode and enables Wi-Fi automatically. To repair a running emulator by hand:

```sh
adb shell cmd connectivity airplane-mode disable
adb shell svc wifi enable
```

Then tap **Retry**. The FastAPI and Kokoro ports are `8000` and `8002`.

If voice help asks you to restart the service, stop the running FastAPI process and start `make backend` from this checkout. Then tap **Retry** to reuse the same transcript and playhead.

## Build the library

Use Flutter 3.47.8, Android SDK and NDK, JDK 17 or newer supported by Gradle, Python 3.14, FFmpeg with FFprobe, and Ollama. Run these commands from the repository root.

```sh
python3.14 -m venv .venv
.venv/bin/pip install -r service/requirements.txt

curl -fL https://archive.org/download/adventures_holmes/adventureholmes_07_doyle.mp3 \
  -o content/sources/carbuncle.mp3
curl -fL https://archive.org/download/adventures_holmes/adventureholmes_09_doyle.mp3 \
  -o content/sources/engineer.mp3
shasum -a 256 -c content/sources/recordings.sha256

for title in carbuncle engineer; do
  ffmpeg -nostdin -v error -i "content/sources/$title.mp3" \
    -map_metadata -1 -ac 1 -c:a aac -b:a 64k -movflags +faststart \
    -fflags +bitexact -flags:a +bitexact "content/sources/$title.m4a"
done

export LOREFLOW_ENCODER_REVISION=5c38ec7c405ec4b44b94cc5a9bb96e735b38267a
.venv/bin/python -m service.content build --output content/generated \
  --encoder-revision "$LOREFLOW_ENCODER_REVISION" \
  content/sources/carbuncle.json content/sources/engineer.json
.venv/bin/python -m service.content export-phone content/generated app/assets/library
```

The first package build downloads the pinned BGE encoder. Use `--local-files-only` after it is cached. Reuse an edition's encoded audio when rebuilding its search index. The builder checks the audio, alignment, vector data, and matching package identity before publishing a catalog. Changes to audio bytes or alignment require a new package version.

The two complete recordings are *The Adventure of the Blue Carbuncle* (J. A. Carter, 41:34) and *The Adventure of the Engineer's Thumb* (Kevin McAsh, 42:03), written by Arthur Conan Doyle. The recording tracks are 7 and 9 from the 2007 LibriVox edition. The aligned excerpts use Project Gutenberg ebook 1661. The source JSON records the attribution and timing for each edition. [LibriVox catalog](https://librivox.org/the-adventures-of-sherlock-holmes/) · [LibriVox public-domain policy](https://librivox.org/pages/public-domain/) · [Project Gutenberg edition](https://www.gutenberg.org/ebooks/1661)

## Run the laptop demo

Start Ollama on loopback and download the local model before testing. Use `qwen3.5:9b-q4_K_M` at digest `56671c2ab9385f9cfcb404638e32cd62d88e3501d44822208363c010179a3c90`. Check the installed digest using `GET http://127.0.0.1:11434/api/tags`.

```sh
export LOREFLOW_PACKAGE_ROOT=content/generated
export LOREFLOW_ENCODER_REVISION=5c38ec7c405ec4b44b94cc5a9bb96e735b38267a
export LOREFLOW_OLLAMA_MODEL=qwen3.5:9b-q4_K_M
export LOREFLOW_OLLAMA_DIGEST=56671c2ab9385f9cfcb404638e32cd62d88e3501d44822208363c010179a3c90
.venv/bin/python -m service
```

The demo editions use reviewed recap points from `content/recaps`. Each file matches a specific manifest fingerprint and cites the aligned transcript passages. Ask and Recap use the current playhead, including after a seek. Editions and positions without a matching reviewed point use the generated recap flow.

Start Kokoro in a second terminal for spoken answers and recaps. The voice worker runs locally in its own Python 3.12 environment. It uses the George preset and leaves the audiobook recordings and citation timestamps intact. [Kokoro ONNX model release](https://github.com/thewh1teagle/kokoro-onnx/releases/tag/model-files-v1.0)

```sh
export LOREFLOW_KOKORO_DIR="${LOREFLOW_KOKORO_DIR:-$HOME/.cache/loreflow/kokoro}"
mkdir -p "$LOREFLOW_KOKORO_DIR"
uv venv --python 3.12 "$LOREFLOW_KOKORO_DIR/.venv"
uv pip install --python "$LOREFLOW_KOKORO_DIR/.venv/bin/python" -r service/requirements-kokoro.txt

for asset in kokoro-v1.0.int8.onnx voices-v1.0.bin; do
  curl -fL "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/$asset" \
    -o "$LOREFLOW_KOKORO_DIR/$asset"
done
(
  cd "$LOREFLOW_KOKORO_DIR" && shasum -a 256 -c <<'SHA256'
6e742170d309016e5891a994e1ce1559c702a2ccd0075e67ef7157974f6406cb  kokoro-v1.0.int8.onnx
bca610b8308e8d99f32e6fe4197e7ec01679264efed0cac9140fe9c29f1fbf7d  voices-v1.0.bin
SHA256
)
"$LOREFLOW_KOKORO_DIR/.venv/bin/python" -m service.kokoro_speech \
  "$LOREFLOW_KOKORO_DIR/kokoro-v1.0.int8.onnx" "$LOREFLOW_KOKORO_DIR/voices-v1.0.bin"
```

Start an Android 12 or newer virtual device in Android Studio Device Manager. Use the emulator ID from `flutter devices` to launch the Flutter app.

```sh
cd app
flutter pub get --enforce-lockfile
flutter devices
flutter run -d <emulator-id>
```

The emulator connects to the laptop's answer service at `http://10.0.2.2:8000` and its Kokoro worker at `http://10.0.2.2:8002`. Use Ask, then Type when capture opens, and use Recap for the walkthrough. Kokoro reads checked responses from typed or spoken questions. If Kokoro is unavailable or takes more than five seconds to return audio, the app tries the installed offline Android voice. For optional microphone input, enable host microphone input in the emulator's Extended Controls and check that the device has on-device English recognition. [Emulator networking](https://developer.android.com/studio/run/emulator-networking-address) · [Emulator microphone settings](https://developer.android.com/studio/run/emulator-extended-controls)

### Enable “Hey Bramble” in the Android demo

Android uses Sherpa-ONNX 2.0.3 and the English GigaSpeech Zipformer 3.3M int8 model to detect “Hey Bramble” on-device. Android's on-device speech recognizer captures the request after wake detection. Wake detection setup uses a pretrained model and needs no account or API key. [Sherpa-ONNX release](https://github.com/k2-fsa/sherpa-onnx/releases/tag/v2.0.3) · [English model and keyword setup](https://k2-fsa.github.io/sherpa/onnx/kws/pretrained_models/index.html#sherpa-onnx-kws-zipformer-gigaspeech-3-3m-2024-01-01-english)

From the repository root, stage the four model files for the debug APK. The generated `keywords.txt` is checked in alongside the model's upstream README.

```sh
(
  set -eu
  download_dir=$(mktemp -d)
  trap 'rm -rf "$download_dir"' EXIT
  model=sherpa-onnx-kws-zipformer-gigaspeech-3.3M-2024-01-01
  archive="$download_dir/$model.tar.bz2"
  curl -fL "https://github.com/k2-fsa/sherpa-onnx/releases/download/kws-models/$model.tar.bz2" -o "$archive"
  printf '%s  %s\n' f170013b4716e41b62b9bfd809687c207cef798ef9bc6534d524e17af9b6561a "$archive" |
    shasum -a 256 -c -
  tar -xjf "$archive" -C "$download_dir"
  cp "$download_dir/$model/"*.int8.onnx "$download_dir/$model/tokens.txt" \
    app/android/app/src/debug/assets/wake-model/
)
```

To regenerate the keyword list, install `sherpa-onnx==2.0.3`, `click`, `sentencepiece`, and `pypinyin` in a Python environment. Run the following with `model_dir` set to the extracted model directory. The list also includes “Hey Brambles” as a competing keyword. LoreFlow opens Ask when Sherpa-ONNX reports “Hey Bramble.”

```sh
printf '%s\n' 'HEY BRAMBLE' 'HEY BRAMBLES' > keywords_raw.txt
sherpa-onnx-cli text2token --tokens "$model_dir/tokens.txt" --tokens-type bpe \
  --bpe-model "$model_dir/bpe.model" keywords_raw.txt \
  app/android/app/src/debug/assets/wake-model/keywords.txt
```

Rebuild and run on Android 12 or newer with on-device English speech recognition. Open **Listening settings** from the library, enable **Active Listening**, allow microphone access, and start narration. When the player shows **Listening for “Hey Bramble”**, say “Hey Bramble” and wait for **Listening…**. Then ask a question or, with the Gemini backend, say “What just happened?” for **Last minute** or “Catch me up from the start” for **Story so far**. “Give me a recap” defaults to **Last minute**. Both recap options stop at the playhead where narration paused. If microphone access was denied, you can grant it in Android’s app permissions. If the build lacks the model or the device cannot run wake detection, the player displays **Voice activation unavailable**. Tap **Ask** to speak or type. [Hands-free acceptance cases](LOREFLOW_IMPLEMENTATION_PLAN.md#9-demo-acceptance-test-cases)

With the Gemini backend, say “Who was Peterson? Save the answer” to ask and save in one request. “Bookmark that answer” saves the previous answer or recap in the current player. Say “Rewind 10 seconds” or “Skip ahead 30 seconds” to move from the paused playhead. Rewind and fast forward default to 10 seconds when you omit the duration.

For the full demo on a USB-connected phone, run the laptop services above, then forward the two loopback ports and launch the debug app with USB mode enabled. Wake detection and question capture also work with the ports disconnected.

```sh
adb -s <phone-id> reverse tcp:8000 tcp:8000
adb -s <phone-id> reverse tcp:8002 tcp:8002
cd app
flutter run -d <phone-id> --dart-define=LOREFLOW_USB_DEMO=true
```

The model archive identifies its license as Apache 2.0. The APK includes the upstream model README when using these debug assets and carries the Apache 2.0 license text with the Sherpa-ONNX library. [Upstream model licensing discussion](https://github.com/k2-fsa/sherpa-onnx/issues/3802)

## Run the checks

```sh
.venv/bin/python -m unittest discover -s service/tests -v
cd app
test -f assets/library/catalog.json || printf '[]\n' > assets/library/catalog.json
flutter pub get --enforce-lockfile
dart format --output=none --set-exit-if-changed lib test
flutter analyze --fatal-infos --no-pub
flutter test --no-pub
flutter build apk --debug --no-pub
```

GitHub Actions runs the Python and Flutter suites and compiles the Android debug app with a fixture catalog. The emulator walkthrough, listening trial, and quality gates are in the [implementation plan](LOREFLOW_IMPLEMENTATION_PLAN.md#9-demo-acceptance-test-cases).

### Benchmark question answering

With the bundled content and Ollama model installed, start `make backend MODEL=qwen`
against a running Ollama server. In another terminal run:

```sh
.venv/bin/python scripts/benchmark-questions.py --target 3
```

The benchmark sends 24 question-and-position pairs across the two editions,
twice by default. It reports complete HTTP response times, including retrieval
and answer verification. It excludes one warmup request, checks expected answers,
neutral outcomes and citation cutoffs, and exits with a failure if any case fails
or p95 meets or exceeds the target. Use `--runs 1` for a single pass and
`--url` to compare with a backend on another local port.

### Try Gemini alongside Qwen

Set `GEMINI_API_KEY` in your shell or in the git-ignored `.env`. Keep the
Qwen backend on port 8000 and start a separate experimental backend:

```sh
LOREFLOW_BACKEND_PORT=8001 make backend
```

Run the same benchmark against each backend, sequentially:

```sh
.venv/bin/python scripts/benchmark-questions.py --url http://127.0.0.1:8000 --runs 1
.venv/bin/python scripts/benchmark-questions.py --url http://127.0.0.1:8001 --runs 1 --interval 10
```

The Gemini backend uses Gemini 3.5 Flash-Lite for both answer generation and
verification. It sends benchmark questions and selected transcript excerpts
to Google's API. Retrieval and citation checks still run locally. Compare the
per-question answers and failures alongside the p95 latencies.

The pause between requests stays outside the measured latency. Adjust it for
your project's [Gemini rate limits](https://aistudio.google.com/rate-limit).
A full 24-case pass plus warmup can use up to 50 API calls because generation
and verification each use a call.
