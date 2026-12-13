// ignore_for_file: experimental_member_use, invalid_use_of_internal_member

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:edge_one_flutter/edge_one_flutter.dart';
import 'package:edge_one_flutter_edge_ai/edge_one_flutter_edge_ai.dart';
import 'package:flutter_edge_ai/engine.dart';
import 'package:test/test.dart';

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

DecisionModelSpec specNamed(String filename, {String name = 'other'}) =>
    DecisionModelSpec(
      name: name,
      files: [
        DecisionModelFile(
          source: NetworkSource('https://example.test/$filename'),
          filename: filename,
        ),
      ],
    );

InstallationFiles installation(String filename, String path) =>
    InstallationFiles(
      installationId: 'fixture',
      paths: {filename: path},
      read: (path) => File(path).readAsBytes(),
    );

const runtimeConfig = RuntimeConfig(maxTokens: 0, modelPath: '');

final class FakeEngine implements DecisionEngine {
  var disposed = 0;

  @override
  Future<SystemOneResponse> evaluate(SystemOneRequest request) =>
      throw UnimplementedError();

  @override
  Future<void> dispose() async => disposed++;
}

void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('edge_one_provider_test');
  });

  tearDown(() async {
    await temp.delete(recursive: true);
  });

  Future<String> writeModel(List<int> bytes) async {
    final file = File('${temp.path}/$modelName');
    await file.writeAsBytes(bytes);
    return file.path;
  }

  group('model identity', () {
    test('the spec helper pins the manifest file, source and size', () {
      final manifest = fixtureManifest();
      final spec = edgeOneDecisionModelSpec(manifest);
      final file = spec.files.single;
      expect(spec.name, manifest.id);
      expect(file.filename, manifest.file);
      expect(file.expectedSize, manifest.bytes);
      expect(file.source, NetworkSource(manifest.source.toString()));
    });

    test('canHandle claims only the manifest file name', () {
      final manifest = fixtureManifest();
      final provider = EdgeOneDecisionModelProvider(manifest);
      expect(provider.canHandle(edgeOneDecisionModelSpec(manifest)), isTrue);
      expect(provider.canHandle(specNamed(modelName)), isTrue);
      expect(provider.canHandle(specNamed('other.gguf')), isFalse);
      expect(provider.canHandle(specNamed('model.gguf.part')), isFalse);
    });

    test('describe lists Choice and Noul on the CPU within the budget', () {
      final manifest = fixtureManifest(nCtx: 1536);
      final provider = EdgeOneDecisionModelProvider(manifest);
      final description = provider.describe(edgeOneDecisionModelSpec(manifest));
      expect(description.questionTypes, {
        DeciderQuestionType.choice,
        DeciderQuestionType.noul,
      });
      expect(
        description.questionTypes,
        isNot(contains(DeciderQuestionType.score)),
      );
      expect(description.backends, {PreferredBackend.cpu});
      expect(description.maxOptions, 26);
      expect(description.maxInputTokens, 1536);
    });

    test('describe refuses a spec it does not claim', () {
      final provider = EdgeOneDecisionModelProvider(fixtureManifest());
      expect(
        () => provider.describe(specNamed('other.gguf')),
        throwsA(isA<DeciderUnsupportedException>()),
      );
    });

    test('the bundled manifest pins the published model', () async {
      final bytes = await File(
        '../edge_one_flutter/assets/model_manifest.json',
      ).readAsBytes();
      final manifest = ModelManifest.parseBundled(
        bytes,
        expectedSha256: pinnedModelManifestSha256,
      );
      final provider = EdgeOneDecisionModelProvider(manifest);
      final spec = edgeOneDecisionModelSpec(manifest);
      expect(
        spec.files.single.filename,
        'Jev-Style-0.8B-Decision-v3-Q4_K_M.gguf',
      );
      expect(provider.canHandle(spec), isTrue);
      expect(provider.describe(spec).maxInputTokens, 2048);
    });
  });

  group('createModel', () {
    late ModelManifest manifest;
    late List<VerifiedModel> opened;
    late FakeEngine engine;
    late EdgeOneDecisionModelProvider provider;

    setUp(() {
      manifest = fixtureManifest();
      opened = [];
      engine = FakeEngine();
      provider = EdgeOneDecisionModelProvider(
        manifest,
        openEngine: (model) async {
          opened.add(model);
          return engine;
        },
      );
    });

    test('a file of the wrong size opens no engine', () async {
      final path = await writeModel([...modelBytes, 0]);
      await expectLater(
        provider.createModel(
          edgeOneDecisionModelSpec(manifest),
          installation(modelName, path),
          runtimeConfig,
        ),
        throwsA(isA<DeciderUnsupportedException>()),
      );
      expect(opened, isEmpty);
    });

    test('a file with the wrong SHA-256 opens no engine', () async {
      final tampered = List<int>.of(modelBytes)..[0] ^= 1;
      final path = await writeModel(tampered);
      await expectLater(
        provider.createModel(
          edgeOneDecisionModelSpec(manifest),
          installation(modelName, path),
          runtimeConfig,
        ),
        throwsA(isA<DeciderUnsupportedException>()),
      );
      expect(opened, isEmpty);
    });

    test('a missing file opens no engine', () async {
      await expectLater(
        provider.createModel(
          edgeOneDecisionModelSpec(manifest),
          installation(modelName, '${temp.path}/missing.gguf'),
          runtimeConfig,
        ),
        throwsA(isA<DeciderUnsupportedException>()),
      );
      expect(opened, isEmpty);
    });

    test('a spec it does not claim opens no engine', () async {
      final path = await writeModel(modelBytes);
      await expectLater(
        provider.createModel(
          specNamed('other.gguf'),
          installation('other.gguf', path),
          runtimeConfig,
        ),
        throwsA(isA<DeciderUnsupportedException>()),
      );
      expect(opened, isEmpty);
    });

    test('a matching file opens the engine on the verified model', () async {
      final path = await writeModel(modelBytes);
      final spec = edgeOneDecisionModelSpec(manifest);
      final model = await provider.createModel(
        spec,
        installation(modelName, path),
        runtimeConfig,
      );
      expect(opened, hasLength(1));
      expect(opened.single.file.path, path);
      expect(opened.single.manifest, same(manifest));
      expect(model, isA<EdgeOneDecisionModel>());
      expect(model.spec, spec);
      expect(model.activeBackend, PreferredBackend.cpu);
      expect(model.description.maxInputTokens, 2048);

      await model.close();
      expect(engine.disposed, 1);
      expect(model.isClosed, isTrue);
    });

    test('sessions are refused until the session mapping exists', () async {
      final path = await writeModel(modelBytes);
      final model = await provider.createModel(
        edgeOneDecisionModelSpec(manifest),
        installation(modelName, path),
        runtimeConfig,
      );
      await expectLater(
        model.createDecider(question: 'Which?', options: [DeciderOption('a')]),
        throwsA(isA<DeciderUnsupportedException>()),
      );
      expect(model.isClosed, isFalse);
      await model.close();
    });
  });
}
