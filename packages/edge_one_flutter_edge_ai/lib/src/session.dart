// ignore_for_file: experimental_member_use

import 'dart:async';
import 'dart:convert';

import 'package:edge_one_flutter/edge_one_flutter.dart';
import 'package:flutter_edge_ai/engine.dart';

import 'calibration.dart';
import 'provider.dart' show DecisionEngine;

/// The native engine was already evaluating another request (status 409).
///
/// `LocalEngine` runs one evaluation at a time and refuses a competing one
/// instead of queueing it. The model stays open; retry after the running
/// `choose` completes.
final class EdgeOneEngineBusyException extends DeciderException {
  const EdgeOneEngineBusyException([
    super.message =
        'The edge_one engine is evaluating another request; retry after it '
        'completes.',
  ]);
}

/// Which call holds a model's shared engine. Only the holder may cancel it,
/// and a call that arrives while another holds it is refused as busy before
/// it reaches the engine.
final class EngineLease {
  Object? _holder;
}

/// One evaluation that holds a model's lease.
final class _RunningCall {
  _RunningCall(this._lease, this._engine);

  final EngineLease _lease;
  final DecisionEngine _engine;
  final done = Completer<void>();

  /// Cancels the engine only while this call still holds the lease.
  Future<void> cancelIfHolding() async {
    if (identical(_lease._holder, this)) await _engine.cancel();
  }
}

/// The one listener a [CancelToken] gets, however many calls reuse it.
///
/// `CancelToken` cannot remove a listener, so a listener per call would pile
/// up on a long-lived token. Each token gets one watch instead, which holds
/// only the calls that are running and cancels those when the token fires.
final class _CancelWatch {
  _CancelWatch._(CancelToken token) {
    unawaited(
      token.whenCancelled
          .then(
            (_) => Future.wait([for (final c in calls) c.cancelIfHolding()]),
          )
          .catchError((Object _) => <void>[]),
    );
  }

  static final _watches = Expando<_CancelWatch>('edge_one cancel watch');

  static _CancelWatch of(CancelToken token) =>
      _watches[token] ??= _CancelWatch._(token);

  final calls = <_RunningCall>{};
}

