# LoreFlow — Presentation Content & Slidewise Blueprint (14 Slides)

> **Target Deliverable:** `LoreFlow_DTI_Presentation.pptx` (**14 slides**)\
> **Source Basis:** `README.md`, `PRODUCT.md`, `DESIGN.md`, `LOREFLOW_IMPLEMENTATION_PLAN.md`, `LoreFlow Innovation.pdf`, `project screenshots/` (`01`–`10`), field research (`N = 37`), and automated verification (**64 Python + 52 Flutter = 116 passing tests**).

---

## Global Design & Visual Consistency
- **Palette (`DESIGN.md`):** Warm cream surface (`Light Mode`) / warm charcoal (`Night Mode`), dark olive primary controls, muted sage saved progress, apricot highlights (**Ask** / badges).
- **Typography:** **Literata** serif for headings/book titles paired with clean system sans-serif for labels, citations, and metrics.
- **Screenshots:** Every feature slide pairs concise, scannable bullets with the matching screenshot from `project screenshots/` (`01`–`10`).

---

## Slide 1 — Title, Group Number & Team Members

- **Title:** **LoreFlow**
- **Subtitle:** *An offline-first audiobook companion that respects your place in the story*
- **Tagline:** Hands-free contextual Q&A, dynamic character relationship graphs, multilingual scaffolding, and spoiler-free recaps—grounded strictly in passages you have already heard.
- **Metadata Block:**
  - **Group:** Group 5 (11 members: AI & Speech · Frontend & UX · Backend & Verification)
  - **Course / Track:** Design Thinking & Innovation (DTI)
- **Visuals:** Warm cream/charcoal title slide with book cover thumbnails (`app/assets/covers/blue-carbuncle.jpg` & `app/assets/covers/engineers-thumb.jpg`).

---

## Slide 2 — The Problem: "The Comprehension Break"

- **What Happens Today:**
  - Listeners are walking, running, commuting, or doing chores when they hear an unfamiliar word, lose track of a character's alias/house, or forget what happened last session.
  - **Two bad choices today:**
    1. **Ignore it** $\rightarrow$ lose plot motives, confuse characters, and eventually abandon the book.
    2. **Stop and search on phone** $\rightarrow$ ~60-second interruption (Stop $\rightarrow$ Unlock $\rightarrow$ Google/Wiki $\rightarrow$ Risk spoilers $\rightarrow$ Find your place again).
- **Visual:** Flow diagram of **"The Comprehension Break"** (`Listening` $\rightarrow$ `Missed word / character / plot` $\rightarrow$ `Ignore (lose immersion)` vs. `Search phone (60s disruption + spoilers)`).

---

## Slide 3 — Empathize: Field Research, Survey Demographics & Pain Points

- **Field Research (`N = 37` campus interviews — athletic ground, gymnasium, hostel corridors, transit routes):**
  - **Running & outdoor jogging:** 11 (29.7%)
  - **Cleaning & chores:** 9 (24.3%)
  - **Commuting & walking:** 7 (18.9%)
  - **Gym & strength workouts:** 6 (16.2%)
  - **Mixed / late-night:** 4 (10.8%)
- **Industry & Cognitive Evidence:**
  - **86%** value multitasking while listening *(APA / Edison Research)*.
  - **50.6%** mind-wandering on audio vs. **35.6%** silent reading *(Varao Sousa, Carriere & Smilek, 2013)*.
  - **28%** abandon dense fiction after a ~23-day gap *(The StoryGraph)*.
- **Direct Listener Quotes:**
  - *"When I'm three kilometers into a run and forget who a side character is, I'm not stopping to pull off sweaty gloves and Google them — I just accept being confused for the next two chapters."* — *2nd-year runner · campus ground*
  - *"Last month I looked up a detective's name mid-book, and Google's autocomplete immediately spoiled that he was the murderer."* — *Daily commuter · mystery listener*
- **Synthesis:** *The body is occupied, the eyes are away — and a spoiler is one search away.*

---

## Slide 4 — Market Gap & Competitive Differentiation

- **Why Existing Platforms Fall Short:**

