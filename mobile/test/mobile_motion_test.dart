import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:greet_mate/api.dart';
import 'package:greet_mate/design.dart';
import 'package:greet_mate/discovery.dart';

class _Feed extends Api {
  final photos = <String>[];
  int actions = 0;
  bool slow = false;
  bool fail = false;
  @override
  Future<Json> call(
    String method,
    String path, {
    Json? body,
    Map<String, String>? query,
    bool versioned = false,
  }) async {
    if (path.startsWith("/users/me/search-preferences/")) {
      return {"min_age": 18, "max_age": 99, "tags": <String>[]};
    }
    if (path == '/recommendations') {
      return {
        'items': [
          for (var i = 1; i <= (slow ? 1 : 3); i++)
            {
              'id': '$i',
              'name': 'Анна $i',
              'age': 24,
              'city': 'Петрозаводск',
              'goal': 'talk',
              'bio': 'Люблю кино и прогулки',
              'photo_id': '$i',
            },
        ],
      };
    }
    actions++;
    if (slow) await Future<void>.delayed(const Duration(seconds: 3));
    if (fail) throw const ApiException('Тестовая ошибка');
    return {'chat_id': body?['action_type'] == 'PASS' ? null : '1'};
  }

  @override
  Future<Uint8List> photo(
    String id, {
    String mode = 'NORMAL',
    String? chatId,
  }) async {
    photos.add(id);
    throw const ApiException('Нет фото');
  }
}

Future<void> _mountFeed(WidgetTester tester, _Feed api, Size size) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: appTheme(Brightness.dark),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(size.width == 320 ? 1.25 : 1)),
        child: child!,
      ),
      home: Scaffold(
        appBar: AppBar(),
        bottomNavigationBar: const SizedBox(height: 66),
        body: DiscoveryTab(
          api: api,
          profile: {
            'demo': api.slow,
            'id': '0',
            'name': 'Я',
            'status': 'ACTIVE',
            'city': 'Петрозаводск',
            'goal': 'talk',
          },
          catalogue: const {
            'goals': {'talk': 'Общение'},
          },
          onProfile: () {},
          onMatch: (_) {},
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Pass tracks the finger and clears the card once', (
    tester,
  ) async {
    const size = Size(390, 844);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final api = _Feed();
    await _mountFeed(tester, api, size);
    final title = find.text('Анна 1, 24');
    final finger = await tester.startGesture(
      tester.getCenter(find.byType(Portrait).first),
    );
    await finger.moveBy(const Offset(-30, 0));
    await tester.pump();
    final x = tester.getTopLeft(title).dx;
    await finger.moveBy(const Offset(-85, 0));
    await tester.pump();
    expect(tester.getTopLeft(title).dx, closeTo(x - 85, .1));
    expect(find.text('Анна 2, 24'), findsOneWidget);
    await finger.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(tester.getTopLeft(title).dx, lessThan(x - 85));
    await tester.pumpAndSettle();
    expect(api.actions, 1);
    expect(title, findsNothing);
    expect(find.text('Анна 2, 24'), findsOneWidget);
    await tester.tap(find.text('Пропустить'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('Анна 3, 24'), findsOneWidget);
    await tester.tap(find.text('Пропустить'));
    await tester.pump(const Duration(milliseconds: 160));
    await tester.pump();
    expect(find.text('Анна 2, 24'), findsNothing);
    expect(api.actions, 2);
    expect(find.text('Это мэтч!'), findsNothing);
    await tester.pumpAndSettle();
  });
  testWidgets('A rejected pass restores the original profile', (tester) async {
    const size = Size(390, 844);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final api = _Feed()..fail = true;
    await _mountFeed(tester, api, size);
    await tester.tap(find.text('Пропустить'));
    await tester.pumpAndSettle();
    expect(find.text('Анна 1, 24'), findsOneWidget);
    expect(find.text('Тестовая ошибка'), findsOneWidget);
    expect(api.actions, 1);
  });

  for (final fail in [false, true]) {
    testWidgets('Last demo card responds before slow server (error=$fail)', (
      tester,
    ) async {
      const size = Size(360, 640);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final api = _Feed()
        ..slow = true
        ..fail = fail;
      await _mountFeed(tester, api, size);
      await tester.tap(find.text('Лайк'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 110));
      expect(find.text('Отправляем лайк…'), findsOneWidget);
      expect(find.text('Это мэтч!'), findsNothing);
      expect(find.text('Сказать привет'), findsNothing);
      expect(find.text('Анна 1, 24'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('Это мэтч!'), findsNothing);
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text(fail ? 'Не отправлено' : 'Это мэтч!'), findsOneWidget);
      expect(find.text('Сказать привет'), fail ? findsNothing : findsOneWidget);
      await tester.tap(find.text('Продолжить просмотр'));
      await tester.pumpAndSettle();
      expect(api.actions, 1);
      expect(find.text('Лайк').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final size in [
    const Size(320, 568),
    const Size(360, 640),
    const Size(390, 844),
    const Size(430, 932),
    const Size(844, 390),
    const Size(1280, 800),
  ]) {
    testWidgets('Swipe, match and blind layout at $size', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final api = _Feed();
      await _mountFeed(tester, api, size);
      expect(api.photos, ['1', '2']);
      expect(find.text('Лайк').hitTestable(), findsOneWidget);
      final card = find.byType(Portrait).first;
      final center = tester.getCenter(card);
      expect(
        find
            .byKey(const ValueKey('feed-swipe'))
            .hitTestable(at: Alignment.topCenter),
        findsOneWidget,
      );
      expect(center.dy, lessThan(tester.getTopLeft(find.text('Лайк')).dy - 20));
      await tester.dragFrom(center, const Offset(42, 0));
      await tester.pumpAndSettle();
      expect(api.actions, 0);
      await tester.dragFrom(center, const Offset(118, 0));
      await tester.pumpAndSettle();
      expect(api.actions, 1);
      expect(find.text('Это мэтч!'), findsOneWidget);
      await tester.ensureVisible(find.text('Продолжить просмотр'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Продолжить просмотр'));
      await tester.pumpAndSettle();
      expect(find.text('Анна 2, 24'), findsOneWidget);
      final count = api.photos.length;
      await tester.tap(find.textContaining('Blind').first);
      await tester.pumpAndSettle();
      expect(api.photos.length, count);
      expect(tester.takeException(), isNull);
    });
  }
}
