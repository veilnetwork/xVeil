import 'dart:convert';
import 'profile.dart';
import 'dart:js_interop';
import 'package:flutter/material.dart';

@JS('checkVeil')
external JSPromise<JSString> checkVeil(
  JSString name,
  JSString key,
  JSString address,
  JSString nodeId,
);

@JS('startVeil')
external void startVeil(
  JSString name,
  JSString key,
  JSString address,
  JSString nodeId,
  JSFunction onStatus,
);
@JS('loginVeil')
external void loginVeil(
  JSString address,
  JSString pin,
  JSString password,
  JSFunction callback,
  JSString network,
  JSString key,
);
@JS('findVeil')
external void findVeil(JSString id);
@JS('sendVeil')
external void sendVeil(JSString target, JSString action, JSString body);
@JS('publishVeil')
external void publishVeil();
@JS('stopVeil')
external void stopVeil();

void main() => runApp(
  MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xff70dacb),
        brightness: Brightness.dark,
      ),
    ),
    home: const Connection(),
  ),
);

class Connection extends StatefulWidget {
  const Connection({super.key});
  @override
  State<Connection> createState() => _ConnectionState();
}

class _ConnectionState extends State<Connection> {
  final network = TextEditingController(text: 'testnet');
  final secret = TextEditingController();
  final pin = TextEditingController();
  final endpoint = TextEditingController();
  bool busy = false;
  bool running = false;
  bool canPublish = false;
  bool signedIn = false;
  bool searching = false;
  String? contactResult;
  final contact = TextEditingController();

  final draft = TextEditingController();
  String? chat;
  bool failed = false;
  final pending = <String>{};
  final peers = <String>{};
  final lines = <String>[];
  void resetChat() {
    chat = null;
    lines.clear();
    failed = false;
    draft.clear();
  }

  void send(String action) {
    sendVeil(
      contact.text.trim().toLowerCase().toJS,
      action.toJS,
      draft.text.toJS,
    );
  }

  void clearContact() {
    resetChat();
    pending.clear();
    peers.clear();
    signedIn = searching = false;
    contactResult = null;
    contact.clear();
  }

  void findContact() {
    if (searching || !signedIn) return;
    setState(() {
      resetChat();
      searching = true;
      contactResult = null;
    });
    findVeil(contact.text.trim().toJS);
  }

