// ignore_for_file: experimental_member_use, invalid_use_of_internal_member

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:edge_one_flutter/edge_one_flutter.dart';
import 'package:edge_one_flutter_edge_ai/edge_one_flutter_edge_ai.dart';
import 'package:flutter_edge_ai/engine.dart';
import 'package:test/test.dart';

import 'fixtures.dart';

void main() {
  late Directory temp;
  late ModelManifest manifest;
  late RecordingEngine engine;
  late DecisionModel model;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('edge_one_session_test');
    final file = File('${temp.path}/$modelName');
    await file.writeAsBytes(modelBytes);
    manifest = fixtureManifest(nCtx: 1024);
    engine = RecordingEngine(
      (_) => choiceAnswer({'refund': 0.25, 'ship': 0.75}, 0.5),
    );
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

  final options = [
    DeciderOption('refund', description: 'The customer wants money back'),
    DeciderOption('ship'),
  ];

  final levels = [
    DeciderOption('0', description: 'Not urgent'),
    DeciderOption('1', description: 'Soon'),
    DeciderOption('2', description: 'Now'),
  ];

  group('request mapping', () {
    test('the input becomes state and the question the instructions', () async {
      final decider = await model.createDecider(
        question: 'What does the customer want?',
        options: options,
      );
      await decider.choose(text('Where is my parcel?'));

      final request = engine.requests.single;
      expect(request.state, 'Where is my parcel?');
      expect(request.model, manifest.id);
      expect(request.questions.keys, ['q']);
      final question = request.questions['q']! as ChoiceQuestion;
      expect(question.instructions, 'What does the customer want?');
      expect(question.criteria, {
        'refund': 'The customer wants money back',
        'ship': null,
      });
      expect(question.criteria.keys, ['refund', 'ship']);
    });

    test('SPI instructions follow the question after a blank line', () async {
      final decider = await model.createDecider(
        question: 'What does the customer want?',
        options: options,
        instructions: 'Answer for the support queue.',
      );
      await decider.choose(text('Where is my parcel?'));

      final question = engine.requests.single.questions['q']! as ChoiceQuestion;
      expect(
        question.instructions,
        'What does the customer want?\n\nAnswer for the support queue.',
      );
    });

    test('empty SPI instructions leave the question alone', () async {
      final decider = await model.createDecider(
        question: 'What does the customer want?',
        options: options,
        instructions: '',
      );
      await decider.choose(text('Where is my parcel?'));

      final question = engine.requests.single.questions['q']! as ChoiceQuestion;
      expect(question.instructions, 'What does the customer want?');
    });

    test(
      'sessions that differ only in question send other instructions',
      () async {
        final first = await model.createDecider(
          question: 'What does the customer want?',
          options: options,
        );
        final second = await model.createDecider(
          question: 'Which team should answer?',
          options: options,
        );
        await first.choose(text('Where is my parcel?'));
        await second.choose(text('Where is my parcel?'));

        final [a, b] = engine.requests;
        expect(a.state, b.state);
        final qa = a.questions['q']! as ChoiceQuestion;
        final qb = b.questions['q']! as ChoiceQuestion;
        expect(qa.criteria, qb.criteria);
        expect(qa.instructions, isNot(qb.instructions));
      },
    );

    test('a Noul question has no criteria', () async {
      engine.reply = (_) => const NoulAnswer(noul: 0.5);
      final decider = await model.createDecider(
        question: 'Is the parcel late?',
        questionType: DeciderQuestionType.noul,
      );
      await decider.choose(text('Ordered three weeks ago.'));

      final request = engine.requests.single;
      expect(request.state, 'Ordered three weeks ago.');
      final question = request.questions['q']! as NoulQuestion;
      expect(question.instructions, 'Is the parcel late?');
      expect(question.criteria, isNull);
    });

    test('Noul no and yes without texts send no criteria either', () async {
      engine.reply = (_) => const NoulAnswer(noul: 0.5);
      final decider = await model.createDecider(
        question: 'Is the parcel late?',
        questionType: DeciderQuestionType.noul,
        options: [DeciderOption('no'), DeciderOption('yes')],
      );
      await decider.choose(text('input'));

      final question = engine.requests.single.questions['q']! as NoulQuestion;
      expect(question.criteria, isNull);
    });

    test('Noul texts become the false and true criteria', () async {
      engine.reply = (_) => const NoulAnswer(noul: 0.5);
      final decider = await model.createDecider(
        question: 'Is the parcel late?',
        questionType: DeciderQuestionType.noul,
        options: [
          DeciderOption('no', description: 'It is on schedule'),
          DeciderOption('yes', description: 'It missed its date'),
        ],
      );
      await decider.choose(text('input'));

      final question = engine.requests.single.questions['q']! as NoulQuestion;
      expect(question.criteria, {
        'false': 'It is on schedule',
        'true': 'It missed its date',
      });
    });

    test('one Noul text sends both keys, the other one null', () async {
      engine.reply = (_) => const NoulAnswer(noul: 0.5);
      final decider = await model.createDecider(
        question: 'Is the parcel late?',
        questionType: DeciderQuestionType.noul,
        options: [
          DeciderOption('no'),
          DeciderOption('yes', description: 'It missed its date'),
        ],
      );
      await decider.choose(text('input'));

      // The schema allows a null value; the renderer gives it the default
      // wording, as for a question without criteria.
      final question = engine.requests.single.questions['q']! as NoulQuestion;
      expect(question.criteria, {'false': null, 'true': 'It missed its date'});
    });

    test('Score levels become the criteria, lowest first', () async {
      engine.reply = (_) => scoreAnswer({'0': 0.2, '1': 0.5, '2': 0.3});
      final decider = await model.createDecider(
        question: 'How urgent is it?',
        questionType: DeciderQuestionType.score,
        options: levels,
      );
      await decider.choose(text('input'));

      final question = engine.requests.single.questions['q']! as ScoreQuestion;
      expect(question.instructions, 'How urgent is it?');
      expect(question.criteria, ['Not urgent', 'Soon', 'Now']);
    });

    test('text examples follow the description; none leave it alone', () async {
      final decider = await model.createDecider(
        question: 'What does the customer want?',
        options: [
          DeciderOption(
            'refund',
            description: 'Money back',
            examples: [
              EmbeddingInput.text('I want my money back'),
              EmbeddingInput.text('Refund me'),
            ],
          ),
          DeciderOption(
            'ship',
            examples: [EmbeddingInput.text('Where is it?')],
          ),
          DeciderOption('other', description: 'Anything else'),
        ],
      );
      engine.reply = (_) =>
          choiceAnswer({'refund': 0.5, 'ship': 0.3, 'other': 0.2}, 0.25);
      await decider.choose(text('input'));

      final question = engine.requests.single.questions['q']! as ChoiceQuestion;
      expect(question.criteria, {
        'refund': 'Money back (examples: I want my money back; Refund me)',
        'ship': 'examples: Where is it?',
        'other': 'Anything else',
      });
    });
  });

  group('answer mapping', () {
    test('Choice ranks by probability and chooses the top option', () async {
      engine.reply = (_) => choiceAnswer({'a': 0.2, 'b': 0.7, 'c': 0.1}, 0.55);
      final decider = await model.createDecider(
        question: 'Which?',
        options: [DeciderOption('a'), DeciderOption('b'), DeciderOption('c')],
      );
      final answer = await decider.choose(text('input'));

      expect(answer.questionType, DeciderQuestionType.choice);
      expect(answer.choice, 'b');
      expect(answer.abstainReason, isNull);
      expect(answer.scoreKind, ScoreKind.probability);
      expect([for (final r in answer.ranked) r.id], ['b', 'a', 'c']);
      expect([for (final r in answer.ranked) r.score], [0.7, 0.2, 0.1]);
      expect([for (final r in answer.ranked) r.probability], [0.7, 0.2, 0.1]);
      expect(answer.probabilities, {'a': 0.2, 'b': 0.7, 'c': 0.1});
      expect(answer.confidence, 0.55);
      expect(answer.margin, closeTo(0.5, 1e-12));
      final provenance = answer.provenance;
      expect(provenance.method, DeciderMethod.crossEncoder);
      expect(provenance.threshold, isNull);
      expect(provenance.abstainSignal, 0.7);
      expect(provenance.abstainSignalKind, AbstainSignalKind.topProbability);
    });

    test(
      'Choice ranks at most topK options but keeps every probability',
      () async {
        engine.reply = (_) =>
            choiceAnswer({'a': 0.2, 'b': 0.7, 'c': 0.1}, 0.55);
        final decider = await model.createDecider(
          question: 'Which?',
          options: [DeciderOption('a'), DeciderOption('b'), DeciderOption('c')],
        );
        final answer = await decider.choose(text('input'), topK: 1);

        expect([for (final r in answer.ranked) r.id], ['b']);
        expect(answer.probabilities, hasLength(3));
        expect(answer.margin, closeTo(0.5, 1e-12));
      },
    );

    test('on a tie the option given first ranks first', () async {
      engine.reply = (_) => const ChoiceAnswer(
        choice: 'b',
        probabilities: {'a': 0.25, 'b': 0.375, 'c': 0.375},
        confidence: 0.0625,
      );
      final decider = await model.createDecider(
        question: 'Which?',
        options: [DeciderOption('a'), DeciderOption('c'), DeciderOption('b')],
      );
      final answer = await decider.choose(text('input'));

      expect(answer.choice, 'c');
      expect([for (final r in answer.ranked) r.id], ['c', 'b', 'a']);
      expect(answer.margin, 0);
    });

    test('a single-option Choice has no confidence', () async {
      engine.reply = (_) => choiceAnswer({'only': 1}, 1);
      final decider = await model.createDecider(
        question: 'Which?',
        options: [DeciderOption('only')],
      );
      final answer = await decider.choose(text('input'));

      expect(answer.choice, 'only');
      expect(answer.confidence, isNull);
      expect(answer.margin, double.infinity);
    });

    test('Noul maps P(yes) over exactly no and yes', () async {
      engine.reply = (_) => const NoulAnswer(noul: 0.8);
      final decider = await model.createDecider(
        question: 'Is the parcel late?',
        questionType: DeciderQuestionType.noul,
      );
      final answer = await decider.choose(text('input'));

      expect(answer.questionType, DeciderQuestionType.noul);
      expect(answer.probabilities!.keys.toSet(), {'no', 'yes'});
      expect(answer.probabilities!['yes'], 0.8);
      expect(answer.probabilities!['no'], 1 - 0.8);
      expect(answer.noul, 0.8);
      expect(answer.choice, 'yes');
      expect([for (final r in answer.ranked) r.id], ['yes', 'no']);
      expect(answer.confidence, isNull);
      expect(answer.provenance.threshold, isNull);
      expect(answer.provenance.abstainSignal, 0.8);
      expect(
        answer.provenance.abstainSignalKind,
        AbstainSignalKind.topProbability,
      );
      expect(answer.abstainReason, isNull);
    });

    test('Noul chooses no when P(yes) is smaller', () async {
      engine.reply = (_) => const NoulAnswer(noul: 0.3);
      final decider = await model.createDecider(
        question: 'Is the parcel late?',
        questionType: DeciderQuestionType.noul,
      );
      final answer = await decider.choose(text('input'));

      expect(answer.choice, 'no');
      expect(answer.noul, 0.3);
    });

    test('Score maps the levels with the request texts as legend', () async {
      engine.reply = (_) => scoreAnswer({'0': 0.2, '1': 0.5, '2': 0.3});
      final decider = await model.createDecider(
        question: 'How urgent is it?',
        questionType: DeciderQuestionType.score,
        options: [
          levels[0],
          DeciderOption(
            '1',
            description: 'Soon',
            examples: [EmbeddingInput.text('By Friday')],
          ),
          levels[2],
        ],
      );
      final answer = await decider.choose(text('input'));

      expect(answer.questionType, DeciderQuestionType.score);
      expect(answer.choice, '1');
      expect(answer.probabilities, {'0': 0.2, '1': 0.5, '2': 0.3});
      expect([for (final r in answer.ranked) r.id], ['1', '2', '0']);
      // The legend is the request's texts, not the criteria with examples:
      // core compares it with the levels exactly.
      expect(answer.legend, {'0': 'Not urgent', '1': 'Soon', '2': 'Now'});
      expect(answer.expectedLevel, closeTo(1.1, 1e-12));
      expect(answer.confidence, 0.25);
      expect(answer.abstainReason, isNull);
      expect(answer.provenance.threshold, isNull);
    });

    test('answers go through the DeciderAnswer constructor checks', () async {
      // Within the engine's 1e-2 sum tolerance, outside DeciderAnswer's 1e-6.
      engine.reply = (_) => choiceAnswer({'a': 0.5, 'b': 0.499}, 0.0);
      final decider = await model.createDecider(
        question: 'Which?',
        options: [DeciderOption('a'), DeciderOption('b')],
      );
      await expectLater(
        decider.choose(text('input')),
        throwsA(isA<ArgumentError>()),
      );
      expect(model.isClosed, isFalse);
    });
  });

  group('errors', () {
    Future<Decider> choiceDecider() =>
        model.createDecider(question: 'Which?', options: options);

    void failWith(LocalEngineException error) {
      engine.reply = (_) => throw error;
    }

    test('image input is refused as unsupported', () async {
      final decider = await choiceDecider();
      await expectLater(
        decider.choose(
          DeciderInput(EmbeddingInput.image(Uint8List.fromList([1, 2, 3]))),
        ),
        throwsA(isA<DeciderUnsupportedException>()),
      );
      expect(engine.requests, isEmpty);
    });

    test('499 is a cancel', () async {
      failWith(const LocalEngineException(499));
      final decider = await choiceDecider();
      await expectLater(
        decider.choose(text('input')),
        throwsA(isA<DeciderCancelledException>()),
      );
      expect(model.isClosed, isFalse);
    });

    test('a cancel during the evaluation stops the engine', () async {
      engine.gate = Completer<void>();
      final decider = await choiceDecider();
      final token = CancelToken();
      final answer = decider.choose(text('input'), cancelToken: token);
      await engine.entered.future;
      token.cancel();
      await expectLater(answer, throwsA(isA<DeciderCancelledException>()));
      expect(engine.cancels, 1);
      expect(model.isClosed, isFalse);
    });

    test('a call refused as busy cannot cancel the running one', () async {
      engine.gate = Completer<void>();
      final first = await choiceDecider();
      final second = await choiceDecider();
      final running = first.choose(text('first'));
      await engine.entered.future;
      final token = CancelToken();
      final refused = second.choose(text('second'), cancelToken: token);
      token.cancel();
      await expectLater(refused, throwsA(isA<Exception>()));
      expect(engine.cancels, 0);
      expect(engine.requests, hasLength(1));
      engine.gate!.complete();
      await running;
    });

    test(
      'closing a decider stops its evaluation and frees the engine',
      () async {
        engine.gate = Completer<void>();
        final first = await choiceDecider();
        final second = await choiceDecider();
        final running = first.choose(text('first'));
        await engine.entered.future;
        final failure = expectLater(running, throwsA(isA<Object>()));
        await first.close();
        await failure;
        expect(engine.cancels, 1);
        engine.gate = null;
        final answer = await second.choose(text('second'));
        expect(answer.choice, 'ship');
        expect(model.isClosed, isFalse);
      },
    );

    test('a second call while one runs is the busy error', () async {
      engine.gate = Completer<void>();
      final first = await choiceDecider();
      final second = await choiceDecider();
      final running = first.choose(text('first'));
      await engine.entered.future;
      await expectLater(
        second.choose(text('second')),
        throwsA(isA<EdgeOneEngineBusyException>()),
      );
      expect(engine.requests, hasLength(1));
      engine.gate!.complete();
      await running;
      expect(model.isClosed, isFalse);
    });

    test('a token reused across calls cancels only the running one', () async {
      final decider = await choiceDecider();
      final token = CancelToken();
      await decider.choose(text('one'), cancelToken: token);
      await decider.choose(text('two'), cancelToken: token);
      engine.gate = Completer<void>();
      final running = decider.choose(text('three'), cancelToken: token);
      await engine.entered.future;
      token.cancel();
      await expectLater(running, throwsA(isA<DeciderCancelledException>()));
      expect(engine.cancels, 1);
    });

    test('a cancel after the answer does not reach the engine', () async {
      final decider = await choiceDecider();
      final token = CancelToken();
      await decider.choose(text('input'), cancelToken: token);
      token.cancel();
      await Future<void>.delayed(Duration.zero);
      expect(engine.cancels, 0);
    });

    test('409 is the busy error and leaves the model open', () async {
      failWith(const LocalEngineException(409));
      final decider = await choiceDecider();
      await expectLater(
        decider.choose(text('input')),
        throwsA(isA<EdgeOneEngineBusyException>()),
      );
      expect(model.isClosed, isFalse);
    });

    test('422 with the token-budget reason is input too long', () async {
      failWith(
        const LocalEngineException(422, reason: LocalFailureReason.tokenBudget),
      );
      final decider = await choiceDecider();
      await expectLater(
        decider.choose(text('a secret request text')),
        throwsA(
          isA<DeciderInputTooLongException>()
              .having((e) => e.maxInputTokens, 'maxInputTokens', 1024)
              .having((e) => e.actualTokens, 'actualTokens', 1025)
              .having((e) => e.optionId, 'optionId', isNull)
              .having((e) => e.message, 'message', isNot(contains('secret'))),
        ),
      );
      expect(model.isClosed, isFalse);
    });

    test('a request over the 4 MiB core limit is input too long', () async {
      final decider = await choiceDecider();
      await expectLater(
        decider.choose(text('x' * (4 * 1024 * 1024))),
        throwsA(
          isA<DeciderInputTooLongException>()
              .having((e) => e.maxInputTokens, 'maxInputTokens', 1024)
              .having((e) => e.actualTokens, 'actualTokens', 1025),
        ),
      );
      expect(engine.requests, isEmpty);
      expect(model.isClosed, isFalse);
    });

    test('any other 422 is an argument error', () async {
      failWith(const LocalEngineException(422));
      final decider = await choiceDecider();
      await expectLater(
        decider.choose(text('input')),
        throwsA(isA<ArgumentError>()),
      );
      expect(model.isClosed, isFalse);
    });

    test('an internal failure closes the model as an engine failure', () async {
      failWith(const LocalEngineException(500));
      final decider = await choiceDecider();
      await expectLater(
        decider.choose(text('input')),
        throwsA(isA<DeciderEngineException>()),
      );
      expect(model.isClosed, isTrue);
    });

    test('a calibration it does not know is refused', () async {
      await expectLater(
        model.createDecider(
          question: 'Which?',
          options: options,
          calibration: const OtherCalibration(),
        ),
        throwsA(isA<ArgumentError>()),
      );
      expect(model.isClosed, isFalse);
    });

    test('a Score question without levels is refused', () async {
      await expectLater(
        model.createDecider(
          question: 'How urgent is it?',
          questionType: DeciderQuestionType.score,
        ),
        throwsA(isA<ArgumentError>()),
      );
      expect(engine.requests, isEmpty);
      expect(model.isClosed, isFalse);
    });

    test('a fitted calibration is refused for a Score question', () async {
      await expectLater(
        model.createDecider(
          question: 'How urgent is it?',
          questionType: DeciderQuestionType.score,
          options: levels,
          calibration: EdgeOneDecisionCalibration(
            question: QuestionCalibration(
              type: 'score',
              temperature: 1,
              threshold: 0.5,
            ),
            modelSha256: manifest.sha256,
          ),
        ),
        throwsA(isA<ArgumentError>()),
      );
      expect(model.isClosed, isFalse);
    });

    test('a fitted calibration is refused with option examples', () async {
      EdgeOneDecisionCalibration fitted() => EdgeOneDecisionCalibration(
        question: QuestionCalibration(
          type: 'choice',
          temperature: 1,
          threshold: 0.5,
        ),
        modelSha256: manifest.sha256,
      );
      await expectLater(
        model.createDecider(
          question: 'Which?',
          options: [
            DeciderOption('a', examples: [EmbeddingInput.text('an a')]),
            DeciderOption('b'),
          ],
          calibration: fitted(),
        ),
        throwsA(isA<ArgumentError>()),
      );
      // The same calibration without examples is accepted.
      await model.createDecider(
        question: 'Which?',
        options: [DeciderOption('a'), DeciderOption('b')],
        calibration: fitted(),
      );
      expect(model.isClosed, isFalse);
    });

    for (final (why, example) in [
      ('an image example', EmbeddingInput.image(Uint8List.fromList([1, 2]))),
      ('an empty text example', EmbeddingInput.text('')),
      ('a blank text example', EmbeddingInput.text('   ')),
      ('an audio example', EmbeddingInput.audio(Uint8List.fromList([1, 2]))),
      (
        'a text example with audio',
        EmbeddingInput(text: 'caption', audio: Uint8List.fromList([1])),
      ),
      (
        'a text example with an image',
        EmbeddingInput(
          text: 'caption',
          images: [
            Uint8List.fromList([1]),
          ],
        ),
      ),
    ]) {
      test('$why is refused before any request', () async {
        await expectLater(
          model.createDecider(
            question: 'Which?',
            options: [
              DeciderOption('a', examples: [example]),
              DeciderOption('b'),
            ],
          ),
          throwsA(isA<ArgumentError>()),
        );
        expect(engine.requests, isEmpty);
        expect(model.isClosed, isFalse);
      });
    }
  });
}
