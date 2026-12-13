// ignore_for_file: experimental_member_use, invalid_use_of_internal_member

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:edge_one_flutter/edge_one_flutter.dart';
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