  void toggle([String? password]) {
    if (running) {
      stopVeil();
      setState(() {
        clearContact();
        running = false;
        canPublish = false;
        status = 'Соединение закрыто.';
      });
      return;
    }
    setState(() {
      running = true;
      status = 'Подключаемся…';
    });
    final authenticated = password != null;
    final callback = ((JSString value) {
      if (!mounted || !running) return;
      setState(() {
        final state = value.toDart;
        if (state.startsWith('pending:')) {
          pending.clear();
          if (signedIn && state.length > 8) {
            pending.addAll(state.substring(8).split(','));
          }
          return;
        }
        if (state.startsWith('peers:')) {
          if (signedIn) {
            peers.addAll(
              (jsonDecode(state.substring(6)) as List).cast<String>(),
            );
          }
          return;
        }
        if (state.startsWith('chat:')) {
          if (!signedIn || contactResult == null) return;
          final event = state.substring(5);
          failed = event == 'failed';
          if (failed) return;
          if (event.startsWith('sent:')) {
            if (draft.text.trim() == event.substring(5)) draft.clear();
          } else if (event.startsWith('lines:')) {
            if (chat != 'ready') return;
            final items = jsonDecode(event.substring(6)) as List;
            lines.clear();
            for (final item in items.cast<Map<String, dynamic>>()) {
              final author = item['mine'] == true
                  ? (item['delivered'] == true
                        ? 'Вы · доставлено'
                        : 'Вы · без подтверждения')
                  : 'Собеседник';
              lines.add('$author · ${item["b"]}');
            }
          } else {
            chat = event;
            if (event != 'available') {
              peers.add(contact.text.trim().toLowerCase());
            }
          }
          return;
        }
        if (state.startsWith('lookup:')) {
          if (!signedIn || !searching) return;
          searching = false;
          final result = state.substring(7);
          contactResult = switch (result) {
            'badid' => 'Введите полный ID из 64 шестнадцатеричных символов.',
            'missing' => 'На этом узле нет документа. Попробуйте другой узел.',
            'registry' => 'Не удалось проверить список устройств собеседника.',
            'certificate' => 'Не удалось проверить ключ шифрования устройства.',
            'incomplete' => 'На узле нет полного набора ключей собеседника.',
            'timeout' => 'Узел не ответил. Повторите поиск.',
            'unsupported' => 'Этот тип подписи пока не поддерживается.',
            _ when RegExp(r'^[a-f0-9]{64}$').hasMatch(result) =>
              'Ключи устройств проверены. ID подписавшего устройства\n$result',
            _ =>
              'Не удалось проверить документ личности. Проверьте ID и срок действия ключа.',
          };
          return;
        }
        if (authenticated && state == 'online') {
          signedIn = true;
        } else if (state != 'published' && state != 'unconfirmed') {
          clearContact();
        }
        canPublish =
            authenticated && (state == 'online' || state == 'unconfirmed');
        running =
            canPublish ||
            state == 'online' ||
            state == 'retrying' ||
            state == 'published';
        status = switch (state) {
          'published' =>
            'Узел подтвердил документ личности, список устройств и ключи шифрования.',
          'unconfirmed' =>
            'Узел не подтвердил публикацию. Можно повторить попытку.',
          'closed' => 'Соединение закрыто.',
          'online' =>
            authenticated
                ? 'Вход выполнен. Узел принял доказательство личности.'
                : 'Зашифрованное соединение с узлом установлено.',
          'rejected' =>
            'Узел не прошёл проверку личности. Проверьте ID и поддержку доказательств сеанса.',
          'address' => 'Проверьте имя сети, ключ точки встречи или адрес WSS.',
          'expired' => 'Срок сеанса истёк. Войдите снова.',
          'invalid' => 'Не удалось открыть ключ. Проверьте пароль.',
          'missing' => 'Сначала создайте ключ в этом браузере.',
          'storage' =>
            'Не удалось прочитать или сохранить данные. Закройте другие вкладки xVeil и проверьте свободное место.',
          'retrying' =>
            'Нет подтверждённого соединения. Повторяем подключение. Проверьте адрес и ID узла.',
          'badpin' =>
            'Для подключения нужен полный ID узла из 64 шестнадцатеричных символов.',
          _ => 'Проверьте имя сети и адрес WSS.',
        };
      });
    }).toJS;
    if (password != null) {
      loginVeil(
        endpoint.text.trim().toJS,
        pin.text.trim().toJS,
        password.toJS,
        callback,
        network.text.toJS,
        secret.text.toJS,
      );
    } else {
      startVeil(
        network.text.toJS,
        secret.text.toJS,
        endpoint.text.trim().toJS,
        pin.text.trim().toJS,
        callback,
      );
    }
  }

  String? status;

  @override
  void dispose() {
    stopVeil();
    network.dispose();
    secret.dispose();
    endpoint.dispose();
    draft.dispose();
    contact.dispose();
    pin.dispose();
    super.dispose();
  }

