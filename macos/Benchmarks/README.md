# General desktop evaluation

Paws uses one outcome-based benchmark format independent of its runtime. Task IDs, expected results and grading rules are never passed to the planner or action model. `native-smoke.json` is the initial set and `native-holdout-2026-12-20.json` contains alternate synthetic macOS task instances with stronger document, spreadsheet, and delivery-review checks. It is a diagnostic subset and does not measure full Skydive coverage.

## Run the same tasks

From the repository root, with the Mac unlocked and ordinary desktop access granted:

```sh
./macos/live-test.sh --universal-benchmark --benchmark-manifest "$PWD/macos/Benchmarks/native-smoke.json" --show-pill
./macos/live-test.sh --universal-benchmark --baseline-legacy --benchmark-manifest "$PWD/macos/Benchmarks/native-smoke.json" --show-pill
```

Use `--benchmark-cases calc-1,editor-1` to select task IDs and `--model saluki` to compare the installed local models. Compatible local GGUF model files can be supplied with `--model-file`, `--projector-file` and `--model-label`; `--gui-native` enables the GUI-Owl coordinate tool-call adapter. Add `--recorded` for on-device recognition of rendered utterances, or `--streamed` for progressively streamed speech at real audio pace with partial transcriptions and interruptions. Neither is a live microphone measurement. Use an isolated synthetic test workspace with no private documents, and reset each application's fixture between paired trials. Use `--show-pill` to enable manual takeover monitoring. The harness stops on manual takeover and records that result. It does not send messages.

Each task has an ID, category, ordered natural-language instructions, optional interval, timeout, and independent checks of actual app identity, window title, accessibility role/content, web URL, distinct new window, exact worksheet cell or message review. Add tasks by extending or supplying a new manifest. The agent is not modified when adding benchmark cases. Native tests produce `BENCHMARK_RESULT` JSON records with actual outcome, action count, first dispatch latency, elapsed time and overlapping instruction count. A model's own completion claim is insufficient to pass.

```sh
python3 macos/Benchmarks/score.py path/to/paws.log --reference path/to/reference.log
```

A reference run must have identical task IDs, initial state, instructions, time budgets and grading checks. Its JSON Lines results require `id`, `passed`, and `elapsedSeconds`. Use the actual Skydive app on an isolated synthetic task environment for paired coverage; the reference score is never inferred from vendor marketing. Coverage is the fraction of paired tasks completed by Skydive that Paws also completes. Missing reference results are excluded from the paired fraction and reported explicitly.

## Broad coverage

