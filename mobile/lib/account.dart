import 'package:material_ui/material_ui.dart';

import 'appearance.dart';

import 'package:image_picker/image_picker.dart';

import 'account_security.dart';
import 'api.dart';
import 'design.dart';
import 'inbox.dart';
import 'orbit.dart';

class WelcomePage extends StatefulWidget {
  const WelcomePage({super.key, required this.api, required this.onSession});
  final Api api;
  final Future<void> Function(String) onSession;

  @override
  State<WelcomePage> createState() => _WelcomePageState();
}

class _WelcomePageState extends State<WelcomePage> {
  final _form = GlobalKey<FormState>();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _birth = TextEditingController();
  bool _register = false;
  bool _consent = false;
  bool _rules = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _birth.dispose();
    super.dispose();
  }

  Future<void> _submit({bool demo = false}) async {
    if (_busy || (!demo && !_form.currentState!.validate())) return;
    if (!demo && _register && (!_consent || !_rules)) {
      setState(
        () => _error = 'Подтвердите правила и согласие на обработку данных.',
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await widget.api.call(
        'POST',
        demo ? '/auth/demo' : (_register ? '/auth/register' : '/auth/login'),
        body: demo
            ? null
            : {
                'email': _email.text,
                'password': _password.text,
                if (_register) ...{
                  'birth_date': _birth.text.trim(),
                  'consent': _consent,
                  'rules_accepted': _rules,
                },
              },
      );
      await widget.onSession(result['access_token'] as String);
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Scaffold(
      body: OrbitBackdrop(
        showOrbits: true,
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(vertical: 28),
            child: PageWidth(
              width: 1010,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final wide = constraints.maxWidth >= 760;
                  final form = Panel(
                    padding: const EdgeInsets.all(26),
                    child: AutofillGroup(
                      child: Form(
                        key: _form,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              _register ? 'Создать аккаунт' : 'Войти',
                              style: theme.textTheme.titleLarge,
                            ),
                            const SizedBox(height: 20),
                            TextFormField(
                              controller: _email,
                              enabled: !_busy,
                              keyboardType: TextInputType.emailAddress,
                              textInputAction: TextInputAction.next,
                              autofillHints: const [AutofillHints.email],
                              decoration: const InputDecoration(
                                labelText: 'Электронная почта',
                              ),
                              validator: (value) => (value ?? '').contains('@')
                                  ? null
                                  : 'Введите email',
                            ),
                            const SizedBox(height: 12),
                            TextFormField(
                              controller: _password,
                              enabled: !_busy,
                              obscureText: true,
                              autofillHints: [
                                _register
                                    ? AutofillHints.newPassword
                                    : AutofillHints.password,
                              ],
                              decoration: const InputDecoration(
                                labelText: 'Пароль',
                              ),
                              validator: (value) =>
                                  (value?.runes.length ?? 0) >= 12
                                  ? null
                                  : 'Минимум 12 символов',
                              onFieldSubmitted: (_) {
                                if (!_register) _submit();
                              },
                            ),
                            if (_register) ...[
                              const SizedBox(height: 12),
                              TextFormField(
                                controller: _birth,
                                enabled: !_busy,
                                keyboardType: TextInputType.datetime,
                                decoration: const InputDecoration(
                                  labelText: 'Дата рождения',
                                  hintText: 'ГГГГ-ММ-ДД',
                                ),
                                validator: (value) =>
                                    RegExp(r'^\d{4}-\d{2}-\d{2}$')
                                        .hasMatch(value?.trim() ?? '')
                                    ? null
                                    : 'Укажите дату в формате ГГГГ-ММ-ДД',
                              ),
                              const SizedBox(height: 8),
                              CheckboxListTile(
                                contentPadding: EdgeInsets.zero,
                                title: const Text(
                                  'Согласен на хранение анкеты и переписки в локальной базе прототипа.',
                                ),
                                controlAffinity:
                                    ListTileControlAffinity.leading,
                                value: _consent,
                                onChanged: _busy
                                    ? null
                                    : (value) =>
                                          setState(() => _consent = value!),
                              ),
                              CheckboxListTile(
                                contentPadding: EdgeInsets.zero,
                                title: const Text(
                                  'Мне есть 18 лет. Использую только тестовые данные.',
                                ),
                                controlAffinity:
                                    ListTileControlAffinity.leading,
                                value: _rules,
                                onChanged: _busy
                                    ? null
                                    : (value) =>
                                          setState(() => _rules = value!),
                              ),
                            ],
                            if (_error != null) ...[
                              const SizedBox(height: 10),
                              Semantics(
                                liveRegion: true,
                                child: Text(
                                  _error!,
                                  style: TextStyle(color: colors.error),
                                ),
                              ),
                            ],
                            const SizedBox(height: 18),
                            FilledButton(
                              onPressed: _busy ? null : _submit,
                              child: Text(
                                _busy
                                    ? 'Подключаемся…'
                                    : (_register
                                          ? 'Зарегистрироваться'
                                          : 'Войти'),
                              ),
                            ),
                            const SizedBox(height: 7),
                            TextButton(
                              onPressed: _busy
                                  ? null
                                  : () => setState(() {
                                      _register = !_register;
                                      _error = null;
                                    }),
                              child: Text(
                                _register
                                    ? 'У меня уже есть аккаунт'
                                    : 'Создать аккаунт',
                              ),
                            ),
                            if (!_register)
                              TextButton(
                                onPressed: _busy
                                    ? null
                                    : () async {
                                        final reset =
                                            await Navigator.of(context)
                                                .push<bool>(
                                                  MaterialPageRoute(
                                                    builder: (_) =>
                                                        ResetPasswordPage(
                                                          api: widget.api,
                                                        ),
                                                  ),
                                                );
                                        if (context.mounted && reset == true) {
                                          ScaffoldMessenger.of(context)
                                              .showSnackBar(
                                                const SnackBar(
                                                  content: Text(
                                                    'Пароль изменён. Войдите с новым паролем.',
                                                  ),
                                                ),
                                              );
                                        }
                                      },
                                child: const Text('Забыли пароль?'),
                              ),
                          ],
                        ),
                      ),
                    ),
                  );
                  final intro = Stack(
                    clipBehavior: Clip.hardEdge,
                    children: [
                      if (!appearance.simple)
                        Positioned(
                          top: wide ? -12 : -16,
                          right: wide ? -94 : -59,
                          child: SignalDial(
                            color: colors.primary.withValues(
                              alpha: wide ? .64 : .74,
                            ),
                            size: wide ? 258 : 187,
                          ),
                        ),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          EntranceBeat(
                            index: 0,
                            child: Text(
                              'На одной\nволне.',
                              style: theme.textTheme.displaySmall?.copyWith(
                                fontSize: wide ? 51 : 37,
                                height: 1.07,
                              ),
                            ),
                          ),
                          const SizedBox(height: 17),
                          EntranceBeat(
                            index: 1,
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth: wide ? 345 : 240,
                              ),
                              child: Text(
                                'Знакомьтесь с людьми из своего города, с которыми есть о чём поговорить.',
                                style: theme.textTheme.bodyLarge,
                              ),
                            ),
                          ),
                          const SizedBox(height: 19),
                          EntranceBeat(
                            index: 2,
                            child: FilledButton.icon(
                              onPressed: _busy
                                  ? null
                                  : () => _submit(demo: true),
                              icon: const Icon(
                                Icons.auto_awesome_rounded,
                                size: 20,
                              ),
                              label: const Text('Попробовать демо'),
                            ),
                          ),
                          const SizedBox(height: 9),
                          Text(
                            'Без регистрации · вымышленные анкеты',
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ],
                  );
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Flexible(child: FittedBox(child: Wordmark())),
                          AppearanceButton(),
                        ],
                      ),
                      SizedBox(height: wide ? 64 : 32),
                      if (wide)
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Expanded(child: intro),
                            const SizedBox(width: 58),
                            Expanded(child: form),
                          ],
                        )
                      else
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [intro, const SizedBox(height: 28), form],
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class ProfileTab extends StatefulWidget {
  const ProfileTab({
    super.key,
    required this.api,
    required this.profile,
    required this.catalogue,
    required this.onChange,
    required this.onLogout,
    required this.onDeleted,
  });
  final Api api;
  final Json profile;
  final Json catalogue;
  final ValueChanged<Json> onChange;
  final Future<void> Function() onLogout;
  final Future<void> Function() onDeleted;

  @override
  State<ProfileTab> createState() => _ProfileTabState();
}

