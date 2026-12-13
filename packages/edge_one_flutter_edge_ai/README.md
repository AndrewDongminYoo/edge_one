# flutter_edge_ai decision model provider

This package will implement the experimental `DecisionModelProvider` SPI of `flutter_edge_ai` with the pinned verdict model of `edge_one_flutter`, for Choice and Noul questions.
It is a scaffold: it declares the dependencies and contains no provider yet.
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
