enum LocalStatusKind {
  busy,
  invalidRequest,
  cancelled,
  internal,
  unavailable,
  unexpected,
}

/// A machine-readable native failure reason from a closed set.
enum LocalFailureReason {
  /// The rendered input exceeds the model's token budget (status 422).
  tokenBudget,
}

/// A native status, without retaining request data or native error payloads.
///
/// [reason] comes from a closed enum; native message text is never kept.
final class LocalEngineException implements Exception {
  const LocalEngineException(this.statusCode, {this.reason});

  final int statusCode;
  final LocalFailureReason? reason;

  LocalStatusKind get kind => switch (statusCode) {
    409 => LocalStatusKind.busy,
    422 => LocalStatusKind.invalidRequest,
    499 => LocalStatusKind.cancelled,
    500 => LocalStatusKind.internal,
    503 => LocalStatusKind.unavailable,
    _ => LocalStatusKind.unexpected,
  };

  @override
  String toString() => switch (reason) {
    null => 'LocalEngineException: $statusCode (${kind.name})',
    final why =>
      'LocalEngineException: $statusCode (${kind.name}, ${why.name})',
  };
}
