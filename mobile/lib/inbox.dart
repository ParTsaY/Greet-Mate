import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'design.dart';
import 'platform.dart' as platform;

String notificationTitle(Json notification) =>
    notification['kind'] == 'MATCH' ? 'Новый мэтч' : 'Новое сообщение';

class InboxPage extends StatefulWidget {
  const InboxPage({super.key, required this.api});
  final Api api;

  @override
  State<InboxPage> createState() => _InboxPageState();
}

class _InboxPageState extends State<InboxPage> {
  late Future<Json> _data = widget.api.call('GET', '/notifications');

  Future<void> _open(Json notification) async {
    try {
      await widget.api.call('PUT', '/notifications/${notification['id']}/read');
      if (!mounted) return;
      await Navigator.of(
        context,
      ).pushNamed('/chat', arguments: notification['chat_id']);
      if (mounted) {
        setState(() => _data = widget.api.call('GET', '/notifications'));
      }
    } catch (error) {
      if (mounted) showError(context, error);
    }
  }

  Future<void> _permission() async {
    try {
      final enabled = await platform.enableNotifications();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            enabled
                ? 'Уведомления устройства включены.'
                : 'Разрешите уведомления в настройках устройства или браузера.',
          ),
        ),
      );
    } catch (error) {
      if (mounted) showError(context, error);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Уведомления'),
      actions: [
        if (platform.canNotify)
          IconButton(
            onPressed: _permission,
            icon: const Icon(Icons.notifications_active_outlined),
            tooltip: 'Включить уведомления устройства',
          ),
        IconButton(
          onPressed: () =>
              setState(() => _data = widget.api.call('GET', '/notifications')),
          icon: const Icon(Icons.refresh),
          tooltip: 'Обновить уведомления',
        ),
      ],
    ),
    body: PageWidth(
      width: 720,
      child: FutureBuilder<Json>(
        future: _data,
        builder: (context, state) {
          if (state.hasError) {
            return Center(child: Text(state.error.toString()));
          }
          if (!state.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final events = items(state.data!);
          if (events.isEmpty) {
            return const Center(child: Text('Пока нет уведомлений.'));
          }
          return ListView(
            children: [
              for (final event in events)
                ListTile(
                  leading: Icon(
                    event['kind'] == 'MATCH'
                        ? Icons.favorite_border
                        : Icons.chat_bubble_outline,
                  ),
                  title: Text(notificationTitle(event)),
                  trailing: event['read'] == false
                      ? const Icon(
                          Icons.circle,
                          size: 10,
                          semanticLabel: 'Непрочитано',
                        )
                      : null,
                  onTap: () => _open(event),
                ),
            ],
          );
        },
      ),
    ),
  );
}

const reportReasons = {
  'HARASSMENT': 'Домогательства или оскорбления',
  'SPAM': 'Спам или мошенничество',
  'UNSAFE': 'Угрозы или опасное поведение',
  'OTHER': 'Другое',
};

class ModerationPage extends StatefulWidget {
  const ModerationPage({super.key, required this.api});
  final Api api;

  @override
  State<ModerationPage> createState() => _ModerationPageState();
}

class _ModerationPageState extends State<ModerationPage> {
  late Future<Json> _queue = widget.api.call('GET', '/moderation/reports');
  String? _processing;

  Future<void> _review(String id, String status) async {
    setState(() => _processing = id);
    try {
      await widget.api.call(
        'PATCH',
        '/moderation/reports/$id',
        body: {'status': status},
      );
      if (mounted) {
        setState(() => _queue = widget.api.call('GET', '/moderation/reports'));
      }
    } catch (error) {
      if (mounted) showError(context, error);
    } finally {
      if (mounted) setState(() => _processing = null);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Очередь жалоб'),
      actions: [
        IconButton(
          tooltip: 'Обновить очередь',
          icon: const Icon(Icons.refresh),
          onPressed: () => setState(
            () => _queue = widget.api.call('GET', '/moderation/reports'),
          ),
        ),
      ],
    ),
    body: PageWidth(
      width: 760,
      child: FutureBuilder<Json>(
        future: _queue,
        builder: (context, state) {
          if (state.hasError) {
            return Center(child: Text(state.error.toString()));
          }
          if (!state.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final reports = items(state.data!);
          if (reports.isEmpty) {
            return const Center(child: Text('Открытых жалоб нет.'));
          }
          return ListView(
            padding: const EdgeInsets.symmetric(vertical: 20),
            children: [
              for (final report in reports)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Panel(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          reportReasons[report['reason']] ?? 'Жалоба',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        Text(
                          'Сообщение от ${report['author_name']}. Жалоба от ${report['reporter_name']}.',
                        ),
                        const SizedBox(height: 8),
                        SelectableText(report['text'] as String),
                        if ((report['comment'] as String).isNotEmpty)
                          Text(report['comment'] as String),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            FilledButton(
                              onPressed: _processing != null
                                  ? null
                                  : () => _review(
                                      report['id'] as String,
                                      'RESOLVED',
                                    ),
                              child: const Text('Отметить рассмотренной'),
                            ),
                            OutlinedButton(
                              onPressed: _processing != null
                                  ? null
                                  : () => _review(
                                      report['id'] as String,
                                      'DISMISSED',
                                    ),
                              child: const Text('Отклонить'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    ),
  );
}
