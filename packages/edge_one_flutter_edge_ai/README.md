# flutter_edge_ai decision model provider

This package implements the experimental `DecisionModelProvider` SPI of `flutter_edge_ai` with the pinned verdict model of `edge_one_flutter`, for Choice and Noul questions.
`EdgeOneDecisionModelProvider` claims only the file that the bundled manifest pins, and `createModel` checks the installed file's size and SHA-256 before it opens a `LocalEngine`.
Each decider sends one single-question System One request per `choose`: the text input becomes `state`, and the question, followed by a blank line and the SPI `instructions` when present, becomes the question's `instructions`.
Native status 499 becomes `DeciderCancelledException`, 409 `EdgeOneEngineBusyException`, 422 with the token-budget reason `DeciderInputTooLongException`, and any other 422 `ArgumentError`.
Only `DecisionCalibration.fromModel()` is accepted until threshold calibration exists; answers never abstain yet.
The design is in `docs/specs/2026-12-13-flutter-edge-ai-decision-provider.md`.

The `flutter_edge_ai` constraint is `>=2.9.0 <2.10.0` because the SPI is `@experimental` and can change in a minor release.
The package is workspace-only, as declared by `publish_to: none`.

## Verification

From the repository root, run:

```sh
flutter pub get --enforce-lockfile
flutter analyze packages/edge_one_flutter_edge_ai
dart format --output=none --set-exit-if-changed packages/edge_one_flutter_edge_ai
```

The package tests build the `edge_one_flutter` native asset, which needs CMake 3.24 or later; run `flutter test` from `packages/edge_one_flutter_edge_ai`.
