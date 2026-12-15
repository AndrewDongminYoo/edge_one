# flutter_edge_ai decision model provider

A new workspace package, `edge_one_flutter_edge_ai`, implements the experimental `DecisionModelProvider` SPI of [`flutter_edge_ai`](https://pub.dev/packages/flutter_edge_ai) 2.9.0 on top of `edge_one_flutter`.
It lets a `flutter_edge_ai` app answer Choice and Noul questions that are defined at request time, with edge_one's pinned general verdict model, through the package's own `Decider` API.
It adds no remote call: escalation stays in `HybridRouter` (see [question-level hybrid routing](2026-10-04-m2-hybrid-routing.md)).

## Why

`flutter_edge_ai` already ships two decider kinds (read from the 2.9.0 archive, `skills/flutter-edge-ai-decisions/SKILL.md`, on 2026-12-13):

- An embedding decider answers Choice only, needs 5–30 example requests per option, and returns probabilities only after `fromLabelled` calibration.
- A language-model decider needs a `.litertlm` file that LiteTune trained on one decision; the question and options at call time must equal the trained ones.

Neither answers a question that the app defines at request time with one general model.
That is what edge_one's verdict scoring does (BLUEPRINT.md § 온디바이스 추론 원리, method A).
The SPI accepts the question, options, question type and instructions at `createDecider` time and opens one engine session per question, so a general model fits it without a trained file per decision.
The package documents the SPI but, at 2.9.0, says no package in its repository ships a provider.

## Goals and non-goals

Goals:

- `FlutterEdgeAi.initialize(decisionModels: [EdgeOneDecisionModelProvider()])` makes the pinned edge_one model installable and usable as a `flutter_edge_ai` decision model.
- `createDecider` with `DeciderQuestionType.choice`, `noul` or `score` returns a `Decider` whose `choose` runs edge_one's native scorer and returns a valid `DeciderAnswer`.
- Answers carry probabilities, a confidence and a ranked list for Choice and Score, and P(yes) for Noul, computed the same way as `LocalEngine.evaluate`; a Choice session with a fitted calibration rescales them first (see [Calibration and abstention](#calibration-and-abstention)).

Non-goals:

- Remote escalation, masking, budgets or shadow mode inside the provider.
- Multi-question prefix sharing through the SPI (see [Limits](#limits)).
- Android, which `edge_one_flutter` does not build yet (issue #14).
- Publishing to pub.dev before the source packaging decision for `edge_one_flutter` (its README; issue #21).

## Package and dependency

The package lives at `packages/edge_one_flutter_edge_ai` in the existing Melos and pub workspace, next to `edge_one_flutter`.
It depends on `edge_one`, `edge_one_flutter` and `flutter_edge_ai`, and declares `publish_to: none` like the other workspace packages.
The name does not use the `flutter_edge_ai_` prefix, which the upstream publisher uses for its own engine packages.

The SPI is `@experimental` and may change in a minor release; 2.9.0 already carried breaking Decider changes.
The constraint is `flutter_edge_ai: '>=2.9.3 <2.10.0'` (2.9.3 is the first release whose decision models take a Score's levels; see [Score](#score)), and files that use the SPI add `// ignore_for_file: experimental_member_use`.
This extends the repository's rule for llama.cpp (exact pin, CI regression check before a bump) to a pub dependency.
A scheduled CI job resolves the newest `flutter_edge_ai` outside the range and runs the package tests, so an upstream break shows before a bump instead of after it.

## Model identity

The provider claims exactly one model: the file that the bundled `assets/model_manifest.json` of `edge_one_flutter` pins (`file`, `bytes`, `sha256`).

- `canHandle(spec)` is true only for a `DecisionModelSpec` whose single file has the manifest's `file` name.
  The provider exposes a helper that builds that spec from the manifest, with `source` and `expectedSize: bytes`, so apps do not retype the pin.
- `describe(spec)` returns question types `{choice, noul, score}`, backends `{cpu}`, `maxOptions: 26` (the local option cap in BLUEPRINT.md) and `maxLevels: 10` (the manifest's `limits.max_levels`), and `maxInputTokens` equal to the manifest's `limits.n_ctx`, which the renderer and scorer enforce as the token budget.
- `createModel(spec, files, config)` checks the installed file's size and SHA-256 against the manifest, with the same digest check that `ModelStore` uses, then builds `VerifiedModel(file, manifest)` (its constructor is public) and opens a `LocalEngine`.
  A size or hash mismatch throws `DeciderUnsupportedException` before the engine opens.

`flutter_edge_ai` downloads and stores the file.
`ModelStore` from `edge_one_flutter` is not used on this path, and the caller-side lease rule of `LocalEngine` (backing bytes immutable until the last `dispose`) still applies to the file that `flutter_edge_ai` installed.

## Session mapping

`openSession(DecisionSessionRequest)` keeps the question, options, question type and instructions.
Each `answer(DeciderRequest)` builds one `SystemOneRequest`:

| SPI value                              | System One field                                  |
| -------------------------------------- | ------------------------------------------------- |
| `DeciderRequest.input` (text only)     | `state`                                           |
| `question` and optional `instructions` | the `instructions` of the single question key `q` |
| `DeciderOption.id`                     | the Choice option name                            |
| `DeciderOption.description`            | the option's criterion (null when absent)         |
| question type                          | `type`: `choice` or `noul`                        |

`ChoiceQuestion` and `NoulQuestion` have no question-text field (only `type`, `instructions` and `criteria`), and the renderer writes `Question [<type>]:` and then `instructions` on the same line, never the question key.
So the question must travel in `instructions`: it is the question alone when the SPI `instructions` is null, and otherwise the question, a blank line, and the SPI `instructions`.
The key `q` carries no meaning for the model.
A test sends two sessions that differ only in `question` and asserts that the rendered prompts differ.

An image or audio input throws `DeciderUnsupportedException`, because the verdict model reads text only.
A non-empty `DeciderInput.context` is already refused by core at 2.9.0, because decision-model deciders report `supportsContext: false`.
The session calls `LocalEngine.evaluate` and maps the answer:

- Choice: `probabilities` from the answer distribution, `ranked` sorted by probability with `ScoreKind.probability`, `confidence` from the same normalized maximum that BLUEPRINT.md defines, and `choice` the top option unless the abstain rule applies.
- Noul: `questionType: noul`, `probabilities` over exactly `no` and `yes` (1 − P(yes) and P(yes)), and `choice` the more probable of the two; `DeciderAnswer.noul` then reads P(yes). Noul never abstains, as the `DeciderAnswer` contract requires.
- Native statuses map to SPI exceptions: 499 to `DeciderCancelledException`, 409 to a typed busy error (`LocalEngine` refuses competing evaluations), and 422 as below.
- Core returns 422 both for an invalid request and for a rendered input over the token budget (`renderer.cpp`, `scorer.cpp`), but the SPI needs `DeciderInputTooLongException` for the second case only.
  The provider must not tell them apart by the error message.
  Instead, `edge_one_core` adds a stable machine-readable reason for the budget case to its error result, keeping status 422 and the five-function ABI unchanged; the provider maps that reason to `DeciderInputTooLongException` and every other 422 to `ArgumentError`.

`DeciderAnswer` validates itself (exactly one of `choice` and `abstainReason`, probabilities that sum to 1 within 1e-6, sorted `ranked`).
The mapping is tested against that constructor for every case, not only against edge_one's own types.

## Calibration and abstention

`DecisionCalibration.fromModel()` uses the temperature from the pinned readout manifest and never abstains.
An `EdgeOneDecisionCalibration` subtype carries one question key's `CalibrationProfile` entry (temperature and threshold) from `thresholds.json`, with the model hash.
On a hash mismatch, `createDecider` throws `ArgumentError`; this is stricter than `HybridRouter`, which falls back, because a decider has no remote path to fall back to.
The session first rescales the engine's probabilities with the entry's temperature (`calibrateProbabilities`), and the answer's probabilities, ranking and confidence come from the rescaled distribution.
It repeats the steps that `edge-one-calibrate` used to compute the stored threshold, in the same order (sorted option ids, normalization at temperature 1, then the fitted temperature), so an observed confidence equal to the threshold passes it with the same double.
`HybridRouter` applies the same rescaling only to compute its gate confidence and leaves the answer's probabilities unchanged; the decider puts the rescaled distribution in the answer because `flutter_edge_ai`'s own `OptionScoringDecider` reports its temperature-scaled probabilities as the answer.
Without a fitted calibration the engine's probabilities pass through unchanged.
With a threshold, a Choice answer whose calibrated confidence is below it abstains with `AbstainReason.belowThreshold`; the probabilities and ranking stay in the answer.
The provenance carries the highest calibrated probability as the signal with `AbstainSignalKind.topProbability`, which `flutter_edge_ai` 2.9.0 defines as that probability, not as the normalized confidence.
The fitted threshold is on the normalized confidence `(K · pmax − 1) / (K − 1)`, which rises with pmax for a fixed K, so the provenance reports the equivalent threshold `(t · (K − 1) + 1) / K` on the top probability.
The session decides with `QuestionCalibration.accepts` on the calibrated confidence; where rounding puts the top probability on the other side of that threshold, the reported threshold moves by the rounding difference only, so the `DeciderAnswer` checks agree with the decision.
An answer at or above the threshold chooses and carries the same signal, as the `DeciderAnswer` contract requires.
Every answer, including one with `DecisionCalibration.fromModel()` and a Noul answer, reports the signal; only a fitted Choice answer reports a threshold.
A `thresholds.json` entry with `threshold: null` means reject every answer, including confidence 1 (`QuestionCalibration.accepts`), so a Choice session with that calibration always abstains with `AbstainReason.belowThreshold`.
Its provenance reports the threshold 2, above every probability; a test asserts that the `DeciderAnswer` constructor accepts that encoding, which it does at 2.9.0.
A Noul answer never abstains, so `createDecider` refuses an `EdgeOneDecisionCalibration` for a Noul question with `ArgumentError` instead of dropping its threshold; so does an entry fitted for another question type.
Any other `DecisionCalibration` subtype is refused with `ArgumentError`, as the SPI requires.

## Score

At 2.9.0, `DecisionModel.createDecider` and `DecisionSessionRequest` carried no level count or legend, so the first version did not list Score.
A LiteTune model reads its levels from the trained file, but a general model needs them from the caller.
Upstream issue DenisovAV/flutter_edge_ai#1016 settled the shape, and core 2.9.3 (DenisovAV/flutter_edge_ai#1019) shipped it: a Score question passes its levels as `options` `"0"` … `"K − 1"`, lowest first, each with its text in `description`, bounded by `DecisionModelDescription.maxLevels`.

- The session sends the levels' texts as `ScoreQuestion.criteria`, in order.
- A Score request without options is refused with `ArgumentError`, because the model has no levels of its own.
- The answer's `legend` is the request's level texts by level id, never the engine's, because core compares it with the levels exactly.
  Its `probabilities` and `confidence` come from the engine's `ScoreAnswer`, and `choice` is the most probable level.
- A Score answer never abstains, so `createDecider` refuses an `EdgeOneDecisionCalibration` for a Score question, as for Noul.

## Options: texts and examples

From 2.9.3 a Noul question may pass `no` and `yes`, each optionally with a description; the session sends those texts as `NoulQuestion.criteria` under `false` and `true`, and sends no criteria when neither has one.
An option or a level with text `examples` is sent as its description followed by `(examples: a; b)`, or `examples: a; b` without a description, because the renderer escapes control characters and an option text cannot hold a line break.
An example that is not text only, or is empty, is refused with `ArgumentError`, because the model reads text.
Without examples the text is exactly the description, so such a request renders as before and the real-model parity and the fitted thresholds still hold; the model was not trained or calibrated with examples, so `createDecider` refuses an `EdgeOneDecisionCalibration` for options that have them.

## Limits

- One question per session: `Decider.chooseAll` over several deciders prefills the same `state` once per decider, so edge_one's exact prefix sharing is not used on this path.
  Apps that need several questions over one state should call `DecisionClient` with one `SystemOneRequest`.
- CPU only, as `edge_one_flutter` is today; macOS and Linux build natively, and iOS has cross-target flags without runtime evidence (issue #11).
- `LocalEngine` runs one evaluation at a time; concurrent `choose` calls on one model get the busy error instead of a queue.

## Verification

1. Package tests with a fake `SystemOneBackend` behind the session: every Choice and Noul mapping row, the question carried in `instructions`, abstention with a threshold, with a null threshold and without calibration, hash mismatch, refused calibration subtype, image input, and each native status, all asserting a valid `DeciderAnswer`.
   A core test covers the new token-budget reason, and the existing native tests still pass.
2. `describe` and `canHandle` tests: the pinned file name is claimed, any other name is not, and every question type is listed with `maxLevels`.
3. A macOS integration test, gated on the pinned model file being present, that installs it through `flutter_edge_ai`, runs Choice, Noul (with and without `no`/`yes` texts) and Score `choose` calls, and compares the probabilities with `LocalEngine.evaluate` on the same request (exact match expected, same engine and settings, with `DecisionCalibration.fromModel()` so no fitted temperature rescales the answer).
4. The scheduled upstream-drift CI job from [Package and dependency](#package-and-dependency).
5. `dart format`, `flutter analyze` and the existing workspace gates pass.

## Open decisions

Each has a default that this spec uses; changing one changes the sections named.

- Package location: in this workspace (default, from the repository's own layout) or a separate repository; affects Package and dependency.
- Hash mismatch: throw (default) or fall back to the manifest temperature with no threshold; affects Calibration and abstention.
- Score: settled upstream as levels in `options` (core 2.9.3) instead of a `legend` field or levels encoded into `instructions`; affects Score.
