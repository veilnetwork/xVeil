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
  const LocalProfile({
    super.key,
    required this.onLogin,
    required this.publicDiscovery,
    required this.onSettings,
    required this.showLogin,
  });
  final ValueChanged<String> onLogin;
  final bool publicDiscovery;
  final VoidCallback onSettings;
  final bool showLogin;
  @override
  State<LocalProfile> createState() => _LocalProfileState();
}

class _LocalProfileState extends State<LocalProfile> {
  final password = TextEditingController();
  final confirmation = TextEditingController();
  int mode = -1;
  void choose(int next) {
    password.clear();
    confirmation.clear();
    setState(() {
      mode = next;
      status = null;
    });
  }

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
    if (widget.showLogin) mode = 0;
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
    if (busy) return;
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
    final submitted = password.text;
    try {
      final result = (await _check(
        create.toJS,
        submitted.toJS,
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
      if (create && RegExp(r'^[0-9a-f]{64}$').hasMatch(result)) {
        choose(0);
        widget.onLogin(submitted);
        return;
      }
      if (result == 'exists') choose(0);
      if (result == 'missing') choose(-1);
      status = switch (result) {
        'storage' => 'Хранилище браузера недоступно.',
        'invalid' => 'Не удалось открыть ключ. Проверьте пароль.',
        'exists' => 'В этом браузере уже есть ключ. Введите его пароль.',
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

  Widget choice(int index, IconData icon, String title, String detail) => Card(
    child: ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      leading: Icon(icon, color: Theme.of(context).colorScheme.primary),
      title: Text(title),
      subtitle: Text(detail),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => choose(index),
    ),
  );

  void login() {
    final value = password.text;
    if (value.isEmpty) {
      setState(() => status = 'Введите пароль браузера.');
      return;
    }
    password.clear();
    widget.onLogin(value);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (mode == -1) ...[
          Text('Как начать?', style: theme.textTheme.headlineSmall),
          const SizedBox(height: 8),
          const Text(
            'Превью для тестовых личностей. Не используйте основной профиль или сертификат восстановления.',
          ),
          const SizedBox(height: 14),
          choice(
            1,
            Icons.add_circle_outline,
            'Создать личность',
            'Начните с нового тестового профиля.',
          ),
          choice(
            2,
            Icons.add_link,
            'Привязать устройство',
            'Используйте QR-код из приложения xVeil.',
          ),
          choice(
            0,
            Icons.lock_open,
            'Войти',
            'Откройте личность, сохранённую в этом браузере.',
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Icon(
                Icons.hub_outlined,
                size: 20,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  widget.publicDiscovery
                      ? 'Узлы найдутся автоматически при входе.'
                      : 'Будет использован ваш узел.',
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: widget.onSettings,
            icon: const Icon(Icons.tune),
            label: const Text('Настройки сети'),
          ),
          const BrowserLimits(),
        ] else ...[
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: busy ? null : () => choose(-1),
              icon: const Icon(Icons.arrow_back),
              label: const Text('Назад'),
            ),
          ),
          Text(switch (mode) {
            1 => 'Новая тестовая личность',
            2 => 'Привязать устройство',
            _ => 'Вход в чаты',
          }, style: theme.textTheme.titleLarge),
          const SizedBox(height: 12),
          if (mode == 2)
            PairBrowser(onLinked: () => choose(0))
          else ...[
            Text(
              create
                  ? 'Задайте пароль от 12 символов. Ключ сохранится в этом браузере. Не закрывайте вкладку до окончания создания.'
                  : 'Введите пароль от тестовой личности в этом браузере. Соединение установится автоматически.',
            ),
            const SizedBox(height: 16),
            TextField(
              controller: password,
              obscureText: true,
              enabled: !busy,
              onSubmitted: create || busy ? null : (_) => login(),
              decoration: const InputDecoration(labelText: 'Тестовый пароль'),
            ),
            if (create) const SizedBox(height: 12),
            if (create)
              TextField(
                controller: confirmation,
                obscureText: true,
                enabled: !busy,
                decoration: const InputDecoration(
                  labelText: 'Повторите пароль',
                ),
              ),
            if (create)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text('Параметры ключа'),
                children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Гибридная подпись'),
                    subtitle: const Text(
                      'Добавляет Falcon-512 к Ed25519. Приглашения станут длиннее. '
                      'После создания личности сменить тип ключа нельзя.',
                    ),
                    value: hybrid,
                    onChanged: busy
                        ? null
                        : (value) => setState(() => hybrid = value),
                  ),
                ],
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
                      ? 'Создание ключа в одном потоке '
                            'займёт несколько минут. Ход поиска '
                            'виден ниже.'
                      : 'Браузер создаёт ключ в одном потоке. Это занимает '
                            'в среднем ${_minutes(meanSeconds!)}. '
                            'Иногда это длится более ${_minutes(p99Seconds!)}. '
                            'Ход поиска '
                            'виден ниже.',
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
            if (widget.publicDiscovery)
              const Text(
                'При входе публичные реле Nostr увидят ваш IP-адрес. Узел Veil получит ID устройства.',
              ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: busy
                  ? null
                  : create
                  ? run
                  : login,
              child: Text(
                busy
                    ? 'Создаём ключ…'
                    : create
                    ? 'Создать и войти'
                    : 'Войти с этой личностью',
              ),
            ),
            if (!create)
              TextButton(
                onPressed: busy ? null : run,
                child: const Text('Проверить пароль без подключения'),
              ),
          ],
        ],
        if (status != null)
          Semantics(liveRegion: true, child: SelectableText(status!)),
      ],
    );
  }
}

class BrowserLimits extends StatelessWidget {
  const BrowserLimits({super.key});
  @override
  Widget build(BuildContext context) => const ExpansionTile(
    tilePadding: EdgeInsets.zero,
    leading: Icon(Icons.info_outline),
    title: Text('Чем отличается веб-версия'),
    children: [
      ListTile(
        title: Text('Сообщения и звонки'),
        subtitle: Text(
          'Держите вкладку открытой. Браузер может приостановить её в фоне. Для постоянной работы используйте приложение.',
        ),
      ),
      ListTile(
        title: Text('Хранение на устройстве'),
        subtitle: Text(
          'Ключ хранится в данных сайта. Если их очистить, браузер потеряет доступ. Скрытый том доступен только в приложении, где есть прямой доступ к файловой системе.',
        ),
      ),
      ListTile(
        title: Text('Срок сеанса'),
        subtitle: Text('Через час войдите снова. Пароль остаётся у вас.'),
      ),
    ],
  );
}
