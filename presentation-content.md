# LoreFlow — Presentation Content & Slidewise Requirements

> **Target Deliverable:** `LoreFlow_DTI_Presentation.pptx` (**10 slides maximum**, per `project-checklist.md`)\
> **Source Basis:** `project-checklist.md`, `LOREFLOW_IMPLEMENTATION_PLAN.md`, `PRODUCT.md`, `DESIGN.md`, `README.md`, `LoreFlow Innovation.pdf`, `project screenshots/`, and automated test results (`48` Python + `42` Flutter unit tests passing).\
> **Note on Placeholders:** Items marked `[TEAM INPUT NEEDED]` represent non-code deliverables (group number, member names, raw empathize interview counts, mind-map images, individual contributions, external Figma/Canva links) that must be filled in by the team before final export.

---

## Global Deck Requirements (from `project-checklist.md`)

- **File name:** `LoreFlow_DTI_Presentation.pptx`
- **Slide limit:** **10 slides maximum** (9 core slides + optional Slide 10 for readable brainstorming/mind-map evidence).
- **Design & Visual Consistency:** Align slide styling with `DESIGN.md` and `LoreFlow Innovation.pdf` (warm cream surface, dark olive/teal primary, muted sage accents, apricot highlights, Literata + clean sans-serif typography).
- **Verification before upload:**
  - Confirm PPTX opens cleanly and has $\le 10$ slides.
  - Confirm all screenshots, mind maps, and diagrams are readable at presentation scale.
  - Upload full-resolution originals (brainstorming notes, mind maps, wireframes, screenshots, demo recording) to their respective submission folders (`Brainstorming_and_Mind_Maps/`, `Design_Files_and_Links/`, `Screenshots_and_Demo/`).

---

## Slide 1 — Project Title, Group Number & Team Members

**Checklist Requirement:** Project title, group number, and team members.

### Slide Content
- **Title:** **LoreFlow**
- **Subtitle:** *An audiobook companion that respects your place in the story*
- **Tagline:** Spoken and typed contextual clarification, spoiler-free recaps, and a playhead-aware notebook — grounded only in passages you have already heard.
- **Metadata Block:**
  - **Group Number:** `[TEAM INPUT NEEDED: Insert Group Number]`
  - **Team Members:** `[TEAM INPUT NEEDED: List all team members & roll numbers/IDs]`
  - **Course / Track:** Design Thinking & Innovation (DTI)

