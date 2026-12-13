/// A `flutter_edge_ai` decision model provider for the edge_one pinned
/// verdict model.
///
/// The provider identifies and verifies the pinned model file and answers
/// Choice and Noul questions; calibration with thresholds follows in a later
/// change.
library;

export 'src/provider.dart';
export 'src/session.dart' show EdgeOneEngineBusyException;
