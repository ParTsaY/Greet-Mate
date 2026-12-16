import 'dart:async';

import 'package:collection/collection.dart';

import 'package:material_ui/material_ui.dart';

import 'appearance.dart';

import 'api.dart';
import 'design.dart';
import 'inbox.dart';
import 'orbit.dart';

class MatchesTab extends StatefulWidget {
  const MatchesTab({
    super.key,
    required this.api,
    required this.revision,
    required this.active,
  });
  final Api api;
  final int revision;
  final bool active;

  @override
  State<MatchesTab> createState() => _MatchesTabState();
}

class _MatchesTabState extends State<MatchesTab> {
  late Future<Json> _result;
  late final Timer _refreshTimer;
  bool _refreshing = false;
  Json? _lastList;

  @override
  void initState() {
    super.initState();
    _load();
    _refreshTimer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (widget.active && ModalRoute.isCurrentOf(context) == true) {
        unawaited(_refresh());
      }
    });
  }

  @override
  void dispose() {
    _refreshTimer.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(MatchesTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.revision != widget.revision) _load();
  }

  void _load() {
    final result = widget.api.call('GET', '/chats');
    result.then((value) {
      if (mounted && identical(result, _result)) _lastList = value;
    }, onError: (Object _) {});
    _lastList = null;
    setState(() {
      _result = result;
    });
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    _refreshing = true;
    final previous = _result;
    try {
      final result = await widget.api.call('GET', '/chats');
      if (mounted &&
          identical(previous, _result) &&
          !const DeepCollectionEquality().equals(_lastList, result)) {
        _lastList = result;
        setState(() => _result = Future.value(result));
      }
    } catch (_) {
      // Keep the last list while the connection recovers.
    } finally {
      _refreshing = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PageWidth(
      width: 740,
      child: FutureBuilder(
        future: _result,
        builder: (context, snapshot) => RefreshIndicator(
          onRefresh: () async {
            _load();
            try {
              await _result;
            } catch (_) {}
          },
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.only(top: 24, bottom: 20),
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Ваши мэтчи',
                      style: theme.textTheme.headlineMedium,
                    ),
                  ),
                  IconButton.filledTonal(
                    tooltip: 'Обновить',
                    onPressed: _load,
                    icon: const Icon(Icons.refresh_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              if (snapshot.connectionState != ConnectionState.done &&
                  !snapshot.hasData)
                const Center(
                  child: CircularProgressIndicator(
                    semanticsLabel: 'Загрузка мэтчей',
                  ),
                )
              else if (snapshot.hasError)
                StatusPanel(
                  icon: Icons.cloud_off,
                  title: 'Не удалось загрузить чаты',
                  description: snapshot.error.toString(),
                  action: FilledButton(
                    onPressed: _load,
                    child: const Text('Повторить'),
                  ),
                )
              else if (snapshot.hasData && items(snapshot.data!).isEmpty)
                const StatusPanel(
                  icon: Icons.favorite_outline,
                  title: 'Пока нет мэтчей',
                  description: 'Если симпатия взаимна, здесь появится чат.',
                )
              else if (snapshot.hasData) ...[
                Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: Panel(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 15,
                    ),
                    child: Stack(
                      clipBehavior: Clip.hardEdge,
                      children: [
                        Positioned(
                          right: -17,
                          top: -28,
                          width: 145,
                          height: 110,
                          child: OrbitArt(color: theme.colorScheme.primary),
                        ),
                        Row(
                          children: [
                            Icon(
                              Icons.forum_outlined,
                              color: theme.colorScheme.primary,
                            ),
                            const SizedBox(width: 11),
                            Expanded(
                              child: Text(
                                'Переписка',
                                style: theme.textTheme.titleLarge,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                for (final chat in items(snapshot.data!)) ...[
                  Panel(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    child: ListTile(
                      title: Text(
                        (chat['partner'] as Json)['name'] as String,
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                      subtitle: Text(
                        chat['closed'] == true
                            ? 'Чат закрыт'
                            : (chat['last_message'] as String? ??
                                  (chat['mode'] == 'BLIND'
                                      ? 'Blind Chemistry · новый мэтч'
                                      : 'Новый мэтч')),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      leading: ClipOval(
                        child: SizedBox.square(
                          dimension: 48,
                          child: Portrait(
                            api: widget.api,
                            person: chat['partner'] as Json,
                            blind: chat['mode'] == 'BLIND',
                            compact: true,
                          ),
                        ),
                      ),
                      trailing: (chat['unread_count'] as int? ?? 0) > 0
                          ? Badge.count(count: chat['unread_count'] as int)
                          : const Icon(Icons.chevron_right),
                      onTap: () async {
                        await Navigator.of(context)
                            .pushNamed('/chat', arguments: chat['id']);
                        if (mounted) _load();
                      },
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class ChatPage extends StatefulWidget {
  const ChatPage({
    super.key,
    required this.api,
    required this.chatId,
    required this.actor,
  });
  final Api api;
  final String chatId;
  final String actor;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  Timer? _timer;
  Object? _error;
  Json? _chat;
  List<Json> _messages = [];
  List<Json> _requests = [];
  List<String> _suggestions = [];
  bool _hasMore = false;
  bool _loadingOlder = false;
  bool _loading = false;
  bool _sending = false;
  bool _acting = false;
  bool _suggestionsLoaded = false;
  bool _markingRead = false;
  bool _markedRead = false;
  String? _readThrough;
  ({String id, String text})? _pending;
  String? _sendError;
  String? _recentMessage;

  String get _path => '/chats/${widget.chatId}';
  bool get _blind => _chat?['mode'] == 'BLIND';
  bool get _closed => _chat?['closed'] == true;
  Json? get _partner => _chat?['partner'] as Json?;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_markVisibleRead);
    _sync();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) => _sync());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _text.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _sync() async {
    if (_loading || !mounted) return;
    _loading = true;
    try {
      final result = await Future.wait([
        widget.api.call('GET', _path),
        widget.api.call('GET', '$_path/messages'),
      ]);
      final chat = result.first;
      final page = result.last;
      final extra = await Future.wait([
        if (chat['mode'] == 'BLIND')
          widget.api.call('GET', '$_path/photo-requests'),
        if (!_suggestionsLoaded && chat['closed'] != true)
          widget.api
              .call('GET', '$_path/suggestions')
              .catchError((_) => <String, dynamic>{'items': []}),
      ]);
      if (!mounted) return;
      final newest = items(page);
      // The server returns a recent window. Older locally loaded history stays intact.
      const same = DeepCollectionEquality();
      if (_error == null &&
          _suggestionsLoaded &&
          same.equals(chat, _chat) &&
          (!_blind || same.equals(_requests, items(extra.first))) &&
          newest.length <= _messages.length &&
          (newest.length != _messages.length ||
              _hasMore == (page['has_more'] == true)) &&
          same.equals(
            newest,
            _messages.sublist(_messages.length - newest.length),
          )) {
        return;
      }
      final scrollToBottom =
          _messages.isEmpty ||
          (_scroll.hasClients && _scroll.position.extentAfter <= 100);
      final merged = {
        for (final m in _messages) m['id'] as String: m,
        for (final m in newest) m['id'] as String: m,
      };
      final hasOld = newest.isNotEmpty && merged.length > newest.length;
      final changed = _messages.length != merged.length;
      final previousLast = _messages.lastOrNull?['id'];
      final animateArrival = changed && _chat != null;
      setState(() {
        _chat = chat;
        _error = null;
        _messages = merged.values.toList()
          ..sort(
            (a, b) =>
                int.parse(a['id'] as String)
                    .compareTo(int.parse(b['id'] as String)),
          );
        if (animateArrival && previousLast != _messages.lastOrNull?['id']) {
          _recentMessage = _messages.lastOrNull?['id'] as String?;
        }
        if (!hasOld) _hasMore = page['has_more'] == true;
        if (_blind) _requests = items(extra.first);
        if (!_suggestionsLoaded && !_closed) {
          _suggestions = strings(extra.last['items']);
          _suggestionsLoaded = true;
        }
      });
      if (changed && scrollToBottom) _scrollDown();
      WidgetsBinding.instance.addPostFrameCallback((_) => _markVisibleRead());
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      _loading = false;
    }
  }

  void _scrollDown() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted && _scroll.hasClients) {
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    }
  });

  Future<void> _markVisibleRead() async {
    if (!mounted ||
        _chat == null ||
        _markingRead ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    if (_scroll.hasClients && _scroll.position.extentAfter > 32) return;
    final last = _messages.lastOrNull?['id'] as String?;
    if (_markedRead && last == _readThrough) return;
    _markingRead = true;
    try {
      await widget.api.call('PUT', '$_path/read', body: {'message_id': last});
      _readThrough = last;
      _markedRead = true;
    } catch (_) {
      // The next successful sync retries the read marker.
    } finally {
      _markingRead = false;
    }
  }

  Future<void> _older() async {
    if (_loadingOlder || _messages.isEmpty) return;
    setState(() => _loadingOlder = true);
    try {
      final page = await widget.api.call(
        'GET',
        '$_path/messages',
        query: {'before_message_id': _messages.first['id'] as String},
      );
      if (mounted) {
        setState(() {
          _messages.insertAll(0, items(page));
          _hasMore = page['has_more'] == true;
        });
      }
    } catch (error) {
      if (mounted) showError(context, error);
    } finally {
      if (mounted) setState(() => _loadingOlder = false);
    }
  }

  Future<void> _send() async {
    final text = _text.text;
    if (_sending || _closed || text.trim().isEmpty) return;
    if (_pending?.text != text) _pending = (id: messageId(), text: text);
    final draft = _pending!;
    appearance.pulse();
    setState(() {
      _sending = true;
      _sendError = null;
    });
    try {
      final saved = await widget.api.call(
        'POST',
        '$_path/messages',
        body: {'text': draft.text, 'client_message_id': draft.id},
      );
      if (!mounted) return;
      setState(() {
        if (_text.text == draft.text) _text.clear();
        _pending = null;
        if (!_messages.any((message) => message['id'] == saved['id'])) {
          _messages.add(saved);
        }
      });
      _scrollDown();
      await _sync();
    } catch (error) {
      if (mounted) setState(() => _sendError = error.toString());
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _chatAction(String action) async {
    if (_acting || _closed) return;
    final block = action == 'block';
    final remove = action == 'close';
    if (block || remove) {
      final confirm = await confirmAction(
        context,
        block ? 'Заблокировать контакт?' : 'Закрыть чат?',
        block
            ? 'Анкеты скроются для вас обоих. Общие чаты закроются и доступ к фото будет отозван.'
            : 'Чат останется в истории. Новые сообщения и доступ к открытым фото будут недоступны.',
        block ? 'Заблокировать' : 'Закрыть чат',
      );
      if (!mounted || !confirm) return;
    }
    setState(() => _acting = true);
    try {
      if (block) {
        await widget.api.call('PUT', '/users/${_partner!['id']}/block');
      } else if (remove) {
        await widget.api.call('DELETE', '/matches/${widget.chatId}');
      } else {
        await widget.api.call(
          'POST',
          '$_path/photo-requests',
          body: {'owner_user_id': _partner!['id']},
        );
      }
      await _sync();
    } catch (error) {
      if (mounted) showError(context, error);
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  Future<void> _decide(Json request, String status) async {
    if (_acting) return;
    setState(() => _acting = true);
    try {
      await widget.api.call(
        'PATCH',
        '/photo-requests/${request['id']}',
        body: {'status': status},
      );
      await _sync();
    } catch (error) {
      if (mounted) showError(context, error);
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final partner = _partner;
    return Scaffold(
      appBar: AppBar(
        title: partner == null
            ? const Text('Чат')
            : Row(
                children: [
                  ClipOval(
                    child: SizedBox.square(
                      dimension: 37,
                      child: Portrait(
                        api: widget.api,
                        person: partner,
                        blind: _blind,
                        compact: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          partner['name'] as String,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (_blind)
                          Text(
                            'Blind Chemistry',
                            style: TextStyle(
                              fontSize: 11,
                              color: theme.colorScheme.primary,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
        actions: [
          if (!_closed && partner != null)
            PopupMenuButton<String>(
              tooltip: 'Действия в чате',
              onSelected: _chatAction,
              itemBuilder: (_) => [
                if (_blind)
                  const PopupMenuItem(
                    value: 'photo',
                    child: Text('Запросить фото'),
                  ),
                const PopupMenuItem(value: 'close', child: Text('Закрыть чат')),
                const PopupMenuItem(
                  value: 'block',
                  child: Text('Заблокировать'),
                ),
              ],
            ),
        ],
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (_chat != null && !appearance.simple) const ChatSky(),
          SafeArea(
            top: false,
            child: PageWidth(
              width: 800,
              padding: 16,
              child: _chat == null
                  ? Center(
                      child: _error == null
                          ? const CircularProgressIndicator(
                              semanticsLabel: 'Загрузка чата',
                            )
                          : StatusPanel(
                              icon: Icons.cloud_off,
                              title: 'Чат недоступен',
                              description: _error.toString(),
                              action: FilledButton(
                                onPressed: _sync,
                                child: const Text('Повторить'),
                              ),
                            ),
                    )
                  : Column(
                      children: [
                        if (_error != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Text(
                              'Связь с сервером прервана. Пробуем снова.',
                              style: TextStyle(color: theme.colorScheme.error),
                            ),
                          ),
                        Expanded(
                          child: ListView(
                            controller: _scroll,
                            padding: const EdgeInsets.only(top: 12, bottom: 10),
                            children: [
                              if (_blind)
                                _PhotoPanel(
                                  api: widget.api,
                                  chatId: widget.chatId,
                                  partner: partner!,
                                  requests: _requests,
                                  closed: _closed,
                                  busy: _acting,
                                  onRequest: () => _chatAction('photo'),
                                  onDecision: _decide,
                                ),
                              if (_hasMore)
                                Center(
                                  child: TextButton(
                                    onPressed: _loadingOlder ? null : _older,
                                    child: const Text(
                                      'Загрузить предыдущие сообщения',
                                    ),
                                  ),
                                ),
                              if (_messages.isEmpty)
                                const StatusPanel(
                                  icon: Icons.auto_awesome_outlined,
                                  title: 'Время сказать «привет»',
                                  description: 'Вы понравились друг другу. Начните разговор.',
                                ),
                              if (!_closed && _messages.isEmpty)
                                for (final suggestion in _suggestions)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 8),
                                    child: OutlinedButton(
                                      onPressed: _sending
                                          ? null
                                          : () => _useSuggestion(suggestion),
                                      style: OutlinedButton.styleFrom(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 8,
                                        ),
                                      ),
                                      child: Row(
                                        children: [
                                          const Icon(
                                            Icons.auto_awesome,
                                            size: 15,
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(child: Text(suggestion)),
                                        ],
                                      ),
                                    ),
                                  ),
                              for (final message in _messages)
                                _bubble(context, message),
                            ],
                          ),
                        ),
                        if (_closed)
                          const Padding(
                            padding: EdgeInsets.all(12),
                            child: Text(
                              'Чат закрыт. История доступна для чтения.',
                            ),
                          )
                        else
                          _composer(context),
                      ],
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _bubble(BuildContext context, Json message) {
    final colors = Theme.of(context).colorScheme;
    final sent = message['sender_id'] == widget.actor;
    final at = DateTime.parse(message['sent_at'] as String).toLocal();
    final time =
        '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
    final bubble = Align(
      alignment: sent ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 410),
        margin: EdgeInsets.only(
          bottom: 8,
          left: sent ? 36 : 0,
          right: sent ? 0 : 36,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: sent ? colors.primary : colors.surface,
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(19),
            topRight: const Radius.circular(19),
            bottomLeft: Radius.circular(sent ? 19 : 6),
            bottomRight: Radius.circular(sent ? 6 : 19),
          ),
          border: sent ? null : Border.all(color: colors.outlineVariant),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText(
              message['text'] as String,
              style: TextStyle(
                color: sent ? colors.onPrimary : colors.onSurface,
                fontSize: 16,
              ),
            ),
            const SizedBox(height: 4),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  time,
                  style: TextStyle(
                    fontSize: 11,
                    color: sent ? colors.onPrimary : colors.onSurfaceVariant,
                  ),
                ),
                if (sent) ...[
                  const SizedBox(width: 4),
                  Icon(
                    Icons.check,
                    size: 14,
                    color: colors.onPrimary,
                    semanticLabel: 'Отправлено',
                  ),
                ] else
                  IconButton(
                    onPressed: () => _report(message),
                    icon: const Icon(Icons.flag_outlined, size: 16),
                    tooltip: 'Пожаловаться на сообщение',
                    constraints: const BoxConstraints.tightFor(
                      width: 40,
                      height: 36,
                    ),
                    padding: EdgeInsets.zero,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
    final id = message['id'] as String;
    if (id != _recentMessage || MediaQuery.disableAnimationsOf(context)) {
      return KeyedSubtree(key: ValueKey(id), child: bubble);
    }
    return TweenAnimationBuilder<double>(
      key: ValueKey(id),
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      child: bubble,
      builder: (context, progress, child) => Opacity(
        opacity: progress,
        child: Transform.translate(
          offset: Offset(0, 8 * (1 - progress)),
          child: child,
        ),
      ),
    );
  }

  Future<void> _report(Json message) async {
    var reason = reportReasons.keys.first;
    var comment = '';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Жалоба на сообщение'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DropdownButtonFormField<String>(
              initialValue: reason,
              decoration: const InputDecoration(labelText: 'Причина'),
              isExpanded: true,
              items: [
                for (final item in reportReasons.entries)
                  DropdownMenuItem(value: item.key, child: Text(item.value)),
              ],
              onChanged: (value) => reason = value ?? reason,
            ),
            const SizedBox(height: 8),
            TextField(
              decoration: const InputDecoration(
                labelText: 'Комментарий (необязательно)',
              ),
              maxLength: 500,
              onChanged: (value) => comment = value,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Отправить жалобу'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    try {
      await widget.api.call(
        'POST',
        '/messages/${message['id']}/report',
        body: {'reason': reason, 'comment': comment},
      );
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Жалоба принята.')));
      }
    } catch (error) {
      if (mounted) showError(context, error);
    }
  }

  void _useSuggestion(String suggestion) {
    _text.value = TextEditingValue(
      text: suggestion,
      selection: TextSelection.collapsed(offset: suggestion.length),
    );
    _focus.requestFocus();
  }

  Widget _composer(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_sendError != null)
          Text(_sendError!, style: TextStyle(color: colors.error)),
        Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  controller: _text,
                  focusNode: _focus,
                  maxLines: 4,
                  minLines: 1,
                  maxLength: 2000,
                  decoration: const InputDecoration(
                    hintText: 'Сообщение',
                    counterText: '',
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: IconButton.filled(
                  tooltip: 'Отправить сообщение',
                  onPressed: _sending ? null : _send,
                  icon: _sending
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.send_rounded),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _PhotoPanel extends StatelessWidget {
  const _PhotoPanel({
    required this.api,
    required this.chatId,
    required this.partner,
    required this.requests,
    required this.closed,
    required this.busy,
    required this.onRequest,
    required this.onDecision,
  });
  final Api api;
  final String chatId;
  final Json partner;
  final List<Json> requests;
  final bool closed;
  final bool busy;
  final VoidCallback onRequest;
  final void Function(Json, String) onDecision;

  @override
  Widget build(BuildContext context) {
    final outgoing = requests
        .where((item) => item['incoming'] == false)
        .firstOrNull;
    final incoming = requests
        .where((item) => item['incoming'] == true)
        .firstOrNull;
    final status = outgoing?['status'] as String?;
    final visible = status == 'APPROVED' && !closed;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Panel(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Blind Chemistry',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
            Text(switch (status) {
              'APPROVED' when visible => 'Собеседник открыл вам фото.',
              'PENDING' => 'Запрос отправлен. Ждём решения собеседника.',
              'REJECTED' => 'Запрос отклонён.',
              'REVOKED' => 'Доступ к фото отозван.',
              'EXPIRED' => 'Срок запроса истёк.',
              _ => 'Фотографии открываются только с согласия владельца.',
            }),
            if (visible)
              ExpansionTile(
                key: ValueKey(outgoing!['photo_id']),
                tilePadding: EdgeInsets.zero,
                leading: const Icon(Icons.image_outlined),
                title: const Text('Посмотреть фото'),
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(16),
                    child: SizedBox.square(
                      dimension: 200,
                      child: Portrait(
                        api: api,
                        person: {...partner, 'photo_id': outgoing['photo_id']},
                        blind: true,
                        chatId: chatId,
                      ),
                    ),
                  ),
                ],
              )
            else if (!closed && status != 'PENDING')
              TextButton(
                onPressed: busy ? null : onRequest,
                child: const Text('Запросить фото'),
              ),
            if (!closed && incoming?['status'] == 'PENDING') ...[
              const Text('Собеседник просит открыть ваше фото.'),
              Wrap(
                spacing: 8,
                children: [
                  FilledButton(
                    onPressed: busy
                        ? null
                        : () => onDecision(incoming!, 'APPROVED'),
                    child: const Text('Открыть фото'),
                  ),
                  OutlinedButton(
                    onPressed: busy
                        ? null
                        : () => onDecision(incoming!, 'REJECTED'),
                    child: const Text('Отклонить'),
                  ),
                ],
              ),
            ],
            if (!closed && incoming?['status'] == 'APPROVED')
              TextButton(
                onPressed: busy ? null : () => onDecision(incoming!, 'REVOKED'),
                child: const Text('Отозвать доступ к моему фото'),
              ),
          ],
        ),
      ),
    );
  }
}