### Visuals & Layout
- Clean title layout using the LoreFlow palette (warm cream background, dark olive/teal accent bar).
- Optional thumbnail pairing of the two bundled book covers:
  - `app/assets/covers/blue-carbuncle.jpg` (*The Adventure of the Blue Carbuncle*)
  - `app/assets/covers/engineers-thumb.jpg` (*The Adventure of the Engineer's Thumb*)

---

## Slide 2 — Empathize: Findings & User Pain Points

**Checklist Requirement:** Empathize findings and user pain points (who you spoke with or observed, how you gathered feedback, and what users struggled with).

### Slide Content
- **Research & Evidence Gathering:**
  - `[TEAM INPUT NEEDED: Add primary user research details — e.g., number of audiobook listeners interviewed/observed, survey count, and observation context]`
  - **Behavioral & Industry Evidence (`LoreFlow Innovation.pdf`, pp. 3–5):**
    - **86%** value multitasking while listening; **84%** value listening on the go; **70%** value an alternative to screen time *(APA/Edison Research, June 2026)*.
    - **Mind-wandering gap:** **50.6%** mind-wandering during listening vs. **35.6%** during silent reading *(Varao Sousa, Carriere & Smilek, 2013)* — listeners drift and miss key details.
    - **Abandonment risk:** Readers/listeners abandon books at **28% average progress** after stalling ~23 days, most often in dense fiction like thrillers and fantasy *(The StoryGraph)*.
- **Core User Pain Points ("The Comprehension Break"):**
  1. **Hands/eyes occupied:** Listeners are walking, commuting, jogging, or cooking — unlocking a phone breaks attention and interrupts narration.
  2. **Spoiler anxiety:** Searching online or flipping ahead risks spoiling later reveals, character aliases, or plot twists.
  3. **Slow, disruptive recovery:** A typical phone search takes ~60 seconds (Stop $\rightarrow$ Unlock $\rightarrow$ Search $\rightarrow$ Risk spoiler $\rightarrow$ Find your place again).
  4. **Lost threads after breaks:** Returning after days away leaves listeners unsure who a character is, what an unfamiliar word meant, or what happened last.

### Visuals & Layout
- Left: **"The Comprehension Break"** flow diagram (`Listening` $\rightarrow$ `Unknown reference` $\rightarrow$ `Ignore it (miss motives)` vs. `Search on phone (risk spoilers & lose immersion)`), adapted from `LoreFlow Innovation.pdf` p. 2.
- Right: Key stats callout cards (`86%` multitask, `50.6%` vs `35.6%` mind-wandering, `28%` abandonment point) + `[TEAM INPUT NEEDED: 1–2 direct user quotes from Empathize interviews]`.

---

## Slide 3 — Define: Problem Statement & Project Objectives

**Checklist Requirement:** Define stage, problem statement, and objectives (the user need prioritized and the problem statement that guided the project).

### Slide Content
- **Prioritized User Need:**
  - Listeners of narrative fiction need a **fast, hands-free or low-friction way** to clarify unfamiliar words, characters, and recent events **without leaving the player or encountering future-chapter spoilers**, and to save useful context for later.
- **Problem Statement:**
  - *How might we help audiobook listeners recover missed context (words, characters, relationships, and plot events) mid-story using only what they have already heard, so they can stay immersed and resume listening at the exact right place?*
- **Project Objectives (Grounded in `PRODUCT.md` & `LOREFLOW_IMPLEMENTATION_PLAN.md`):**
  1. **Zero-spoiler Knowledge Horizon:** Enforce a strict `cutoff_ms` at the current playhead so retrieval, answers, recaps, and notebook visibility never leak future passages.
  2. **Brief, Verifiable Help:** Deliver concise quick glosses (~3–5 words) and deeper cited explanations ($\le 20$s) backed by exact chapter and timestamp citations, or honestly say *"I couldn't find an answer in the story so far."*
  3. **Hands-Free & Resilient Playback:** Support opt-in wake-phrase asking (*"Hey Bramble"*) and on-device voice capture, with reliable typed fallback, offline playback, and automatic resume.
  4. **Playhead-Aware Notebook:** Let listeners save answers, recaps, unanswered questions, and personal *Theory* notes scoped to the exact book and edition.

### Visuals & Layout
- **Knowledge Horizon Diagram** (from `LoreFlow Innovation.pdf` p. 9): Timeline split at playhead **`T`** (`Heard Passages — Available to retrieval` vs. `Future Chapters — Excluded from retrieval`).
- 4 concise objective pillars below the diagram.

---

## Slide 4 — Ideate: Brainstorming, Ideas Considered & Mind Map

**Checklist Requirement:** Ideate stage, brainstorming activities, ideas generated, and a readable mind map. *(Note: Use Slide 10 if needed to display the mind map / brainstorming evidence at readable size.)*

### Slide Content
- **Brainstorming Activities:**
  - `[TEAM INPUT NEEDED: Describe the team's brainstorming session(s) — e.g., Crazy 8s, How Might We prompts, affinity mapping]`
- **Ideas Considered & Scope Decisions (`LoreFlow Innovation.pdf` p. 13 & `LOREFLOW_IMPLEMENTATION_PLAN.md` §7):**
  - **Selected for MVP / Working Demo:**
    - Two complete, timestamp-aligned public-domain audiobooks (*The Blue Carbuncle* & *The Engineer's Thumb*) to prove book switching and isolated progress/notes.
    - Hybrid retrieval (BM25 + semantic embeddings via RRF) + LLM generation with strict verbatim-quote verification.
    - Two-level help (quick word gloss vs. deeper story/character answer), brief recaps (*Last minute* & *Story so far*), and a spoiler-gated Notebook.
    - Opt-in on-device wake phrase (*"Hey Bramble"* via Sherpa-ONNX) + Android on-device STT + local Kokoro TTS with offline Android TTS fallback.
  - **Considered & Deferred to Pilot / Later Releases:**
    - *Pilot:* One-tap earlier-scene audio replay with return-to-position, dedicated character/relationship cards, theory-to-evidence linking.
    - *Later:* Adaptive playback speed, spaced-repetition vocabulary practice, ambient audio, custom companion personas.
- **Why This Concept Won:**
  - Prioritizes **core reliability and zero-spoiler trust** before richer immersion, and keeps playback + notebook 100% functional offline even when the local answer service is stopped.

### Visuals & Layout
- `[TEAM INPUT NEEDED: Insert readable Mind Map image (and/or move full-size Mind Map to Slide 10 and reference it here)]`
- Compact comparison table: **MVP (Built Now)** vs. **Pilot** vs. **Later** (from `LoreFlow Innovation.pdf` p. 13).

---

## Slide 5 — Prototype: Wireframes & Design Revisions

**Checklist Requirement:** Prototype stage, wireframes, and design revisions, and how they informed the working app.

### Slide Content
- **From Early Concept to Working Prototype:**
  - **Design System (`DESIGN.md`):** Warm cream surface (`Light Mode`) and warm charcoal (`Night Mode`), muted sage for saved progress, dark olive for playback/primary actions, apricot for cover mat and **Ask**, paired with **Literata** serif titles for a calm, book-first reading feel.
  - **Wireframes / Early Mockups:** `[TEAM INPUT NEEDED: Add wireframe screenshots or Figma/Canva prototype snapshots and link]`
- **Key Design Revisions Informed by Prototyping:**
  1. **Single-screen Player Focus:** Centered square cover art above title/credits, grouped transport controls (rewind, Play/Pause, forward), followed directly by **Ask**, **Recap**, and **Notebook**.
  2. **Voice + Typed Co-existence:** Added an immediate **Type** route alongside 12-second voice capture, plus keyboard submission and editable recognized text so misheard proper names (e.g., *Holmes*, *Hatherley*, *Ryder*) can be fixed without losing the frozen story cutoff.
  3. **Explicit Distinctions in UI:** Separated *"I couldn't find an answer in the story so far"* (neutral grounded outcome) from service-unavailable errors (Retry / Play), and added a clear **Theory** tag in Notebook to separate personal interpretations from sourced facts.
  4. **Cutoff Transparency:** Surfaced the exact `cutoff` timestamp on recap results and chapter/timestamp labels on cited answers.

### Visuals & Layout
- Side-by-side evolution: `[TEAM INPUT NEEDED: Early Wireframe]` $\rightarrow$ **Implemented UI** (`project screenshots/03-player-light.png` & `project screenshots/12-player-night.png`, or `04-recap-options-light.png`).

---

## Slide 6 — Test: User Feedback, Verification & Changes Made

**Checklist Requirement:** Test stage, feedback, what changed as a result, and any remaining limitations.

### Slide Content
- **Testing & Verification Conducted (Achieved Records):**
  - **Automated Verification (Current Repo State):**
    - **48 Python unit tests** (`service/tests`) passing — covering request validation (`422`), package/fingerprint matching (`409`), strict `cutoff_ms` evidence filtering, hybrid BM25 + BGE retrieval & RRF fusion, recap windowing, and verbatim citation verification.
    - **42 Flutter tests** (`app/test`) passing — covering played-range merging/gaps/rewinds, active help request identity & stale-callback rejection, notebook visibility boundaries, and failed-write recovery.
    - **CI Pipeline (`.github/workflows/unit-tests.yml`):** Runs Python + Flutter suites and compiles the Android debug APK.
  - **Wake-Phrase & Device Verification (`LOREFLOW_IMPLEMENTATION_PLAN.md` §9, Dec 5–6, 2026):**
    - *"Hey Bramble"* (Dec 6, emulator): Paused and opened capture for *"Hey Bramble"*; ignored *"Bramble"* and *"Hey Brambles"*; matched **7/7** quiet synthesized samples with **0 false wake matches** across both complete audiobooks (~83.6 min total audio).
    - Prior *"Hey Genie"* baseline (Dec 5, physical phone CPH2767 + emulator): **145 ms** mic handoff on phone; **1.10s** wake-to-ready in airplane mode; **12/28** mixed-with-narration matches; **0** false triggers across both audiobooks.
  - **Team / User Listening Feedback:** `[TEAM INPUT NEEDED: Summarize qualitative feedback from team/user test sessions]`
- **Key Changes Made as a Result of Testing:**
  - **Wake-phrase change & competing keyword:** Switched to *"Hey Bramble"* with competing keyword *"Hey Brambles"* (`keywords.txt`) to eliminate accidental triggers during narration; wake-to-ready measured at **1.16s** (Dec 6).
  - **Grounding & dialogue fixes (from git history):** Added speaker verification for quoted dialogue, rebuttal checking against eligible passages, dialogue-correction grounding, separate vocabulary meaning generation, and playhead-gated notebook visibility.
  - **Audio polish:** Added a quiet lead-in cue before Kokoro companion speech and keyboard submit for typed questions.
- **Remaining Limitations (Honest Scope):**
  - Formal **Section 8 listening trial** (3+ external listeners, 60 held-out prompt-position pairs, 20 warm + 4 cold latency benchmarks) is defined in `LOREFLOW_IMPLEMENTATION_PLAN.md` and pending final scored execution.
  - Wake phrase requires waiting for the listening cue (~1.1s) rather than one-breath continuous capture.
  - Earlier-scene tap-to-replay is deferred to the Pilot.

### Visuals & Layout
- Verification scorecard table (Automated Tests: `48 Python + 42 Flutter`, Wake-word: `7/7 quiet, 0 false triggers across 83.6 min`, Phone handoff: `145 ms`) + screenshot of no-answer/fallback handling (`project screenshots/09c-question-no-answer-light.png` or `09b-typed-question-light.png`).

---

## Slide 7 — Final Solution, Key Features & Screenshots

**Checklist Requirement:** Final solution, key features, and screenshots of the final app.

### Slide Content
- **Architecture Overview:**
  - **Android App (Flutter + Kotlin):** Offline audio playback (`media_session` / audio focus), SQLite progress & notebook storage keyed by `(book_id, package_version)`, Sherpa-ONNX 2.0.3 wake detector, Android on-device `SpeechRecognizer`, and Kokoro TTS client (with offline Android TTS fallback).
  - **Local Answer Service (Python FastAPI + Ollama):** Stateless `POST /v1/help` endpoint with `BAAI/bge-small-en-v1.5` embeddings + BM25 hybrid retrieval, `qwen3.5:9b-q4_K_M` structured generation, and verbatim quote/speaker verification within a 20s deadline.
- **Key Implemented Features:**
  1. **Offline Library & Book Switching:** Two complete Sherlock Holmes audiobooks (*The Blue Carbuncle*, 41:34; *The Engineer's Thumb*, 42:03) with independent resume positions and played ranges.
  2. **Contextual Ask (Voice, Wake Word & Typed):** *"Hey Bramble"* or tap **Ask** $\rightarrow$ freeze `cutoff_ms` $\rightarrow$ grounded answer with chapter + timestamp citations + optional Kokoro spoken reply + optional 5s auto-rewind.
  3. **Spoiler-Free Recaps:** *Last minute* (60s window) and *Story so far* (opening, turning point, latest development), using reviewed recap points or verified model synthesis.
  4. **Playhead-Aware Notebook:** Save answers, recaps, unanswered questions, or personal *Theory* notes; future entries stay hidden behind an aggregate count after a rewind until playback reaches them.
  5. **Light & Night Modes:** Full Material 3 warm cream and warm charcoal themes.

### Visuals & Layout (Curated 4–5 Screenshots from `project screenshots/`)
- `01-library-light.png` — Library shelf with two bundled titles & progress labels
- `03-player-light.png` — Player with cover art, chapter, transport, Ask/Recap/Notebook
- `05-recap-result-light.png` (or `14-recap-result-night.png`) — Cited recap/answer with cutoff & sources
- `06-notebook-light.png` (or `15-notebook-night.png`) — Notebook with saved entries & Theory notes
- `17-voice-capture-night.png` (or `09-voice-capture-light.png`) — Voice capture / Night mode showcase

---

## Slide 8 — Working Demonstration & Final Outcome

**Checklist Requirement:** Working demonstration and final outcome.

### Slide Content
- **How the Demo Runs (Laptop + Android Emulator / USB Phone):**
  - **Offline Mode:** App launches directly to the Library; both books play, seek, track played ranges, and save/view Notebook entries with FastAPI stopped.
  - **Connected Local AI Mode:** Laptop runs `service` (FastAPI on `127.0.0.1:8000`), `Ollama` (`qwen3.5:9b-q4_K_M`), and `Kokoro` speech worker (`127.0.0.1:8002`); emulator connects via `10.0.2.2` (or USB phone via `adb reverse`).
- **Live Walkthrough Flow (Mapped to Acceptance Cases `D-01` – `D-15`):**
  1. **Library & Playback (`D-01`–`D-03`):** Open *The Blue Carbuncle*, play across chapters, seek, and verify persistent resume & played intervals.
  2. **Spoiler Boundary (`D-07`):** Ask about a reveal *before* its sentence finishes (neutral/earlier-only answer), then *after* the reveal (cited answer), then rewind (future facts hidden again).
  3. **Hands-Free & Typed Ask (`D-04`, `D-05`, `D-14`):** Trigger via *"Hey Bramble"* or tap **Ask** / **Type**; hear Kokoro companion voice and observe auto-resume.
  4. **Recap & Notebook (`D-09`, `D-11`):** Generate a *Last minute* or *Story so far* recap, save it to Notebook, add a *Theory* note, and verify book-switching isolation (`D-12`).
- **Final Outcome:**
  - A working, end-to-end Android audiobook companion with verified retrieval, citation grounding, offline resilience, and **90 passing automated tests** (`48` Python + `42` Flutter) plus **23 captured UI screenshots** across Light and Night modes.
  - `[TEAM INPUT NEEDED: Insert link to recorded demo video / backup screen recording in Screenshots_and_Demo/]`

### Visuals & Layout
- Left: Clean 4-step demo architecture diagram (`Android App [Flutter + Sherpa-ONNX + SQLite]` $\leftrightarrow$ `FastAPI /v1/help [BM25 + BGE-small]` $\leftrightarrow$ `Ollama [qwen3.5:9b]` + `Kokoro TTS`).
- Right: `project screenshots/19-engineers-thumb-night.png` or `20-seeking-and-playback-night.png` + Demo Video link badge.

---

## Slide 9 — Individual Contributions & Supporting Files

**Checklist Requirement:** Individual contributions and links to supporting files.

### Slide Content
- **Team Contributions Summary:**
  - `[TEAM INPUT NEEDED: Fill in each member's name, role, specific technical/design work, and deliverables produced (matching Team_Contributions.pdf)]`

| Team Member | Role / Focus Area | Specific Contributions & Deliverables |
|---|---|---|
| `[Member 1]` | `[e.g., Flutter App & Audio Playback]` | `[TODO]` |
| `[Member 2]` | `[e.g., Answer Service, RAG & Grounding]` | `[TODO]` |
| `[Member 3]` | `[e.g., Wake-Word, Speech & Android Bridge]` | `[TODO]` |
| `[Member 4]` | `[e.g., Design Thinking, UI/UX & Testing]` | `[TODO]` |

- **Links to Supporting Submission Files (per `project-checklist.md` §3–4):**
  - **Report:** `LoreFlow_DTI_Report.pdf`
  - **Source Code & Setup:** `Source_Code/` (includes `README.md`, `LOREFLOW_IMPLEMENTATION_PLAN.md`, `PRODUCT.md`, `DESIGN.md`, `app/`, `service/`, `content/`)
  - **Screenshots & Demo:** `Screenshots_and_Demo/` (23 Light/Night screenshots + demo video)
  - **Brainstorming & Mind Maps:** `Brainstorming_and_Mind_Maps/` `[TEAM INPUT NEEDED: Add Drive/file link]`
  - **Design Files & Wireframes:** `Design_Files_and_Links/` `[TEAM INPUT NEEDED: Add Figma/Canva viewing link]`
  - **Team Contributions:** `Team_Contributions.pdf`

### Visuals & Layout
- Clean two-part layout: Contributions table on top, Supporting Files directory/link cards at the bottom.

---

## Slide 10 (Optional) — Brainstorming & Mind-Mapping Evidence

**Checklist Requirement:** Use slide 10 if needed to show brainstorming or mind-mapping evidence at a readable size. Upload the full originals separately.

### Slide Content
- **Purpose:** Dedicated full-slide canvas so evaluators can read the team's mind map, affinity clusters, and raw ideation notes without shrinking them onto Slide 4.
- **Included Evidence:**
  - `[TEAM INPUT NEEDED: High-resolution Mind Map image]`
  - `[TEAM INPUT NEEDED: Affinity diagram / brainstorming board snapshot]`
- **Caption:** *Full-resolution originals uploaded separately in `Brainstorming_and_Mind_Maps/`.*

---

## Pre-Submission Checklist for Presentation Authors

- [ ] Replace all `[TEAM INPUT NEEDED: ...]` placeholders with verified team details.
- [ ] Export/build `LoreFlow_DTI_Presentation.pptx` with **9 or 10 slides max**.
- [ ] Verify every screenshot path from `project screenshots/` renders crisply in PowerPoint/Keynote/Google Slides.
- [ ] Verify all external links (Figma, Canva, Demo Video, Google Drive folder) have evaluator view access.
- [ ] Confirm `Team_Contributions.pdf` matches Slide 9 and `LoreFlow_DTI_Report.pdf` matches Slides 2–8.
