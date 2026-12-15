# flutter_edge_ai decision model provider implementation plan

**Goal:** Ship the workspace package `edge_one_flutter_edge_ai`, which implements the experimental `DecisionModelProvider` SPI of `flutter_edge_ai` 2.9.0 with the pinned verdict model for Choice and Noul questions.

**Architecture:** `EdgeOneDecisionModelProvider` identifies and verifies the pinned GGUF from the bundled manifest and opens a `LocalEngine`.
Each `DecisionSession` turns one `DeciderRequest` into a single-question `SystemOneRequest`, calls an injected `SystemOneBackend`, and maps the answer into a `DeciderAnswer`.
`edge_one_core` gains a machine-readable reason for the token-budget 422 so the session can raise `DeciderInputTooLongException`.

**Tech Stack:** Dart 3.9+, Flutter 3.50, `flutter_edge_ai` `>=2.9.0 <2.10.0`, the existing `edge_one`, `edge_one_flutter` and `edge_one_core` packages, CMake 3.24 or later.

**Spec:** `docs/specs/2026-12-13-flutter-edge-ai-decision-provider.md`.

## Global constraints

- No remote call, credential, masking or budget code in the new package; escalation stays in `HybridRouter`.
- No model download in CI beyond what the existing Linux parity job already fetches; the real-model test runs only when a local model path is given.
- The status codes and the five-function C ABI stay unchanged.
- Files that use the SPI carry `// ignore_for_file: experimental_member_use`.
- A manifest change regenerates `pubspec.lock` with the CI command (`flutter pub get`) in the same commit.
- New GitHub Actions steps pin each action by full SHA, as the existing workflows do.
- Run `trunk check -n` on the changed files before every commit.

## Review focus

- The question must reach the rendered prompt through `instructions`; the key `q` carries no meaning.
- Every mapped answer must pass the `DeciderAnswer` constructor's own validation.
- A null calibrated threshold must never accept an answer.
- A model-hash mismatch must fail before any session opens.
- The token-budget reason must not leak request text or the native message into Dart.

## Task 1: token-budget reason in core and LocalEngineException

Files: `packages/edge_one_core/src/core.hpp`, `src/api.cpp`, `src/renderer.cpp`, `src/scorer.cpp`, `tests/api_test.cpp`; `packages/edge_one_flutter/lib/src/native_api.dart`, `lib/src/local_exception.dart`, `test/native_engine_test.dart`.

- [x] Write a failing core test: a request whose rendered input exceeds `limits.n_ctx` returns status 422 and an error object with `"reason": "token_budget"`, and an ordinary invalid request returns 422 without that reason.
- [x] Give `Error` an optional reason, write it in `failure()` only when set, and set it at the two budget throws in `renderer.cpp` and `scorer.cpp`.
- [x] Write a failing Flutter test: on a non-200 status, `native_api.dart` reads only `error.reason` from the owned result, frees it with `eo_free`, and throws `LocalEngineException` with a `LocalFailureReason.tokenBudget` value; the native message is not retained.
- [x] Implement it, then run `bash tools/test_ffi_lifecycle.sh` (CTest and the Flutter suite) and `dart analyze`.

Correction (2026-12-13), from execution:

- The scorer had one combined throw for the budget and for structural faults, plus a second combined check for the prefix. Both were split, so three sites carry the reason and structural 422s carry none; `tests/scorer_test.cpp` checks this, because `api_test.cpp` cannot reach the scorer.
- `lib/src/native_engine.dart` also changed: the worker isolate sent only the status, so the reason now crosses the isolate by enum name.
- `include/edge_one.h` and the core `README.md` document the optional `reason` key.

## Task 2: package scaffold and dependency

Files: root `pubspec.yaml` (`workspace:`), `pubspec.lock`, `packages/edge_one_flutter_edge_ai/pubspec.yaml`, `lib/edge_one_flutter_edge_ai.dart`, `analysis_options.yaml`, `README.md`.