The external research references are [OSWorld 2.1](https://github.com/xlang-ai/OSWorld-V2), used in Skydive's launch evaluation, and [MacArena](https://github.com/MacPaw/MacArena), which supplies native macOS tasks and execution-based evaluators. Full external benchmark execution requires their fixtures, licensed task data, suitable isolated virtual machines and their independent evaluators. MacArena includes noncommercial task data that must be excluded for commercial product evaluation unless separately licensed. Neither full external suite has been executed or integrated with the native harness yet. The macOS host has 16 GB RAM and limited disk space, so use a separate properly provisioned test workspace for full evaluation. Report official upstream scores and paired native desktop scores separately because their environments differ.

Freeze a release before evaluating held-out tasks, and use fresh task instances across different apps, task lengths, multi-app workflows, non-English speech, mid-task corrections, visual controls and manual takeover. Retain previous failures as regressions without adding task-specific production pathways. Track absolute success, partial checks, first action latency, end-to-end latency and unintended effects. Only describe parity when the paired results support it.

## Disposable native workflow tests

The signed integration bundle can create and close two temporary AppKit editor applications. These tests exercise real Accessibility, keyboard and clipboard dispatch through the production controller, with an independent evaluator checking every selected document and the untouched initial windows. They never use personal documents or send messages.

```sh
./macos/live-test.sh --target-binding-fixtures
./macos/live-test.sh --fixture-workflows --benchmark-manifest "$PWD/macos/Benchmarks/native-fixture-workflows-v1.json"
./macos/live-test.sh --fixture-workflows --benchmark-manifest "$PWD/macos/Benchmarks/native-fixture-workflows-v1.json" --streamed
./macos/live-test.sh --worksheet-fixture
./macos/live-test.sh --browser-fixture --installed-identity
./macos/live-test.sh --message-fixture --installed-identity
```

The first command verifies rejection of stale writes after same-application and cross-application focus changes. The second covers ordered overlapping instructions, returning to a previously created document, exact revisions, reasoning across apps, and a mid-creation correction. The streamed test supplies real-time rendered audio to Apple's local recognizer. The worksheet test requires Numbers and creates a distinct disposable sheet before modifying cells. Use an unlocked Mac and leave the keyboard alone during fixture tests. Any manual takeover ends the active trial.

## Offline model and workflow qualification

These tests use the production local model, shared instruction state, scoped action schema, text patch engine, and calculation tools. They do not control the desktop. The workflow environment has deterministic synthetic app state and independent expected outcomes. It helps diagnose reasoning, memory, tool selection and completion errors without disturbing the user's computer. Its results are separate from native execution or an OSWorld score.

```sh
./macos/test.sh
PAWS_QUALIFY_MODEL=poodle PAWS_QUALIFICATION_FORMAT=verbose PAWS_QUALIFICATION_MANIFEST="$PWD/macos/Benchmarks/action-qualification-v1.json" macos/.build/replay
PAWS_EDIT_MODEL=poodle PAWS_QUALIFICATION_MANIFEST="$PWD/macos/Benchmarks/document-edits-v1.json" macos/.build/replay
PAWS_WORKFLOW_MODEL=poodle PAWS_QUALIFICATION_FORMAT=verbose PAWS_QUALIFICATION_MANIFEST="$PWD/macos/Benchmarks/workflow-qualification-v1.json" macos/.build/replay
PAWS_STREAM_ASR=1 PAWS_ASR_ALTERNATIVES=1 macos/.build/replay
python3 macos/Benchmarks/fetch-screenspot.py macos/.build/screenspot-mac --count 24
PAWS_GROUND_MODEL=poodle PAWS_QUALIFICATION_MANIFEST="$PWD/macos/.build/screenspot-mac/manifest.json" macos/.build/replay
```

Select a subset of workflow case IDs using `PAWS_WORKFLOW_CASES=calculate-report-01,calculate-sheet-01`. The frozen workflow manifest has 100 independently graded task instances across ten workflow families. Its generator fixes the random seed and never conditions the data on model output. Run without selecting cases for full coverage. To evaluate another model, set its name and `PAWS_QUALIFICATION_WEIGHTS` and `PAWS_QUALIFICATION_PROJECTOR` to local GGUF paths. `PAWS_QUALIFICATION_SPEC=mtp` or `promptLookup` enables an experimental speculative decoder. Use the same mode and manifest for paired results. Keep other inference workloads stopped for latency measurements.

`workflow-holdout-v2.json` freezes 24 additional varied tasks, including multiple source pages, a distractor with a title matching the search query, calculator symbol-form input, spreadsheet reasoning and revisions, explicit delivery cancellation, and exact reviewed message delivery. Freeze the candidate and run this manifest before using its failures for further development.

### Evidence recorded on 20 December 2026

| Test | Observed result | Measurement |
| --- | --- | --- |
| Native target binding | Blocked stale writes in both focus-switch cases | 100 live window validations in 3.2 ms |
| Ordered native two-document workflow | 8/8 checks | 1.71 s |
| Native document revision | 7/7 checks | 5.21 s including the 2.5 s instruction interval |
| Native return to earlier document | 8/8 checks | 3.56 s, two overlapping instructions |
| Native cross-app evidence and arithmetic | 11/11 checks | 9.24 s |
| Native mid-creation correction | 7/7 checks, one new corrected document | 6.95 s |
| Frozen action model probes | Poodle 18/30, Saluki 21/30 | Warmed median 0.91 s and 4.77 s respectively, different prompt revisions |
| External ScreenSpot Mac subset | Poodle 18/24, UI-Venus 2B 21/24 | Median 3.09 s and 1.82 s |
| Exact document edits | Poodle 15/16 | Median 1.17 s |
| Speculative MTP edit comparison | 14/16 | Median 0.92 s, therefore experimental |

The native fixture outcomes were checked in the actual windows, including no modifications to the two pre-existing documents per app. The 100-case offline workflow suite is a separate, harder qualification. Its initial baseline was deliberately stopped after 16 cases when systemic cross-stage memory loss was discovered (1/16 passed, 73/126 checks). The next ten-case pilot passed 2/10 workflows and 56/78 outcome checks, with median elapsed time 60.00 s. Shared artifact composition with complete source observations, structured worksheet payloads, evidence-based verification and direct owned-draft review raised the paired pilot to 10/10 workflows and 78/78 checks, with median elapsed time 4.96 s. The six-stage research-to-message-review task passed in 26.67 s. These are development cases and offline simulated outcomes.

The frozen full 100-case Poodle workflow run completed 89/100 workflows and 707/780 outcome checks, with median elapsed time 5.34 s. Eleven cases failed, primarily failure to select the intended search result, incomplete spreadsheet rows, and one omitted report fact. The first ten cases were development cases. These results are simulation evidence rather than a native desktop or held-out external benchmark result.

Grounded search-result selection and literal worksheet position verification were evaluated in a 17-case regression subset, which passed 14/17. All three remaining failures misplaced coordinate labels into the worksheet. The next candidate passed all four grid regression cases with 49/49 checks; the three six-stage cases took 10.46–11.47 s. These were regression cases, not independent held-out evidence.

The resulting frozen candidate reran all 100 original simulation cases and passed **100/100 workflows and 780/780 checks**. Median elapsed time was 4.70 s across all tasks and 12.64 s across the ten six-stage research-to-message-review instances. Other local inference experiments were active during portions of the run, so the measured times should not be treated as a controlled paired performance comparison. These are development and regression cases, not proof of native external benchmark parity.

The subsequent 0.5.5 candidate passed the newly frozen 24-case holdout simulation, including 200/200 checks, with a median of 4.85 s. This candidate also adds speech boundary handling, source-aware document revisions and explicit delivery cancellation. The signed installed app reported Accessibility and Screen Recording granted. For broader benchmark setup, the MacArena [OSWorld VM disk alone is 54.1 GB](https://huggingface.co/buckets/macpaw-research/MacArena/tree/osworld.utm/Data), versus about 12 GiB available on the test host.

After the Mac unlocked, the native WhatsApp fixture preserved a pre-existing self-chat draft without changing or sending it. The first streamed editor trial exposed premature test grading and an app-name recognition error; one correction could reach an existing fixture editor without first creating the requested document. Creation intent now remains mandatory even when the app name is misrecognized. The next run showed that an unresolved name could select an unrelated app, so app-name resolution now uses a unique close phonetic match or asks for clarification, and fixture tests enumerate only the disposable apps. In the subsequent streamed run both intended editor apps opened before their utterances ended and the literal documents were created, but exact-content grading still failed (6/8 checks in the two-document task; 5/7 in the correction task). A multi-sentence literal was committed before the speaker finished. The latest scheduler changes hold literal dictation until a clear instruction boundary, with regression assertions for the boundary rules. Native speech remains an open qualification requirement.

The initial Screen Recording permission appeared enabled in System Settings, while both the actual ScreenCaptureKit call and the permission preflight failed. macOS logged a mismatch between a saved ad-hoc executable hash requirement and the signed application. After replacing only the Paws Screen Recording entry, preflight passed in the installed app and remained enabled after installing the next signed build. Actual ScreenCaptureKit captured the disposable fixture window (548 × 340). The native Numbers test passed eight cell checks after workbook creation in 2.05 s, and a subsequent B3 revision in 0.67 s. The isolated Safari Google search passed in 3.08 s. The local ASR test delivered first transcript segments in about 1.05 s on all eight synthetic clips. Six of eight clips satisfied the recognized instruction criteria after accepting symbol-form calculator input; two contained recognition errors. Alternate transcripts included a corrected proper-name spelling in one of the two misses. The computer locked before the native WhatsApp and streamed desktop trials, so those outcomes remain unverified. These measurements do not establish Skydive parity.

The separate [FluidAudio Parakeet EOU 120M](https://github.com/FluidInference/FluidAudio) experiment used the same eight rendered clips and 160 ms model, paced in real time via `ParakeetProbe.swift`. On the first clip cold first-token latency was 6.12 seconds; warm partial output was generally faster than Apple Speech (median of the other seven 0.79 s). The strict phrase and timing grader passed 2/8 clips, with several benign formatting differences and substantive recognition errors such as dropping "Wait" in a correction. The default remains Apple Speech with alternate transcriptions available for ambiguous names. The third-party model and experiment artifacts reside under `.build/asr-research`; they are not part of the app or its runtime dependencies.

Sources for external evaluation: [ScreenSpot dataset](https://huggingface.co/datasets/Voxel51/ScreenSpot), [UI-Venus model card](https://huggingface.co/inclusionAI/UI-Venus-1.5-2B), [Skydive launch evaluation](https://openai.com/index/meet-skydive/), and the MacArena/OSWorld references above.
