import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';

import 'appearance.dart';

import 'account.dart';
import 'account_security.dart';
import 'api.dart';
import 'chat.dart';
import 'design.dart';
import 'discovery.dart';
import 'inbox.dart';
import 'platform.dart' as platform;
import 'orbit.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await appearance.load();
  runApp(const GreetMateApp());
}

class GreetMateApp extends StatefulWidget {
  const GreetMateApp({super.key});

  @override
  State<GreetMateApp> createState() => _GreetMateAppState();
}

class _GreetMateAppState extends State<GreetMateApp> {
  final _api = Api();
  final _navigator = GlobalKey<NavigatorState>();
  Json? _profile;
  Json? _catalogue;
  bool _restoring = true;
  String? _restoreError;

  @override
  void initState() {
    super.initState();
    _api.onUnauthorized = () {
      if (_profile != null) unawaited(_clearSession());
    };
    _restore();
  }

  Future<void> _restore() async {
    setState(() {
      _restoring = true;
      _restoreError = null;
    });
    try {
      _api.token = await platform.readSession();
      if (kIsWeb || _api.token != null) await _loadAccount();
    } on ApiException catch (error) {
      if (error.status == 401) {
        await _clearSession();
      } else if (mounted) {
        _restoreError = error.message;
      }
    } catch (error) {
      if (mounted) _restoreError = 'Не удалось восстановить вход.';
    } finally {
      if (mounted) setState(() => _restoring = false);
    }
  }

  Future<void> _loadAccount() async {
    final values = await Future.wait([
      _api.call('GET', '/users/me'),
      _api.call('GET', '/catalog'),
    ]);
    if (mounted) {
      _api.accountId = values.first['id'] as String;
      setState(() {
        _profile = values.first;
        _catalogue = values.last;
      });
    }
  }

  Future<void> _signIn(String token) async {
    _api.token = kIsWeb ? null : token;
    await platform.saveSession(_api.token);
    await _loadAccount();
  }

  Future<void> _signOut() async {
    try {
      await _api.call('POST', '/auth/logout');
    } on ApiException catch (error) {
      if (error.status != 401) rethrow;
    }
    await _clearSession();
  }

  Future<void> _clearSession() async {
    _api.token = null;
    _api.accountId = null;
    _api.profileVersion = null;
    if (mounted) {
      _navigator.currentState?.popUntil((route) => route.isFirst);
      setState(() => _profile = null);
    }
    try {
      await platform.saveSession(null);
    } catch (_) {
      // The server has already invalidated this session.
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

  Widget _startPage() {
    if (_restoring) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_restoreError != null) {
      return Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_restoreError!),
              const SizedBox(height: 8),
              FilledButton(onPressed: _restore, child: const Text('Повторить')),
            ],
          ),
        ),
      );
    }
    final profile = _profile;
    if (profile == null) return WelcomePage(api: _api, onSession: _signIn);
    if (profile['email_verified'] != true) {
      return VerifyEmailPage(
        api: _api,
        email: profile['email'] as String,
        onVerified: _loadAccount,
        onLogout: _signOut,
      );
    }
    return _Home(
      key: ValueKey(profile['id']),
      api: _api,
      profile: profile,
      catalogue: _catalogue!,
      onProfile: (value) => setState(() => _profile = value),
      onLogout: _signOut,
      onDeleted: _clearSession,
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: appearance,
    builder: (context, _) => MaterialApp(
      title: 'Greet & Mate',
      debugShowCheckedModeBanner: false,
      locale: const Locale('ru'),
      supportedLocales: const [Locale('ru')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: appTheme(Brightness.light),
      darkTheme: appTheme(Brightness.dark),
      themeMode: appearance.dark ? ThemeMode.dark : ThemeMode.light,
      themeAnimationDuration: appearance.simple
          ? Duration.zero
          : const Duration(milliseconds: 220),
      builder: (context, child) {
        final media = MediaQuery.of(context);
        if (!appearance.simple) return MediaQuery(data: media, child: child!);
        return MediaQuery(
          data: media.copyWith(
            highContrast: true,
            disableAnimations: true,
            boldText: true,
            textScaler: media.textScaler.clamp(minScaleFactor: 1.25),
          ),
          child: child!,
        );
      },
      onGenerateRoute: _route,
      navigatorKey: _navigator,
      home: _startPage(),
    ),
  );
}

class _Home extends StatefulWidget {
  const _Home({
    super.key,
    required this.api,
    required this.profile,
    required this.catalogue,
    required this.onProfile,
    required this.onLogout,
    required this.onDeleted,
  });
  final Api api;
  final Json profile;
  final Json catalogue;
  final ValueChanged<Json> onProfile;
  final Future<void> Function() onLogout;
  final Future<void> Function() onDeleted;

  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> with SingleTickerProviderStateMixin {
  late final AnimationController _tabMotion = AnimationController(
    vsync: this,
    value: 1,
    duration: const Duration(milliseconds: 230),
  );

  int _index = 0;
  int _chatRevision = 0;
  int _notifications = 0;
  String? _inboxCursor;
  bool _polling = false;
  late final Timer _inboxPoll;

  @override
  void initState() {
    super.initState();
    _pollInbox();
    _inboxPoll = Timer.periodic(
      const Duration(seconds: 5),
      (_) => _pollInbox(),
    );
  }

  @override
  void dispose() {
    _inboxPoll.cancel();
    _tabMotion.dispose();
    super.dispose();
  }

  Future<void> _pollInbox() async {
    if (_polling) return;
    _polling = true;
    final oldCursor = _inboxCursor;
    try {
      final result = await widget.api.call(
        'GET',
        '/notifications',
        query: {'since': ?oldCursor},
      );
      if (!mounted) return;
      setState(() {
        _inboxCursor = result['cursor'] as String;
        _notifications = result['unread_count'] as int;
      });
      if (oldCursor != null) {
        for (final event in items(
          result,
        ).where((event) => event['read'] == false)) {
          await platform.showNotification(
            event['id'] as String,
            notificationTitle(event),
          );
        }
      }
    } catch (_) {
      // An interrupted poll retries on the next tick.
    } finally {
      _polling = false;
    }
  }

  Future<void> _openInbox() async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => InboxPage(api: widget.api)));
    if (mounted) await _pollInbox();
  }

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
    if (index != _index) appearance.pulse();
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

    final wide =
        MediaQuery.sizeOf(context).width >= (appearance.simple ? 1000 : 800);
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
                        const Flexible(child: FittedBox(child: Wordmark())),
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
                              style: navigationTabStyle(
                                theme.colorScheme,
                                selected: _index == index,
                              ),
                              label: Text(_tabs[index].label),
                            ),
                          const Spacer(),
                        ],
                        IconButton.filledTonal(
                          tooltip: 'Уведомления',
                          onPressed: _openInbox,
                          icon: Badge.count(
                            count: _notifications,
                            isLabelVisible: _notifications > 0,
                            child: const Icon(
                              Icons.notifications_none_outlined,
                            ),
                          ),
                        ),
                        const AppearanceButton(),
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
                    return Transform.translate(
                      offset: Offset(0, 7 * (1 - value)),
                      child: child,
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
                        onLogout: widget.onLogout,
                        onDeleted: widget.onDeleted,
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
