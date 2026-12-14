import 'package:material_ui/material_ui.dart';

import 'account.dart';
import 'api.dart';
import 'chat.dart';
import 'design.dart';
import 'discovery.dart';
import 'orbit.dart';

void main() => runApp(const GreetMateApp());

class GreetMateApp extends StatefulWidget {
  const GreetMateApp({super.key});

  @override
  State<GreetMateApp> createState() => _GreetMateAppState();
}

class _GreetMateAppState extends State<GreetMateApp> {
  final _api = Api();
  Json? _profile;
  Json? _catalogue;
  ThemeMode _theme = ThemeMode.dark;

  Future<void> _signIn(String token) async {
    _api.token = token;
    try {
      final values = await Future.wait([
        _api.call('GET', '/users/me'),
        _api.call('GET', '/catalog'),
      ]);
      if (mounted) {
        setState(() {
          _profile = values.first;
          _catalogue = values.last;
        });
      }
    } catch (_) {
      _api.token = null;
      rethrow;
    }
  }

  Future<void> _signOut() async {
    try {
      await _api.call('POST', '/auth/logout');
    } finally {
      _api.token = null;
      _api.profileVersion = null;
      if (mounted) setState(() => _profile = null);
    }
  }

  Route<dynamic>? _route(RouteSettings settings) {
    if (settings.name == '/chat' &&
        _profile != null &&
        settings.arguments is String) {
      return MaterialPageRoute(
        settings: settings,
        builder: (_) => ChatPage(
          api: _api,
          chatId: settings.arguments as String,
          actor: _profile!['id'] as String,
        ),
      );
    }
    return null;
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Greet & Mate',
    debugShowCheckedModeBanner: false,
    locale: const Locale('ru'),
    supportedLocales: const [Locale('ru')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: appTheme(Brightness.light),
    darkTheme: appTheme(Brightness.dark),
    themeMode: _theme,
    onGenerateRoute: _route,
    home: _profile == null
        ? WelcomePage(api: _api, onSession: _signIn)
        : _Home(
            api: _api,
            profile: _profile!,
            catalogue: _catalogue!,
            onProfile: (profile) => setState(() => _profile = profile),
            onLogout: _signOut,
            onToggleTheme: (isDark) => setState(
              () => _theme = isDark ? ThemeMode.dark : ThemeMode.light,
            ),
          ),
  );
}

class _Home extends StatefulWidget {
  const _Home({
    required this.api,
    required this.profile,
    required this.catalogue,
    required this.onProfile,
    required this.onLogout,
    required this.onToggleTheme,
  });
  final Api api;
  final Json profile;
  final Json catalogue;
  final ValueChanged<Json> onProfile;
  final Future<void> Function() onLogout;
  final ValueChanged<bool> onToggleTheme;

  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> with SingleTickerProviderStateMixin {
  late final AnimationController _tabMotion = AnimationController(
    vsync: this,
    value: 1,
    duration: const Duration(milliseconds: 230),
  );

  @override
  void dispose() {
    _tabMotion.dispose();
    super.dispose();
  }

  int _index = 0;
  int _chatRevision = 0;

  static const _tabs = [
    (
      label: 'Лента',
      icon: Icons.explore_outlined,
      selected: Icons.explore_rounded,
    ),
    (
      label: 'Мэтчи',
      icon: Icons.favorite_border_rounded,
      selected: Icons.favorite_rounded,
    ),
    (
      label: 'Профиль',
      icon: Icons.person_outline,
      selected: Icons.person_rounded,
    ),
  ];

  void _select(int index) {
    if (index != _index && !MediaQuery.disableAnimationsOf(context)) {
      _tabMotion.forward(from: 0);
    }
    setState(() {
      _index = index;
      if (index == 1) _chatRevision++;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final wide = MediaQuery.sizeOf(context).width >= 720;
    return Scaffold(
      body: OrbitBackdrop(
        child: SafeArea(
          bottom: false,
          child: Column(
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  color: theme.colorScheme.surface,
                  border: Border(
                    bottom: BorderSide(
                      color: theme.colorScheme.outlineVariant.withValues(
                        alpha: .5,
                      ),
                    ),
                  ),
                ),
                child: PageWidth(
                  width: 1060,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Row(
                      children: [
                        const Wordmark(),
                        const Spacer(),
                        if (wide) ...[
                          for (var index = 0; index < _tabs.length; index++)
                            TextButton.icon(
                              onPressed: () => _select(index),
                              icon: Icon(
                                _index == index
                                    ? _tabs[index].selected
                                    : _tabs[index].icon,
                                size: 19,
                              ),
                              style: TextButton.styleFrom(
                                foregroundColor: _index == index
                                    ? theme.colorScheme.primary
                                    : theme.colorScheme.onSurface,
                                backgroundColor: _index == index
                                    ? theme.colorScheme.primaryContainer
                                    : null,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 15,
                                  vertical: 12,
                                ),
                              ),
                              label: Text(_tabs[index].label),
                            ),
                          const Spacer(),
                        ],
                        IconButton.filledTonal(
                          tooltip: dark ? 'Светлая тема' : 'Тёмная тема',
                          onPressed: () => widget.onToggleTheme(!dark),
                          icon: Icon(
                            dark
                                ? Icons.light_mode_outlined
                                : Icons.dark_mode_outlined,
                            size: 20,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              Expanded(
                child: AnimatedBuilder(
                  animation: _tabMotion,
                  builder: (context, child) {
                    final value = Curves.easeOutCubic.transform(
                      _tabMotion.value,
                    );
                    return Opacity(
                      opacity: .7 + .3 * value,
                      child: Transform.translate(
                        offset: Offset(0, 7 * (1 - value)),
                        child: child,
                      ),
                    );
                  },
                  child: IndexedStack(
                    index: _index,
                    children: [
                      DiscoveryTab(
                        api: widget.api,
                        profile: widget.profile,
                        catalogue: widget.catalogue,
                        onProfile: () => _select(2),
                        onMatch: (_) => setState(() => _chatRevision++),
                      ),
                      MatchesTab(
                        api: widget.api,
                        revision: _chatRevision,
                        active: _index == 1,
                      ),
                      ProfileTab(
                        api: widget.api,
                        profile: widget.profile,
                        catalogue: widget.catalogue,
                        onChange: widget.onProfile,
                        onLogout: () async {
                          try {
                            await widget.onLogout();
                          } catch (_) {
                            // The local session is cleared even when the server is unreachable.
                          }
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      bottomNavigationBar: wide
          ? null
          : NavigationBar(
              selectedIndex: _index,
              onDestinationSelected: _select,
              destinations: [
                for (final tab in _tabs)
                  NavigationDestination(
                    icon: Icon(tab.icon),
                    selectedIcon: Icon(tab.selected),
                    label: tab.label,
                  ),
              ],
            ),
    );
  }
}
