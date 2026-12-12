import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';

import 'account.dart';
import 'account_security.dart';
import 'api.dart';
import 'chat.dart';
import 'design.dart';
import 'discovery.dart';
import 'inbox.dart';
import 'platform.dart' as platform;

void main() => runApp(const GreetMateApp());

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
  ThemeMode _theme = ThemeMode.system;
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
      onToggleTheme: (isDark) =>
          setState(() => _theme = isDark ? ThemeMode.dark : ThemeMode.light),
    );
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
    navigatorKey: _navigator,
    onGenerateRoute: _route,
    home: _startPage(),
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
    required this.onToggleTheme,
  });
  final Api api;
  final Json profile;
  final Json catalogue;
  final ValueChanged<Json> onProfile;
  final Future<void> Function() onLogout;
  final Future<void> Function() onDeleted;
  final ValueChanged<bool> onToggleTheme;

  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> {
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
      body: SafeArea(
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
                        tooltip: 'Уведомления',
                        onPressed: _openInbox,
                        icon: Badge.count(
                          count: _notifications,
                          isLabelVisible: _notifications > 0,
                          child: const Icon(Icons.notifications_none_outlined),
                        ),
                      ),
                      const SizedBox(width: 6),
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
          ],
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
