import 'package:flutter/widgets.dart';

// The app only hosts integration_test/smoke_test.dart on iOS.
void main() {
  runApp(
    const Directionality(
      textDirection: TextDirection.ltr,
      child: Center(child: Text('edge_one iOS smoke')),
    ),
  );
}
