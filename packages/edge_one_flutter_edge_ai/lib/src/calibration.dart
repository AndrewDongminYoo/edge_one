// ignore_for_file: experimental_member_use

import 'dart:typed_data';

import 'package:edge_one_flutter/edge_one_flutter.dart';
import 'package:flutter_edge_ai/engine.dart';

/// One question key's entry of an offline `thresholds.json`
/// ([CalibrationProfile]), bound to the model it was fitted on.
///
/// A session with this calibration scales the engine's probabilities with
/// [question]'s temperature and abstains with `AbstainReason.belowThreshold`
/// when their calibrated confidence is below [question]'s threshold, the same
/// gate that `QuestionCalibration.accepts` applies. A null threshold abstains
/// on every answer. Only Choice questions take it: a Noul answer never
/// abstains, so a Noul session refuses it.
///
/// `DecisionModel.createDecider` throws [ArgumentError] when [modelSha256] is
/// not the SHA-256 of the opened model, or when [question] was fitted for
/// another question type.
final class EdgeOneDecisionCalibration extends DecisionCalibration {
  EdgeOneDecisionCalibration({
    required this.question,
    required this.modelSha256,
  });

  /// The entry of [profile] for the question [key]. Throws [ArgumentError]
  /// when [profile] has no such entry.
  factory EdgeOneDecisionCalibration.fromProfile(
    CalibrationProfile profile,
    String key,
  ) => EdgeOneDecisionCalibration(
    question:
        profile.questions[key] ??
        (throw ArgumentError.value(key, 'key', 'is not in the profile')),
    modelSha256: profile.modelSha256,
  );

  /// The fitted temperature and threshold of one question.
  final QuestionCalibration question;

  /// The SHA-256 of the model file the profile was fitted on.
  final String modelSha256;

  @override
  String toString() =>
      'EdgeOneDecisionCalibration(${question.type}, '
      'temperature: ${question.temperature}, '
      'threshold: ${question.threshold})';
}

/// The threshold that a null `QuestionCalibration.threshold` reports: above
/// every probability, so the `topProbability` signal is always below it and
/// every answer abstains.
const nullThresholdTopProbability = 2.0;

/// The `AbstainSignalKind.topProbability` threshold over [candidates] options
/// that makes the same decision as [threshold] on the normalized confidence
/// `(K · pmax − 1) / (K − 1)`, which `thresholds.json` is fitted on.
///
/// For a fixed K the confidence rises with pmax, so `confidence >= threshold`
/// holds exactly when `pmax >= (threshold · (K − 1) + 1) / K`. With one
/// candidate the threshold is 1, which its probability of 1 reaches, as
/// `distributionConfidence` gives a one-option distribution confidence 1.
double topProbabilityThreshold(double? threshold, int candidates) =>
    threshold == null
    ? nullThresholdTopProbability
    : (threshold * (candidates - 1) + 1) / candidates;

/// The [threshold] to report next to the `topProbability` signal [top] for a
/// decision that `QuestionCalibration.accepts` made on the confidence.
///
/// [topProbabilityThreshold] and `distributionConfidence` round differently,
/// so at the exact boundary [top] can fall on the other side of [threshold]
/// than the decision. Then the reported threshold moves only as far as that
/// rounding difference: to [top] when the answer chooses, and to the next
/// double above [top] when it abstains. `DeciderAnswer` requires
/// `signal >= threshold` for a choice and `signal < threshold` for an
/// abstention, so the answer it builds always reports the decision that
/// `accepts` made.
double agreeingThreshold(
  double threshold,
  double top, {
  required bool abstains,
}) {
  if (abstains) return top < threshold ? threshold : _nextAbove(top);
  return top >= threshold ? threshold : top;
}

/// The next double above [value], which is positive and finite: a top
/// probability.
double _nextAbove(double value) {
  final bits = ByteData(8)..setFloat64(0, value);
  return (bits..setInt64(0, bits.getInt64(0) + 1)).getFloat64(0);
}
