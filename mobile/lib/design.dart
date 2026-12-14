import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'appearance.dart';

import 'api.dart';
import 'orbit.dart';

const purple = Color(0xff6533b2);
const ink = Color(0xff201633);
const pale = Color(0xfffaf6ff);
const lavender = Color(0xffe9dfff);

ButtonStyle navigationTabStyle(ColorScheme colors, {required bool selected}) {
  final foreground = selected ? colors.onPrimaryContainer : colors.onSurface;
  return TextButton.styleFrom(
    foregroundColor: foreground,
    iconColor: foreground,
    backgroundColor: selected ? colors.primaryContainer : null,
    padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
  );
}

ThemeData appTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final bg = dark ? Colors.black : Colors.white;
  final fg = dark ? Colors.white : Colors.black;
  final seed = Color(appearance.seed);
  final generated = ColorScheme.fromSeed(
    seedColor: seed,
    brightness: brightness,
    dynamicSchemeVariant: DynamicSchemeVariant.vibrant,
  );
  final colors = appearance.simple
      ? ColorScheme.fromSeed(
          seedColor: fg,
          brightness: brightness,
          dynamicSchemeVariant: DynamicSchemeVariant.monochrome,
          contrastLevel: 1,
          surface: bg,
          onSurface: fg,
          onSurfaceVariant: fg,
          primary: fg,
          onPrimary: bg,
          outlineVariant: fg,
          primaryContainer: fg,
          onPrimaryContainer: bg,
          secondaryContainer: fg,
          onSecondaryContainer: bg,
        )
      : seed != purple
      ? generated
      : ColorScheme.fromSeed(
          seedColor: purple,
          brightness: brightness,
          primary: dark ? const Color(0xffddbcff) : purple,
          onPrimary: dark ? const Color(0xff26123a) : Colors.white,
          primaryContainer: dark
              ? const Color(0xff41295b)
              : const Color(0xffead9ff),
          onPrimaryContainer: dark
              ? const Color(0xffeed9ff)
              : const Color(0xff331452),
          secondaryContainer: dark
              ? const Color(0xff39264c)
              : const Color(0xffebddfa),
          surfaceContainerHigh: dark
              ? const Color(0xff2d1e3d)
              : const Color(0xfff0e5f9),
          outlineVariant: dark
              ? const Color(0xff554065)
              : const Color(0xffdecce9),
          surface: dark ? const Color(0xff22162e) : Colors.white,
          onSurface: dark ? const Color(0xfff6efff) : ink,
        );

  final background = appearance.simple
      ? bg
      : Color.alphaBlend(
          seed.withValues(alpha: dark ? 0.13 : .045),
          dark ? const Color(0xff0a0910) : Colors.white,
        );
  final base = ThemeData(
    useMaterial3: true,
    fontFamily: 'Manrope',
    colorScheme: colors,
    scaffoldBackgroundColor: background,
    appBarTheme: AppBarTheme(
      backgroundColor: background,
      scrolledUnderElevation: 0,
    ),
    navigationBarTheme: NavigationBarThemeData(
      height: appearance.simple ? 80 : 66,
      backgroundColor: colors.surface,
      elevation: 0,
      indicatorColor: colors.primaryContainer,
      iconTheme: WidgetStateProperty.resolveWith(
        (states) => IconThemeData(
          color: states.contains(WidgetState.selected)
              ? colors.onPrimaryContainer
              : colors.onSurface,
        ),
      ),
      labelTextStyle: WidgetStatePropertyAll(
        TextStyle(
          color: colors.onSurface,
          fontWeight: FontWeight.w800,
          fontSize: 12,
        ),
      ),
    ),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(64, 48),
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: colors.surface,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: colors.outlineVariant),
      ),
    ),
  );
  return base.copyWith(
    textTheme: base.textTheme.copyWith(
      displaySmall: TextStyle(
        fontFamily: appearance.simple ? 'Manrope' : 'Unbounded',
        color: colors.onSurface,
        fontSize: 38,
        height: 1.16,
        fontWeight: FontWeight.w900,
        letterSpacing: -1.7,
      ),
      headlineMedium: TextStyle(
        fontFamily: appearance.simple ? 'Manrope' : 'Unbounded',
        color: colors.onSurface,
        fontSize: 27,
        height: 1.12,
        fontWeight: FontWeight.w900,
        letterSpacing: -.9,
      ),
      titleLarge: TextStyle(
        fontFamily: 'Manrope',
        color: colors.onSurface,
        fontSize: 21,
        fontWeight: FontWeight.w800,
      ),
      bodyLarge: TextStyle(
        fontFamily: 'Manrope',
        color: colors.onSurface,
        fontSize: 16,
        height: 1.5,
      ),
      bodyMedium: TextStyle(
        fontFamily: 'Manrope',
        color: colors.onSurface,
        fontSize: 14,
        height: 1.5,
      ),
    ),
  );
}