- [x] Add the package to the workspace with `publish_to: none`, dependencies on `edge_one`, `edge_one_flutter` and `flutter_edge_ai: '>=2.9.0 <2.10.0'`, and the same lint setup as `edge_one_flutter`.
- [x] Regenerate `pubspec.lock` with `flutter pub get`, then confirm `flutter pub get --enforce-lockfile` and `flutter analyze packages/edge_one_flutter_edge_ai` pass.
- [x] Confirm the resolved `flutter_edge_ai` version is 2.9.x and record it in the commit message.

Correction (2026-12-13), from execution:

- No `analysis_options.yaml` was added: `edge_one_flutter` has none and no package in the repository has one, so the same lint setup is the analyzer default.
- `flutter pub get` resolved `flutter_edge_ai` 2.9.0 and added only new entries to `pubspec.lock`; no existing package version changed.

## Task 3: provider identity and model opening

Files: `lib/src/provider.dart`, `test/provider_test.dart` (paths relative to `packages/edge_one_flutter_edge_ai`).

- [x] Write failing tests: the spec helper builds a `DecisionModelSpec` from the manifest (`file`, `source`, `expectedSize: bytes`); `canHandle` accepts that file name and rejects others; `describe` lists `{choice, noul}`, `{cpu}`, `maxOptions: 26` and `maxInputTokens` equal to `limits.n_ctx`, and never Score.
- [x] Write failing tests for `createModel`: a file with the wrong size or SHA-256 throws `DeciderUnsupportedException` and opens no engine; a matching file builds `VerifiedModel(file, manifest)` and calls an injected engine opener.
- [x] Implement `EdgeOneDecisionModelProvider` and an `EdgeOneDecisionModel` whose engine opener defaults to `LocalEngine.open` and is injectable for tests.
- [x] Run the package tests and `flutter analyze`.

Correction (2026-12-13), from execution:

- `canHandle` and `describe` are synchronous and the bundled manifest loads asynchronously, so the provider takes a `ModelManifest` in its constructor; `EdgeOneDecisionModelProvider.load()` reads the bundled one. The spec's `EdgeOneDecisionModelProvider()` without arguments is not possible.
- `LocalEngine` has a private constructor, so the injectable opener returns a `DecisionEngine` (a `SystemOneBackend` with `dispose`); the default wraps `LocalEngine.open`.
- `maxOptions` comes from the manifest's `limits.max_options` (26), the cap the core enforces.
- Until Task 4, `openSession` throws `DeciderUnsupportedException`, which core rethrows without closing the model.
- The package now depends on `crypto` for the digest and has `test` as a dev dependency; `pubspec.lock` did not change.
- Files outside the list also changed: `lib/edge_one_flutter_edge_ai.dart` exports `src/provider.dart` so that apps can register the provider, the package `README.md` describes the provider and the CMake requirement of its tests in place of the scaffold sentence, and the root `.gitignore` ignores `packages/edge_one_flutter_edge_ai/build/`, because `flutter test` writes JSON files there that `trunk check --all` reports.

## Task 4: session mapping

Files: `lib/src/session.dart`, `test/session_test.dart`.

- [x] Write failing tests with a fake `SystemOneBackend` that records requests:
      the input text becomes `state`; the question alone, or the question, a blank line and the SPI instructions, becomes `instructions` of key `q`; option ids and descriptions become Choice names and criteria; two sessions differing only in `question` send requests whose `instructions` differ.
      Task 6 checks the same property through the real renderer and model.
- [x] Write failing answer tests: Choice maps probabilities, `ScoreKind.probability` ranking, normalized confidence and the top choice; Noul maps probabilities over exactly `no` and `yes` and chooses the larger; every mapped answer is built through the `DeciderAnswer` constructor.
- [x] Write failing error tests: image or audio input throws `DeciderUnsupportedException`; 499 maps to `DeciderCancelledException`; 409 to the busy error; 422 with the token-budget reason to `DeciderInputTooLongException`; any other 422 to `ArgumentError`.
- [x] Implement `openSession` and `EdgeOneDecisionSession`, then run the package tests.

Correction (2026-12-13), from execution:

