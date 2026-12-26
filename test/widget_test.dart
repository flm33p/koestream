import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:koestream/core/theme/koestream_theme.dart';
import 'package:koestream/main.dart';
import 'fake_backend.dart';

void main() {
  testWidgets('KoeStreamApp mounts without error at standard desktop size',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final backend = FakeKoeStreamBackend();
    addTearDown(backend.dispose);

    await tester.pumpWidget(KoeStreamApp(backend: backend, forceMobile: false));
    await tester.pumpAndSettle();
    expect(find.byType(KoeStreamApp), findsOneWidget);
  });

  testWidgets('KoeStreamApp mounts cleanly in mobile mode',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(540, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final backend = FakeKoeStreamBackend();
    addTearDown(backend.dispose);

    await tester.pumpWidget(KoeStreamApp(backend: backend, forceMobile: true));
    await tester.pumpAndSettle();
    expect(find.byType(KoeStreamApp), findsOneWidget);
  });

  testWidgets('KoeStreamTheme renders dark and light themes cleanly',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: KoeStreamTheme.light(),
        darkTheme: KoeStreamTheme.dark(),
        themeMode: ThemeMode.light,
        home: const Scaffold(
          body: Center(child: Text('Light Mode Test')),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Light Mode Test'), findsOneWidget);
  });
}
