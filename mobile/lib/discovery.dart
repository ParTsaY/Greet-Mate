import 'package:material_ui/material_ui.dart';

import 'api.dart';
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

typedef Filters = ({int min, int max, String? tag});
const Filters defaultFilters = (min: 18, max: 99, tag: null);

class _DiscoveryTabState extends State<DiscoveryTab> {
  String _mode = 'NORMAL';
  final Map<String, Filters> _filters = {};
  List<Json> _cards = [];
  bool _loading = true;
  bool _reacting = false;
  Object? _error;
  int _requestNumber = 0;
  final _drag = ValueNotifier<double>(0);
  int _exitDirection = 0;

  bool get _blind => _mode == 'BLIND';
  bool get _active => widget.profile['status'] == 'ACTIVE';
  Filters get _filter => _filters[_mode] ?? defaultFilters;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _drag.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(DiscoveryTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.profile != widget.profile) _load();
  }

  Future<void> _load() async {
    final request = ++_requestNumber;
    if (!_active) return;
    setState(() {
      _loading = true;
      _error = null;
      _drag.value = 0;
    });
    try {
      final data = await widget.api.call(
        'GET',
        '/recommendations',
        query: {
          'mode': _mode,
          'min_age': '${_filter.min}',
          'max_age': '${_filter.max}',
          if (_filter.tag != null) 'tag': _filter.tag!,
        },
      );
      if (mounted && request == _requestNumber) {
        setState(() => _cards = items(data));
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
    final result = await showDialog<Filters>(
      context: context,
      builder: (_) => FilterDialog(
        filter: _filter,
        choices: strings(widget.catalogue['tags']),
      ),
    );
    if (result == null || !mounted) return;
    _filters[_mode] = result;
    await _load();
  }

  Future<void> _react(String action) async {
    if (_cards.isEmpty || _reacting || _loading) return;
    final person = _cards.first;
    final exit = MediaQuery.disableAnimationsOf(context)
        ? Future<void>.value()
        : Future<void>.delayed(const Duration(milliseconds: 175));
    setState(() {
      _reacting = true;
      _exitDirection = action == 'LIKE' ? 1 : -1;
      _drag.value = 0;
    });
    try {
      final response = await widget.api.call(
        'PUT',
        '/users/${person['id']}/reaction',
        body: {'mode': _mode, 'action_type': action},
      );
      if (!mounted) return;
      final chatId = response['chat_id'] as String?;
      if (chatId != null) widget.onMatch(chatId);
      await exit;
      if (!mounted) return;
      if (_cards.length == 1) {
        await _load();
      } else {
        setState(() {
          _cards.removeAt(0);
          _exitDirection = 0;
        });
      }
      if (chatId != null && mounted) {
        await _showMatch(person, chatId);
      }
    } catch (error) {
      if (mounted) showError(context, error);
    } finally {
      if (mounted) {
        setState(() {
          _reacting = false;
          _exitDirection = 0;
        });
      }
    }
  }

  Future<void> _showMatch(Json person, String chatId) async {
    final open = await showDialog<bool>(
      context: context,
      builder: (context) {
        const accent = Color(0xffe6c6ff);
        const text = Color(0xfff9efff);
        Widget portrait(Json profile) => Container(
          width: 79,
          height: 94,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(22),
            boxShadow: const [
              BoxShadow(color: Color(0x77c88dff), blurRadius: 16),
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
              person: _blind ? const <String, dynamic>{} : profile,
              blind: _blind,
              compact: true,
            ),
          ),
        );
        return Dialog(
          backgroundColor: Colors.transparent,
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 20,
            vertical: 24,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 414),
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: const RadialGradient(
                  center: Alignment(0, -.5),
                  radius: .85,
                  colors: [Color(0xff543379), Color(0xff261537)],
                ),
                border: Border.all(color: const Color(0xff8a66a1)),
                borderRadius: BorderRadius.circular(30),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x70090010),
                    blurRadius: 42,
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
                    MatchOrbit(
                      left: portrait(widget.profile),
                      right: portrait(person),
                    ),
                    Text(
                      'Это мэтч!',
                      textAlign: TextAlign.center,
                      style: Theme.of(
                        context,
                      ).textTheme.headlineMedium!.copyWith(color: text),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      'Вы и ${person['name']} понравились друг другу.',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Color(0xffe0ccec),
                        fontSize: 15,
                      ),
                    ),
                    const SizedBox(height: 22),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: accent,
                        foregroundColor: const Color(0xff29143e),
                      ),
                      onPressed: () => Navigator.pop(context, true),
                      icon: const Icon(
                        Icons.chat_bubble_outline_rounded,
                        size: 19,
                      ),
                      label: const Text('Сказать привет'),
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
        );
      },
    );
    if (mounted && open == true) {
      Navigator.of(context).pushNamed('/chat', arguments: chatId);
    }
  }

  Future<void> _details(Json person) async {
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
    final wide = MediaQuery.sizeOf(context).width >= 720;
    return PageWidth(
      width: 960,
      padding: wide ? 28 : 17,
      child: Column(
        children: [
          Expanded(
            child: ListView(
              padding: EdgeInsets.only(top: wide ? 22 : 14, bottom: 10),
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _blind ? 'Blind Chemistry' : 'На одной волне.',
                            style: theme.textTheme.headlineMedium,
                          ),
                          if (_active)
                            Padding(
                              padding: const EdgeInsets.only(top: 7),
                              child: Text(
                                '${widget.profile['city']} · ${(widget.catalogue['goals'] as Json)[widget.profile['goal']]}',
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (_active)
                      IconButton.filledTonal(
                        tooltip: 'Фильтры',
                        onPressed: _reacting ? null : _editFilters,
                        icon: const Icon(Icons.tune_rounded),
                      ),
                  ],
                ),
                SizedBox(height: wide ? 16 : 12),
                if (_active) ...[
                  Align(
                    alignment: Alignment.centerLeft,
                    child: SegmentedButton<String>(
                      segments: const [
                        ButtonSegment(value: 'NORMAL', label: Text('Обычный')),
                        ButtonSegment(
                          value: 'BLIND',
                          label: Text('Blind Chemistry'),
                        ),
                      ],
                      selected: {_mode},
                      onSelectionChanged: _reacting
                          ? null
                          : (modes) {
                              if (_mode == modes.first) return;
                              setState(() => _mode = modes.first);
                              _load();
                            },
                    ),
                  ),
                  const SizedBox(height: 15),
                ],
                AnimatedSwitcher(
                  key: ValueKey(_mode),
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 240),
                  switchInCurve: Curves.easeOutCubic,
                  layoutBuilder: (current, previous) => Stack(
                    alignment: Alignment.topCenter,
                    children: [
                      for (final child in previous)
                        Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          child: ExcludeSemantics(
                            child: IgnorePointer(child: child),
                          ),
                        ),
                      ?current,
                    ],
                  ),
                  transitionBuilder: (child, animation) => FadeTransition(
                    opacity: animation,
                    child: SlideTransition(
                      position: Tween(
                        begin: const Offset(0, .024),
                        end: Offset.zero,
                      ).animate(animation),
                      child: child,
                    ),
                  ),
                  child: KeyedSubtree(
                    key: ValueKey((
                      _mode,
                      _cards.firstOrNull?['id'],
                      _loading,
                      _error,
                      _active,
                    )),
                    child: _content(wide: wide),
                  ),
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
      return StatusPanel(
        icon: Icons.person_add_alt_1_outlined,
        title: 'Заполните анкету',
        description:
            'После этого появятся рекомендации по вашему городу и цели знакомства.',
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
    final person = _cards.first;
    final disableMotion = MediaQuery.disableAnimationsOf(context);
    return AnimatedSlide(
      offset: disableMotion ? Offset.zero : Offset(_exitDirection * .33, 0),
      duration: disableMotion
          ? Duration.zero
          : const Duration(milliseconds: 190),
      curve: Curves.easeOutCubic,
      child: AnimatedOpacity(
        opacity: disableMotion || _exitDirection == 0 ? 1 : .22,
        duration: disableMotion
            ? Duration.zero
            : const Duration(milliseconds: 150),
        child: GestureDetector(
          onHorizontalDragUpdate: _reacting
              ? null
              : (event) => _drag.value += event.delta.dx,
          onHorizontalDragCancel: () => _drag.value = 0,
          onHorizontalDragEnd: _reacting
              ? null
              : (_) {
                  final value = _drag.value;
                  _drag.value = 0;
                  if (value.abs() >= 74) _react(value > 0 ? 'LIKE' : 'PASS');
                },
          child: ValueListenableBuilder<double>(
            valueListenable: _drag,
            builder: (context, drag, child) => Transform.translate(
              offset: disableMotion
                  ? Offset.zero
                  : Offset((drag * .6).clamp(-100.0, 100.0), 0),
              child: Transform.rotate(
                angle: disableMotion ? 0 : (drag / 1000).clamp(-.20, .20),
                child: child,
              ),
            ),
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
                              235.0,
                              410.0,
                            ),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          Portrait(
                            key: ValueKey('${person['id']}:$_mode'),
                            api: widget.api,
                            person: person,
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
                                style: Theme.of(context).textTheme.titleLarge
                                    ?.copyWith(
                                      color: Colors.white,
                                      fontSize: 30,
                                      letterSpacing: -1,
                                    ),
                              ),
                            ),
                          Positioned(
                            top: 52,
                            left: 15,
                            child: ValueListenableBuilder<double>(
                              valueListenable: _drag,
                              builder: (context, drag, _) {
                                if (drag.abs() <= 19 && _exitDirection == 0) {
                                  return const SizedBox.shrink();
                                }
                                final positive = _exitDirection == 0
                                    ? drag > 0
                                    : _exitDirection > 0;
                                return DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: const Color(0xff29163c),
                                    border: Border.all(
                                      color: const Color(0xffd5afff),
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
                                      style: const TextStyle(
                                        color: Color(0xffe8cbff),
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
                                color: const Color(0xc226143d),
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
                              onPressed: _reacting
                                  ? null
                                  : () => _details(person),
                              icon: const Icon(
                                Icons.open_in_full_rounded,
                                size: 18,
                              ),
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
                        if (wide) ...[
                          const SizedBox(height: 20),
                          _reactionButtons(),
                        ],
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
          ),
        ),
      ),
    );
  }

  Widget _reactionButtons() => Row(
    children: [
      Expanded(
        child: OutlinedButton.icon(
          onPressed: _reacting ? null : () => _react('PASS'),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(0, 50),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
          ),
          icon: const Icon(Icons.close_rounded),
          label: const Text('Пропустить'),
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
  const FilterDialog({super.key, required this.filter, required this.choices});
  final Filters filter;
  final List<String> choices;

  @override
  State<FilterDialog> createState() => _FilterDialogState();
}

class _FilterDialogState extends State<FilterDialog> {
  late RangeValues _range = RangeValues(
    widget.filter.min.toDouble(),
    widget.filter.max.toDouble(),
  );
  late String? _tag = widget.filter.tag;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Фильтры'),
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
          initialValue: _tag ?? '',
          decoration: const InputDecoration(labelText: 'Интерес'),
          items: [
            const DropdownMenuItem(value: '', child: Text('Любой')),
            for (final tag in widget.choices)
              DropdownMenuItem(value: tag, child: Text(tag)),
          ],
          onChanged: (value) =>
              setState(() => _tag = value == '' ? null : value),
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
          tag: _tag,
        )),
        child: const Text('Применить'),
      ),
    ],
  );
}
