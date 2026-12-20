# Paws for macOS

## Paws 0.5.6 — universal Live controller

The default Live session uses a model-independent desktop action contract (`AgentDecision`, `AgentObservation`), a persistent instruction/receipt memory, a local goal planner and one shared executor. The model chooses installed applications, grounded controls, text, keyboard actions, scrolls, drag targets, browser navigation, questions and completion. Accessibility and a rolling window frame feed the observation layer. Speech recognition runs independently and can revise pending goals; each correction invalidates older work and waits for cancelled execution before dispatching replacement actions. User takeover pauses the executor. The current model consumes text transcriptions and sampled window images; it does not consume native audio/video token streams.

The runtime resolves explicit app openings immediately, composes literal document creation and detected keypad arithmetic into verified native action sequences, keeps additive speech queued, and excludes repeated actions from the same observed state. Model decoding constrains each action and target to available controls. Tagged event tracking prevents Paws’ own actions from being mistaken for user takeover. A model-specific visual adapter supports GUI-Owl tool calls; it requires macOS Screen Recording permission to receive window images.

Message drafting and exact-recipient/content send reviews remain verified capabilities. The prior command parser is retained only for opt-in legacy regression runs. The model adapter runs through a loopback llama.cpp server and supports Poodle (default), Saluki, or a compatible local GGUF/vision projector. Advanced settings can select `PawsLocalModel` (`poodle` or `saluki`) or absolute `PawsModelWeights` and `PawsModelProjector` paths with `PawsModelContextTokens`. No hosted inference is used.

See [the independent benchmark harness](Benchmarks/README.md) for the common task format, baseline comparison, streamed speech runs and scoring. Native outcome trials are required before claiming capability parity.

## Try Live

Build with the macOS 26 SDK and Swift 6.2. Quit any older copy of Paws first. From the project root run

```sh
./macos/build.sh
open macos/.build/Paws.app
```

Live runs on macOS 26. Click **Start Live** or press **⌥ Space** to use the microphone. Click **Type Live** to start with the microphone off. Expand the floating pill to type a command, or use its microphone button to switch input in the same session.

Grant Accessibility for app actions and Microphone for voice. Safari, WhatsApp, Finder, and TextEdit use Accessibility. Chrome also uses Automation. Screen Recording is optional and enables window-specific vision through **Enable screen capture for vision** in the pill.

The build uses your Apple Development identity when exactly one is available. Use `PAWS_SIGN_IDENTITY` to choose a particular certificate. Permissions can persist across builds signed with the same identity. If a previous Paws entry was approved under a different signature, remove that entry in Accessibility and add the newly built app. The build leaves installed copies untouched.

### WhatsApp and TextEdit

Use the native WhatsApp app with an active linked account. Start with your self-chat.

- “Open WhatsApp and find my self chat.” Use the full name for another chat and choose the chat yourself if several contacts share that name.
- “Summarize the latest messages.” Paws reads the messages visible in the selected conversation and shows the answer in the pill.
- “Draft a message saying I’m testing Paws on this Mac.” Then “Make it shorter and friendlier.”
- “Put that draft in a new TextEdit note.” This creates a new unsaved document.
- “Send it.” Review the actual recipient and text in the pill, then click **Send message** to confirm or **Cancel** to keep the draft. A review is valid for 60 seconds. Changes to the chat, draft, or app focus require a fresh review.

### Safari and Finder

- “Open Safari and search for NASA missions. Open the first result.” Safari uses the existing window. You can also name a visible link, scroll, or go back.
- “Open Finder and open my Downloads folder.” Finder can also open Documents, Desktop, and your home folder, inspect the visible window, and select a uniquely named visible item.
- “Create a new note with Meeting notes for Thursday.”

### Chrome

- “Open Chrome and search for flights to Paris, actually Rome, and open the second result.”
- “Find the GitHub repo for llama.cpp, go to the README, actually show me the Mac install instructions.”
- “Scroll down.” “Go back.” “Open the first result.”

The pill shows the transcript, current action, and verified result. Expand it for an in-memory event log with timings. Click, type, or scroll in the controlled app to take over while Paws is working. You can also say “wait” or click pause. The microphone stays on during a pause. Return to the original window and say “continue” or give a new command. **Stop**, “stop,” two presses of Escape within a second, or **⌥ Space** ends Live. The app windows stay open.