class _ProfileTabState extends State<ProfileTab> {
  bool _uploading = false;
  bool _changingAccount = false;

  Future<void> _visibility(bool visible) async {
    setState(() => _changingAccount = true);
    try {
      final profile = await widget.api.call(
        'PUT',
        '/users/me/visibility',
        body: {'visible': visible},
      );
      if (mounted) widget.onChange(profile);
    } catch (error) {
      if (mounted) showError(context, error);
    } finally {
      if (mounted) setState(() => _changingAccount = false);
    }
  }

  Future<void> _deleteAccount() async {
    var password = '';
    final demo = widget.profile['demo'] == true;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Удалить аккаунт?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Анкета, фото, реакции и связанные чаты будут удалены.'),
            if (!demo) ...[
              const SizedBox(height: 12),
              TextField(
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Текущий пароль'),
                onChanged: (value) => password = value,
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Удалить аккаунт'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    setState(() => _changingAccount = true);
    try {
      await widget.api.call(
        'DELETE',
        '/users/me',
        body: {'confirm': true, if (!demo) 'password': password},
      );
      await widget.onDeleted();
    } catch (error) {
      if (mounted) showError(context, error);
    } finally {
      if (mounted) setState(() => _changingAccount = false);
    }
  }

  Future<void> _photo({bool remove = false}) async {
    if (_uploading) return;
    setState(() => _uploading = true);
    try {
      if (remove) {
        final ok = await confirmAction(
          context,
          'Удалить фото?',
          'Выданный доступ к этому фото будет отозван.',
          'Удалить',
        );
        if (!ok) return;
        await widget.api.call('DELETE', '/users/me/photos');
      } else {
        final file = await ImagePicker().pickImage(
          source: ImageSource.gallery,
          maxWidth: 1600,
          maxHeight: 1600,
        );
        if (file == null || !mounted) return;
        if (await file.length() > 10 * 1024 * 1024) {
          throw const ApiException('Размер фото должен быть до 10 МБ.');
        }
        if (!mounted) return;
        if (widget.profile['photo_id'] != null) {
          final ok = await confirmAction(
            context,
            'Заменить фото?',
            'Выданный доступ к старому фото будет отозван.',
            'Заменить',
          );
          if (!ok) return;
        }
        await widget.api.uploadPhoto(await file.readAsBytes(), file.name);
      }
      final profile = await widget.api.call('GET', '/users/me');
      if (mounted) widget.onChange(profile);
    } catch (error) {
      if (mounted) showError(context, error);
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _edit() async {
    final result = await Navigator.of(context).push<Json>(
      MaterialPageRoute(
        builder: (context) => ProfileEditor(
          api: widget.api,
          profile: widget.profile,
          catalogue: widget.catalogue,
        ),
      ),
    );
    if (mounted && result != null) widget.onChange(result);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final profile = widget.profile;
    final completion = profile['completion'] as int;
    final filled = (profile['completion_tasks'] as List).isEmpty;
    return PageWidth(
      width: 730,
      child: ListView(
        padding: const EdgeInsets.only(top: 24, bottom: 24),
        children: [
          Text('Мой профиль', style: theme.textTheme.headlineMedium),
          const SizedBox(height: 18),
          Panel(
            child: Column(
              children: [
                SizedBox(
                  height: 111,
                  child: Stack(
                    alignment: Alignment.center,
                    fit: StackFit.expand,
                    children: [
                      OrbitArt(color: theme.colorScheme.primary),
                      Center(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: theme.colorScheme.primary,
                              width: 2,
                            ),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(4),
                            child: ClipOval(
                              child: SizedBox.square(
                                dimension: 81,
                                child: Portrait(
                                  api: widget.api,
                                  person: profile,
                                  compact: true,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  filled
                      ? '${profile['name']}, ${profile['age']}'
                      : 'Заполните анкету',
                  style: theme.textTheme.titleLarge,
                  textAlign: TextAlign.center,
                ),
                if ((profile['city'] as String).isNotEmpty)
                  Text(profile['city'] as String),
                const SizedBox(height: 14),
                FilledButton.icon(
                  onPressed: _edit,
                  icon: const Icon(Icons.edit_outlined),
                  label: Text(
                    filled ? 'Редактировать анкету' : 'Заполнить анкету',
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TweenAnimationBuilder<double>(
                  tween: Tween(end: completion.toDouble()),
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 430),
                  curve: Curves.easeOutCubic,
                  builder: (context, value, _) => Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        'Анкета заполнена на ${value.round()}%',
                        style: theme.textTheme.titleLarge,
                      ),
                      const SizedBox(height: 10),
                      LinearProgressIndicator(
                        value: value / 100,
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ],
                  ),
                ),
                if (!filled) ...[
                  const SizedBox(height: 8),
                  const Text(
                    'Укажите имя, город, описание от 20 символов и минимум три интереса.',
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Фото', style: theme.textTheme.titleLarge),
                const SizedBox(height: 6),
                const Text(
                  'В обычном режиме видно фото или аватар. В Blind Chemistry вы решаете, кому открыть фото.',
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _uploading ? null : _photo,
                      icon: const Icon(Icons.add_photo_alternate_outlined),
                      label: Text(
                        _uploading
                            ? 'Обрабатываем…'
                            : (profile['photo_id'] != null
                                  ? 'Заменить фото'
                                  : 'Добавить фото'),
                      ),
                    ),
                    if (profile['photo_id'] != null)
                      TextButton(
                        onPressed: _uploading
                            ? null
                            : () => _photo(remove: true),
                        child: const Text('Удалить'),
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Panel(
            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 12),
            child: Column(
              children: [
                SwitchListTile(
                  title: const Text('Показывать анкету'),
                  subtitle: const Text(
                    'На паузе текущие чаты остаются доступны.',
                  ),
                  value: profile['visible'] == true,
                  onChanged: _changingAccount ? null : _visibility,
                ),
                if (profile['moderator'] == true)
                  ListTile(
                    leading: const Icon(Icons.flag_outlined),
                    title: const Text('Очередь жалоб'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => ModerationPage(api: widget.api),
                      ),
                    ),
                  ),
                ListTile(
                  leading: const Icon(Icons.delete_outline),
                  title: const Text('Удалить аккаунт'),
                  onTap: _changingAccount ? null : _deleteAccount,
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          TextButton.icon(
            onPressed: () async {
              try {
                await widget.onLogout();
              } catch (error) {
                if (context.mounted) showError(context, error);
              }
            },
            icon: const Icon(Icons.logout),
            label: const Text('Выйти'),
          ),
        ],
      ),
    );
  }
}

class ProfileEditor extends StatefulWidget {
  const ProfileEditor({
    super.key,
    required this.api,
    required this.profile,
    required this.catalogue,
  });
  final Api api;
  final Json profile;
  final Json catalogue;

  @override
  State<ProfileEditor> createState() => _ProfileEditorState();
}

class _ProfileEditorState extends State<ProfileEditor> {
  final _key = GlobalKey<FormState>();
  late final _name = TextEditingController(
    text: widget.profile['name'] as String,
  );
  late final _bio = TextEditingController(
    text: widget.profile['bio'] as String,
  );
  late String _goal = widget.profile['goal'] as String;
  late String _city = widget.profile['city'] as String;
  late String _avatar = widget.profile['avatar'] as String;
  late final _tags = strings(widget.profile['interests']).toSet();
  bool _saving = false;
  String? _tagError;

  @override
  void dispose() {
    _name.dispose();
    _bio.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final formOk = _key.currentState!.validate();
    setState(
      () => _tagError = _tags.length < 3
          ? 'Выберите хотя бы три интереса.'
          : null,
    );
    if (!formOk || _tagError != null) return;
    setState(() => _saving = true);
    try {
      final updated = await widget.api.call(
        'PATCH',
        '/users/me',
        versioned: true,
        body: {
          'name': _name.text,
          'city': _city,
          'goal': _goal,
          'bio': _bio.text,
          'interests': _tags.toList(),
          'avatar': _avatar,
        },
      );
      if (mounted) Navigator.pop(context, updated);
    } catch (error) {
      if (mounted) showError(context, error);
      if (error is ApiException && error.status == 412) {
        try {
          await widget.api.call('GET', '/users/me');
        } catch (_) {}
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final goals = widget.catalogue['goals'] as Json;
    return Scaffold(
      appBar: AppBar(title: const Text('Анкета'), scrolledUnderElevation: 0),
      body: PageWidth(
        width: 730,
        child: Form(
          key: _key,
          child: ListView(
            padding: const EdgeInsets.symmetric(vertical: 20),
            children: [
              TextFormField(
                controller: _name,
                maxLength: 50,
                decoration: const InputDecoration(labelText: 'Имя'),
                validator: (value) => (value?.trim().runes.length ?? 0) >= 2
                    ? null
                    : 'Введите имя',
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                initialValue: _city.isEmpty ? null : _city,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Город'),
                items: [
                  for (final city in strings(widget.catalogue['cities']))
                    DropdownMenuItem(value: city, child: Text(city)),
                ],
                validator: (value) => value == null ? 'Выберите город' : null,
                onChanged: (value) => setState(() => _city = value ?? ''),
              ),
              const SizedBox(height: 14),
              DropdownButtonFormField<String>(
                initialValue: _goal,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Цель знакомства'),
                items: [
                  for (final entry in goals.entries)
                    DropdownMenuItem(
                      value: entry.key,
                      child: Text(entry.value as String),
                    ),
                ],
                onChanged: (value) => setState(() => _goal = value ?? _goal),
              ),
              const SizedBox(height: 14),
              TextFormField(
                controller: _bio,
                minLines: 3,
                maxLines: 7,
                maxLength: 1000,
                decoration: const InputDecoration(
                  labelText: 'О себе',
                  alignLabelWithHint: true,
                ),
                validator: (value) => (value?.trim().runes.length ?? 0) >= 20
                    ? null
                    : 'Напишите от 20 символов',
              ),
              const SizedBox(height: 10),
              Text('Интересы', style: theme.textTheme.titleLarge),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final item in strings(widget.catalogue['tags']))
                    FilterChip(
                      label: Text(item),
                      selected: _tags.contains(item),
                      onSelected: _tags.length == 15 && !_tags.contains(item)
                          ? null
                          : (selected) => setState(() {
                              if (selected) {
                                _tags.add(item);
                              } else {
                                _tags.remove(item);
                              }
                              _tagError = null;
                            }),
                    ),
                ],
              ),
              if (_tagError != null)
                Semantics(
                  liveRegion: true,
                  child: Text(
                    _tagError!,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
              const SizedBox(height: 16),
              Text('Цвет аватара', style: theme.textTheme.titleLarge),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                children: [
                  for (final entry in const {
                    'iris': 'Сирень',
                    'peach': 'Роза',
                    'mint': 'Мята',
                    'night': 'Индиго',
                  }.entries)
                    ChoiceChip(
                      label: Text(entry.value),
                      selected: _avatar == entry.key,
                      avatar: CircleAvatar(
                        backgroundColor: avatarColors[entry.key]!.$1,
                        radius: 8,
                      ),
                      onSelected: (_) => setState(() => _avatar = entry.key),
                    ),
                ],
              ),
              const SizedBox(height: 20),
              FilledButton(
                onPressed: _saving ? null : _save,
                child: Text(_saving ? 'Сохраняем…' : 'Сохранить анкету'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
