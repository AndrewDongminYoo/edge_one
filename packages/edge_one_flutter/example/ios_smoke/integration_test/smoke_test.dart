import 'dart:ffi';
import 'dart:io';

import 'package:edge_one_flutter/edge_one_flutter.dart';
// The smoke test calls the bundled core through the package's @Native
// bindings, which the package does not export.
// ignore: implementation_imports
import 'package:edge_one_flutter/src/generated/edge_one_native.dart' as native;
import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // A missing code asset makes the @Native call throw before any expect runs,
  // so only a bundled core that runs its C code can return this text.
  test('the bundled core library loads and runs its C code', () {
    using((arena) {
      final path = ''.toNativeUtf8(allocator: arena).cast<Char>();
      final error = arena<Pointer<Char>>();
      final handle = native.eo_open(path, nullptr, error);
      try {
        expect(handle, nullptr);
        expect(error.value, isNot(nullptr));
        expect(error.value.cast<Utf8>().toDartString(), 'Model path is empty');
      } finally {
        native.eo_free(error.value);
      }
    });
  });

  test('LocalEngine.open fails with 503 for a missing model file', () async {
    final manifest = await loadPinnedModelManifest();
    final missing = File(
      '${Directory.systemTemp.path}/edge_one_ios_smoke/missing-${manifest.file}',
    );
    expect(missing.existsSync(), isFalse);
    // The timeout shows that open returns its error and does not keep a
    // worker waiting.
    await expectLater(
      LocalEngine.open(
        VerifiedModel(missing, manifest),
      ).timeout(const Duration(seconds: 30)),
      throwsA(
        isA<LocalEngineException>().having(
          (error) => error.statusCode,
          'native status',
          503,
        ),
      ),
    );
  });
}