- `DeciderRequest` has only a private constructor, so the tests drive each session through `createModel`, `createDecider` and `choose` with a fake `DecisionEngine` that round-trips requests through `SystemOneJson` and checks its answers as `LocalEngine` does.
  Core refuses image and audio input before the session runs; the session keeps its own text-only check, and the image test sees the refusal of core.
- The busy error is `EdgeOneEngineBusyException`, a `DeciderException` subtype exported by the package: core closes the model for any other exception type, so 409 must not reach it as `LocalEngineException`.
  Other native statuses pass through unchanged, and core closes the model as an engine failure.
- The engine reports no token count for the budget case, so `DeciderInputTooLongException.actualTokens` is `maxInputTokens + 1`, the lower bound.
- Core refuses request JSON over 4 MiB while it parses, before it renders, so that 422 has no token-budget reason.
  The session measures the encoded request first and throws `DeciderInputTooLongException` for one over that limit, which is far longer than the model's window, instead of letting it become an `ArgumentError`.
- `openSession` refuses every calibration except `DecisionCalibration.fromModel()` with `ArgumentError`; Task 5 adds `EdgeOneDecisionCalibration`.
- No answer reports an abstain signal yet, because this run adds no abstain rule.
  Task 5 must reconcile two definitions: the spec's Calibration section names the calibrated confidence as the signal, and `flutter_edge_ai` defines `AbstainSignalKind.topProbability` as the highest calibrated probability.
- Noul answers carry no confidence, as the spec and BLUEPRINT.md require; Choice answers carry the engine's confidence, and a single-option Choice carries none.
  Ties rank the option given first, and `choice` is the first ranked option, not the engine's `choice` field.
  `ranked` holds at most `topK` options; `probabilities` holds every option.
- A `cancelToken` cancelled while the engine evaluates calls `DecisionEngine.cancel`, so the native evaluation stops with 499 instead of running to the end.
  The sessions of one model share an `EngineLease`: only the call that holds it may cancel the engine, and a call that arrives while another holds it is refused with the busy error before it reaches the engine, so a cancel never stops another session's evaluation.
  Closing a session cancels its own running evaluation and waits until it releases the engine, so other sessions are not left busy.
  `CancelToken` cannot remove a listener, so each token gets one listener, kept in an `Expando`, that holds only the calls still running; a token reused across many calls does not pile up listeners.
- Empty SPI `instructions` count as absent.
- The provenance names `DeciderMethod.crossEncoder` and the calibration `supplied`, and reports the whole engine call as `scoreTime`, because the engine renders, prefills and scores in one call.
- Files outside the list also changed: `lib/src/provider.dart` opens the session, `lib/edge_one_flutter_edge_ai.dart` exports the busy error, `test/provider_test.dart` replaces the refused-session test, the shared test fixtures moved to `test/fixtures.dart`, and the package `README.md` describes the mapping.

## Task 5: calibration and abstention

Files: `lib/src/calibration.dart`, `test/calibration_test.dart`.

- [x] Write failing tests: `DecisionCalibration.fromModel()` uses the manifest temperature and never abstains; `EdgeOneDecisionCalibration` with a threshold abstains below it with `AbstainReason.belowThreshold` and `AbstainSignalKind.topProbability`, and chooses at or above it with the same signal; a hash mismatch throws `ArgumentError` from `createDecider`; another calibration subtype throws `ArgumentError`.
- [x] Write a test that builds a null-threshold abstention with a reported threshold above 1 through the `DeciderAnswer` constructor.
      If the constructor accepts it, a null-threshold session always abstains; if it refuses every such encoding, `createDecider` refuses the calibration. Record which branch held in the commit message and in the spec's Calibration section.
- [x] Implement the calibration subtype and the abstain rule, then run the package tests.

Correction (2026-12-13), from execution:

- The abstain signal is the highest calibrated probability, as `flutter_edge_ai` 2.9.0 defines `AbstainSignalKind.topProbability` (`lib/src/decision/decider.dart`), as `InferenceDeciderCalibration.abstainBelow` describes it, and as `OptionScoringDecider` reports it (`abstainSignal: p[top]`).
  Reporting the normalized confidence under that kind would misreport it: two options at 0.6 and 0.4 would report 0.2.
  The `thresholds.json` threshold stays on the normalized confidence; for a fixed option count the confidence rises with the top probability, so the session reports the equivalent top-probability threshold `(t · (K − 1) + 1) / K` and makes the same decision as `QuestionCalibration.accepts`.
  The session decides with `accepts` on the calibrated confidence.
  The top-probability threshold and the confidence round differently, so at the exact boundary the top probability can fall on the other side of the threshold than `accepts` decided, for example (0.6, 0.4) at threshold 0.2; there the reported threshold moves by that rounding difference only, to the signal for a choice and to the next double above it for an abstention, so the `DeciderAnswer` checks agree with the decision.
  The spec's Calibration section now says this.
- The null-threshold branch that held: the `DeciderAnswer` constructor accepts a `belowThreshold` abstention whose threshold is above 1, so a null-threshold session reports the threshold 2 and always abstains.
- `EdgeOneDecisionCalibration` takes a `QuestionCalibration` and the model hash, or reads both from a `CalibrationProfile` with `fromProfile`.
  Its temperature rescales the engine's probabilities with `calibrateProbabilities`, as `HybridRouter` does, and the answer carries the rescaled probabilities and their confidence.
- `createDecider` refuses it with `ArgumentError`, and keeps the model open, for another model hash, an entry fitted for another question type, and a Noul question, which cannot abstain under the SPI.
- Every answer now reports the top-probability signal, including `fromModel` and Noul answers, as `OptionScoringDecider` does; only a fitted Choice answer reports a threshold.
  The Task 4 tests that expected no signal changed accordingly.
- Files outside the list also changed: `lib/src/session.dart` applies the rule, `lib/src/provider.dart` passes the verified hash to the session, `lib/edge_one_flutter_edge_ai.dart` exports the calibration, the shared test fakes moved from `test/session_test.dart` to `test/fixtures.dart`, and the package `README.md` describes the calibration.

## Task 6: real-model check on macOS

Files: `test/real_model_test.dart`, package `README.md`.

- [x] Write a test that skips unless `EDGE_ONE_MODEL_PATH` points at a file matching the manifest; it registers the provider, installs the file with `FlutterEdgeAi.installDecisionModel()`, runs one Choice and one Noul `choose`, and compares the probabilities with `LocalEngine.evaluate` on the same request (exact match expected).
- [x] In the same test, two Choice deciders that differ only in `question` return different probabilities for the same input, which shows the question reaches the model.
- [x] Run it locally only while no other build or emulator runs; the model file is 529,296,864 bytes, and downloading it is a separate, explicit decision.
- [x] Document the run command and the skip condition in the package README.

Correction (2026-12-14), from execution:

- flutter_tester has no `shared_preferences` or `path_provider` plugin, and `FlutterEdgeAi.initialize` and the install storage use both, so the test sets `SharedPreferences.setMockInitialValues({})` and a `PathProviderPlatform` that keeps the storage in a temporary directory.
  The package therefore has `shared_preferences`, `path_provider_platform_interface` and `plugin_platform_interface` as dev dependencies; all three were already in `pubspec.lock` as transitive packages, and `flutter pub get` changed no line of it.
- The test installs the file with `fromFile`, which reads it in place, so the 529,296,864-byte file is not copied; `fromFile` names the installation after the file, so the skip condition also requires the pinned file name, and the provider then checks the SHA-256.
- The test reads the manifest from `edge_one_flutter/assets/model_manifest.json` with its compiled-in digest, as `test/provider_test.dart` does, because the skip decision must be synchronous.
- The flutter_edge_ai answers are collected first and `FlutterEdgeAi.dispose()` closes the model before `LocalEngine` opens the same file, so only one engine is open at a time.
- Result of the one local run on macOS (12 cores, load average 6.6 at the start, no other build or emulator): passed in 17 seconds, with exact equality for both Choice and Noul.
  For the state "I ordered a jacket three weeks ago and the tracking page has not changed since it left the warehouse.", the Choice question "What does the customer want?" gave refund 0.024581544708617186, status 0.9675733639192513 and cancel 0.007845091372131425; "How does the customer feel?" gave refund 0.04194821895827947, status 0.948144481743469 and cancel 0.00990729929825153; the Noul question "Is the parcel late?" gave yes 0.5692143201779991.