class Wordmark extends StatelessWidget {
  const Wordmark({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                colors.primary,
                Color.lerp(colors.primary, colors.primaryContainer, .35)!,
              ],
            ),
            borderRadius: BorderRadius.circular(13),
          ),
          child: Icon(
            Icons.auto_awesome_rounded,
            color: colors.onPrimary,
            size: 22,
          ),
        ),
        const SizedBox(width: 10),
        Text(
          'greet & mate',
          style: Theme.of(context).textTheme.titleLarge!.copyWith(
            fontFamily: appearance.simple ? 'Manrope' : 'Unbounded',
            fontSize: 17,
            fontWeight: FontWeight.w800,
            letterSpacing: -.45,
          ),
        ),
      ],
    );
  }
}

class PageWidth extends StatelessWidget {
  const PageWidth({
    super.key,
    required this.child,
    this.width = 900,
    this.padding = 22,
  });
  final Widget child;
  final double width;
  final double padding;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: width),
      child: SizedBox(
        width: double.infinity,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: padding),
          child: child,
        ),
      ),
    ),
  );
}

class Panel extends StatelessWidget {
  const Panel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(22),
  });
  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.alphaBlend(
              colors.primary.withValues(alpha: .045),
              colors.surface,
            ),
            colors.surface,
          ],
        ),
        border: Border.all(color: colors.outlineVariant.withValues(alpha: .65)),
        borderRadius: BorderRadius.circular(24),
      ),
      child: Padding(padding: padding, child: child),
    );
  }
}

class StatusPanel extends StatelessWidget {
  const StatusPanel({
    super.key,
    required this.icon,
    required this.title,
    this.description,
    this.action,
  });
  final IconData icon;
  final String title;
  final String? description;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Panel(
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: Theme.of(context).colorScheme.primary, size: 36),
          const SizedBox(height: 12),
          Text(
            title,
            style: Theme.of(context).textTheme.titleLarge,
            textAlign: TextAlign.center,
          ),
          if (description != null) ...[
            const SizedBox(height: 6),
            Text(description!, textAlign: TextAlign.center),
          ],
          if (action != null) ...[const SizedBox(height: 16), action!],
        ],
      ),
    ),
  );
}

const avatarColors = <String, (Color, Color)>{
  'iris': (Color(0xff955bfd), Color(0xff4b2087)),
  'peach': (Color(0xffd8799e), Color(0xff873755)),
  'mint': (Color(0xff5aa593), Color(0xff285f62)),
  'night': (Color(0xff636cbb), Color(0xff38315f)),
};

class Portrait extends StatefulWidget {
  const Portrait({
    super.key,
    required this.api,
    required this.person,
    this.blind = false,
    this.chatId,
    this.compact = false,
    this.prepared,
    this.managed = false,
  });
  final Api api;
  final Json person;
  final bool blind;
  final String? chatId;
  final bool compact;
  final Uint8List? prepared;
  final bool managed;

  @override
  State<Portrait> createState() => _PortraitState();
}

class _PortraitState extends State<Portrait> {
  Future<Uint8List>? _image;

  String? get _photoId => widget.person['photo_id'] as String?;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(Portrait oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.person['photo_id'] != _photoId ||
        oldWidget.blind != widget.blind ||
        oldWidget.chatId != widget.chatId) {
      _load();
    }
  }

  void _load() {
    _image =
        widget.managed ||
            widget.prepared != null ||
            _photoId == null ||
            (widget.blind && widget.chatId == null)
        ? null
        : widget.api.photo(
            _photoId!,
            mode: widget.blind ? 'BLIND' : 'NORMAL',
            chatId: widget.chatId,
          );
  }

  @override
  Widget build(BuildContext context) {
    final hidden = widget.blind;
    final scheme = Theme.of(context).colorScheme;
    final (start, end) = hidden
        ? (scheme.primaryContainer, scheme.surface)
        : avatarColors[widget.person['avatar']] ?? avatarColors['iris']!;
    final placeholder = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [start, end],
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (!widget.compact && !hidden)
            const OrbitArt(color: Color(0xffe6c6ff), background: true),
          Center(
            child: hidden
                ? (widget.compact
                      ? Icon(
                          Icons.blur_on_rounded,
                          color: scheme.primary,
                          size: 23,
                        )
                      : Icon(
                          Icons.blur_on_rounded,
                          color: scheme.primary,
                          size: 90,
                        ))
                : Text(
                    _initial(widget.person['name'] as String? ?? ''),
                    style: TextStyle(
                      fontSize: widget.compact ? 20 : 112,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                    ),
                  ),
          ),
        ],
      ),
    );
    if (widget.prepared != null && !hidden) {
      return Image.memory(
        widget.prepared!,
        fit: BoxFit.cover,
        excludeFromSemantics: true,
      );
    }
    if (_image == null) return placeholder;
    return FutureBuilder<Uint8List>(
      future: _image,
      builder: (_, snapshot) =>
          _image != null &&
              snapshot.connectionState == ConnectionState.done &&
              snapshot.hasData
          ? Image.memory(
              snapshot.data!,
              fit: BoxFit.cover,
              excludeFromSemantics: true,
            )
          : placeholder,
    );
  }

  String _initial(String name) =>
      name.trim().isEmpty ? '✦' : name.trim().characters.first.toUpperCase();
}

void showError(BuildContext context, Object error) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(
        error is ApiException
            ? error.message
            : 'Действие не выполнено. Повторите попытку.',
      ),
    ),
  );
}

Future<bool> confirmAction(
  BuildContext context,
  String title,
  String description,
  String action,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(description),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;
