# Product

<!-- impeccable:product-schema 1 -->

## Platform

android

## Users

LoreFlow serves audiobook listeners who lose track of a word, character, or plot point and want enough context to continue listening without leaving the player or encountering a spoiler.

## Product Purpose

Listeners can ask a question by voice or text, request a brief recap, and return to the story at the right place. They can save useful answers and their own timestamped notes in the book's notebook.

## Positioning

LoreFlow grounds story help in the current audiobook edition. Ask and Recap use the playhead when the request starts and cite only complete source passages that end by that cutoff. A seek changes which passages are eligible. Citations identify the chapter and timestamp so listeners can place the answer in the story.

## Operating Context

The Android demo bundles two complete English-language audiobooks. Playback, resume progress, and the notebook work offline. The development build sends text and request metadata to a local answer service on the demo laptop. Voice input depends on on-device recognition, and companion speech depends on an available voice.

## Capabilities and Constraints

- Keep playback progress and notebook entries scoped to the book and edition. Notebook visibility follows the current playhead to protect against spoilers after a rewind.
- Pause narration while the listener asks a question or hears an answer. Automatic resume depends on the prior playback state and subsequent listener actions.
- The answer service has no listener accounts or persistent listener state. The app stores progress and notes on the device.
- Completion, retention, willingness to pay, and licensing demand remain hypotheses for later testing.

## Evidence on Hand

- [Recording metadata and timing](content/sources/) for Arthur Conan Doyle's *The Adventure of the Blue Carbuncle* and *The Adventure of the Engineer's Thumb*, recorded by LibriVox and aligned to the Project Gutenberg text.
- [Reviewed recaps](content/recaps/) for specific positions in the demo editions.
- [Demo acceptance cases](LOREFLOW_IMPLEMENTATION_PLAN.md#9-demo-acceptance-test-cases) for playback, spoiler protection, book switching, and listening trials.

## Product Principles

- Protect the listener's place in the story, both in playback and in what the app reveals.
- Keep help brief enough for the listener to return to narration.
- Cite the current edition and say when the available passages cannot support an answer.
- Keep listening usable when voice or the answer service is unavailable.

## Accessibility & Inclusion

Give player controls meaningful accessible labels, provide a typed path for questions, and show spoken answers as text.
