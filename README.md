<div align="center">
  <img src="design/icons/high-five/white.png" alt="Paws logo" width="128" />
  <h1>Paws</h1>
  <p><strong>A local AI companion that operates your Mac while you talk.</strong></p>
  <p>macOS · Swift · On-device inference · v0.5.6</p>
</div>

Paws is a native macOS research preview for continuous, voice-driven computer use. Start a Live session, describe a task in ordinary language, and guide it while it works across apps. You can correct an instruction, add another step, or take over with your keyboard and mouse.

The model runs on your Mac through llama.cpp. Paws combines the accessibility tree with window-specific screen capture to observe the desktop, ground actions, and inspect their results.

## What Paws can do

- Listen to progressive speech and accept new instructions while actions are running.
- Open applications, navigate the web, select controls, and enter text in a verified window.
- Carry information across apps, create spreadsheets and reports, and revise earlier documents.
- Read supported Gmail and WhatsApp conversations, prepare drafts, and request confirmation with the exact recipient and message.
- Show the transcript, action progress, and controls in a floating Live pill.

## How it works

```mermaid
flowchart TD
    V[Voice or typed input] --> S[Streaming instruction state]
    S --> M[Local model and planner]
    A[Accessibility and window capture] --> M
    M --> G[Grounded action and target checks]
    G --> D[macOS desktop]
    D --> A
    U[User corrections and takeover] --> S
    U --> G
    M --> F[Live pill and voice feedback]
```

The speech recognizer, action scheduler, and window observer operate independently. Paws uses verified native actions for straightforward operations and local model reasoning for more open-ended requests. Message delivery requires an explicit review.

## Try Paws

**Requirements**

- Apple Silicon Mac with macOS 26 for Live.
- The macOS 26 SDK and Swift 6.2 or newer.
- Homebrew llama.cpp and a compatible local vision-language model. Development testing used Poodle 4B on a 16 GB M4 Mac.

```sh
git clone https://github.com/vedantxn/paws.git
cd paws
brew install llama.cpp
mkdir -p "$HOME/Library/Application Support/Paws/models"
```

Place the Poodle model and vision projector in the models directory:

```text
Underdog-Poodle-4B.Q4_K_M.gguf
Underdog-Poodle-4B.mmproj-Q8_0.gguf
```

For Live, a compatible local GGUF and matching projector may also be configured using the `PawsModelWeights` and `PawsModelProjector` user defaults. The repository contains no model weights. See the [macOS setup guide](macos/README.md#local-dependencies) for model options and the optional Woof speech worker.

```sh
./macos/build.sh
open macos/.build/Paws.app
```

Click **Start Live** or press **Option + Space**. Grant Accessibility, Microphone, and Screen Recording as needed. Choose **Type Live** to use typed instructions with the microphone off.

Try these commands in a session:

> Open Calculator and calculate 137 plus 246.
>
> Open Safari and search Google for NASA missions.
>
> Create a report in a new document.
>
> Actually, add a short summary at the end.

Use the pill's stop button or Option + Space to end the session. The model and speech worker are released when Live stops.

## Benchmarks

The project includes frozen task manifests, independently graded simulated workflows, and opt-in tests against native macOS applications.

| Evaluation | Outcome |
| --- | --- |
| Simulated regression workflows | 100/100 |
| Additional held-out simulated workflows | 24/24 |
| Native Calculator example | 0.86 s |
| Native Numbers worksheet creation | 2.05 s |
| Native Safari Google search | 3.08 s |

The 100-workflow regression run had a median elapsed time of 4.70 seconds. The 24-workflow holdout run had a median of 4.85 seconds. These measurements come from development candidates leading to the current app version. Continuous spoken workflows still have recognition and instruction-boundary failures, and general desktop benchmark parity remains unverified.

Read the [benchmark methodology](macos/Benchmarks/README.md), [100-case results](macos/Benchmarks/results/poodle-regression.jsonl), and [24-case holdout results](macos/Benchmarks/results/poodle-holdout.jsonl). Run the basic replay suite:

```sh
./macos/test.sh
```

## Project layout

| Path | Purpose |
| --- | --- |
| `macos/Sources/Paws/` | Native app, audio, local inference, desktop observation and execution |
| `macos/Tests/` | Replays, real-app fixtures and integration tests |
| `macos/Benchmarks/` | Frozen tasks, independent scoring and measurements |
| `design/icons/` | Paws app icon and mark |

## Research preview

Paws is under active development. Keep a Live session visible while testing, especially when using personal accounts or existing documents. Browser and messaging apps use their normal network connections. Inference runs locally.

The current app supports on-device transcribed speech and sampled visual observations. Streaming speech accuracy, arbitrary app capabilities, and long-horizon native workflow reliability remain active research areas.

Built by [Loyal.ai](https://loyal.ai).