| Capability | **Audible / Spotify** | **Kindle (X-Ray)** | **Generic AI Chatbots** | **LoreFlow** |
| --- | :---: | :---: | :---: | :---: |
| **Hands-free voice Q&A while playing** | No | No (screen-only) | Manual copy/paste | **Yes ("Hey Jarvis" + auto-resume)** |
| **Zero-spoiler `cutoff_ms` horizon** | N/A | Partial (chapter-level, leaks aliases) | No (knows whole book) | **Yes (exact sentence `end_ms`)** |
| **Visual Temporal Character Graph** | No | Static list only | No | **Yes (playhead-filtered + clickable edges)** |
| **Multilingual "Code-Switch" Answers** | No | Dictionary only (English) | Unverified / spoilers | **Yes (20+ languages + English citations)** |
| **Offline Playback + Local Notebook** | Playback only | Highlighting (no playhead gate) | Online only | **Yes (100% offline SQLite + rewind gate)** |

- **Unique Value Proposition:** LoreFlow is the only audiobook player that pairs **exact sentence-level spoiler protection** with **hands-free voice Q&A**, a **playhead-filtered visual character graph**, and **cross-lingual scaffolding**.

---

## Slide 5 — Define: Problem Statement & Project Objectives

- **Prioritized User Need:**
  - Audiobook listeners need a **fast, hands-free, zero-spoiler way** to clarify words, character relationships, and recent events using **only what they have already heard**, and to save context for later without breaking immersion.
- **Problem Statement:**
  - *How might we help audiobook listeners recover missed context (words, characters, relationships, and plot events) mid-story using only what they have already heard, so they stay immersed and resume at the exact right place?*
- **Core Design Objectives:**
  1. **Strict Knowledge Horizon (`cutoff_ms`):** Never reveal a passage, alias, graph edge, or notebook entry beyond the current playhead.
  2. **Brief, Cited Answers:** Ground every claim in exact verbatim excerpts with chapter + timestamp, or honestly say *"I couldn't find an answer in the story so far."*
  3. **Accessible & Inclusive:** Support hands-free wake phrase, typed fallback, and multilingual responses (Hindi, Bengali, Spanish, etc.).
- **Visual:** **Knowledge Horizon Diagram** (`Heard Passages <= cutoff_ms` vs. `Future Passages Excluded`).

---

## Slide 6 — Ideate: From Pain Points to Implemented Solution

- **Ideation Process:**
  - Ran structured **How Might We (HMW)** framing and **affinity clustering** over the 37 interview pain points, grouping ideas into four pillars: *Hands-free trigger*, *Spoiler-safe memory*, *Character/relationship clarity*, and *Language accessibility*.