### Gmail in Safari

Click **Gmail in Safari** or say “Check my Gmail in Safari” during Live. Paws uses the active Gmail tab in Safari when available. Otherwise it opens Gmail in a tab. The account comes from the active Safari profile.

- “Open the Gmail thread about team lunch.” Use a unique part of a subject visible in the inbox. You can also open a conversation yourself.
- “Draft a reply asking if a recording will be available.”
- “Make it shorter and friendlier.”

Poodle creates the text locally from the visible conversation. Paws checks the tab, thread, and editor before changing a draft and verifies the new text afterward. A revision applies to the draft created in this session. Say “Send it” to request a review. Paws needs to read a single recipient and the active account from Gmail to show the confirmation.

## Legacy 0.4 controller (regression reference)

- Apple SpeechTranscriber provides timestamped English speech on device with Dictation as a fallback. Each prefers installed Indian English, then US English. SpeechDetector and the microphone meter help interrupt playback and distinguish speech from silence.
- Paws opens the selected app from a partial command and observes its Accessibility tree while the microphone stays live. With Screen Recording enabled, it also keeps a rolling frame of the selected window for local vision. More specific actions wait for the instruction to settle or for the next clause to make the action clear. A correction invalidates older decisions.
- Chrome can open during a partial command. Searches wait for a complete clause or at least 650 ms of quiet. A correction cancels superseded work. Paws cannot retract a request Chrome has already sent. Saying “wait” holds the current draft. Say “actually” followed by the replacement to edit it while paused, then “continue” to run it.
- Paws creates a new Chrome window in your normal profile. It uses Chrome Apple events for tab navigation, Accessibility for link and text lookup, and optional window-specific ScreenCaptureKit frames for visual disambiguation. Google Web results stay in page order. Named searches can include a site restriction for GitHub or Wikipedia. The Google result reader uses headings, displayed domains and snippets. For an opaque Google redirect, Paws activates the result in Chrome and checks the landing domain before the next action.
- Paws verifies navigation and Back in the original tab. It checks that page elements moved after scrolling and can retry with Page Up or Page Down when page content has focus. The pill shows confirmed actions and errors. Page inspection has an eight-second deadline.
- Local Poodle selects candidates and can receive a window image when labels are inconclusive. Woof provides brief speech through a Python worker. Both processes stop at session end. The current selected window, transcript, and diagnostics are held in memory. Browser and messaging activity use the apps' normal networking.
- Browsing uses real Google searches and third-party sites with your profile's cookies and history. Use public pages. There is no form entry, arbitrary script execution or purchase tool. URL filtering cannot guarantee a website won't redirect or trigger a download. If a consent screen, CAPTCHA, account prompt or ambiguous result appears, take over. The model can choose incorrectly. Watch the browser while testing.

## Local dependencies

Homebrew llama.cpp (tested with b13368) supplies `llama-cli` and `llama-server`. The server listens on loopback with a per-session credential. These assets are external to the bundle, under `~/Library/Application Support/Paws/`.

- `models/Underdog-Poodle-4B.Q4_K_M.gguf`
- `models/Underdog-Poodle-4B.mmproj-Q8_0.gguf`
- `models/woof-speech/` with the underdog_woof Python package, weights and notices
- `speech-venv/bin/python` with NumPy

Voice by Underdog Woof. This is a personal research build. Keep the model notices and check the model licenses before redistribution or commercial use.

## Tests

```sh
./macos/test.sh
PAWS_TEST_MODELS=1 ./macos/test.sh
PAWS_TEST_ASR=1 ./macos/test.sh
```

The default checks use simulated Chrome pages and include delayed results and manual takeover. The model checks need installed speech assets, Poodle and Woof. They stream a synthetic correction in real time and run 30 commands on fixture pages. The ASR check renders 30 tasks with Samantha to temporary files and scores recognition and parsing separately. These tests leave Chrome, speakers and the microphone alone.

For a speaker-to-microphone replay on the same Mac, quit Paws and launch it with `open macos/.build/Paws.app --args -PawsAcousticTest YES`. This launch disables echo cancellation and spoken replies. Start Live and wait for Listening before playing the test command. Quit and reopen normally to restore the regular audio configuration.

### Opt-in hardware tests

