import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'appearance.dart';

import 'api.dart';
import 'daily_card.dart';
import 'design.dart';
import 'orbit.dart';

class DiscoveryTab extends StatefulWidget {
  const DiscoveryTab({
    super.key,
    required this.api,
    required this.profile,
    required this.catalogue,
    required this.onProfile,
    required this.onMatch,
  });
  final Api api;
  final Json profile;
  final Json catalogue;
  final VoidCallback onProfile;
  final ValueChanged<String> onMatch;

  @override
  State<DiscoveryTab> createState() => _DiscoveryTabState();
}

typedef _Reaction = ({String? chat, Object? error});

typedef Filters = ({int min, int max, List<String> tags, String? city});
const Filters defaultFilters = (min: 18, max: 99, tags: [], city: null);

Filters _filterFrom(Json data) => (
  min: data['min_age'] as int,
  max: data['max_age'] as int,
  tags: strings(data['tags']),
  city: data['city'] as String?,
);

class _DiscoveryTabState extends State<DiscoveryTab>
    with SingleTickerProviderStateMixin {
  String _mode = 'NORMAL';
  final Map<String, Filters> _filters = {};
  List<Json> _cards = [];
  bool _loading = true;
  bool _reacting = false;
  bool _savingFilters = false;
  bool _waiting = false;
  Object? _error;
  int _requestNumber = 0;
  late final _drag = AnimationController.unbounded(vsync: this);
  final _photos = <String, Uint8List>{};
  final _revealing = ValueNotifier(false);
  final _direction = ValueNotifier(0);
  final _deckKey = GlobalKey();

  double get _deckWidth =>
      _deckKey.currentContext?.size?.width ?? MediaQuery.sizeOf(context).width;

  void _trackDrag() {
    _revealing.value = _drag.value != 0;
    if (!_reacting || _drag.value == 0) {
      _direction.value = _drag.value.abs() < 24 ? 0 : _drag.value.sign.toInt();
    }
  }

  // Keep only the current and next public feed portraits. Blind never preloads.
  Future<void> _warmPhotos(int request) async {
    if (_blind) return;
    final ids = _cards
        .take(2)
        .map((card) => card['photo_id'])
        .whereType<String>()
        .toList();
    _photos.removeWhere((key, _) => !ids.contains(key));
    for (final id in ids) {
      if (_photos.containsKey(id)) continue;
      try {
        final bytes = await widget.api.photo(id);
        if (!mounted || request != _requestNumber || _blind) return;
        setState(() => _photos[id] = bytes);
        await precacheImage(MemoryImage(bytes), context, onError: (_, _) {});
        if (!mounted || request != _requestNumber) return;
      } catch (_) {
        // A missing photo leaves the avatar visible.
      }
    }
  }

  void _springBack() {
    if (_reacting) return;
    _drag.animateTo(
      0,
      duration: const Duration(milliseconds: 165),
      curve: Curves.easeOutCubic,
    );
  }

  bool get _blind => _mode == 'BLIND';
  bool get _active => widget.profile['status'] == 'ACTIVE';
  Filters get _filter => _filters[_mode] ?? defaultFilters;

  @override
  void initState() {
    super.initState();
    _drag.addListener(_trackDrag);
    _load();
  }

  @override
  void dispose() {
    _drag.dispose();
    _revealing.dispose();
    _direction.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(DiscoveryTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.profile != widget.profile) _load();
  }

  Future<void> _load() async {
    final request = ++_requestNumber;
    _photos.clear();
    if (!_active) return;
    setState(() {
      _loading = true;
      _error = null;
      _drag.value = 0;
    });
    try {
      final mode = _mode;
      final data = await Future.wait([
        widget.api.call('GET', '/users/me/search-preferences/$mode'),
        widget.api.call('GET', '/recommendations', query: {'mode': mode}),
      ]);
      if (mounted && request == _requestNumber) {
        setState(() {
          _filters[mode] = _filterFrom(data.first);
          _cards = items(data.last);
        });
        _warmPhotos(request);
      }
    } catch (error) {
      if (mounted && request == _requestNumber) setState(() => _error = error);
    } finally {
      if (mounted && request == _requestNumber) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _editFilters() async {
    final mode = _mode;
    if (_reacting) return;
    final result = await showDialog<Filters>(
      context: context,
      builder: (_) => FilterDialog(
        filter: _filter,
        choices: strings(widget.catalogue['tags']),
        cities: strings(widget.catalogue['cities']),
      ),
    );
    if (result == null || !mounted) return;
    setState(() => _savingFilters = true);
    try {
      final saved = await widget.api.call(
        'PUT',
        '/users/me/search-preferences/$mode',
        body: {
          'city': result.city,
          'min_age': result.min,
          'max_age': result.max,
          'tags': result.tags,
        },
      );
      if (!mounted) return;
      _filters[mode] = _filterFrom(saved);
      await _load();
    } catch (error) {
      if (mounted) showError(context, error);
    } finally {
      if (mounted) setState(() => _savingFilters = false);
    }
  }

  Future<void> _openDaily() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DailyCardPage(api: widget.api, mode: _mode),
      ),
    );
    if (mounted) await _load();
  }

  Future<void> _react(String action, {double velocity = 0}) async {
    if (_cards.isEmpty || _reacting || _loading || _savingFilters) return;
    appearance.pulse();
    final person = _cards.first;
    final generation = _requestNumber;
    final photo = _photos[person['photo_id']];
    final motion = !MediaQuery.disableAnimationsOf(context);
    final demoLike = action == 'LIKE' && widget.profile['demo'] == true;
    final last = _cards.length == 1;
    final slide = motion && !demoLike && (!last || action == 'PASS');
    final width = _deckWidth;
    final target = slide ? (action == 'LIKE' ? width : -width) : 0.0;
    final remaining = ((target - _drag.value).abs() / width).clamp(0.0, 1.0);
    final flick = velocity.abs() > 850 && velocity.sign == target.sign;
    final duration = ((width > 600 ? 330 : 265) * remaining * (flick ? .72 : 1))
        .round()
        .clamp(110, 330);
    // Keep the existing card layers intact during the gesture.
    _reacting = true;
    final slow = Timer(const Duration(milliseconds: 450), () {
      if (mounted && _reacting) setState(() => _waiting = true);
    });

    // A demo like begins locally. Only the server can confirm a match.
    final request = widget.api
        .call(
          'PUT',
          '/users/${person['id']}/reaction',
          body: {'mode': _mode, 'action_type': action},
        )
        .then<_Reaction>((response) {
          final id = response['chat_id'] as String?;
          if (id != null && mounted && generation == _requestNumber) {
            appearance.pulse(match: true);
          }
          return (chat: id, error: null);
        }, onError: (Object error) => (chat: null, error: error));
    try {
      final preview = demoLike ? _showMatch(person, request, photo) : null;
      if (motion && (slide || _drag.value != 0)) {
        await _drag
            .animateTo(
              target,
              duration: Duration(milliseconds: slide ? duration : 190),
              curve: !slide || flick
                  ? Curves.easeOutQuad
                  : const Cubic(.22, .38, .42, 1),
            )
            .orCancel;
      }
      final result = await request;
      slow.cancel();
      if (!mounted || generation != _requestNumber) return;
      if (_waiting) setState(() => _waiting = false);
      final chatId = result.chat;
      final open = preview != null
          ? await preview
          : chatId != null
          ? await _showMatch(person, request, photo, confirmed: true)
          : false;
      if (!mounted || generation != _requestNumber) return;
      if (result.error != null) {
        if (slide) {
          await _drag
              .animateTo(
                0,
                duration: const Duration(milliseconds: 280),
                curve: Curves.easeOutQuad,
              )
              .orCancel;
        }
        if (mounted && !demoLike) showError(context, result.error!);
        return;
      }
      _drag.value = 0;

      if (chatId != null) widget.onMatch(chatId);
      if (open == true && chatId != null) {
        Navigator.of(context).pushNamed('/chat', arguments: chatId);
      }
      if (last) {
        await _load();
      } else {
        setState(() => _cards.removeAt(0));
        _warmPhotos(++_requestNumber);
      }
    } on TickerCanceled {
      return;
    } catch (error) {
      if (mounted) showError(context, error);
    } finally {
      slow.cancel();
      if (mounted) {
        setState(() {
          _waiting = false;
          _reacting = false;

          _drag.value = 0;
        });
      }
    }
  }

  Future<bool?> _showMatch(
    Json person,
    Future<_Reaction> request,
    Uint8List? photo, {
    bool confirmed = false,
  }) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    final profile = widget.profile;
    final blind = _blind;
    return showGeneralDialog<bool>(
      context: context,
      barrierDismissible: true,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierColor: Colors.black.withValues(alpha: .62),
      transitionDuration: reduced
          ? Duration.zero
          : const Duration(milliseconds: 380),
      transitionBuilder: (context, animation, _, child) {
        if (reduced) return child;
        final eased = animation.drive(CurveTween(curve: Curves.easeInOutSine));
        return FadeTransition(
          opacity: eased,
          child: ScaleTransition(
            scale: Tween(begin: .94, end: 1.0).animate(eased),
            child: child,
          ),
        );
      },
      pageBuilder: (context, animation, secondary) {
        final scheme = Theme.of(context).colorScheme;
        final accent = scheme.primary;
        final text = scheme.onSurface;
        Widget portrait(Json profile) => Container(
          width: 79,
          height: 94,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(22),
            boxShadow: [
              BoxShadow(color: accent.withValues(alpha: .28), blurRadius: 8),
            ],
          ),
          foregroundDecoration: BoxDecoration(
            border: Border.all(color: accent, width: 2),
            borderRadius: BorderRadius.circular(22),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(22),
            child: Portrait(
              api: widget.api,
              prepared: identical(profile, person) ? photo : null,
              person: blind ? const <String, dynamic>{} : profile,
              blind: blind,
              compact: true,
            ),
          ),
        );
        return SafeArea(
          child: Dialog(
            elevation: 0,
            backgroundColor: Colors.transparent,
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 20,
              vertical: 24,
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 414),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(0, -.5),
                    radius: .85,
                    colors: [
                      appearance.simple
                          ? scheme.surface
                          : scheme.primaryContainer,
                      scheme.surface,
                    ],
                  ),
                  border: Border.all(color: scheme.outline),
                  borderRadius: BorderRadius.circular(30),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x70090010),
                      blurRadius: 16,
                      offset: Offset(0, 15),
                    ),
                  ],
                ),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(19, 16, 19, 13),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (!appearance.simple)
                        MatchOrbit(
                          left: portrait(profile),
                          right: portrait(person),
                        ),
                      FutureBuilder<_Reaction>(
                        future: request,
                        builder: (context, snapshot) {
                          final failed = snapshot.data?.error != null;
                          final pending = !confirmed && !snapshot.hasData;
                          final matched =
                              confirmed || snapshot.data?.chat != null;
                          return TweenAnimationBuilder<double>(
                            key: ValueKey((pending, matched, failed)),
                            tween: Tween(begin: 0, end: 1),
                            duration: reduced
                                ? Duration.zero
                                : const Duration(milliseconds: 300),
                            curve: Curves.easeInOutSine,
                            builder: (context, t, child) => Opacity(
                              opacity: t,
                              child: Transform.translate(
                                offset: Offset(0, 6 * (1 - t)),
                                child: child,
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Semantics(
                                  liveRegion: true,
                                  child: Text(
                                    matched
                                        ? 'Это мэтч!'
                                        : failed
                                        ? 'Не отправлено'
                                        : pending
                                        ? 'Ваш лайк'
                                        : 'Лайк отправлен',
                                    textAlign: TextAlign.center,
                                    style: Theme.of(context)
                                        .textTheme
                                        .headlineMedium!
                                        .copyWith(color: text),
                                  ),
                                ),
                                const SizedBox(height: 10),
                                ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    minHeight: 42,
                                  ),
                                  child: Center(
                                    child: Text(
                                      matched
                                          ? 'Вы и ${person['name']} понравились друг другу.'
                                          : failed
                                          ? snapshot.data!.error.toString()
                                          : pending
                                          ? 'Отправляем лайк…'
                                          : 'Ждём ответного лайка.',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        color: text,
                                        fontSize: 15,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 16),
                                if (matched)
                                  FilledButton.icon(
                                    style: FilledButton.styleFrom(
                                      backgroundColor: accent,
                                      foregroundColor: scheme.onPrimary,
                                    ),
                                    onPressed: () =>
                                        Navigator.pop(context, true),
                                    icon: const Icon(
                                      Icons.chat_bubble_outline_rounded,
                                      size: 19,
                                    ),
                                    label: const Text('Сказать привет'),
                                  )
                                else
                                  SizedBox(
                                    height: 48,
                                    child: Center(
                                      child: pending && !reduced
                                          ? const LinearProgressIndicator(
                                              semanticsLabel: 'Отправка лайка',
                                            )
                                          : Icon(
                                              failed
                                                  ? Icons.cloud_off
                                                  : Icons.favorite_outline,
                                            ),
                                    ),
                                  ),
                              ],
                            ),
                          );
                        },
                      ),
                      const SizedBox(height: 3),
                      TextButton(
                        style: TextButton.styleFrom(foregroundColor: text),
                        onPressed: () => Navigator.pop(context, false),
                        child: const Text('Продолжить просмотр'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _details(Json person) async {
    if (_reacting) return;
    final blocked = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (context) => FractionallySizedBox(
        heightFactor: .85,
        child: PageWidth(
          width: 580,
          child: ListView(
            padding: const EdgeInsets.only(bottom: 20),
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(20),
                child: SizedBox(
                  height: 260,
                  child: Portrait(
                    api: widget.api,
                    person: person,
                    blind: _blind,
                  ),
                ),
              ),
              const SizedBox(height: 14),
              PersonInfo(
                person: person,
                goals: widget.catalogue['goals'] as Json,
              ),
              const SizedBox(height: 14),
              OutlinedButton.icon(
                onPressed: () async {
                  final ok = await confirmAction(
                    context,
                    'Заблокировать контакт?',
                    'Вы перестанете видеть анкеты друг друга. Общие чаты закроются.',
                    'Заблокировать',
                  );
                  if (!context.mounted || !ok) return;
                  try {
                    await widget.api.call(
                      'PUT',
                      '/users/${person['id']}/block',
                    );
                    if (context.mounted) Navigator.pop(context, true);
                  } catch (error) {
                    if (context.mounted) showError(context, error);
                  }
                },
                icon: const Icon(Icons.block),
                label: const Text('Заблокировать'),
              ),
            ],
          ),
        ),
      ),
    );
    if (mounted && blocked == true) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final size = MediaQuery.sizeOf(context);
    final wide = size.width >= 780 && size.height >= 510;
    final compact = size.height < 700 || size.width < 360;
    final short = !wide && _active && (size.height < 625 || size.width < 360);
    final modes = SegmentedButton<String>(
      showSelectedIcon: !short,
      segments: [
        const ButtonSegment(value: 'NORMAL', label: Text('Обычный')),
        ButtonSegment(
          value: 'BLIND',
          label: Text(short ? 'Blind' : 'Blind Chemistry'),
        ),
      ],
      selected: {_mode},
      onSelectionChanged: _reacting || _savingFilters
          ? null
          : (modes) {
              if (_reacting || _mode == modes.first) return;
              setState(() => _mode = modes.first);
              _load();
            },
    );
    final filters = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: 'Анкета дня',
          onPressed: _reacting || _savingFilters ? null : _openDaily,
          icon: const Icon(Icons.auto_awesome_outlined),
        ),
        IconButton.filledTonal(
          tooltip: 'Фильтры',
          onPressed: _reacting || _savingFilters || _loading
              ? null
              : _editFilters,
          icon: const Icon(Icons.tune_rounded),
        ),
      ],
    );
    return PageWidth(
      width: 960,
      padding: wide
          ? 28
          : compact
          ? 10
          : 16,
      child: Column(
        children: [
          Expanded(
            child: ListView(
              padding: EdgeInsets.only(
                top: wide
                    ? 22
                    : compact
                    ? 6
                    : 14,
                bottom: 10,
              ),
              children: [
                if (short) ...[
                  Row(
                    children: [
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: modes,
                        ),
                      ),
                      filters,
                    ],
                  ),
                  const SizedBox(height: 6),
                ] else ...[
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _blind ? 'Blind Chemistry' : 'На одной волне.',
                              style: compact
                                  ? theme.textTheme.titleLarge
                                  : theme.textTheme.headlineMedium,
                            ),
                            if (_active)
                              Padding(
                                padding: const EdgeInsets.only(top: 7),
                                child: Text(
                                  '${_filter.city ?? widget.profile['city']} · ${(widget.catalogue['goals'] as Json)[widget.profile['goal']]}',
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (_active) filters,
                    ],
                  ),
                  SizedBox(
                    height: wide
                        ? 16
                        : compact
                        ? 6
                        : 12,
                  ),
                  if (_active) ...[
                    Align(alignment: Alignment.centerLeft, child: modes),
                    SizedBox(height: compact ? 7 : 15),
                  ],
                ],
                TweenAnimationBuilder<double>(
                  key: ValueKey((_mode, _filter, _loading, _active)),
                  tween: Tween(begin: 0, end: 1),
                  duration: _reacting || MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  builder: (context, t, child) => Transform.translate(
                    offset: Offset(0, 12 * (1 - t)),
                    child: child,
                  ),
                  child: _content(wide: wide),
                ),
              ],
            ),
          ),
          if (!wide &&
              _active &&
              !_loading &&
              _error == null &&
              _cards.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 7, bottom: 9),
              child: _reactionButtons(),
            ),
        ],
      ),
    );
  }

  Widget _content({required bool wide}) {
    if (!_active) {
      if (widget.profile['status'] == 'PAUSED') {
        return StatusPanel(
          icon: Icons.visibility_off_outlined,
          title: 'Анкета скрыта',
          description:
              'Возобновите показ анкеты в профиле, чтобы вернуться к подбору.',
          action: FilledButton(
            onPressed: widget.onProfile,
            child: const Text('Открыть профиль'),
          ),
        );
      }
      return StatusPanel(
        icon: Icons.person_add_alt_1_outlined,
        title: 'Заполните анкету',
        description: 'После этого появятся рекомендации по вашему городу и цели знакомства.',
        action: FilledButton(
          onPressed: widget.onProfile,
          child: const Text('Перейти в профиль'),
        ),
      );
    }
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.all(44),
        child: Center(
          child: CircularProgressIndicator(semanticsLabel: 'Загрузка анкет'),
        ),
      );
    }
    if (_error != null) {
      return StatusPanel(
        icon: Icons.cloud_off_outlined,
        title: 'Не удалось загрузить анкеты',
        description: _error.toString(),
        action: FilledButton(onPressed: _load, child: const Text('Повторить')),
      );
    }
    if (_cards.isEmpty) {
      return StatusPanel(
        icon: Icons.explore_outlined,
        title: 'Подходящих анкет пока нет',
        description: 'Обновите ленту позже или измените фильтры.',
        action: Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: WrapAlignment.center,
          children: [
            FilledButton(
              onPressed: _editFilters,
              child: const Text('Открыть фильтры'),
            ),
            OutlinedButton(onPressed: _load, child: const Text('Обновить')),
          ],
        ),
      );
    }
    final disableMotion = MediaQuery.disableAnimationsOf(context);
    return GestureDetector(
      key: const ValueKey('feed-swipe'),
      onHorizontalDragUpdate: (event) {
        if (_reacting) return;
        final width = _deckWidth;
        _drag.value = (_drag.value + event.delta.dx).clamp(-width, width);
      },
      onHorizontalDragCancel: _springBack,
      onHorizontalDragEnd: (details) {
        if (_reacting) return;
        final dx = _drag.value;
        final speed = details.primaryVelocity ?? 0;
        if (dx.abs() >= 74 ||
            (dx.abs() > 28 && speed.abs() > 850 && speed.sign == dx.sign)) {
          _react(dx > 0 ? 'LIKE' : 'PASS', velocity: speed);
        } else {
          _springBack();
        }
      },
      child: Stack(
        key: _deckKey,
        clipBehavior: Clip.hardEdge,
        children: [
          if (!disableMotion)
            Positioned.fill(
              child: ValueListenableBuilder<bool>(
                valueListenable: _revealing,
                builder: (context, visible, child) =>
                    Offstage(offstage: !visible, child: child),
                child: ExcludeFocus(
                  child: ExcludeSemantics(
                    child: IgnorePointer(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(24),
                        child: OverflowBox(
                          alignment: Alignment.topCenter,
                          maxHeight: double.infinity,
                          child: _cards.length > 1
                              ? _panel(_cards[1], wide, behind: true)
                              : const StatusPanel(
                                  icon: Icons.done_rounded,
                                  title: 'Анкеты просмотрены',
                                ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          AnimatedBuilder(
            key: const ValueKey('active-card'),
            animation: _drag,
            builder: (context, child) {
              if (disableMotion) return child!;
              return Transform.translate(
                offset: Offset(_drag.value, 0),
                child: child,
              );
            },
            child: _panel(_cards.first, wide),
          ),
          if (_waiting &&
              ModalRoute.isCurrentOf(context) == true &&
              !disableMotion)
            const Positioned(
              left: 16,
              right: 16,
              top: 0,
              child: LinearProgressIndicator(
                minHeight: 2,
                semanticsLabel: 'Отправка реакции',
              ),
            ),
        ],
      ),
    );
  }

  Widget _panel(Json person, bool wide, {bool behind = false}) {
    return RepaintBoundary(
      child: Panel(
        padding: EdgeInsets.all(wide ? 12 : 7),
        child: Builder(
          builder: (context) {
            final portrait = ClipRRect(
              borderRadius: BorderRadius.circular(22),
              child: SizedBox(
                width: wide ? 350 : double.infinity,
                height: wide
                    ? 438
                    : (MediaQuery.sizeOf(context).height * .43).clamp(
                        145.0,
                        410.0,
                      ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Portrait(
                      key: ValueKey('${person['id']}:$_mode'),
                      api: widget.api,
                      person: person,
                      prepared: _photos[person["photo_id"]],
                      managed: true,
                      blind: _blind,
                    ),
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Color(0x3014091f),
                            Colors.transparent,
                            Color(0xeb170c24),
                          ],
                          stops: [0, .45, 1],
                        ),
                      ),
                    ),
                    if (!wide)
                      Positioned(
                        left: 16,
                        bottom: 17,
                        right: 66,
                        child: Text(
                          '${person['name']}, ${person['age']}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleLarge
                              ?.copyWith(
                                color: Colors.white,
                                fontSize: MediaQuery.sizeOf(context).width < 360
                                    ? 24
                                    : 30,
                                letterSpacing: -1,
                              ),
                        ),
                      ),
                    if (!behind)
                      Positioned(
                        top: 52,
                        left: 15,
                        child: ValueListenableBuilder<int>(
                          valueListenable: _direction,
                          builder: (context, drag, _) {
                            if (drag == 0) {
                              return const SizedBox.shrink();
                            }
                            final positive = drag > 0;
                            return DecoratedBox(
                              decoration: BoxDecoration(
                                color: Theme.of(context)
                                    .colorScheme
                                    .primaryContainer,
                                border: Border.all(
                                  color: Theme.of(context).colorScheme.primary,
                                ),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 13,
                                  vertical: 7,
                                ),
                                child: Text(
                                  positive ? 'Лайк' : 'Дальше',
                                  style: TextStyle(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onPrimaryContainer,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    Positioned(
                      left: 12,
                      top: 12,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.black87,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          child: Text(
                            _blind
                                ? 'Фото скрыто'
                                : (widget.profile['demo'] == true
                                      ? 'Демо-анкета'
                                      : person['city'] as String),
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      right: 12,
                      bottom: 12,
                      child: IconButton.filledTonal(
                        tooltip: 'Открыть анкету',
                        onPressed: _reacting ? null : () => _details(person),
                        icon: const Icon(Icons.open_in_full_rounded, size: 18),
                      ),
                    ),
                  ],
                ),
              ),
            );
            final info = Padding(
              padding: EdgeInsets.all(wide ? 26 : 11),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  PersonInfo(
                    person: person,
                    goals: widget.catalogue['goals'] as Json,
                    showTitle: wide,
                  ),
                  if (wide) ...[const SizedBox(height: 20), _reactionButtons()],
                ],
              ),
            );
            return wide
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      portrait,
                      Expanded(child: info),
                    ],
                  )
                : Column(children: [portrait, info]);
          },
        ),
      ),
    );
  }

  Widget _reactionButtons() {
    final narrow =
        MediaQuery.sizeOf(context).width < 360 ||
        MediaQuery.textScalerOf(context).scale(16) > 18;
    return Row(
      children: [
        Expanded(
          child: OutlinedButton.icon(
            onPressed: _reacting ? null : () => _react('PASS'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 50),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
            ),
            icon: const Icon(Icons.close_rounded),
            label: Text(narrow ? 'Дальше' : 'Пропустить'),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: FilledButton.icon(
            onPressed: _reacting ? null : () => _react('LIKE'),
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 50),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
            ),
            icon: const Icon(Icons.favorite_rounded, size: 18),
            label: const Text('Лайк'),
          ),
        ),
      ],
    );
  }
}

class PersonInfo extends StatelessWidget {
  const PersonInfo({
    super.key,
    required this.person,
    required this.goals,
    this.showTitle = true,
  });
  final Json person;
  final Json goals;
  final bool showTitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final common = strings(person['common_interests']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showTitle) ...[
          Text(
            '${person['name']}, ${person['age']}',
            style: theme.textTheme.headlineMedium,
          ),
          const SizedBox(height: 5),
        ],
        Text(
          '${person['city']} · ${goals[person['goal']]}',
          style: TextStyle(color: colors.primary, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 14),
        Text(person['bio'] as String, style: theme.textTheme.bodyLarge),
        const SizedBox(height: 13),
        Text(
          common.isNotEmpty ? 'Интересы · общих ${common.length}' : 'Интересы',
          style: const TextStyle(fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final tag in strings(person['interests']))
              DecoratedBox(
                decoration: BoxDecoration(
                  color: common.contains(tag)
                      ? colors.primaryContainer
                      : colors.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  child: Text(
                    tag,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: common.contains(tag)
                          ? colors.onPrimaryContainer
                          : colors.onSurface,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class FilterDialog extends StatefulWidget {
  const FilterDialog({
    super.key,
    required this.filter,
    required this.choices,
    required this.cities,
  });
  final Filters filter;
  final List<String> choices;
  final List<String> cities;

  @override
  State<FilterDialog> createState() => _FilterDialogState();
}

class _FilterDialogState extends State<FilterDialog> {
  late RangeValues _range = RangeValues(
    widget.filter.min.toDouble(),
    widget.filter.max.toDouble(),
  );
  late final _tags = widget.filter.tags.toSet();
  late String? _city = widget.filter.city;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Фильтры'),
    scrollable: true,
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Возраст · ${_range.start.round()}–${_range.end.round()}'),
        RangeSlider(
          values: _range,
          min: 18,
          max: 99,
          divisions: 81,
          labels: RangeLabels(
            '${_range.start.round()}',
            '${_range.end.round()}',
          ),
          onChanged: (value) => setState(() => _range = value),
        ),
        DropdownButtonFormField<String>(
          isExpanded: true,
          initialValue: _city ?? '',
          decoration: const InputDecoration(labelText: 'Город поиска'),
          items: [
            const DropdownMenuItem(value: '', child: Text('Город из анкеты')),
            for (final city in widget.cities)
              DropdownMenuItem(value: city, child: Text(city)),
          ],
          onChanged: (value) =>
              setState(() => _city = value == '' ? null : value),
        ),
        const SizedBox(height: 12),
        const Text('Интересы · до пяти'),
        Wrap(
          spacing: 8,
          children: [
            for (final tag in widget.choices)
              FilterChip(
                label: Text(tag),
                selected: _tags.contains(tag),
                onSelected: !_tags.contains(tag) && _tags.length == 5
                    ? null
                    : (selected) {
                        setState(() {
                          if (selected) {
                            _tags.add(tag);
                          } else {
                            _tags.remove(tag);
                          }
                        });
                      },
              ),
          ],
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context, defaultFilters),
        child: const Text('Сбросить'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, (
          min: _range.start.round(),
          max: _range.end.round(),
          tags: _tags.toList(),
          city: _city,
        )),
        child: const Text('Применить'),
      ),
    ],
  );
}
