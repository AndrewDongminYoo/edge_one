# flutter_edge_ai decision model provider

This package implements the experimental `DecisionModelProvider` SPI of `flutter_edge_ai` with the pinned verdict model of `edge_one_flutter`, for Choice, Noul and Score questions.
`EdgeOneDecisionModelProvider` claims only the file that the bundled manifest pins, and `createModel` checks the installed file's size and SHA-256 before it opens a `LocalEngine`.
Each decider sends one single-question System One request per `choose`: the text input becomes `state`, and the question, followed by a blank line and the SPI `instructions` when present, becomes the question's `instructions`.
Native status 499 becomes `DeciderCancelledException`, 409 `EdgeOneEngineBusyException`, 422 with the token-budget reason `DeciderInputTooLongException`, and any other 422 `ArgumentError`.
`DecisionCalibration.fromModel()` keeps the engine's probabilities and never abstains.
`EdgeOneDecisionCalibration` carries one question's `thresholds.json` entry with the model hash; a Choice decider created with it rescales the probabilities with the fitted temperature and abstains with `AbstainReason.belowThreshold` when `QuestionCalibration.accepts` would reject the calibrated confidence, including always for a null threshold.
Every answer reports its highest probability as the `topProbability` abstain signal, and a fitted threshold is reported as the equivalent top probability.
`createDecider` refuses that calibration with `ArgumentError` for another model hash, another question type, or a Noul or Score question.
A Score question passes its levels as options `"0"` … `"K − 1"` with their texts, at most 10; the answer's `legend` is those texts, and a Score question without levels is refused with `ArgumentError`.
A Noul question's `no` and `yes` texts, when given, reach the model as its `false` and `true` criteria.
Text `examples` of an option or a level are sent after its description as `(examples: a; b)`; any other example is refused with `ArgumentError`.
The model was neither trained nor calibrated with examples, so `createDecider` refuses an `EdgeOneDecisionCalibration` for options that have them.
The design is in `docs/specs/2026-12-13-flutter-edge-ai-decision-provider.md`.

The `flutter_edge_ai` constraint is `>=2.9.3 <2.10.0`: 2.9.3 is the first release whose decision models take a Score's levels, and the SPI is `@experimental` and can change in a minor release.
The weekly workflow `.github/workflows/flutter-edge-ai-drift.yml` runs `tools/check_flutter_edge_ai_drift.sh`, which runs the package tests in a scratch copy of the workspace with `flutter_edge_ai` overridden to the newest published version; a failure is the signal to review the SPI before widening the constraint.
The package is workspace-only, as declared by `publish_to: none`.

## Verification

From the repository root, run:

```sh
flutter pub get --enforce-lockfile
flutter analyze packages/edge_one_flutter_edge_ai
dart format --output=none --set-exit-if-changed packages/edge_one_flutter_edge_ai
```

The package tests build the `edge_one_flutter` native asset, which needs CMake 3.24 or later; run `flutter test` from `packages/edge_one_flutter_edge_ai`.

## Real-model check

`test/real_model_test.dart` installs the pinned model through `FlutterEdgeAi.installDecisionModel()`, runs one Choice and one Noul `choose`, and expects the same probabilities as `LocalEngine.evaluate` on the same requests.
It also checks that two Choice deciders that differ only in `question` give different probabilities.
It skips unless `EDGE_ONE_MODEL_PATH` names a file called `Jev-Style-0.8B-Decision-v3-Q4_K_M.gguf` with the pinned size; the provider then checks its SHA-256.
The model file is 529,296,864 bytes, and the test does not download it.
Run it on macOS only while no other build or emulator runs, from `packages/edge_one_flutter_edge_ai`:

```sh
EDGE_ONE_MODEL_PATH=/path/to/Jev-Style-0.8B-Decision-v3-Q4_K_M.gguf flutter test test/real_model_test.dart
```
