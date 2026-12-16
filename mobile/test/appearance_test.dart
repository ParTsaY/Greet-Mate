import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:greet_mate/appearance.dart';
import 'package:greet_mate/main.dart';
import 'package:greet_mate/design.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final mode in Brightness.values) {
    test(
      'High contrast navigation uses opposite foreground and background in $mode',
      () {
        final previous = appearance.simple;
        addTearDown(() => appearance.simple = previous);
        appearance.simple = true;
        final theme = appTheme(mode);
        final colors = theme.colorScheme;
        void check(Color foreground, Color background) {
          expect(
            (foreground.computeLuminance() - background.computeLuminance())
                .abs(),
            closeTo(1, .001),
          );
        }

        for (final active in [true, false]) {
          final states = <WidgetState>{if (active) WidgetState.selected};
          final tab = navigationTabStyle(colors, selected: active);
          final bg = tab.backgroundColor?.resolve(states) ?? colors.surface;
          check(tab.foregroundColor!.resolve(states)!, bg);
          check(tab.iconColor!.resolve(states)!, bg);
          final bar = theme.navigationBarTheme;
          check(
            bar.iconTheme!.resolve(states)!.color!,
            active ? bar.indicatorColor! : bar.backgroundColor!,
          );
          check(
            bar.labelTextStyle!.resolve(states)!.color!,
            bar.backgroundColor!,
          );
        }
        check(colors.onSecondaryContainer, colors.secondaryContainer);
        check(colors.onPrimary, colors.primary);
      },
    );
  }

  testWidgets('Settings apply and persist on a narrow phone', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    await appearance.load();
    const channel = MethodChannel('greet/platform');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(const GreetMateApp());
    await tester.pumpAndSettle();
    await tester.tap(find.byType(AppearanceButton));
    await tester.pumpAndSettle();
    for (final label in [
      'Пион',
      'Океан',
      'Свой цвет',
      'Высокий контраст',
      'Тёмная тема',
    ]) {
      final target = find.text(label);
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
    final saved = Appearance();
    await saved.load();
    expect(saved.simple, isTrue);
    expect(saved.dark, isFalse);
    expect(saved.seed, appearance.seed);
    for (final mode in Brightness.values) {
      final scheme = appTheme(mode).colorScheme;
      expect(
        (scheme.onSurface.computeLuminance() -
                scheme.surface.computeLuminance())
            .abs(),
        closeTo(1, .001),
      );
    }
  });
}