- No defect in Tasks 1 to 5 appeared, so their behavior did not change.

## Task 7: CI and upstream drift

Files: `.github/workflows/ci.yml`, a new scheduled workflow under `.github/workflows/`.

- [x] Add the package's tests and analysis to the "System One schema and generated types" job, next to its "Test blocking native FFI lifecycle and bundled bindings" step, which already builds the native core with `tools/test_ffi_lifecycle.sh`.
- [x] Add a weekly scheduled workflow that copies the workspace, overrides `flutter_edge_ai` to the newest published version, and runs the package tests; a failure is the signal to review the SPI before widening the range.
- [x] Open the PR, let the hosted review and CI run, and record the first scheduled-run result once it exists.

Correction (2026-12-14), from execution:

- The new CI step runs `dart format`, `flutter analyze` and `flutter test` for the package; the job's earlier "Resolve and analyze Dart workspace" step does not change.
- The scheduled workflow is `.github/workflows/flutter-edge-ai-drift.yml`; it runs every Monday at 04:17 UTC and has a `workflow_dispatch` trigger, so it can run before the first schedule.
- The work is in `tools/check_flutter_edge_ai_drift.sh`: it copies the tracked files into an empty scratch directory, reads the newest version from the pub.dev API (or from `FLUTTER_EDGE_AI_VERSION`), appends a `dependency_overrides` entry to the copy's root `pubspec.yaml`, runs `flutter pub get`, checks the resolved version, and runs `flutter test` in the package.
  The checkout is not changed, and the lockfile of the copy is not enforced, because the override changes it.
  A scratch directory given as the argument must be empty, also when it is a symlink, and is kept; one the script makes with `mktemp -d` is removed on exit.
- One local run on macOS resolved `flutter_edge_ai` 2.9.1, the newest published version on 2026-12-14, and all package tests passed.
- The PR and the hosted review happen in this run; the first scheduled-run result can exist only after the merge, so it is recorded then and the third checkbox stays open.
- Files outside the list also changed: `tools/check_flutter_edge_ai_drift.sh` holds the drift check, and the package `README.md` describes the weekly workflow and what a failure means.

Correction (2026-12-14), after the merge:

- The PR was #79, merged as 6f56801.
- The first run of the drift workflow was started by hand through `workflow_dispatch` on 6f56801, before the first schedule ([run 49177437655](https://github.com/AndrewDongminYoo/edge_one/actions/runs/49177437655)).
  It resolved `flutter_edge_ai` 2.9.1, and 53 package tests passed with 1 skipped (the real-model test); the run succeeded in under 3 minutes.
- The scheduled runs that follow use the same workflow and job, so this plan does not record them; a failed run is the signal described in Task 7.

## Follow-up outside this plan

- Propose an optional Score `legend` on `DecisionModel.createDecider` and `DecisionSessionRequest` upstream, then add Score once it exists.
- Android support waits for issue #14; publishing waits for the `edge_one_flutter` source packaging decision (issue #21).

Correction (2026-12-15), Score follow-up:

- The proposal was DenisovAV/flutter_edge_ai#1016. Upstream chose levels as `options` over a new `legend` parameter, and added `DecisionModelDescription.maxLevels` at this repository's request, because the pinned model bounds Choice options at 26 and Score levels at 10.
- Core 2.9.3 (DenisovAV/flutter_edge_ai#1019) shipped both, together with optional `no`/`yes` texts for Noul and a rule that a provider refuses option `examples` it cannot use.
- The provider now lists Score with `maxLevels: 10`, sends Noul texts and text examples to the model, and raises its lower bound to 2.9.3; the spec's Score and Options sections describe the mapping.
- The real-model test now also runs a Noul question with `no`/`yes` texts and a three-level Score question. One local run on macOS passed with exact equality to `LocalEngine.evaluate` for both, and the Choice and Noul probabilities without texts were identical to the Task 6 run, so a request without texts or examples renders as before.