These tests run the signed Live controller, microphone and a real Chrome window in your normal profile. Leave the Mac unlocked, stay in the new Chrome window and use a quiet room. The acoustic test plays public browsing commands at the current speaker volume. A normal run logs scores and timings under `macos/.build/` and closes the test tab if it still controls the single-tab window.

```sh
./macos/live-test.sh --smoke -PawsAcousticTest YES
./macos/live-test.sh --soak -PawsAcousticTest YES
./macos/live-test.sh --whatsapp-live --show-pill
./macos/live-test.sh --desktop-surfaces --show-pill
```

The smoke run covers each task once. The full run tests five wordings each for GitHub installation help, a Wikipedia article, NASA Missions, first result and Back, scrolling both directions, and a held search followed by Continue. The soak flag keeps the session active for at least 30 minutes. Omitting the acoustic flag feeds text commands for diagnosis. Score microphone runs separately from text and fixture runs.

The WhatsApp trial uses the self-chat and starts with an empty composer. It verifies the draft in WhatsApp, cancels the send review, and copies the draft to a new TextEdit document. It preserves the unsent draft. The desktop trial runs a Google search in Safari, opens a result, goes back, opens Finder Downloads, and creates a TextEdit note.

Require at least 27/30 overall and 4/5 per task. Separately check the Paris-to-Rome correction during page load, interruption during spoken output in normal mode, manual takeover, tab switching, restart and stop controls. Reject a run with a crash, an action outside the controlled tab, a stale action or a repeated permission request after approval.

## Single questions

On macOS 14 or newer, press Return to ask a question or ⌘O to attach a PNG or JPEG. Paws describes an image sent alone. Edit question keeps the attachment. New question starts fresh. This mode uses an offline llama-cli process per reply and removes its temporary question and response files on normal completion or cancellation.


## Paws 0.4 desktop controller

Live discovers installed applications through their local application bundles. Supported fast paths handle Safari, Finder, TextEdit, WhatsApp and Gmail. Other desktop actions use fresh accessibility candidates and local screen/OCR grounding with Poodle. An expected app/window transition is tracked separately from manual takeover. The user can correct an instruction while speech is streaming; stale actions are cancelled. Summaries and drafts have separate references for copying into a new TextEdit note. Sending a message still requires review of its exact recipient and content.

Poodle remains the default model. Run the small local action-choice benchmark with `PAWS_TEST_CONTROLLER_MODELS=1 ./macos/test.sh`.

From the repository root, the signed integration harness supports:

- `./macos/live-test.sh --complex --show-pill --workflows 1,2,4,5,6,7 --repeat-complex 3` for the six original workflows
- `./macos/live-test.sh --complex --recorded --show-pill --workflows 1,2,4,5,6,7` for on-device transcription and the same executor
- `./macos/live-test.sh --complex --held-out --show-pill --workflows 8,9,10` for Calendar, Notes and Preview
- `./macos/live-test.sh --progressive-suite --show-pill` for real-time streamed test audio
- `./macos/live-test.sh --desktop-soak --show-pill` for 30 minutes of active microphone and foreground-window stability

Leave the selected desktop windows available during integration trials. Manual takeover interrupts actions by design. Inbox/draft tests use the signed-in Gmail session and a suitable routine thread, and leave replies unsent.


### Research-to-office workflow

On a Mac with Numbers and Pages installed, Live accepts consecutive spoken research and office instructions while prior actions run. Create a blank spreadsheet, set specific cells, add a research result to a cell, analyze the worksheet, and create a report in Pages. The native grid controller verifies individual cell contents. Research numbers must appear in the locally observed source content. Corrections can switch the requested delivery channel before a message is prepared.

Run the real research acceptance scenario with `./macos/live-test.sh --research-office --show-pill --review-wait`. This uses on-device recognition of successive rendered spoken instructions, actual Safari pages, actual Numbers cells, Pages, and WhatsApp self-chat. It verifies the two numerical worksheet values and requests review of the actual WhatsApp draft.

The longer `./macos/live-test.sh --research-long --recorded --show-pill` scenario queues 33 successive utterances, performs five independent web research requests, enters five rows and classifications into Numbers, corrects a column header, analyzes the data, creates a report in Pages, and verifies a WhatsApp self-chat review before canceling delivery.