- **Selected for Working System (Built & Verified):**
  - **Two Complete Public-Domain Audiobooks** (*The Blue Carbuncle*, 41:34; *The Engineer's Thumb*, 42:03) proving isolated per-book progress & notes.
  - **Hybrid Retrieval + Adaptive Windows:** BM25 + `BGE-small` (RRF) with automatic local vs. story-wide window sizing and verbatim quote verification.
  - **Hands-Free Voice Pipeline:** On-device `"Hey Jarvis"` (`openWakeWord` ONNX + AEC/NS) $\rightarrow$ Android STT $\rightarrow$ Kokoro / Android locale TTS.
  - **Temporal Character Relationship Graph:** Offline visual canvas + BFS lineage & edge-tap Q&A.
  - **Multilingual "Code-Switch" Scaffolding:** On-demand or default answers in 20+ languages.
- **Deferred to Pilot / Later:** One-tap audio replay of cited scenes, spaced-repetition vocabulary cards, ambient soundscapes.

---

## Slide 7 — Prototype: Design System & UI Implementation

- **Design System (`DESIGN.md`):**
  - Warm cream (`Light`) and warm charcoal (`Night`) surfaces, dark olive primary transport, muted sage progress, apricot **Ask** / accent badges, and **Literata** serif titles.
- **Key Design Decisions:**
  1. **Single-Screen Player Focus:** Centered square cover art above title/credits, transport controls, and quick actions (**Ask**, **Recap**, **Notebook**, **Characters**).
  2. **Voice + Typed Co-existence:** Immediate **Type** fallback, editable recognized text, and distinct neutral vs. service-error states.
  3. **Playhead Transparency:** Exact `cutoff` timestamps on recaps, citations, and the Character Graph header.
- **Screenshots:**
  - `project screenshots/01-library.jpg` — *Library shelf with resume progress*
  - `project screenshots/03-player.jpg` — *Now listening player with Ask, Recap, Notebook & Characters*

---

## Slide 8 — Solution & Tech Stack: End-to-End Architecture

- **Android App (Flutter + Kotlin):**
  - **Playback & Storage:** Media3 ExoPlayer/MediaSession + local SQLite (`progress`, `played_range`, `notebook`, `preference`) keyed by `(book_id, package_version)`.
  - **Speech & Wake Word:** **openWakeWord** (`melspectrogram.onnx`, `embedding_model.onnx`, `hey_jarvis_v0.1.onnx`) on `onnxruntime-android:1.20.0` with `AcousticEchoCanceler` + `NoiseSuppressor`, Android on-device `SpeechRecognizer`, and **Kokoro TTS** (`bm_george`) / dynamic Android `TextToSpeech` locale routing.
- **Local Answer Service (Python 3.14 + FastAPI):**
  - **Retrieval & Graph:** `BAAI/bge-small-en-v1.5` + BM25 (RRF) with adaptive context-window sizing (`service/retrieval.py`), plus pure-Python BFS temporal graph (`service/graph.py`, `GET /v1/graph/...`).
  - **Models & Verification:** `gemini-3.5-flash-lite` with automatic HTTP `503` fallback (`3.5 → 3.1 → 2.5 Flash-Lite`) or local Ollama (`qwen3.5:9b-q4_K_M`), enforcing a 20s deadline and verbatim English quote verification (`service/answers.py`).
- **Visual:** 4-box architecture diagram (`Flutter + SQLite + openWakeWord` $\leftrightarrow$ `FastAPI /v1/help & /v1/graph` $\leftrightarrow$ `Gemini / Ollama` + `Kokoro / Android TTS`).

---

## Slide 9 — Feature Deep Dive 1: Hands-Free Wake Word & Adaptive Retrieval

- **What It Does:**
  - Say **"Hey Jarvis"** while listening (opt-in via **Listening settings**) or tap **Ask**.
  - **Adaptive Context-Window Sizing:** Automatically judges targeted questions (`6,000`-char local hits + neighbors) vs. broad/list questions like *"list all the characters in the story"* (`12,000`-char budget across 14 evenly spaced story-wide windows).
- **User Empathy Angle:**
  - *Hands-free immersion:* Multitasking listeners don't have to unlock their phone or lose focus.
  - *No dead ends after long breaks:* Broad overview questions actually work instead of failing when keywords don't match a single paragraph.
- **Screenshots:**
  - `project screenshots/02-listening-settings.png` — *Listening settings (`"Hey Jarvis"` + Help response language)*
  - `project screenshots/04-broad-characters-question.jpg` — *Broad story-wide character recap with multi-part citations*

---

## Slide 10 — Feature Deep Dive 2: Dynamic Temporal Character Relationship Graph

- **What It Does:**
  - **Offline Visual Graph (`Characters`):** Pan/zoom canvas displaying *only* characters, aliases, and connections reached at `playback.positionMs`.
  - **Tap-to-Ask & Voice Lineage:** Tap any node or edge (e.g., `John Watson ↔ Sherlock Holmes` · `friend`) to inspect its verbatim quote and launch *"Where did they meet?"* or *"How are they connected?"* (`graph_entities` + BFS shortest path).
  - **Honorific-Tolerant & Relationship-Aware:** Spoken `"Mrs Hudson"` matches `"Mrs. Hudson"`, and `RELATIONSHIP_TASK` answers interaction-based connections cleanly.
- **User Empathy Angle:**
  - *Solves the "Russian novel / epic fantasy" overload:* Listeners visually untangle characters, houses, and aliases at a glance—without ever seeing a future-chapter spoiler or identity twist.
- **Screenshots:**
  - `project screenshots/08-character-graph.png` — *Auto-fitted Character Graph (`11 characters · 7 connections`)*
  - `project screenshots/09-character-node-sheet.jpg` — *Node detail sheet (`Sherlock Holmes`)*
  - `project screenshots/10-character-edge-sheet.png` — *Edge detail sheet (`John Watson ↔ Sherlock Holmes`)*
  - `project screenshots/05-relationship-question-mrs-hudson.jpg` — *Grounded relationship answer (`Mrs. Hudson` & `Sherlock Holmes`)*

---

## Slide 11 — Feature Deep Dive 3: Multilingual Scaffolding & Playhead-Aware Notebook

- **What It Does:**
  - **Multilingual "Code-Switch" Scaffolding (20+ Languages):** Ask *"Relationship between James Watson and Sherlock Holmes in Bengali"* or set a default **Help response language** (Hindi, Bengali, Spanish, French, German, Tamil, Japanese, etc.). Answers are generated and cross-lingually verified against exact English `verbatim` quotes, then spoken in the matching Android `TextToSpeech` locale voice.
  - **Playhead-Aware Notebook:** Save answers, recaps, unanswered questions, or personal *Theory* notes; entries from later positions stay hidden behind an aggregate count after a rewind.
- **User Empathy Angle:**
  - *Inclusion for non-native listeners & language learners:* Enjoy English literature while getting instant native-language clarity for hard idioms or relationships—without breaking immersion or trusting ungrounded translations.
- **Screenshots:**
  - `project screenshots/06-multilingual-answer-hindi.jpg` — *Grounded Hindi response with English citation*
  - `project screenshots/07-multilingual-answer-bengali.jpg` — *Grounded Bengali response with English citation*

---

## Slide 12 — Test: User Feedback, Iterations & Honest Limitations

- **User Testing Feedback & Direct Iterations:**
  1. **Wake-word misses during speaker playback** (*"It misses when the book is playing out loud"*) $\rightarrow$ Replaced Sherpa-ONNX `"Hey Bramble"` (30–40% recall) with **openWakeWord (`"Hey Jarvis"`)** + `AcousticEchoCanceler` / `NoiseSuppressor` + `WAKE_THRESHOLD = 0.35f`.
  2. **Broad overview questions returning no answer** (*"I asked to list all characters and it couldn't answer"*) $\rightarrow$ Added **adaptive context-window sizing** (`6,000` vs. `12,000` chars across 14 story-wide windows).
  3. **Character graph clutter & missed spoken honorifics** (*"Nodes overlap on screen, and 'Mrs Hudson' wasn't found"*) $\rightarrow$ Added viewport auto-fitting, collision-free spacing, staggered edge labels, honorific normalization (`Mrs Hudson` $\rightarrow$ `Mrs. Hudson`), and `RELATIONSHIP_TASK`.
  4. **Language barrier for non-native listeners** (*"Can it answer and speak in Hindi, and other languages too?"*) $\rightarrow$ Built **multi-language scaffolding** (`response_language` across 20+ languages) with dynamic Android `TextToSpeech` locale voices.
  5. **Cloud API overload errors** (*"Story help is busy or unavailable"*) $\rightarrow$ Added **3-tier Gemini fallback** (`3.5 → 3.1 → 2.5 Flash-Lite`) on HTTP `503`.
- **Automated Verification & Honest Limitations:**
  - **116 passing automated tests** (**64 Python** + **52 Flutter**) + `flutter analyze --fatal-infos` clean.
  - *Limitations:* openWakeWord uses pretrained `"Hey Jarvis"` (custom `"Hey Bramble"` requires ~20–30 min ONNX training); non-English TTS depends on installed Android locale voices.

---

## Slide 13 — Working Demonstration & Final Outcome

- **How the Demo Runs:**
  - **Offline Mode:** Library, playback, played-range persistence, Notebook, and the **Characters** visual graph work 100% offline.
  - **Connected AI Mode (`.\scripts\demo.ps1` / `make demo`):** Starts Kokoro (`127.0.0.1:8002`), FastAPI (`127.0.0.1:8000` with Gemini fallback chain), forwards ADB ports, and launches on the USB-connected Android phone.
- **Live Walkthrough Summary:**
  1. Open *The Blue Carbuncle* (`01-library.jpg`, `03-player.jpg`) $\rightarrow$ say **"Hey Jarvis"**.
  2. Ask a broad question (*"all the characters"*, `04-broad-characters-question.jpg`) & a relationship question (*"Mrs Hudson and Sherlock Holmes"*, `05-relationship-question-mrs-hudson.jpg`).
  3. Ask in Hindi/Bengali (`06-multilingual-answer-hindi.jpg`, `07-multilingual-answer-bengali.jpg`) and hear native locale speech.
  4. Open **Characters** (`08-character-graph.png`) $\rightarrow$ tap an edge (`10-character-edge-sheet.png`) $\rightarrow$ ask about the connection.
- **Final Outcome:** A working, end-to-end Android audiobook companion with **116 passing automated tests** (`64` Python + `52` Flutter) and **10 curated device screenshots**.

---

## Slide 14 — Group 5: Team & Individual Contributions

| Roll No. | Team Member | Track / Role | Specific Contributions |
| :--- | :--- | :--- | :--- |
| `IIT2024212` | **Lakshya Gupta** | AI · TTS & Voice | Benchmarked local TTS; integrated Kokoro-82M (`bm_george`, 24 kHz), lead-in cue, and dynamic multi-language Android `TextToSpeech` locale routing (English + 20+ languages including Hindi & Bengali). |
| `IIT2024210` | **Harsh Verma** | AI · Wake Word & STT | Migrated wake detection from Sherpa-ONNX to **openWakeWord** (`hey_jarvis_v0.1.onnx` via `onnxruntime-android:1.20.0`), `AcousticEchoCanceler` + `NoiseSuppressor`, `WAKE_THRESHOLD = 0.35f`, 16 kHz `AudioRecord` → Android STT. |
| `IIT2024194` | **Vinay Mohan Vinod** | AI · RAG & Verification | BM25 + BGE RRF retrieval with **adaptive context-window sizing** (`6,000` vs. `12,000` chars across 14 story-wide windows), Gemini (`3.5 → 3.1 → 2.5 Flash-Lite` fallback) & Ollama prompting, cross-lingual & relationship (`RELATIONSHIP_TASK`) verification. |
| `IIT2024167` | **Divyansh Gupta** | Frontend · Player & State | Flutter state machine, multi-chapter player, seek handling, request guards against stale callbacks, and `graph_entities` / `response_language` session wiring. |
| `IIT2024188` | **Fatima Hussain** | Frontend · UX & Design | Co-led 37 campus interviews; Warm Alabaster / Charcoal system + Literata; Library, Player, Settings (including **Help response language**), and **Character Graph** UI (`InteractiveViewer` auto-fit + collision-free layout). |
| `IIT2024159` | **Sanchita Anil Agte** | Frontend · Notebook & Voice UI | Playhead-aware notebook, Theory composer, citation cards, voice/typed fallback with no-answer states, and interactive Character Graph node/edge bottom sheets. |
| `IIT2024207` | **Mangesh Agrawal** | Backend · API | Stateless `POST /v1/help` & `GET /v1/graph/{book_id}/{package_version}`, 422/409/503/504 validation, single-slot lock, 20s deadline, privacy-safe logs. |
| `IIT2024208` | **Javvadi Jagannadha Suri** | Backend · Horizon Engine | Millisecond `cutoff_ms` engine, deictic boost in a 90s window, `manifest_fingerprint` isolation, and temporal **Character Graph** (`service/graph.py` BFS lineage + honorific normalization). |
| `IIT2024109` | **Yuvraj Kumawat** | Backend · Content Pipeline | Deterministic build/export CLI (cross-platform Windows/POSIX), LibriVox–Gutenberg alignment, BGE matrices, catalog manifests, and temporal graph extraction (`scripts/build-graphs.py`). |
| `IIT2024112` | **Hemant Gaurav** | Backend · SQLite & Progress | App-private schema, atomic played-range writes, playhead-gated queries, edition-isolated recovery, and `response_language` preference persistence. |
| `IIT2024204` | **Akshay Kumar Bandhu** | Backend · QA & Bridge | **116-test suite (64 Python + 52 Flutter)**, GitHub Actions CI, Kotlin↔Flutter bridge, Windows single-script launcher (`scripts/demo.ps1`), latency benchmarks. |

- **Deliverables (`project-checklist.md`):** `LoreFlow_DTI_Presentation.pptx` · `LoreFlow_DTI_Report.pdf` · `Source_Code/` · `Screenshots_and_Demo/` (`10` screenshots) · `Team_Contributions.pdf`
