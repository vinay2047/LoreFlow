# LoreFlow

LoreFlow is an Android audiobook player with offline playback, a local notebook, and on-demand story help. Ask by voice or text, or request a recap. The development build sends text to a local answer service and cites only complete passages reached in the current edition.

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

Start Ollama on loopback and download the local model before testing. The prepared demo computer used `qwen3:8b` at digest `500a1f067a9f782620b40bee6f7b0c89e17ae61f686b92c24933e4ca4b2b8b41`. Check the installed digest using `GET http://127.0.0.1:11434/api/tags`.

```sh
export LOREFLOW_PACKAGE_ROOT=content/generated
export LOREFLOW_ENCODER_REVISION=5c38ec7c405ec4b44b94cc5a9bb96e735b38267a
export LOREFLOW_OLLAMA_MODEL=qwen3:8b
export LOREFLOW_OLLAMA_DIGEST=500a1f067a9f782620b40bee6f7b0c89e17ae61f686b92c24933e4ca4b2b8b41
.venv/bin/python -m service
```

Start an Android 12 or newer virtual device in Android Studio Device Manager. Use the emulator ID from `flutter devices` to launch the Flutter app.

```sh
cd app
flutter pub get --enforce-lockfile
flutter devices
flutter run -d <emulator-id>
```

The emulator connects to the laptop's loopback service at `http://10.0.2.2:8000`. Use Ask, then Type when capture opens, and use Recap for the walkthrough. For an optional spoken turn, enable host microphone input in the emulator's Extended Controls and check that the virtual device has on-device English recognition and an offline English voice. [Emulator networking](https://developer.android.com/studio/run/emulator-networking-address) · [Emulator microphone settings](https://developer.android.com/studio/run/emulator-extended-controls)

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
