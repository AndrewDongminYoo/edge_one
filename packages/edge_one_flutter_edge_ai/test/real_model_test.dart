// ignore_for_file: experimental_member_use

// Runs the pinned verdict model through `flutter_edge_ai` and compares the
// answers with `LocalEngine.evaluate` on the same requests. It skips unless
// EDGE_ONE_MODEL_PATH names a file with the pinned name and size; the
// provider then checks its SHA-256.

import 'dart:io';

import 'package:edge_one_flutter/edge_one_flutter.dart';
import 'package:edge_one_flutter_edge_ai/edge_one_flutter_edge_ai.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_edge_ai/flutter_edge_ai.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:test/test.dart';

/// Keeps `flutter_edge_ai`'s storage in [root]: flutter_tester has no
/// path_provider plugin.
final class _TempPaths extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _TempPaths(this.root);

  final String root;

  @override
  Future<String?> getApplicationDocumentsPath() async => root;

  @override
  Future<String?> getApplicationSupportPath() async => root;

  @override
  Future<String?> getApplicationCachePath() async => root;

  @override
  Future<String?> getLibraryPath() async => root;

  @override
  Future<String?> getTemporaryPath() async => root;
}

ModelManifest _bundledManifest() => ModelManifest.parseBundled(
  File('../edge_one_flutter/assets/model_manifest.json').readAsBytesSync(),
  expectedSha256: pinnedModelManifestSha256,
);

/// The reason to skip, or null when [path] names a file with the pinned name
/// and size.
String? _skipReason(String? path, ModelManifest manifest) {
  if (path == null || path.isEmpty) {
    return 'EDGE_ONE_MODEL_PATH is not set';
  }
  final file = File(path);
  if (file.uri.pathSegments.last != manifest.file) {
    return 'EDGE_ONE_MODEL_PATH does not name ${manifest.file}';
  }
  if (!file.existsSync() || file.lengthSync() != manifest.bytes) {
    return 'EDGE_ONE_MODEL_PATH is not a file of ${manifest.bytes} bytes';
  }
  return null;
}

const _state =
    'I ordered a jacket three weeks ago and the tracking page has not '
    'changed since it left the warehouse.';
const _choiceQuestion = 'What does the customer want?';
const _otherChoiceQuestion = 'How does the customer feel?';
const _noulQuestion = 'Is the parcel late?';
final _options = [
  DeciderOption('refund', description: 'The customer wants money back'),
  DeciderOption('status', description: 'The customer wants a delivery update'),
  DeciderOption('cancel'),
];

/// The request that a session of [question] sends, as `session.dart` builds
/// it: the question alone as instructions, the options as criteria in order.
SystemOneRequest _request(String model, SystemOneQuestion question) =>
    SystemOneRequest(state: _state, model: model, questions: {'q': question});

ChoiceQuestion _choice(String question) => ChoiceQuestion(
  instructions: question,
  criteria: {for (final option in _options) option.id: option.description},
);

void main() {
  final manifest = _bundledManifest();
  final modelPath = Platform.environment['EDGE_ONE_MODEL_PATH'];
  final skip = _skipReason(modelPath, manifest);

  test(
    'flutter_edge_ai answers match LocalEngine on the pinned model',
    () async {
      WidgetsFlutterBinding.ensureInitialized();
      final temp = await Directory.systemTemp.createTemp('edge_one_real_model');
      addTearDown(() => temp.delete(recursive: true));
      SharedPreferences.setMockInitialValues({});
      PathProviderPlatform.instance = _TempPaths(temp.path);

      await FlutterEdgeAi.initialize(
        decisionModels: [EdgeOneDecisionModelProvider(manifest)],
      );
      final DeciderAnswer choice;
      final DeciderAnswer otherChoice;
      final DeciderAnswer noul;
      try {
        await FlutterEdgeAi.installDecisionModel()
            .fromFile(modelPath!)
            .install();
        final model = await FlutterEdgeAi.getActiveDecisionModel();
        expect(model, isA<EdgeOneDecisionModel>());
        Future<DeciderAnswer> choose(
          String question, {
          DeciderQuestionType questionType = DeciderQuestionType.choice,
        }) async {
          final decider = await model.createDecider(
            question: question,
            questionType: questionType,
            options: identical(questionType, DeciderQuestionType.choice)
                ? _options
                : const [],
            calibration: const DecisionCalibration.fromModel(),
          );
          try {
            return await decider.choose(
              DeciderInput(EmbeddingInput.text(_state)),
            );
          } finally {
            await decider.close();
          }
        }

        choice = await choose(_choiceQuestion);
        otherChoice = await choose(_otherChoiceQuestion);
        noul = await choose(
          _noulQuestion,
          questionType: DeciderQuestionType.noul,
        );
      } finally {
        // Closes the model and its engine before LocalEngine opens another.
        await FlutterEdgeAi.dispose();
      }

      final engine = await LocalEngine.open(
        VerifiedModel(File(modelPath), manifest),
      );
      final SystemOneResponse expectedChoice;
      final SystemOneResponse expectedNoul;
      try {
        expectedChoice = await engine.evaluate(
          _request(manifest.id, _choice(_choiceQuestion)),
        );
        expectedNoul = await engine.evaluate(
          _request(
            manifest.id,
            const NoulQuestion(instructions: _noulQuestion),
          ),
        );
      } finally {
        await engine.dispose();
      }

      final choiceAnswer = expectedChoice.answers['q']! as ChoiceAnswer;
      printOnFailure('Choice through flutter_edge_ai: ${choice.probabilities}');
      printOnFailure(
        'Choice through LocalEngine: ${choiceAnswer.probabilities}',
      );
      expect(choice.probabilities, {
        for (final option in _options)
          option.id: choiceAnswer.probabilities[option.id]!.toDouble(),
      });
      expect(choice.confidence, choiceAnswer.confidence.toDouble());
      expect(choice.choice, isNotNull);

      final noulAnswer = expectedNoul.answers['q']! as NoulAnswer;
      printOnFailure('Noul through flutter_edge_ai: ${noul.probabilities}');
      printOnFailure('Noul through LocalEngine: ${noulAnswer.noul}');
      expect(noul.probabilities, {
        'no': 1 - noulAnswer.noul.toDouble(),
        'yes': noulAnswer.noul.toDouble(),
      });

      // Only the question differs, so a different answer shows that the
      // question reaches the rendered prompt.
      printOnFailure('Other question: ${otherChoice.probabilities}');
      expect(otherChoice.probabilities, isNot(choice.probabilities));

      // ignore: avoid_print
      print(
        'choice ${choice.probabilities}, other question '
        '${otherChoice.probabilities}, noul ${noul.probabilities}',
      );
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 10)),
  );
}
