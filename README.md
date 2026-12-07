# LoreFlow

**An offline-first Android audiobook companion that respects your place in the story.**

LoreFlow plays audiobooks offline and lets listeners recover missed context—unfamiliar words, character relationships, or recent plot events—by voice or text without leaving the player or encountering future-chapter spoilers. Every answer, recap, character graph edge, and notebook entry is strictly gated by the listener's current playhead (`cutoff_ms`) and cites only complete passages already heard.

---

## Key Features

- **Zero-Spoiler Knowledge Horizon (`cutoff_ms`):** Retrieval, recaps, character graphs, and notebook visibility all stop at the current playhead. Rewinding hides later facts until playback reaches them again.
- **Hands-Free Voice & Typed Ask (*"Hey Jarvis"*):** Opt-in on-device wake detection via **openWakeWord** (`onnxruntime-android` + `AcousticEchoCanceler` / `NoiseSuppressor`) paired with Android on-device `SpeechRecognizer` and a reliable typed fallback.
- **Adaptive Context-Window Retrieval:** Hybrid **BM25 + `BAAI/bge-small-en-v1.5`** retrieval with Reciprocal Rank Fusion automatically switches between focused local context (`6,000` chars) for specific questions and 14-window story-wide sampling (`12,000` chars) for broad queries like *"list all the characters"*.
- **Dynamic Temporal Character Graph:** Interactive offline **Characters** view showing only nodes, aliases, and relationships reached at the current playhead. Tap any node or edge (e.g. `John Watson ↔ Sherlock Holmes`) to inspect its verbatim citation or ask *"Where did they meet?"* / *"How are they connected?"*, with honorific-tolerant matching (`Mrs Hudson` → `Mrs. Hudson`).
- **Multilingual "Code-Switch" Scaffolding:** Ask in-line (*"What does carbuncle mean in Hindi?"*, *"Explain in Spanish"*) or set a default **Help response language** in **Listening settings**. Answers are generated and cross-lingually verified in 20+ languages while keeping `verbatim` citations in English, spoken via **Kokoro TTS** (`bm_george`) for English and dynamic Android `TextToSpeech` locale voices for other languages.
- **Spoiler-Free Recaps & Playhead-Aware Notebook:** *Last minute* and *Story so far* recaps, plus a local SQLite Notebook for saved answers, recaps, unanswered questions, and personal *Theory* notes.

---

## Screenshots

| Library & Settings | Player & Broad Q&A |
| :---: | :---: |
| <img src="project%20screenshots/01-library.jpg" width="220" alt="Library" /><br>*Library (`01-library.jpg`)* | <img src="project%20screenshots/03-player.jpg" width="220" alt="Player" /><br>*Player (`03-player.jpg`)* |
| <img src="project%20screenshots/02-listening-settings.png" width="220" alt="Listening Settings" /><br>*Listening Settings (`02-listening-settings.png`)* | <img src="project%20screenshots/04-broad-characters-question.jpg" width="220" alt="Broad Characters Q&A" /><br>*Broad Story-Wide Q&A (`04-broad-characters-question.jpg`)* |

| Relationship & Multilingual Q&A | Temporal Character Graph |
| :---: | :---: |
| <img src="project%20screenshots/05-relationship-question-mrs-hudson.jpg" width="220" alt="Relationship Q&A" /><br>*Relationship Q&A (`05-relationship-question-mrs-hudson.jpg`)* | <img src="project%20screenshots/08-character-graph.png" width="220" alt="Character Graph" /><br>*Character Graph (`08-character-graph.png`)* |
| <img src="project%20screenshots/06-multilingual-answer-hindi.jpg" width="220" alt="Hindi Answer" /><br>*Hindi Scaffolding (`06-multilingual-answer-hindi.jpg`)* | <img src="project%20screenshots/09-character-node-sheet.jpg" width="220" alt="Node Sheet" /><br>*Node Sheet (`09-character-node-sheet.jpg`)* |
| <img src="project%20screenshots/07-multilingual-answer-bengali.jpg" width="220" alt="Bengali Answer" /><br>*Bengali Scaffolding (`07-multilingual-answer-bengali.jpg`)* | <img src="project%20screenshots/10-character-edge-sheet.png" width="220" alt="Edge Sheet" /><br>*Edge Detail & Quick-Ask (`10-character-edge-sheet.png`)* |

---

## Architecture & Tech Stack

### System Architecture
![LoreFlow System Architecture](docs/architecture/loreflow-system-architecture.png)

