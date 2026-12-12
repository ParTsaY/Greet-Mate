import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'design.dart';

class DailyCardPage extends StatefulWidget {
  const DailyCardPage({super.key, required this.api, required this.mode});
  final Api api;
  final String mode;

  @override
  State<DailyCardPage> createState() => _DailyCardPageState();
}

class _DailyCardPageState extends State<DailyCardPage> {
  Json? _offer;
  Duration _offset = Duration.zero;
  bool _loading = true;
  bool _sending = false;
  String? _error;
  late final Timer _ticker;

  @override
  void initState() {
    super.initState();
    _load();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_offer != null) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await widget.api.call(
        'GET',
        '/daily-recommendation',
        query: {'mode': widget.mode},
      );
      if (!mounted) return;
      setState(() {
        _offer = data['recommendation'] as Json?;
        _offset = DateTime.parse(
          data['server_now'] as String,
        ).difference(DateTime.now());
      });
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _respond(String action) async {
    final id = _offer!['id'];
    setState(() => _sending = true);
    try {
      await widget.api.call(
        'POST',
        '/daily-recommendation/$id/response',
        body: {'action_type': action},
      );
      if (mounted) {
        await _load();
      }
    } catch (error) {
      if (mounted) {
        showError(context, error);
        if (error is ApiException && error.status == 409) await _load();
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Анкета дня')),
    body: PageWidth(
      width: 660,
      child: ListView(
        padding: const EdgeInsets.symmetric(vertical: 20),
        children: [_content(context)],
      ),
    ),
  );

  Widget _content(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return StatusPanel(
        icon: Icons.cloud_off_outlined,
        title: 'Не удалось загрузить анкету',
        description: _error,
        action: FilledButton(onPressed: _load, child: const Text('Повторить')),
      );
    }
    final offer = _offer;
    if (offer == null) {
      return StatusPanel(
        icon: Icons.explore_outlined,
        title: 'Подходящих анкет пока нет',
        action: FilledButton(onPressed: _load, child: const Text('Обновить')),
      );
    }
    final remaining = DateTime.parse(
      offer['expires_at'] as String,
    ).difference(DateTime.now().add(_offset));
    if (remaining <= Duration.zero) {
      return StatusPanel(
        icon: Icons.schedule_outlined,
        title: 'Время отклика истекло',
        action: FilledButton(onPressed: _load, child: const Text('Обновить')),
      );
    }
    final timeLeft =
        '${remaining.inHours} ч ${remaining.inMinutes.remainder(60)} мин';
    final person = offer['profile'] as Json?;
    if (person == null) {
      return StatusPanel(
        icon: Icons.visibility_off_outlined,
        title: 'Анкета больше недоступна',
        description:
            'Следующая рекомендация появится через $timeLeft, если найдётся подходящая анкета.',
      );
    }
    final blind = offer['mode'] == 'BLIND';
    final theme = Theme.of(context);
    return Panel(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Осталось $timeLeft · ${blind ? 'Blind Chemistry' : 'Обычный'}'),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: AspectRatio(
              aspectRatio: 1.6,
              child: Portrait(api: widget.api, person: person, blind: blind),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            '${person['name']}, ${person['age']}',
            style: theme.textTheme.headlineSmall,
          ),
          Text('${person['city']}'),
          const SizedBox(height: 8),
          Text('${person['bio']}'),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              for (final tag in strings(person['interests']))
                Chip(label: Text(tag)),
            ],
          ),
          const SizedBox(height: 12),
          if (offer['status'] == 'RESPONDED') ...[
            Text(
              offer['response'] == 'LIKE'
                  ? 'Лайк отправлен'
                  : 'Анкета пропущена',
            ),
            if (offer['chat_id'] != null)
              FilledButton(
                onPressed: () => Navigator.of(
                  context,
                ).pushNamed('/chat', arguments: offer['chat_id']),
                child: const Text('Открыть чат'),
              ),
          ] else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton(
                  onPressed: _sending ? null : () => _respond('PASS'),
                  child: const Text('Пропустить'),
                ),
                FilledButton(
                  onPressed: _sending ? null : () => _respond('LIKE'),
                  child: const Text('Лайк'),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