  Future<void> connect() async {
    setState(() {
      busy = true;
      status = null;
    });
    String result;
    try {
      final host = (await checkVeil(
        network.text.toJS,
        secret.text.toJS,
        endpoint.text.trim().toJS,
        pin.text.trim().toJS,
      ).toDart).toDart;
      result = switch (host) {
        'badpin' => 'Укажите полный ID узла из 64 шестнадцатеричных символов.',
        'verified' =>
          'Узел подтвердил свой ID и ответил по зашифрованному каналу. Проверка завершена.',
        'unverified' =>
          'Проверка не прошла. Проверьте адрес и ID узла. Поддерживаются только узлы с прямой привязкой Ed25519.',
        'empty' =>
          'Нет свежих объявлений WSS. Проверьте сеть и ключ или укажите адрес вручную.',
        'offline' => 'Узел не ответил по WSS.',
        'invalid' => 'Проверьте имя сети или адрес вида wss://example.org/ws.',
        _ =>
          'Получен ответ Veil по WSS · $host\nПодлинность узла Veil ещё не проверена.',
      };
    } catch (_) {
      result = 'Не удалось проверить соединение.';
    }
    if (mounted) {
      setState(() {
        busy = false;
        status = result;
      });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: SizedBox(
            width: 420,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'xVeil · Web',
                  style: Theme.of(context).textTheme.headlineMedium,
                ),
                const SizedBox(height: 8),
                const Text('Подключение к узлу Veil'),
                const SizedBox(height: 24),
                TextField(
                  controller: network,
                  enabled: !busy && !running,
                  decoration: const InputDecoration(labelText: 'Имя сети'),
                ),
                TextField(
                  controller: secret,
                  enabled: !busy && !running,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'Ключ точки встречи (если есть)',
                  ),
                ),
                TextField(
                  controller: endpoint,
                  enabled: !busy && !running,
                  decoration: const InputDecoration(
                    labelText: 'Адрес WSS вручную',
                    hintText: 'wss://example.org/ws',
                  ),
                ),
                TextField(
                  controller: pin,
                  enabled: !busy && !running,
                  decoration: const InputDecoration(
                    labelText: 'ID узла',
                    helperText:
                        'Получите ID у владельца узла. Без него проверяется только доступность.',
                    helperMaxLines: 3,
                  ),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Если адрес пуст, браузер запросит узлы у публичных реле Nostr. Они увидят ваш IP-адрес.',
                ),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: busy ? null : toggle,
                  child: Text(running ? 'Отключиться' : 'Подключиться'),
                ),
                if (!running)
                  TextButton(
                    onPressed: busy ? null : connect,
                    child: Text(busy ? 'Проверяем…' : 'Проверить подключение'),
                  ),
                if (status != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Semantics(liveRegion: true, child: Text(status!)),
                  ),
                if (signedIn) ...[
                  const Divider(height: 32),
                  if (pending.isNotEmpty) ...[
                    const Text(
                      'Входящие пакеты · отправители ещё не проверены',
                    ),
                    const Text(
                      'Узел увидит запрос ключей. На проверку есть до 30 секунд, затем попросите отправить ещё раз.',
                    ),
                    for (final id in pending)
                      ListTile(
                        leading: const Icon(Icons.mark_email_unread_outlined),
                        title: Text(id),
                        subtitle: const Text('Проверить отправителя'),
                        enabled: !searching,
                        onTap: () {
                          contact.text = id;
                          findContact();
                        },
                      ),
                    const Divider(),
                  ],
                  if (peers.isNotEmpty)
                    ExpansionTile(
                      title: const Text('Сохранённые диалоги'),
                      subtitle: const Text(
                        'Нажмите на ID, чтобы проверить ключи и открыть переписку.',
                      ),
                      children: [
                        for (final id in peers)
                          ListTile(
                            title: Text(id),
                            enabled: !searching,
                            onTap: () {
                              contact.text = id;
                              findContact();
                            },
                          ),
                      ],
                    ),
                  TextField(
                    controller: contact,
                    enabled: !searching,
                    autocorrect: false,
                    enableSuggestions: false,
                    onSubmitted: (_) => findContact(),
                    onChanged: (_) => setState(() {
                      contactResult = null;
                      resetChat();
                    }),
                    decoration: const InputDecoration(
                      labelText: 'ID собеседника',
                    ),
                  ),
                  const Text(
                    'Выбранный узел увидит, чей документ вы запрашиваете.',
                  ),
                  FilledButton.tonal(
                    onPressed: searching ? null : findContact,
                    child: Text(
                      searching ? 'Ищем…' : 'Проверить ключ собеседника',
                    ),
                  ),
                  if (contactResult != null)
                    Semantics(
                      liveRegion: true,
                      child: SelectableText(contactResult!),
                    ),
                  if (chat != null) ...[
                    const SizedBox(height: 12),
                    const Text(
                      'В этом браузере сохраняются последние 100 сообщений. Для продолжения переписки снова проверьте ID собеседника.',
                    ),
                    if (chat == 'ready') ...[
                      for (final line in lines)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: SelectableText(line),
                        ),
                      TextField(
                        controller: draft,
                        maxLength: 800,
                        onSubmitted: (_) => send('message'),
                        decoration: const InputDecoration(
                          labelText: 'Сообщение',
                        ),
                      ),
                      FilledButton(
                        onPressed: () => send('message'),
                        child: const Text('Отправить'),
                      ),
                    ] else
                      FilledButton(
                        onPressed: () =>
                            send(chat == 'invite' ? 'accept' : 'request'),
                        child: Text(switch (chat) {
                          'invite' => 'Принять запрос на переписку',
                          'waiting' => 'Повторить запрос',
                          _ => 'Запросить переписку',
                        }),
                      ),
                    if (failed)
                      const Text(
                        'Отправить не удалось. Проверьте ключи и подключение.',
                      ),
                  ],
                ],
                if (canPublish) ...[
                  const SizedBox(height: 16),
                  const Text(
                    'Будут опубликованы постоянный ID, список устройств и открытые ключи. Другие узлы смогут получить и сохранить его.',
                  ),
                  OutlinedButton(
                    onPressed: () {
                      setState(() {
                        canPublish = false;
                        status = 'Проверяем публикацию…';
                      });
                      publishVeil();
                    },
                    child: const Text('Опубликовать открытые ключи'),
                  ),
                ],
                if (!running && !busy)
                  LocalProfile(onLogin: (password) => toggle(password)),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
