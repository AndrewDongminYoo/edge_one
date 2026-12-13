// ignore_for_file: experimental_member_use, invalid_use_of_internal_member

import 'dart:io';

import 'package:edge_one_flutter/edge_one_flutter.dart';
import 'package:edge_one_flutter_edge_ai/edge_one_flutter_edge_ai.dart';
import 'package:edge_one_flutter_edge_ai/src/calibration.dart'
    show topProbabilityThreshold;
import 'package:flutter_edge_ai/engine.dart';
import 'package:test/test.dart';

import 'fixtures.dart';

void main() {
  late Directory temp;
  late ModelManifest manifest;
  late RecordingEngine engine;
  late DecisionModel model;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('edge_one_calibration_test');
    final file = File('${temp.path}/$modelName');
    await file.writeAsBytes(modelBytes);
    manifest = fixtureManifest();
    engine = RecordingEngine((_) => choiceAnswer({'a': 0.3, 'b': 0.7}, 0.4));
    model =
        await EdgeOneDecisionModelProvider(
          manifest,
          openEngine: (_) async => engine,
        ).createModel(
          edgeOneDecisionModelSpec(manifest),
          installation(modelName, file.path),
          runtimeConfig,
        );
  });

  tearDown(() async {
    await model.close();
    await temp.delete(recursive: true);
  });

  DeciderInput text(String value) => DeciderInput(EmbeddingInput.text(value));

  /// The calibrated distribution over [p] as `edge-one-calibrate` computes
  /// it: option ids sorted, normalized at temperature 1, then scaled with
  /// [temperature].
  Map<String, double> offlineScaled(Map<String, num> p, double temperature) {
    final ids = p.keys.toList()..sort();
    final scaled = calibrateProbabilities(
      calibrateProbabilities([for (final id in ids) p[id]!], 1),
      temperature,
    );
    return {for (var i = 0; i < ids.length; i++) ids[i]: scaled[i]};
  }

  final twoOptions = [DeciderOption('a'), DeciderOption('b')];

  EdgeOneDecisionCalibration fitted({
    double temperature = 1,
    required double? threshold,
    String type = 'choice',
    String? modelSha256,
  }) => EdgeOneDecisionCalibration(
    question: QuestionCalibration(
      type: type,
      temperature: temperature,
      threshold: threshold,
    ),
    modelSha256: modelSha256 ?? manifest.sha256,
  );

  Future<DeciderAnswer> chooseWith(
    DecisionCalibration calibration, {
    List<DeciderOption>? options,
  }) async {
    final decider = await model.createDecider(
      question: 'Which?',
      options: options ?? twoOptions,
      calibration: calibration,
    );
    return decider.choose(text('input'));
  }

  group('fromModel', () {
    test(
      'keeps the engine probabilities, which carry the manifest temperature, '
      'and never abstains',
      () async {
        // Close to uniform: any threshold above 0 would abstain here.
        engine.reply = (_) => choiceAnswer({'a': 0.49, 'b': 0.51}, 0.02);
        final answer = await chooseWith(const DecisionCalibration.fromModel());

        expect(answer.choice, 'b');
        expect(answer.abstainReason, isNull);
        expect(answer.probabilities, {'a': 0.49, 'b': 0.51});
        expect(answer.confidence, 0.02);
        expect(answer.provenance.threshold, isNull);
        expect(answer.provenance.abstainSignal, 0.51);
        expect(
          answer.provenance.abstainSignalKind,
          AbstainSignalKind.topProbability,
        );
      },
    );
  });

  group('threshold', () {
    test('abstains below it with the top probability as the signal', () async {
      // Confidence (2 * 0.7 - 1) / 1 = 0.4, below 0.5.
      final answer = await chooseWith(fitted(threshold: 0.5));

      expect(answer.choice, isNull);
      expect(answer.abstainReason, AbstainReason.belowThreshold);
      expect(answer.confidence, closeTo(0.4, 1e-12));
      expect(answer.probabilities!['b'], closeTo(0.7, 1e-12));
      expect([for (final r in answer.ranked) r.id], ['b', 'a']);
      final provenance = answer.provenance;
      expect(provenance.abstainSignalKind, AbstainSignalKind.topProbability);
      expect(provenance.abstainSignal, answer.probabilities!['b']);
      // (0.5 * (2 - 1) + 1) / 2: the top probability at confidence 0.5.
      expect(provenance.threshold, 0.75);
      expect(provenance.calibration, 'supplied');
    });

    test('chooses at or above it and carries the same signal', () async {
      engine.reply = (_) => choiceAnswer({'a': 0.2, 'b': 0.8}, 0.6);
      final answer = await chooseWith(fitted(threshold: 0.5));

      expect(answer.choice, 'b');
      expect(answer.abstainReason, isNull);
      expect(answer.provenance.threshold, 0.75);
      expect(answer.provenance.abstainSignal, closeTo(0.8, 1e-12));
      expect(
        answer.provenance.abstainSignalKind,
        AbstainSignalKind.topProbability,
      );
    });

    test('decides as QuestionCalibration.accepts on the confidence', () async {
      final options = [
        DeciderOption('a'),
        DeciderOption('b'),
        DeciderOption('c'),
      ];
      const distributions = <Map<String, num>>[
        {'a': 0.6, 'b': 0.3, 'c': 0.1},
        {'a': 0.34, 'b': 0.33, 'c': 0.33},
        {'a': 0.05, 'b': 0.05, 'c': 0.9},
        {'a': 0.45, 'b': 0.45, 'c': 0.1},
      ];
      for (final temperature in [0.5, 1.0, 2.0]) {
        for (final threshold in [0.0, 0.1, 0.37, 0.8, 1.0]) {
          final calibration = fitted(
            temperature: temperature,
            threshold: threshold,
          );
          for (final p in distributions) {
            engine.reply = (_) => choiceAnswer(p, 0);
            final answer = await chooseWith(calibration, options: options);
            final accepts = calibration.question.accepts(
              distributionConfidence(offlineScaled(p, temperature).values),
            );

            expect(
              answer.choice != null,
              accepts,
              reason: 'p $p, T $temperature, threshold $threshold',
            );
          }
        }
      }
    });

    test('follows QuestionCalibration.accepts where the top-probability '
        'threshold rounds the other way', () async {
      // At T = 1 each pair has confidence t in exact arithmetic. In
      // doubles, (0.6, 0.4) has confidence below 0.2 although its top
      // probability reaches (0.2 + 1) / 2, and (0.75, 0.25) has confidence
      // 0.5 although its rescaled top probability is below (0.5 + 1) / 2.
      const cases = <(Map<String, num>, double)>[
        ({'a': 0.6, 'b': 0.4}, 0.2),
        ({'a': 0.75, 'b': 0.25}, 0.5),
      ];
      for (final (p, threshold) in cases) {
        engine.reply = (_) => choiceAnswer(p, 0);
        final calibration = fitted(threshold: threshold);
        final answer = await chooseWith(calibration);
        final scaled = offlineScaled(p, 1).values.toList();
        final accepts = calibration.question.accepts(
          distributionConfidence(scaled),
        );
        final provenance = answer.provenance;

        expect(
          scaled[0] >= topProbabilityThreshold(threshold, 2),
          !accepts,
          reason: 'the case $p must sit on the rounding boundary',
        );
        expect(answer.choice != null, accepts, reason: 'p $p');
        expect(provenance.abstainSignal, scaled[0]);
        expect(
          provenance.threshold,
          closeTo(topProbabilityThreshold(threshold, 2), 1e-15),
        );
      }
    });

    test('accepts a confidence equal to the threshold that the offline '
        'calibrator observed, whatever the option order', () async {
      // Summed in the listed order c, b, a, this distribution has a
      // confidence below the one that the calibrator computes over the
      // sorted ids a, b, c and stores as the threshold.
      const p = <String, num>{'a': 0.1, 'b': 0.3, 'c': 0.6};
      final threshold = distributionConfidence(offlineScaled(p, 1).values);
      final listed = calibrateProbabilities(
        calibrateProbabilities([p['c']!, p['b']!, p['a']!], 1),
        1,
      );
      expect(
        distributionConfidence(listed),
        lessThan(threshold),
        reason: 'the listed order must round below the stored threshold',
      );
      engine.reply = (_) => choiceAnswer(p, 0);

      final answer = await chooseWith(
        fitted(threshold: threshold),
        options: [DeciderOption('c'), DeciderOption('b'), DeciderOption('a')],
      );

      expect(answer.choice, 'c');
      expect(answer.confidence, threshold);
      expect(answer.probabilities!.keys, ['c', 'b', 'a']);
    });

    test('rescales the probabilities with the fitted temperature', () async {
      engine.reply = (_) => choiceAnswer({'a': 0.2, 'b': 0.8}, 0.6);
      final answer = await chooseWith(fitted(temperature: 2, threshold: 0));

      // softmax(log(p) / 2) of (0.2, 0.8) is (1/3, 2/3).
      expect(answer.probabilities!['a'], closeTo(1 / 3, 1e-12));
      expect(answer.probabilities!['b'], closeTo(2 / 3, 1e-12));
      expect(answer.confidence, closeTo(1 / 3, 1e-12));
      expect(answer.provenance.abstainSignal, answer.probabilities!['b']);
      expect(answer.ranked.first.probability, answer.probabilities!['b']);
      expect(answer.choice, 'b');
    });

    test('a single option at threshold 1 is chosen', () async {
      engine.reply = (_) => choiceAnswer({'only': 1}, 1);
      final answer = await chooseWith(
        fitted(threshold: 1),
        options: [DeciderOption('only')],
      );

      expect(answer.choice, 'only');
      expect(answer.confidence, isNull);
      expect(answer.provenance.threshold, 1);
      expect(answer.provenance.abstainSignal, 1);
    });
  });

  group('null threshold', () {
    test('the DeciderAnswer constructor takes a threshold above 1', () {
      final answer = DeciderAnswer(
        choice: null,
        abstainReason: AbstainReason.belowThreshold,
        ranked: const [
          RankedOption(id: 'b', score: 1, probability: 1),
          RankedOption(id: 'a', score: 0, probability: 0),
        ],
        scoreKind: ScoreKind.probability,
        margin: 1,
        confidence: 1,
        probabilities: const {'a': 0, 'b': 1},
        provenance: const DeciderProvenance(
          method: DeciderMethod.crossEncoder,
          calibration: 'supplied',
          encodeTime: Duration.zero,
          scoreTime: Duration.zero,
          threshold: 2,
          abstainSignal: 1,
          abstainSignalKind: AbstainSignalKind.topProbability,
        ),
      );

      expect(answer.abstainReason, AbstainReason.belowThreshold);
    });

    test('abstains on every answer, even certainty', () async {
      engine.reply = (_) => choiceAnswer({'a': 0, 'b': 1}, 1);
      final answer = await chooseWith(fitted(threshold: null));

      expect(answer.choice, isNull);
      expect(answer.abstainReason, AbstainReason.belowThreshold);
      expect(answer.confidence, 1);
      expect(answer.provenance.abstainSignal, 1);
      expect(answer.provenance.threshold, greaterThan(1));
      expect([for (final r in answer.ranked) r.id], ['b', 'a']);
    });

    test('abstains on a single option', () async {
      engine.reply = (_) => choiceAnswer({'only': 1}, 1);
      final answer = await chooseWith(
        fitted(threshold: null),
        options: [DeciderOption('only')],
      );

      expect(answer.abstainReason, AbstainReason.belowThreshold);
    });
  });

  group('refused calibrations', () {
    Future<void> expectRefused(
      DecisionCalibration calibration, {
      DeciderQuestionType questionType = DeciderQuestionType.choice,
    }) async {
      await expectLater(
        model.createDecider(
          question: 'Which?',
          options: identical(questionType, DeciderQuestionType.choice)
              ? twoOptions
              : const [],
          questionType: questionType,
          calibration: calibration,
        ),
        throwsA(isA<ArgumentError>()),
      );
      expect(model.isClosed, isFalse);
      expect(engine.requests, isEmpty);
    }

    test(
      'a model-hash mismatch is refused and the model stays usable',
      () async {
        await expectRefused(fitted(threshold: 0.5, modelSha256: 'f' * 64));

        final answer = await chooseWith(const DecisionCalibration.fromModel());
        expect(answer.choice, 'b');
      },
    );

    test('a calibration fitted for another question type is refused', () async {
      await expectRefused(fitted(threshold: 0.5, type: 'noul'));
    });

    test('a Noul question refuses a fitted calibration', () async {
      await expectRefused(
        fitted(threshold: 0.5, type: 'noul'),
        questionType: DeciderQuestionType.noul,
      );
    });

    test('another calibration subtype is refused', () async {
      await expectRefused(const OtherCalibration());
    });
  });

  group('fromProfile', () {
    test('reads one question entry and the model hash', () {
      final profile = CalibrationProfile.fromJson({
        'version': 1,
        'model_sha256': manifest.sha256,
        'target_error': 0.05,
        'confidence': 'normalized_max_probability',
        'questions': {
          'intent': {'type': 'choice', 'temperature': 1.5, 'threshold': 0.4},
        },
      });
      final calibration = EdgeOneDecisionCalibration.fromProfile(
        profile,
        'intent',
      );

      expect(calibration.modelSha256, manifest.sha256);
      expect(calibration.question.temperature, 1.5);
      expect(calibration.question.threshold, 0.4);
      expect(
        () => EdgeOneDecisionCalibration.fromProfile(profile, 'missing'),
        throwsArgumentError,
      );
    });
  });
}