```mermaid
flowchart LR
    subgraph Mobile["Android / Flutter Client"]
        UI["Flutter UI<br/>(Material 3 · Light/Night)"]
        Player["Media3 ExoPlayer<br/>& MediaSession"]
        Wake["openWakeWord<br/>(onnxruntime-android:1.20.0 + AEC/NS)"]
        STT["Android SpeechRecognizer<br/>& TextToSpeech"]
        DB[("sqlite3<br/>Progress & Notebook")]
    end

    subgraph Backend["Python 3.14 Answer Service (FastAPI)"]
        API["FastAPI Endpoints"]
        Retrieval["Hybrid Retrieval<br/>BAAI/bge-small-en-v1.5 + BM25 (RRF)"]
        Graph["Temporal Character Graph<br/>Pure-Python BFS (service/graph.py)"]
        TTS["Kokoro ONNX<br/>(bm_george)"]
    end

    subgraph LLM["LLM Backends"]
        Gemini["Gemini Fallback Chain<br/>3.5-flash-lite → 3.1-flash-lite → 2.5-flash-lite"]
        Ollama["Local Ollama<br/>qwen3.5:9b-q4_K_M"]
    end

    UI <--> Player
    UI <--> DB
    Wake -->|"'Hey Jarvis' Trigger"| STT
    STT -->|Query + Playhead| API
    UI -->|Typed Ask / Graph Tap| API
    API --> Retrieval
    API --> Graph
    Retrieval --> LLM
    Graph --> LLM
    LLM --> API
    API --> TTS
    TTS -->|Audio Answer| UI
    API -->|Fallback Text| STT
```

### Spoiler-Safe Query, Retrieval & Graph Pipeline
![LoreFlow Query & Graph Pipeline](docs/architecture/loreflow-help-pipeline.png)

```mermaid
flowchart TD
    Q["User Query + Current Playhead (cutoff_ms)"] --> Gate["Spoiler Horizon Filter<br/>Exclude events after cutoff_ms"]
    Gate --> R["Hybrid Search<br/>BAAI/bge-small-en-v1.5 + BM25 (RRF)"]
    Gate --> G["Temporal Graph BFS<br/>(service/graph.py)"]
    R --> Ctx["Grounded Context<br/>(Book Passages + Graph Relations)"]
    G --> Ctx
    Ctx --> Gen{"LLM Generation<br/>Gemini (3.5 → 3.1 → 2.5) or Ollama"}
    Gen --> Out["Spoiler-Safe Answer + Citations<br/>(+ Multilingual Scaffolding)"]
    Out --> Voice["Kokoro ONNX (bm_george)<br/>or Android TTS"]
```

| Layer | Technology |
| --- | --- |
| **Mobile App** | Flutter (`Dart`), Material 3 (Light & Night themes), `sqlite3` local progress & notebook storage |
| **Android Audio & Speech** | Kotlin, Media3 ExoPlayer & MediaSession, `openWakeWord` (`onnxruntime-android:1.20.0` + AEC/NS), Android `SpeechRecognizer`, Android `TextToSpeech` |
| **Answer Service** | Python 3.14, FastAPI, `BAAI/bge-small-en-v1.5` + BM25 (RRF), pure-Python BFS temporal graph (`service/graph.py`) |
| **LLM & TTS** | Gemini (`3.5-flash-lite` → `3.1-flash-lite` → `2.5-flash-lite` 503 fallback) or local Ollama (`qwen3.5:9b-q4_K_M`), Kokoro ONNX (`bm_george`) |
| **Tests** | **116 passing automated tests** (`64` Python `unittest` + `52` Flutter `flutter test`) |

---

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

On Windows PowerShell, run the equivalent single-script launcher:

```powershell
.\scripts\demo.ps1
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

The demo editions use reviewed recap points from `content/recaps` and temporal character relationship graphs from `content/graphs` (built with `scripts/build-graphs.py` and bundled offline in `app/assets/graphs/`). Each file matches a specific manifest fingerprint and cites the aligned transcript passages. Ask, Recap, and the **Characters** graph screen use the current playhead, including after a seek—hiding unreached characters, later aliases, and future relationships. Editions and positions without a matching reviewed point use the generated recap flow.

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

### Enable “Hey Jarvis” in the Android demo

Android uses [openWakeWord](https://github.com/dscripka/openWakeWord) (`v0.5.1`) via ONNX Runtime (`onnxruntime-android:1.20.0`) to detect “Hey Jarvis” on-device with `AcousticEchoCanceler` and `NoiseSuppressor` attached when supported. Android's on-device speech recognizer captures the request after wake detection. Wake detection setup uses pretrained open-source ONNX models and needs no account or API key.

From the repository root, stage the three ONNX model files for the debug APK into `app/android/app/src/debug/assets/openwakeword/`:

```sh
mkdir -p app/android/app/src/debug/assets/openwakeword
for asset in melspectrogram.onnx embedding_model.onnx hey_jarvis_v0.1.onnx; do
  curl -fL "https://github.com/dscripka/openWakeWord/releases/download/v0.5.1/$asset" \
    -o "app/android/app/src/debug/assets/openwakeword/$asset"
