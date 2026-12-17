import 'package:control/app.dart';
import 'package:control/core/models/device.dart';
import 'package:control/core/state/control_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('Desktop Receiver shows inline QR and Receiver tabs',
      (tester) async {
    final controller = ControlController(
      localPlatform: DevicePlatform.linux,
      localDeviceName: 'TestHost',
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      ControlApp(
        controller: controller,
        autoStartServices: false,
      ),
    );

    expect(find.text('TestHost'), findsOneWidget);
    expect(find.text('Scan this QR code from your phone once to pair'),
        findsOneWidget);
    expect(find.text('LAN Diagnostics'), findsOneWidget);
    expect(find.text('Receiver'), findsOneWidget);
    expect(find.text('Files'), findsOneWidget);
    expect(find.text('Activity'), findsOneWidget);
    expect(find.text('Mirror'), findsOneWidget);
    expect(find.text('Control'), findsNothing);

    await tester.tap(find.byIcon(Icons.folder_shared));
    await tester.pumpAndSettle();
    expect(find.text('No file transfers in queue yet.'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.sync));
    await tester.pumpAndSettle();
    expect(find.textContaining('Receiver Session Log'), findsOneWidget);
  });

  testWidgets('Mobile Controller shows QR scanner button and Control tab',
      (tester) async {
    final controller = ControlController(
      localPlatform: DevicePlatform.android,
      localDeviceName: 'PixelPhone',
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      ControlApp(
        controller: controller,
        autoStartServices: false,
      ),
    );

    expect(find.text('PixelPhone'), findsOneWidget);
    expect(find.text('Scan Receiver QR'), findsOneWidget);
    expect(find.text('Auto-connect on same Wi-Fi'), findsOneWidget);
    expect(find.text('Receivers'), findsOneWidget);
    expect(find.byIcon(Icons.mouse), findsOneWidget);
    expect(find.text('Files'), findsOneWidget);
    expect(find.text('Sync'), findsOneWidget);
    expect(find.text('Mirror'), findsOneWidget);
  });
}