/// One question over the pinned model: each [answer] sends a single-question
/// [SystemOneRequest] to the engine and maps its answer into a
/// [DeciderAnswer].
///
/// The session borrows the engine; the model disposes it.
final class EdgeOneDecisionSession implements DecisionSession {
  /// Throws [ArgumentError] for a calibration other than
  /// [DecisionCalibration.fromModel] and a Choice
  /// [EdgeOneDecisionCalibration] fitted on [modelSha256], for a Score
  /// question without levels, and for an option example that is not text;
  /// [DeciderUnsupportedException] for a question type other than Choice,
  /// Noul or Score.
  factory EdgeOneDecisionSession(
    DecisionSessionRequest request, {
    required DecisionEngine engine,
    required EngineLease lease,
    required String model,
    required String modelSha256,
    required int maxInputTokens,
  }) {
    final QuestionCalibration? calibration;
    switch (request.calibration) {
      case ModelDecisionCalibration():
        calibration = null;
      case EdgeOneDecisionCalibration(:final question, modelSha256: final hash):
        if (hash != modelSha256) {
          throw ArgumentError.value(
            request.calibration,
            'calibration',
            'was fitted on the model $hash, not on $modelSha256',
          );
        }
        if (!identical(request.questionType, DeciderQuestionType.choice)) {
          throw ArgumentError.value(
            request.calibration,
            'calibration',
            'applies to choice questions only: a '
                '${request.questionType.name} answer never abstains',
          );
        }
        if (question.type != DeciderQuestionType.choice.name) {
          throw ArgumentError.value(
            request.calibration,
            'calibration',
            'was fitted for a ${question.type} question, not a choice one',
          );
        }
        // Examples change what the model reads, and the threshold was
        // fitted without them.
        if (request.options.any((option) => option.examples.isNotEmpty)) {
          throw ArgumentError.value(
            request.calibration,
            'calibration',
            'was fitted without option examples, so it does not cover a '
                'question whose options have them',
          );
        }
        calibration = question;
      default:
        throw ArgumentError.value(
          request.calibration,
          'calibration',
          'edge_one supports only DecisionCalibration.fromModel() and '
              'EdgeOneDecisionCalibration',
        );
    }
    final instructions = switch (request.instructions) {
      null || '' => request.question,
      final extra => '${request.question}\n\n$extra',
    };
    final SystemOneQuestion question;
    Map<String, String>? legend;
    if (identical(request.questionType, DeciderQuestionType.choice)) {
      question = ChoiceQuestion(
        instructions: instructions,
        criteria: {
          for (final option in request.options) option.id: _criterion(option),
        },
      );
    } else if (identical(request.questionType, DeciderQuestionType.noul)) {
      // Core has checked that the options are empty or `no` and `yes`, in
      // that order; the model names them `false` and `true`.
      final criteria = request.options.isEmpty
          ? null
          : {
              'false': _criterion(request.options[0]),
              'true': _criterion(request.options[1]),
            };
      question = NoulQuestion(
        instructions: instructions,
        criteria: criteria == null || criteria.values.every((c) => c == null)
            ? null
            : criteria,
      );
    } else if (identical(request.questionType, DeciderQuestionType.score)) {
      // Core has checked that the options are empty or the levels "0" …
      // "K − 1", each with its text, and at most `maxLevels` of them.
      if (request.options.isEmpty) {
        throw ArgumentError.value(
          request.options,
          'options',
          'edge_one has no levels of its own: a score question needs its '
              'levels as options',
        );
      }
      question = ScoreQuestion(
        instructions: instructions,
        // Every level has a description, so every criterion is text.
        criteria: [for (final option in request.options) _criterion(option)!],
      );
      // Core compares the answer's legend with the request's texts exactly,
      // so it comes from the options, never from the engine.
      legend = {
        for (final option in request.options) option.id: option.description!,
      };
    } else {
      throw DeciderUnsupportedException(
        'edge_one answers choice, noul and score questions, not '
        '${request.questionType.name}.',
      );
    }
    return EdgeOneDecisionSession._(
      engine,
      lease,
      model,
      maxInputTokens,
      [for (final option in request.options) option.id],
      question,
      calibration,
      legend,
    );
  }

  /// The text the model reads for [option]: its description, followed by
  /// its text examples when it has any. Without examples it is exactly the
  /// description, so such a request renders as it did before 2.9.3.
  ///
  /// Throws [ArgumentError] for an example that is not text only, or blank:
  /// the model reads text.
  static String? _criterion(DeciderOption option) {
    if (option.examples.isEmpty) return option.description;
    final examples = [
      for (final example in option.examples)
        if (example.text case final text?
            when text.trim().isNotEmpty &&
                example.images.isEmpty &&
                example.audio == null)
          text
        else
          throw ArgumentError.value(
            option.id,
            'options',
            'edge_one reads text examples only, and none blank',
          ),
    ];
    final listed = 'examples: ${examples.join('; ')}';
    return switch (option.description) {
      null => listed,
      final description => '$description ($listed)',
    };
  }

  EdgeOneDecisionSession._(
    this._engine,
    this._lease,
    this._model,
    this._maxInputTokens,
    this._optionIds,
    this._question,
    this._calibration,
    this._legend,
  );

  /// The key of the single question. It carries no meaning for the model:
  /// the renderer writes the type and the instructions, never the key.
  static const questionKey = 'q';

  /// The largest request JSON, in UTF-8 bytes, that the native core parses.
  /// It mirrors `max_bytes` in `parse_json` of `edge_one_core/src/request.cpp`,
  /// which refuses a longer request with a 422 that has no token-budget
  /// reason. A request this long is far longer than the model's window.
  static const maxRequestBytes = 4 * 1024 * 1024;

  final DecisionEngine _engine;
  final EngineLease _lease;
  final String _model;
  final int _maxInputTokens;
  final List<String> _optionIds;
  final SystemOneQuestion _question;

  /// The fitted temperature and threshold of a Choice session; null for
  /// [DecisionCalibration.fromModel], which never abstains.
  final QuestionCalibration? _calibration;

  /// A Score session's level texts by level id, from the request's options;
  /// null for Choice and Noul.
  final Map<String, String>? _legend;
  var _closed = false;