done
```

Rebuild and run on Android 12 or newer with on-device English speech recognition. Open **Listening settings** from the library, enable **Active Listening**, allow microphone access, and start narration. When the player shows **Listening for “Hey Jarvis”**, say “Hey Jarvis” at a natural pace and wait for **Listening…**. Then ask a question or, with the Gemini backend, say “What just happened?” for **Last minute** or “Catch me up from the start” for **Story so far**. “Give me a recap” defaults to **Last minute**. Both recap options stop at the playhead where narration paused. If microphone access was denied, you can grant it in Android’s app permissions. If the build lacks the model or the device cannot run wake detection, the player displays **Voice activation unavailable**. Tap **Ask** to speak or type. [Hands-free acceptance cases](LOREFLOW_IMPLEMENTATION_PLAN.md#9-demo-acceptance-test-cases)

With the Gemini backend, say “Who was Peterson? Save the answer” to ask and save in one request. “Bookmark that answer” saves the previous answer or recap in the current player. Say “Rewind 10 seconds” or “Skip ahead 30 seconds” to move from the paused playhead. Rewind and fast forward default to 10 seconds when you omit the duration. To get an answer or definition in another language, either ask in-line (for example, “What does carbuncle mean in Hindi?” or “Explain this in Spanish”) or set **Help response language** in **Listening settings**; English answers use Kokoro (`bm_george`) with Android TTS fallback, while non-English answers use the matching installed Android `TextToSpeech` voice.

For the full demo on a USB-connected phone, run the laptop services above, then forward the two loopback ports and launch the debug app with USB mode enabled (or run `.\scripts\demo.ps1` on Windows). Wake detection and question capture also work with the ports disconnected.

```sh
adb -s <phone-id> reverse tcp:8000 tcp:8000
adb -s <phone-id> reverse tcp:8002 tcp:8002
cd app
flutter run -d <phone-id> --dart-define=LOREFLOW_USB_DEMO=true
```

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

The Gemini backend uses Gemini 3.5 Flash-Lite (`LOREFLOW_GEMINI_MODEL`) for both answer generation and verification, with automatic HTTP 503 fallback through `gemini-3.1-flash-lite` and `gemini-2.5-flash-lite` (configurable via `LOREFLOW_GEMINI_FALLBACK_MODELS`). It sends benchmark questions and selected transcript excerpts to Google's API. Retrieval and citation checks still run locally. Compare the per-question answers and failures alongside the p95 latencies.

The pause between requests stays outside the measured latency. Adjust it for
your project's [Gemini rate limits](https://aistudio.google.com/rate-limit).
A full 24-case pass plus warmup can use up to 50 API calls because generation
and verification each use a call.

---

## Contributors

**Group 5 — Design Thinking & Innovation**

- **Lakshya Gupta** ([@Lakshya-Gupta1224](https://github.com/Lakshya-Gupta1224)) — AI · TTS & Voice *(local TTS benchmarking, Kokoro-82M `bm_george` 24 kHz, lead-in cue, Android TTS fallback, wireless demo & APK)*
- **Vinay Mohan Vinod** ([@vinay2047](https://github.com/vinay2047)) — AI · RAG & Verification *(BM25 + BGE RRF retrieval, LLM prompting for answers/recaps, verbatim quote, speaker & rebuttal checks)*
- **Harsh Verma** ([@harshverma14](https://github.com/harshverma14)) — AI · Wake Word & STT *(`openWakeWord` with `onnxruntime-android` + AEC/NS, competing-phrase suppression, 16 kHz `AudioRecord` → STT)*
- **Divyansh Gupta** ([@divyansh9369](https://github.com/divyansh9369)) — Frontend · Player & State *(Flutter state machine, multi-chapter player, seek handling, request guards against stale callbacks)*
- **Fatima Hussain** ([@fatimacysc](https://github.com/fatimacysc)) — Frontend · UX & Design *(co-led 37 interviews, Warm Alabaster + Literata design system, Library, Player & Settings UI)*
- **Sanchita Anil Agte** ([@san-dae](https://github.com/san-dae)) — Frontend · Notebook & Voice UI *(playhead-aware notebook, Theory composer, citation cards, voice/typed fallback with no-answer states)*
- **Mangesh Agrawal** ([@MangeshCodes](https://github.com/MangeshCodes)) — Backend · API *(stateless `/v1/help`, 422/409/503/504 validation, single-slot lock, 20 s deadline, privacy-safe logs)*
- **Javvadi Jagannadha Suri** ([@jagannadh37](https://github.com/jagannadh37)) — Backend · Horizon Engine *(millisecond `cutoff_ms` engine, deictic boost in 90 s window, `manifest_fingerprint` isolation)*
- **Yuvraj Kumawat** ([@newdayrocks](https://github.com/newdayrocks)) — Backend · Content Pipeline *(deterministic build/export CLI, LibriVox–Gutenberg alignment, BGE matrices, catalog manifests)*
- **Hemant Gaurav** ([@MatrixVoyage](https://github.com/MatrixVoyage)) — Backend · SQLite & Progress *(app-private schema, atomic played-range writes, playhead-gated queries, edition-isolated recovery)*
