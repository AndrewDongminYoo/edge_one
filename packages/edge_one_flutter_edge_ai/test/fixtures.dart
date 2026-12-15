// ignore_for_file: experimental_member_use, invalid_use_of_internal_member

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:edge_one_flutter/edge_one_flutter.dart';
import 'package:edge_one_flutter_edge_ai/edge_one_flutter_edge_ai.dart';
import 'package:flutter_edge_ai/engine.dart';

const revision = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const modelName = 'model.gguf';
final modelBytes = utf8.encode('good model bytes');

ModelManifest fixtureManifest({int nCtx = 2048}) {
  final json = {
    'id': 'fixture-model',
    'revision': revision,
    'file': modelName,
    'sha256': sha256.convert(modelBytes).toString(),
    'bytes': modelBytes.length,
    'template': 'macjev-render-v1',
    'readout': 'verdict',
    'slot_tokens': {'yes': 1, 'no': 2, 'verdict_slot': 3},
    'temperature': {'global': 0.8800546821789332},
    'limits': {'max_options': 26, 'max_levels': 10, 'n_ctx': nCtx},
    'license': 'Apache-2.0',
    'legal_assets': {
      'license_sha256':
          'bbedc3fda3305820b977265f01b8619d87570a6739de3a5582c3464840f1e57a',
      'notice_sha256':
          '5b20e266b5b9b9c12df4cb53db6801bc08fe8f1471355aaec15c1a9f9aa0b201',
    },
    'source': 'https://example.test/resolve/$revision/$modelName',
    'mirrors': <String>[],
  };
  final bytes = Uint8List.fromList(utf8.encode(jsonEncode(json)));
  return ModelManifest.parseBundled(
    bytes,
    expectedSha256: sha256.convert(bytes).toString(),
  );
}

InstallationFiles installation(String filename, String path) =>
    InstallationFiles(
      installationId: 'fixture',
      paths: {filename: path},
      read: (path) => File(path).readAsBytes(),
    );

const runtimeConfig = RuntimeConfig(maxTokens: 0, modelPath: '');

/// Records each request as `LocalEngine.evaluate` sees it (after a JSON
/// round trip) and answers with [reply], checked as `LocalEngine` checks it.
final class RecordingEngine implements DecisionEngine {
  RecordingEngine(this.reply);

  SystemOneAnswer Function(SystemOneRequest request) reply;
  final requests = <SystemOneRequest>[];
  var disposed = 0;
  var cancels = 0;

  /// When set, an evaluation waits here until [cancel] fails it with 499, as
  /// a blocking native evaluation does.
  Completer<void>? gate;

  /// Completes when an evaluation has started waiting at [gate].
  final entered = Completer<void>();

  @override
  Future<SystemOneResponse> evaluate(SystemOneRequest request) async {
    final snapshot = SystemOneJson.decodeRequest(
      SystemOneJson.encodeRequest(request),
    );
    requests.add(snapshot);
    if (gate case final waiting?) {
      entered.complete();
      await waiting.future;
    }
    final response = SystemOneResponse(
      model: snapshot.model,
      answers: {
        for (final key in snapshot.questions.keys) key: reply(snapshot),
      },
      usage: const Usage(inputTokens: 1, outputTokens: 0),
    );
    SystemOneJson.checkAnswers(snapshot.questions, response);
    return response;
  }

  @override
  Future<void> cancel() async {
    cancels++;
    final waiting = gate;
    if (waiting != null && !waiting.isCompleted) {
      waiting.completeError(const LocalEngineException(499));
    }
  }

  @override
  Future<void> dispose() async => disposed++;
}

final class OtherCalibration extends DecisionCalibration {
  const OtherCalibration();
}

ChoiceAnswer choiceAnswer(Map<String, num> probabilities, num confidence) {
  final top = probabilities.entries.reduce((a, b) => b.value > a.value ? b : a);
  return ChoiceAnswer(
    choice: top.key,
    probabilities: probabilities,
    confidence: confidence,
  );
}

/// A Score answer over [probabilities] by level id, with confidence 0.25 and
/// a legend unlike any request's, so a test can tell which legend reaches the
/// `DeciderAnswer`.
ScoreAnswer scoreAnswer(Map<String, num> probabilities) => ScoreAnswer(
  score: probabilities.entries.fold<num>(
    0,
    (sum, e) => sum + int.parse(e.key) * e.value,
  ),
  legend: {for (final id in probabilities.keys) id: 'engine level $id'},
  probabilities: probabilities,
  confidence: 0.25,
);