  /// This session's running call, so that [close] stops only this session's
  /// evaluation and waits for it.
  _RunningCall? _running;

  @override
  Future<DeciderAnswer> answer(
    DeciderRequest request, {
    CancelToken? cancelToken,
  }) async {
    if (_closed) throw StateError('The decision session is closed.');
    final input = request.input.input;
    final text = input.text;
    if (text == null || input.images.isNotEmpty || input.audio != null) {
      throw const DeciderUnsupportedException(
        'The edge_one verdict model reads text only.',
      );
    }
    if (cancelToken?.isCancelled ?? false) {
      throw const DeciderCancelledException();
    }
    final engineRequest = SystemOneRequest(
      state: text,
      model: _model,
      questions: {questionKey: _question},
    );
    if (utf8
            .encode(jsonEncode(SystemOneJson.encodeRequest(engineRequest)))
            .length >
        maxRequestBytes) {
      throw _inputTooLong();
    }
    // Sessions of one model share its engine. Only the call that holds the
    // lease may cancel the engine, so a cancel never stops another session's
    // evaluation; a call that finds the lease held is busy, as the engine
    // would answer with 409.
    if (_lease._holder != null) throw const EdgeOneEngineBusyException();
    final call = _RunningCall(_lease, _engine);
    _lease._holder = call;
    final watch = cancelToken == null ? null : _CancelWatch.of(cancelToken);
    watch?.calls.add(call);
    _running = call;
    final done = call.done;
    final stopwatch = Stopwatch()..start();
    final SystemOneResponse response;
    try {
      response = await _engine.evaluate(engineRequest);
    } on LocalEngineException catch (error) {
      switch ((error.statusCode, error.reason)) {
        case (499, _):
          throw const DeciderCancelledException();
        case (409, _):
          throw const EdgeOneEngineBusyException();
        case (422, LocalFailureReason.tokenBudget):
          throw _inputTooLong();
        case (422, _):
          throw ArgumentError('The edge_one engine refused the request (422).');
        default:
          rethrow;
      }
    } finally {
      _lease._holder = null;
      watch?.calls.remove(call);
      _running = null;
      done.complete();
    }
    stopwatch.stop();
    // The engine renders, prefills and scores in one call, so its whole time
    // is the score time.
    final scoreTime = stopwatch.elapsed;
    return switch ((_question, response.answers[questionKey])) {
      (
        ChoiceQuestion(),
        ChoiceAnswer(:final probabilities, :final confidence),
      ) =>
        _choice(
          {
            for (final id in _optionIds)
              id:
                  probabilities[id]?.toDouble() ??
                  (throw StateError('The engine gave no probability for $id.')),
          },
          confidence.toDouble(),
          topK: request.topK,
          scoreTime: scoreTime,
        ),
      (NoulQuestion(), NoulAnswer(:final noul)) => _ranked(
        ids: const ['no', 'yes'],
        probabilities: {'no': 1 - noul.toDouble(), 'yes': noul.toDouble()},
        topK: request.topK,
        questionType: DeciderQuestionType.noul,
        confidence: null,
        threshold: null,
        abstains: false,
        scoreTime: scoreTime,
      ),
      (ScoreQuestion(), ScoreAnswer(:final probabilities, :final confidence)) =>
        _ranked(
          ids: _optionIds,
          probabilities: {
            for (final id in _optionIds)
              id:
                  probabilities[id]?.toDouble() ??
                  (throw StateError('The engine gave no probability for $id.')),
          },
          topK: request.topK,
          questionType: DeciderQuestionType.score,
          confidence: confidence.toDouble(),
          threshold: null,
          abstains: false,
          scoreTime: scoreTime,
          legend: _legend,
        ),
      (_, final other) => throw StateError(
        'The engine answered a ${_question.runtimeType} with $other.',
      ),
    };
  }

  /// The engine reports no token count, only that the input is longer than
  /// the budget: one more token is the lower bound.
  DeciderInputTooLongException _inputTooLong() => DeciderInputTooLongException(
    'The rendered request is longer than the $_maxInputTokens-token budget '
    'of the edge_one model.',
    maxInputTokens: _maxInputTokens,
    actualTokens: _maxInputTokens + 1,
  );

