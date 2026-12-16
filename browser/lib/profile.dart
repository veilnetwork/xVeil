import 'pairing.dart';
import 'dart:js_interop';
import 'package:flutter/material.dart';

@JS('profileCheck')
external JSPromise<JSString> _check(JSBoolean create, JSString password);

class LocalProfile extends StatefulWidget {
  const LocalProfile({super.key, required this.onLogin});
  final ValueChanged<String> onLogin;
  @override
  State<LocalProfile> createState() => _LocalProfileState();
}

class _LocalProfileState extends State<LocalProfile> {
  final password = TextEditingController();
  final confirmation = TextEditingController();
  int mode = 0;
  bool get create => mode == 1;
  bool busy = false;
  String? status;

  @override
  void dispose() {
    password.dispose();
    confirmation.dispose();
    super.dispose();
  }

  Future<void> run() async {
    if (create &&
        (password.text.runes.length < 12 ||
            password.text != confirmation.text)) {
      setState(
        () => status = 'Введите одинаковый пароль длиной от 12 символов.',
      );
      return;
    }
    setState(() {
      busy = true;
      status = null;
    });
    try {
      final result = (await _check(
        create.toJS,
        password.text.toJS,
      ).toDart).toDart;
      if (!mounted) return;
      status = switch (result) {
        'storage' => 'Хранилище браузера недоступно.',
        'invalid' => 'Не удалось открыть ключ. Проверьте пароль.',
        'exists' => 'В этом браузере уже есть ключ. Выберите «Войти».',
        'missing' => 'Сначала создайте тестовый ключ.',
        _ => 'Идентификатор тестовой личности\n$result',
      };
    } catch (_) {
      status = 'Не удалось выполнить проверку.';
    } finally {
      if (mounted) {
        password.clear();
        confirmation.clear();
        setState(() => busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) => ExpansionTile(
    tilePadding: EdgeInsets.zero,
    title: const Text('Локальный ключ личности'),
    children: [
      const Text(
        'Только для теста. Ключ хранится в этом браузере и исчезнет при очистке данных сайта. Для входа укажите ID доверенного узла. Оставьте адрес пустым для поиска по подписи узла. Узел увидит постоянный ID устройства. Сеанс действует один час.',
      ),
      const SizedBox(height: 12),
      SegmentedButton<int>(
        segments: const [
          ButtonSegment(value: 0, label: Text('Войти')),
          ButtonSegment(value: 1, label: Text('Создать')),
          ButtonSegment(value: 2, label: Text('Привязать')),
        ],
        showSelectedIcon: false,
        selected: {mode},
        onSelectionChanged: busy
            ? null
            : (s) => setState(() {
                mode = s.single;
                status = null;
                password.clear();
                confirmation.clear();
              }),
      ),
      if (mode == 2)
        const PairBrowser()
      else ...[
        TextField(
          controller: password,
          obscureText: true,
          enabled: !busy,
          decoration: const InputDecoration(labelText: 'Тестовый пароль'),
        ),
        if (create)
          TextField(
            controller: confirmation,
            obscureText: true,
            enabled: !busy,
            decoration: const InputDecoration(labelText: 'Повторите пароль'),
          ),
        const SizedBox(height: 12),
        if (!create)
          FilledButton(
            onPressed: busy
                ? null
                : () {
                    final value = password.text;
                    password.clear();
                    widget.onLogin(value);
                  },
            child: const Text('Войти с этой личностью'),
          ),
        TextButton(
          onPressed: busy ? null : run,
          child: Text(
            busy
                ? 'Подождите…'
                : create
                ? 'Создать ключ'
                : 'Проверить пароль',
          ),
        ),
        if (status != null) SelectableText(status!),
      ],
    ],
  );
}
