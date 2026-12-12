import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'daily_card.dart';
import 'design.dart';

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

typedef Filters = ({int min, int max, List<String> tags, String? city});
const Filters defaultFilters = (min: 18, max: 99, tags: [], city: null);

Filters _filterFrom(Json data) => (
  min: data['min_age'] as int,
  max: data['max_age'] as int,
  tags: strings(data['tags']),
  city: data['city'] as String?,
);

class _DiscoveryTabState extends State<DiscoveryTab> {
  String _mode = 'NORMAL';
  final Map<String, Filters> _filters = {};
  List<Json> _cards = [];
  bool _loading = true;
  bool _reacting = false;
  bool _savingFilters = false;
  Object? _error;
  int _requestNumber = 0;
  double _drag = 0;

  bool get _blind => _mode == 'BLIND';
  bool get _active => widget.profile['status'] == 'ACTIVE';
  Filters get _filter => _filters[_mode] ?? defaultFilters;

  @override
  void initState() {
    super.initState();
    _load();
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
      _drag = 0;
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

  Future<void> _react(String action) async {
    if (_cards.isEmpty || _reacting || _loading || _savingFilters) return;
    final person = _cards.first;
    setState(() {
      _reacting = true;
      _drag = 0;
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
      if (_cards.length == 1) {
        await _load();
      } else {
        setState(() => _cards.removeAt(0));
      }
      if (chatId != null && mounted) {
        await _showMatch(person, chatId);
      }
    } catch (error) {
      if (mounted) showError(context, error);
    } finally {
      if (mounted) setState(() => _reacting = false);
    }
  }

  Future<void> _showMatch(Json person, String chatId) async {
    final open = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        icon: Icon(
          Icons.favorite_rounded,
          color: Theme.of(context).colorScheme.primary,
          size: 38,
        ),
        title: const Text('Это мэтч!'),
        content: Text(
          'У вас с пользователем ${person['name']} взаимная симпатия. Можно начать переписку.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Продолжить просмотр'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Сказать привет'),
          ),
        ],
      ),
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
      child: Column(
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.only(top: 22, bottom: 12),
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _blind ? 'Blind Chemistry' : 'Люди рядом',
                            style: theme.textTheme.headlineMedium,
                          ),
                          if (_active)
                            Text(
                              '${_filter.city ?? widget.profile['city']} · ${(widget.catalogue['goals'] as Json)[widget.profile['goal']]}',
                              style: theme.textTheme.bodyMedium,
                            ),
                        ],
                      ),
                    ),
                    if (_active)
                      IconButton.filledTonal(
                        tooltip: 'Фильтры',
                        onPressed: _reacting || _savingFilters || _loading
                            ? null
                            : _editFilters,
                        icon: const Icon(Icons.tune_rounded),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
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
                      onSelectionChanged: _reacting || _savingFilters
                          ? null
                          : (modes) {
                              if (_mode == modes.first) return;
                              setState(() => _mode = modes.first);
                              _load();
                            },
                    ),
                  ),
                  const SizedBox(height: 15),
                  Panel(
                    padding: const EdgeInsets.all(4),
                    child: ListTile(
                      leading: const Icon(Icons.auto_awesome_outlined),
                      title: const Text('Анкета дня'),
                      subtitle: const Text('Одна рекомендация на 24 часа'),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: _openDaily,
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                _content(wide: wide),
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
    return GestureDetector(
      onHorizontalDragUpdate: _reacting
          ? null
          : (event) => setState(() => _drag += event.delta.dx),
      onHorizontalDragCancel: () => setState(() => _drag = 0),
      onHorizontalDragEnd: _reacting
          ? null
          : (_) {
              final value = _drag;
              setState(() => _drag = 0);
              if (value.abs() >= 74) _react(value > 0 ? 'LIKE' : 'PASS');
            },
      child: Transform.rotate(
        angle: disableMotion ? 0 : (_drag / 1000).clamp(-.20, .20),
        child: Panel(
          padding: const EdgeInsets.all(10),
          child: Builder(
            builder: (context) {
              final portrait = ClipRRect(
                borderRadius: BorderRadius.circular(17),
                child: SizedBox(
                  width: wide ? 358 : double.infinity,
                  height: wide ? 405 : 275,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Portrait(
                        key: ValueKey('${person['id']}:$_mode'),
                        api: widget.api,
                        person: person,
                        blind: _blind,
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
                          onPressed: _reacting ? null : () => _details(person),
                          icon: const Icon(Icons.north_east_rounded),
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
    );
  }

  Widget _reactionButtons() => Row(
    children: [
      Expanded(
        child: OutlinedButton.icon(
          onPressed: _reacting ? null : () => _react('PASS'),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(0, 48),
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
  const PersonInfo({super.key, required this.person, required this.goals});
  final Json person;
  final Json goals;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final common = strings(person['common_interests']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${person['name']}, ${person['age']}',
          style: theme.textTheme.headlineMedium,
        ),
        const SizedBox(height: 5),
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
