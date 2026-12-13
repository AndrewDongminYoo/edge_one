/// A `flutter_edge_ai` decision model provider for the edge_one pinned
/// verdict model.
///
/// The provider identifies and verifies the pinned model file and answers
/// Choice and Noul questions. A Choice decider abstains below a threshold
/// fitted offline when it is created with an `EdgeOneDecisionCalibration`.
library;

export 'src/calibration.dart' show EdgeOneDecisionCalibration;
export 'src/provider.dart';
export 'src/session.dart' show EdgeOneEngineBusyException;
