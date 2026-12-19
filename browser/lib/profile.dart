import 'pairing.dart';
import 'dart:js_interop';
import 'package:flutter/material.dart';

@JS('profileCheck')
external JSPromise<JSString> _check(
  JSBoolean create,
  JSString password,
  JSFunction onProgress,
  JSBoolean hybrid,
);

@JS('powEstimate')
external JSPromise<JSObject> _estimate();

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
  bool hybrid = false;
  String? status;

  /// What creating a key costs here, read from the module rather than copied.
  int? targetBits;
  int? meanSeconds;
  int? p99Seconds;

  /// Live progress while the single-threaded search runs.
  int? tried;
  int? bestBits;
  int? elapsed;

  @override
  void initState() {
    super.initState();
    _readEstimate();
  }

  Future<void> _readEstimate() async {
    try {
      final e = (await _estimate().toDart).dartify() as Map;
      if (!mounted) return;
      setState(() {
        targetBits = (e['bits'] as num).toInt();
        meanSeconds = (e['meanSeconds'] as num).toInt();
        p99Seconds = (e['p99Seconds'] as num).toInt();
      });
    } catch (_) {
      // Without the module the warning below still says it is slow and single
      // threaded; only the numbers are missing.
    }
  }

  String _minutes(int seconds) {
    if (seconds < 90) return '$seconds с';
    final m = (seconds / 60).round();
    return '$m мин';
  }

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
      tried = null;
      bestBits = null;
      elapsed = null;
    });
    try {
      final result = (await _check(
        create.toJS,
        password.text.toJS,
        ((JSObject progress) {
          final p = progress.dartify() as Map;
          if (!mounted) return;
          setState(() {
            tried = (p['tried'] as num).toInt();
            bestBits = (p['bestBits'] as num).toInt();
            elapsed = (p['seconds'] as num).toInt();
          });
        }).toJS,
        hybrid.toJS,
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
        if (create)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Гибридная подпись'),
            subtitle: const Text(
              'Добавляет Falcon-512 к Ed25519. Приглашения станут длиннее. '
              'После создания личности сменить тип ключа нельзя.',
            ),
            value: hybrid,
            onChanged: busy ? null : (value) => setState(() => hybrid = value),
          ),
        // Said before the person commits, not after a frozen page. The search is
        // single threaded because the shipped miner is compiled out for wasm and
        // drives std::thread; the numbers come from the module and a measurement
        // in real Chrome, not from a guess.
        if (create)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              targetBits == null
                  ? 'Создание ключа выполняет доказательство работы в одном потоке '
                        'и займёт минуты. Вкладка останется отзывчивой; ход поиска '
                        'виден ниже.'
                  : 'Создание ключа выполняет доказательство работы ($targetBits бит) '
                        'в одном потоке: в среднем ${_minutes(meanSeconds!)}, '
                        'в худшем случае до ${_minutes(p99Seconds!)}. Это ограничение '
                        'браузера, а не сети. Вкладка останется отзывчивой, ход поиска '
                        'виден ниже; закрыть страницу — значит начать заново.',
              style: TextStyle(
                color: Theme.of(context).colorScheme.tertiary,
              ),
            ),
          ),
        if (create && busy && tried != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'Проверено $tried вариантов, лучше $bestBits из $targetBits бит, '
              'прошло ${_minutes(elapsed!)}.',
            ),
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
