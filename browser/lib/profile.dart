import 'language.dart';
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
  UiMessage? status;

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
    if (seconds < 90) return ui('$seconds с', '$seconds s');
    final m = (seconds / 60).round();
    return ui('$m мин', '$m min');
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
        () => status = UiMessage(
          'Введите одинаковый пароль длиной от 12 символов.',
          'Enter the same password of at least 12 characters twice.',
        ),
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
        'storage' => UiMessage(
          'Хранилище браузера недоступно.',
          'Browser storage unavailable.',
        ),
        'invalid' => UiMessage(
          'Не удалось открыть ключ. Проверьте пароль.',
          'Could not unlock the key. Check your password.',
        ),
        'exists' => UiMessage(
          'В этом браузере уже есть ключ. Введите его пароль.',
          'This browser already has a key. Enter its password.',
        ),
        'missing' => UiMessage(
          'Сначала создайте тестовый ключ.',
          'Create a test key first.',
        ),
        _ => UiMessage(
          'Идентификатор тестовой личности\n$result',
          'Test identity ID\n$result',
        ),
      };
    } catch (_) {
      status = UiMessage('Не удалось выполнить проверку.', 'Check failed.');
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
      setState(
        () => status = UiMessage(
          'Введите пароль браузера.',
          'Enter your browser password.',
        ),
      );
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
          Text(
            ui('Как начать?', 'How do I start?'),
            style: theme.textTheme.headlineSmall,
          ),
          const SizedBox(height: 8),
          Text(
            ui(
              'Превью для тестовых личностей. Не используйте основной профиль или сертификат восстановления.',
              'Preview for test identities. Do not use your primary profile or recovery certificate.',
            ),
          ),
          const SizedBox(height: 14),
          choice(
            1,
            Icons.add_circle_outline,
            ui('Создать личность', 'Create identity'),
            ui(
              'Начните с нового тестового профиля.',
              'Start with a new test profile.',
            ),
          ),
          choice(
            2,
            Icons.add_link,
            ui('Привязать устройство', 'Link device'),
            ui(
              'Используйте QR-код из приложения xVeil.',
              'Use a QR code from the xVeil app.',
            ),
          ),
          choice(
            0,
            Icons.lock_open,
            ui('Войти', 'Sign in'),
            ui(
              'Откройте личность, сохранённую в этом браузере.',
              'Open the identity saved in this browser.',
            ),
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
                      ? ui(
                          'Узлы найдутся автоматически при входе.',
                          'Nodes will be discovered automatically when you sign in.',
                        )
                      : ui(
                          'Будет использован ваш узел.',
                          'Your own node will be used.',
                        ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: widget.onSettings,
            icon: const Icon(Icons.tune),
            label: Text(ui('Настройки сети', 'Network settings')),
          ),
          BrowserLimits(),
        ] else ...[
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: busy ? null : () => choose(-1),
              icon: const Icon(Icons.arrow_back),
              label: Text(ui('Назад', 'Back')),
            ),
          ),
          Text(switch (mode) {
            1 => ui('Новая тестовая личность', 'New test identity'),
            2 => ui('Привязать устройство', 'Link device'),
            _ => ui('Вход в чаты', 'Sign in to chats'),
          }, style: theme.textTheme.titleLarge),
          const SizedBox(height: 12),
          if (mode == 2)
            PairBrowser(onLinked: () => choose(0))
          else ...[
            Text(
              create
                  ? ui(
                      'Задайте пароль от 12 символов. Ключ сохранится в этом браузере. Не закрывайте вкладку до окончания создания.',
                      'Set a password of at least 12 characters. The key will be saved in this browser. Keep this tab open until creation finishes.',
                    )
                  : ui(
                      'Введите пароль от тестовой личности в этом браузере. Соединение установится автоматически.',
                      'Enter the password for the test identity in this browser. It will connect automatically.',
                    ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: password,
              obscureText: true,
              enabled: !busy,
              onSubmitted: create || busy ? null : (_) => login(),
              decoration: InputDecoration(
                labelText: ui('Тестовый пароль', 'Test password'),
              ),
            ),
            if (create) const SizedBox(height: 12),
            if (create)
              TextField(
                controller: confirmation,
                obscureText: true,
                enabled: !busy,
                decoration: InputDecoration(
                  labelText: ui('Повторите пароль', 'Repeat password'),
                ),
              ),
            if (create)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text(ui('Параметры ключа', 'Key settings')),
                children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(ui('Гибридная подпись', 'Hybrid signature')),
                    subtitle: Text(
                      ui(
                        'Добавляет Falcon-512 к Ed25519. Приглашения станут длиннее. '
                            'После создания личности сменить тип ключа нельзя.',
                        'Adds Falcon-512 to Ed25519. Invitations will be longer. You cannot change the key type after creating an identity.',
                      ),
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
                      ? ui(
                          'Создание ключа в одном потоке '
                              'займёт несколько минут. Ход поиска '
                              'виден ниже.',
                          'Creating a key on a single thread takes a few minutes. Follow progress below.',
                        )
                      : ui(
                          'Браузер создаёт ключ в одном потоке. Это занимает '
                              'в среднем ${_minutes(meanSeconds!)}. '
                              'Иногда это длится более ${_minutes(p99Seconds!)}. '
                              'Ход поиска '
                              'виден ниже.',
                          'This browser creates a key on one thread. It takes ${_minutes(meanSeconds!)} on average and sometimes more than ${_minutes(p99Seconds!)}. Follow progress below.',
                        ),
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.tertiary,
                  ),
                ),
              ),
            if (create && busy && tried != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  ui(
                    'Проверено $tried вариантов, лучше $bestBits из $targetBits бит, '
                        'прошло ${_minutes(elapsed!)}.',
                    'Tried $tried candidates, best $bestBits of $targetBits bits, elapsed ${_minutes(elapsed!)}.',
                  ),
                ),
              ),
            const SizedBox(height: 12),
            if (widget.publicDiscovery)
              Text(
                ui(
                  'При входе публичные реле Nostr увидят ваш IP-адрес. Узел Veil получит ID устройства.',
                  'When you sign in, public Nostr relays will see your IP address. The Veil node will receive your device ID.',
                ),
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
                    ? ui('Создаём ключ…', 'Creating key…')
                    : create
                    ? ui('Создать и войти', 'Create and sign in')
                    : ui(
                        'Войти с этой личностью',
                        'Sign in with this identity',
                      ),
              ),
            ),
            if (!create)
              TextButton(
                onPressed: busy ? null : run,
                child: Text(
                  ui(
                    'Проверить пароль без подключения',
                    'Check password offline',
                  ),
                ),
              ),
          ],
        ],
        if (status != null)
          Semantics(
            liveRegion: true,
            child: SelectionArea(child: Text(status!.text)),
          ),
      ],
    );
  }
}

