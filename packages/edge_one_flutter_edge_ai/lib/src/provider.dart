// ignore_for_file: experimental_member_use

import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:edge_one_flutter/edge_one_flutter.dart';
import 'package:flutter/services.dart' show AssetBundle;
import 'package:flutter_edge_ai/engine.dart';

import 'session.dart';

/// The native engine a model reads from: one evaluation at a time, stopped by
/// [cancel] and freed by [dispose].
abstract interface class DecisionEngine implements SystemOneBackend {
  /// Stops the running evaluation, which then fails with status 499.
  Future<void> cancel();

  Future<void> dispose();
}

/// Opens [DecisionEngine]s on bytes that the provider has verified.
typedef DecisionEngineOpener =
    Future<DecisionEngine> Function(VerifiedModel model);

/// The [DecisionModelSpec] of the model that [manifest] pins: its file name,
/// its source and its size, so that an app does not retype the pin.
DecisionModelSpec edgeOneDecisionModelSpec(ModelManifest manifest) =>
    DecisionModelSpec(
      name: manifest.id,
      files: [
        DecisionModelFile(
          source: NetworkSource(manifest.source.toString()),
          filename: manifest.file,
          expectedSize: manifest.bytes,
        ),
      ],
    );

/// A `flutter_edge_ai` decision model provider for the one model file that
/// [manifest] pins.
final class EdgeOneDecisionModelProvider extends DecisionModelProvider {
  /// [openEngine] defaults to [LocalEngine.open].
  EdgeOneDecisionModelProvider(
    this.manifest, {
    DecisionEngineOpener? openEngine,
  }) : _openEngine = openEngine ?? _openLocalEngine;

  /// A provider for the manifest that `edge_one_flutter` bundles, after its
  /// compiled-in digest check.
  static Future<EdgeOneDecisionModelProvider> load({
    AssetBundle? bundle,
  }) async => EdgeOneDecisionModelProvider(
    await loadPinnedModelManifest(bundle: bundle),
  );

  final ModelManifest manifest;
  final DecisionEngineOpener _openEngine;

  @override
  String get name => 'edge_one';

  @override
  bool canHandle(DecisionModelSpec spec) =>
      spec.files.single.filename == manifest.file;

  @override
  DecisionModelDescription describe(DecisionModelSpec spec) {
    _checkClaimed(spec);
    return _description();
  }

  @override
  Future<DecisionModel> createModel(
    DecisionModelSpec spec,
    InstallationFiles files,
    RuntimeConfig config,
  ) async {
    _checkClaimed(spec);
    final file = File(files.path(spec.files.single.filename));
    if (!await _matchesManifest(file)) {
      throw DeciderUnsupportedException(
        'The installed ${manifest.file} does not match the pinned size and '
        'SHA-256.',
      );
    }
    final engine = await _openEngine(VerifiedModel(file, manifest));
    return EdgeOneDecisionModel._(
      spec,
      _description(),
      engine,
      manifest.id,
      manifest.sha256,
    );
  }

  void _checkClaimed(DecisionModelSpec spec) {
    if (!canHandle(spec)) {
      throw DeciderUnsupportedException(
        '$name runs only ${manifest.file}, not '
        '${spec.files.single.filename}.',
      );
    }
  }

  DecisionModelDescription _description() => DecisionModelDescription(
    questionTypes: {
      DeciderQuestionType.choice,
      DeciderQuestionType.noul,
      DeciderQuestionType.score,
    },
    maxInputTokens: manifest.limits['n_ctx']!,
    backends: {PreferredBackend.cpu},
    maxOptions: manifest.limits['max_options'],
    maxLevels: manifest.limits['max_levels'],
  );

  /// The same size and digest check that `ModelStore` makes.
  Future<bool> _matchesManifest(File file) async {
    if (!await file.exists() || await file.length() != manifest.bytes) {
      return false;
    }
    final digest = await crypto.sha256.bind(file.openRead()).first;
    return digest.toString() == manifest.sha256;
  }

  static Future<DecisionEngine> _openLocalEngine(VerifiedModel model) async =>
      _LocalDecisionEngine(await LocalEngine.open(model));
}

/// The pinned model opened on a [DecisionEngine].
final class EdgeOneDecisionModel extends DecisionModel {
  EdgeOneDecisionModel._(
    this.spec,
    this.description,
    this._engine,
    this._modelId,
    this._modelSha256,
  );

  @override
  final DecisionModelSpec spec;

  @override
  final DecisionModelDescription description;

  final DecisionEngine _engine;

  /// Shared by every session, so that only the running call cancels [_engine].
  final _lease = EngineLease();

  /// The `model` field of the requests that its sessions send.
  final String _modelId;

  /// The verified SHA-256 that an `EdgeOneDecisionCalibration` must name.
  final String _modelSha256;

  @override
  PreferredBackend get activeBackend => PreferredBackend.cpu;

  @override
  Future<DecisionSession> openSession(DecisionSessionRequest request) async =>
      EdgeOneDecisionSession(
        request,
        engine: _engine,
        lease: _lease,
        model: _modelId,
        modelSha256: _modelSha256,
        maxInputTokens: description.maxInputTokens,
      );

  @override
  Future<void> closeModel() => _engine.dispose();
}

final class _LocalDecisionEngine implements DecisionEngine {
  _LocalDecisionEngine(this._engine);

  final LocalEngine _engine;

  @override
  Future<SystemOneResponse> evaluate(SystemOneRequest request) =>
      _engine.evaluate(request);

  @override
  Future<void> cancel() => _engine.cancel();

  @override
  Future<void> dispose() => _engine.dispose();
}
