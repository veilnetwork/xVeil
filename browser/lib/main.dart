import 'profile.dart';
import 'dart:js_interop';
import 'package:flutter/material.dart';

@JS('checkVeil')
external JSPromise<JSString> checkVeil(
  JSString name,
  JSString key,
  JSString address,
);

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
  final endpoint = TextEditingController();
  bool busy = false;
  String? status;

  @override
  void dispose() {
    network.dispose();
    secret.dispose();
    endpoint.dispose();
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
      ).toDart).toDart;
      result = switch (host) {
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
                const Text('Проверка подключения к сети'),
                const SizedBox(height: 24),
                TextField(
                  controller: network,
                  enabled: !busy,
                  decoration: const InputDecoration(labelText: 'Имя сети'),
                ),
                TextField(
                  controller: secret,
                  enabled: !busy,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'Ключ точки встречи (если есть)',
                  ),
                ),
                TextField(
                  controller: endpoint,
                  enabled: !busy,
                  decoration: const InputDecoration(
                    labelText: 'Адрес WSS вручную',
                    hintText: 'wss://example.org/ws',
                  ),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Если адрес пуст, браузер запросит узлы у публичных реле Nostr. Они увидят ваш IP-адрес.',
                ),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: busy ? null : connect,
                  child: Text(busy ? 'Проверяем…' : 'Проверить подключение'),
                ),
                if (status != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Semantics(liveRegion: true, child: Text(status!)),
                  ),
                const LocalProfile(),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