  /// The Choice answer over the engine's [probabilities], in option order.
  ///
  /// Without a fitted calibration they and the engine's [confidence] pass
  /// through, and the answer never abstains. With one, its temperature
  /// rescales them, the confidence is recomputed from the result,
  /// `QuestionCalibration.accepts` on that confidence decides whether the
  /// answer abstains, and the fitted threshold becomes the equivalent
  /// `topProbability` threshold.
  DeciderAnswer _choice(
    Map<String, double> probabilities,
    double confidence, {
    required int topK,
    required Duration scoreTime,
  }) {
    final n = _optionIds.length;
    final calibration = _calibration;
    if (calibration == null) {
      return _ranked(
        ids: _optionIds,
        probabilities: probabilities,
        topK: topK,
        questionType: DeciderQuestionType.choice,
        confidence: n < 2 ? null : confidence,
        threshold: null,
        abstains: false,
        scoreTime: scoreTime,
      );
    }
    // The same steps that `edge-one-calibrate` fits the threshold with, so
    // an answer at the threshold passes it.
    final scaledById = calibrateOptionProbabilities(
      probabilities,
      calibration.temperature,
    );
    final calibrated = distributionConfidence(scaledById.values);
    return _ranked(
      ids: _optionIds,
      probabilities: {for (final id in _optionIds) id: scaledById[id]!},
      topK: topK,
      questionType: DeciderQuestionType.choice,
      confidence: n < 2 ? null : calibrated,
      threshold: topProbabilityThreshold(calibration.threshold, n),
      abstains: !calibration.accepts(calibrated),
      scoreTime: scoreTime,
    );
  }

  /// The answer whose signal is the highest of [probabilities]
  /// (`AbstainSignalKind.topProbability`, as `flutter_edge_ai` defines it).
  /// It abstains with `AbstainReason.belowThreshold` when [abstains], and
  /// otherwise chooses the most probable of [ids]; on a tie the id listed
  /// first. [abstains] is true only with a [threshold], and the provenance
  /// reports that threshold as [agreeingThreshold] gives it, so the
  /// `DeciderAnswer` checks always agree with the decision.
  static DeciderAnswer _ranked({
    required List<String> ids,
    required Map<String, double> probabilities,
    required int topK,
    required DeciderQuestionType questionType,
    required double? confidence,
    required double? threshold,
    required bool abstains,
    required Duration scoreTime,
    Map<String, String>? legend,
  }) {
    final order = List<int>.generate(ids.length, (i) => i)
      ..sort((a, b) {
        final byProbability = probabilities[ids[b]]!.compareTo(
          probabilities[ids[a]]!,
        );
        return byProbability != 0 ? byProbability : a.compareTo(b);
      });
    final sorted = [for (final i in order) ids[i]];
    final top = probabilities[sorted.first]!;
    final n = ids.length;
    final reported = threshold == null
        ? null
        : agreeingThreshold(threshold, top, abstains: abstains);
    return DeciderAnswer(
      choice: abstains ? null : sorted.first,
      abstainReason: abstains ? AbstainReason.belowThreshold : null,
      ranked: [
        for (final id in sorted.take(topK))
          RankedOption(
            id: id,
            score: probabilities[id]!,
            probability: probabilities[id],
          ),
      ],
      scoreKind: ScoreKind.probability,
      margin: n < 2 ? double.infinity : top - probabilities[sorted[1]]!,
      confidence: confidence,
      probabilities: probabilities,
      questionType: questionType,
      legend: legend,
      provenance: DeciderProvenance(
        method: DeciderMethod.crossEncoder,
        calibration: 'supplied',
        encodeTime: Duration.zero,
        scoreTime: scoreTime,
        threshold: reported,
        abstainSignal: top,
        abstainSignalKind: AbstainSignalKind.topProbability,
      ),
    );
  }

  /// Stops this session's running evaluation, if any, and waits until it has
  /// released the shared engine, so that other sessions are not left busy.
  @override
  Future<void> close() async {
    _closed = true;
    if (_running case final call?) {
      await call.cancelIfHolding();
      await call.done.future;
    }
  }
}
