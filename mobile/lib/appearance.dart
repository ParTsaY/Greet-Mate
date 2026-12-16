import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'vibration_stub.dart' if (dart.library.js_interop) 'vibration_web.dart';

const palettes = {'Ирис': 0xff6533b2, 'Пион': 0xffde2476, 'Океан': 0xff1465ee};
final appearance = Appearance();

class Appearance extends ChangeNotifier {
  SharedPreferences? _store;
  int seed = palettes.values.first;
  bool dark = true, simple = false, touch = true;

  Future<void> load() async {
    try {
      final store = _store = await SharedPreferences.getInstance();
      seed = store.getInt('seed') ?? seed;
      dark = store.getBool('dark') ?? dark;
      simple = store.getBool('simple') ?? simple;
      touch = store.getBool('touch') ?? touch;
    } catch (_) {
      // Storage can be unavailable in private browsing.
    }
  }

  void update({int? color, bool? night, bool? contrast, bool? feedback}) {
    if (color != null) {
      seed = color;
      _store?.setInt('seed', seed);
    }
    if (night != null) {
      dark = night;
      _store?.setBool('dark', dark);
    }
    if (contrast != null) {
      simple = contrast;
      _store?.setBool('simple', simple);
    }
    if (feedback != null) {
      touch = feedback;
      _store?.setBool('touch', touch);
    }
    notifyListeners();
    pulse();
  }

  Future<void> pulse({bool match = false}) async {
    if (!touch) return;
    try {
      if (webPulse(match)) return;
      if (!match) return await HapticFeedback.selectionClick();
      await HapticFeedback.mediumImpact();
      await Future<void>.delayed(const Duration(milliseconds: 110));
      if (touch) await HapticFeedback.heavyImpact();
    } on PlatformException {
      // Haptics are optional.
    } on MissingPluginException {
      return;
    }
  }
}

class AppearanceButton extends StatelessWidget {
  const AppearanceButton({super.key});
  @override
  Widget build(BuildContext context) => IconButton.filledTonal(
    tooltip: 'Оформление и доступность',
    icon: const Icon(Icons.palette_outlined),
    onPressed: () => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => const _Settings(),
    ),
  );
}

class _Settings extends StatefulWidget {
  const _Settings();
  @override
  State<_Settings> createState() => _SettingsState();
}

class _SettingsState extends State<_Settings> {
  late double hue = HSVColor.fromColor(Color(appearance.seed)).hue;
  late bool custom = !palettes.containsValue(appearance.seed);
  Color get preview => HSVColor.fromAHSV(1, hue, .82, .9).toColor();

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: appearance,
    builder: (context, _) {
      final theme = Theme.of(context);
      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Оформление',
                      style: theme.textTheme.titleLarge,
                    ),
                  ),
                  const CloseButton(),
                ],
              ),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('Высокий контраст'),
                subtitle: const Text('Крупный текст, без фоновых эффектов'),
                value: appearance.simple,
                onChanged: (v) => appearance.update(contrast: v),
              ),
              if (!appearance.simple) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final entry in palettes.entries)
                      ChoiceChip(
                        label: Text(entry.key),
                        avatar: CircleAvatar(
                          backgroundColor: Color(entry.value),
                        ),
                        selected: !custom && appearance.seed == entry.value,
                        onSelected: (_) {
                          setState(() => custom = false);
                          appearance.update(color: entry.value);
                        },
                      ),
                    ChoiceChip(
                      label: const Text('Свой цвет'),
                      avatar: const Icon(Icons.tune, size: 18),
                      selected: custom,
                      onSelected: (_) {
                        setState(() => custom = true);
                        appearance.update(color: preview.toARGB32());
                      },
                    ),
                  ],
                ),
                if (custom) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      CircleAvatar(radius: 14, backgroundColor: preview),
                      const SizedBox(width: 10),
                      Text(
                        '#${preview.toARGB32().toRadixString(16).substring(2).toUpperCase()}',
                      ),
                    ],
                  ),
                  Semantics(
                    label: 'Оттенок',
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        Container(
                          height: 9,
                          margin: const EdgeInsets.symmetric(horizontal: 22),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(9),
                            gradient: LinearGradient(
                              colors: [
                                for (int i = 0; i <= 6; i++)
                                  HSVColor.fromAHSV(
                                    1,
                                    i * 60.0,
                                    .76,
                                    1,
                                  ).toColor(),
                              ],
                            ),
                          ),
                        ),
                        Slider(
                          value: hue,
                          max: 360,
                          activeColor: Colors.transparent,
                          inactiveColor: Colors.transparent,
                          thumbColor: theme.colorScheme.onSurface,
                          onChanged: (v) => setState(() => hue = v),
                          onChangeEnd: (_) =>
                              appearance.update(color: preview.toARGB32()),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('Тёмная тема'),
                value: appearance.dark,
                onChanged: (v) => appearance.update(night: v),
              ),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('Тактильный отклик'),
                value: appearance.touch,
                onChanged: (v) => appearance.update(feedback: v),
              ),
              if (!supportsPulse)
                const Text('Этот браузер не поддерживает вибрацию.')
              else if (appearance.touch)
                OutlinedButton.icon(
                  onPressed: () => appearance.pulse(match: true),
                  icon: const Icon(Icons.vibration),
                  label: const Text('Проверить вибрацию мэтча'),
                ),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Готово'),
              ),
            ],
          ),
        ),
      );
    },
  );
}
