import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'design.dart';

class VerifyEmailPage extends StatefulWidget {
  const VerifyEmailPage({
    super.key,
    required this.api,
    required this.email,
    required this.onVerified,
    required this.onLogout,
  });

  final Api api;
  final String email;
  final Future<void> Function() onVerified;
  final Future<void> Function() onLogout;

  @override
  State<VerifyEmailPage> createState() => _VerifyEmailPageState();
}

class _VerifyEmailPageState extends State<VerifyEmailPage> {
  final _code = TextEditingController();
  bool _busy = false;
  String? _notice;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _act({bool resend = false}) async {
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      if (resend) {
        final result = await widget.api.call('POST', '/auth/email/resend');
        if (result['verified'] == true) {
          await widget.onVerified();
        } else if (mounted) {
          setState(() => _notice = 'Запросили новое письмо.');
        }
      } else {
        await widget.api.call(
          'POST',
          '/auth/email/verify',
          body: {'code': _code.text.trim()},
        );
        await widget.onVerified();
      }
    } catch (error) {
      if (mounted) showError(context, error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Wordmark()),
    body: PageWidth(
      width: 580,
      child: ListView(
        padding: const EdgeInsets.symmetric(vertical: 24),
        children: [
          Text(
            'Подтвердите почту',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: 8),
          Text(
            'Введите код из письма на ${widget.email}. Код действует 15 минут.',
          ),
          const SizedBox(height: 20),
          TextField(
            controller: _code,
            decoration: const InputDecoration(labelText: 'Код из письма'),
            textInputAction: TextInputAction.done,
            onSubmitted: (_) {
              if (!_busy) _act();
            },
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _busy ? null : () => _act(),
            child: const Text('Подтвердить'),
          ),
          TextButton(
            onPressed: _busy ? null : () => _act(resend: true),
            child: const Text('Запросить новый код'),
          ),
          if (_notice != null) Text(_notice!),
          TextButton(
            onPressed: _busy
                ? null
                : () async {
                    try {
                      await widget.onLogout();
                    } catch (error) {
                      if (context.mounted) showError(context, error);
                    }
                  },
            child: const Text('Выйти'),
          ),
        ],
      ),
    ),
  );
}

class ResetPasswordPage extends StatefulWidget {
  const ResetPasswordPage({super.key, required this.api});
  final Api api;

  @override
  State<ResetPasswordPage> createState() => _ResetPasswordPageState();
}

class _ResetPasswordPageState extends State<ResetPasswordPage> {
  final _email = TextEditingController();
  final _code = TextEditingController();
  final _password = TextEditingController();
  bool _requested = false;
  bool _busy = false;

  @override
  void dispose() {
    _email.dispose();
    _code.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit({bool resend = false}) async {
    setState(() => _busy = true);
    try {
      final email = _email.text.trim();
      if (!_requested || resend) {
        await widget.api.call(
          'POST',
          '/auth/password-reset/request',
          body: {'email': email},
        );
        if (mounted) setState(() => _requested = true);
      } else {
        await widget.api.call(
          'POST',
          '/auth/password-reset/confirm',
          body: {
            'email': email,
            'code': _code.text.trim(),
            'password': _password.text,
          },
        );
        if (mounted) Navigator.of(context).pop(true);
      }
    } catch (error) {
      if (mounted) showError(context, error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Восстановление пароля')),
    body: PageWidth(
      width: 540,
      child: ListView(
        padding: const EdgeInsets.symmetric(vertical: 24),
        children: [
          TextField(
            controller: _email,
            enabled: !_requested && !_busy,
            decoration: const InputDecoration(labelText: 'Электронная почта'),
            keyboardType: TextInputType.emailAddress,
          ),
          if (_requested) ...[
            const SizedBox(height: 12),
            const Text('Если аккаунт существует, на его почту придёт код.'),
            const SizedBox(height: 12),
            TextField(
              controller: _code,
              decoration: const InputDecoration(labelText: 'Код из письма'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _password,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Новый пароль',
                helperText: 'От 12 символов',
              ),
            ),
          ],
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _busy ? null : _submit,
            child: Text(
              _requested ? 'Сохранить новый пароль' : 'Запросить код',
            ),
          ),
          if (_requested)
            TextButton(
              onPressed: _busy ? null : () => _submit(resend: true),
              child: const Text('Запросить новый код'),
            ),
        ],
      ),
    ),
  );
}