class BrowserLimits extends StatelessWidget {
  const BrowserLimits({super.key});
  @override
  Widget build(BuildContext context) => ExpansionTile(
    tilePadding: EdgeInsets.zero,
    leading: Icon(Icons.info_outline),
    title: Text(ui('Чем отличается веб-версия', 'How the Web preview differs')),
    children: [
      ListTile(
        title: Text(ui('Сообщения и звонки', 'Messages and calls')),
        subtitle: Text(
          ui(
            'Держите вкладку открытой. Браузер может приостановить её в фоне. Для постоянной работы используйте приложение.',
            'Keep the tab open. Your browser may suspend it in the background. Use the app to stay connected.',
          ),
        ),
      ),
      ListTile(
        title: Text(ui('Хранение на устройстве', 'Device storage')),
        subtitle: Text(
          ui(
            'Ключ хранится в данных сайта. Если их очистить, браузер потеряет доступ. Скрытый том доступен только в приложении, где есть прямой доступ к файловой системе.',
            'Your key is stored in site data. Clearing it removes browser access. Hidden volumes require direct file system access and are available only in the app.',
          ),
        ),
      ),
      ListTile(
        title: Text(ui('Срок сеанса', 'Session duration')),
        subtitle: Text(
          ui(
            'Через час войдите снова. Пароль остаётся у вас.',
            'Sign in again after one hour. Your password stays with you.',
          ),
        ),
      ),
    ],
  );
}
