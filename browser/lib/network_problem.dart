import 'package:flutter/material.dart';

String? networkReason(String code, {required bool pinned}) => switch (code) {
  'empty' =>
    pinned
        ? 'По указанным ID не найдено действующих адресов узлов. Проверьте имя сети и ключ или введите адрес WSS вручную.'
        : 'В этой сети не найдено действующих адресов узлов. Проверьте имя сети и ключ или введите адрес WSS вручную.',
  'relays' =>
    'Реле Nostr не завершили поиск узлов. Проверьте доступ к интернету или введите адрес WSS вручную.',
  'disconnected' =>
    'Браузер сообщает, что устройство не в сети. Проверьте Wi-Fi, кабель или мобильный интернет.',
  'offline' =>
    'Браузер не смог открыть соединение WSS. Проверьте доступ к интернету, попробуйте другой адрес узла или другую сеть.',
  'silent' =>
    'Соединение WSS открылось, но узел не ответил. Попробуйте другой адрес WSS или другую сеть.',
  'interrupted' =>
    'Обмен по WSS начался, затем ответы перестали приходить. Попробуйте другую сеть или другой адрес узла.',
  'unverified' || 'rejected' =>
    pinned
        ? 'Не удалось подтвердить подлинность узла. Сверьте его ID и адрес с владельцем узла.'
        : 'Ответ по WSS не прошёл проверку протокола Veil. Проверьте адрес узла.',
  'retrying' =>
    'Соединение с узлом прервалось. Если подключение не восстановится, попробуйте другую сеть или другой адрес WSS.',
  _ => null,
};

class NetworkProblem extends StatelessWidget {
  const NetworkProblem({super.key, required this.reason, this.stop});
  final String reason;
  final VoidCallback? stop;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      liveRegion: true,
      child: Card(
        margin: const EdgeInsets.symmetric(vertical: 12),
        color: theme.colorScheme.surfaceContainerHigh,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: DefaultTextStyle(
            style: theme.textTheme.bodyMedium!.copyWith(
              color: theme.colorScheme.onSurface,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.cloud_off_outlined,
                      color: theme.colorScheme.error,
                    ),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Text(
                        'Нет подключения к сети Veil',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(reason),
                if (stop != null) ...[
                  const SizedBox(height: 8),
                  const Text('xVeil попробует подключиться снова.'),
                  TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: theme.colorScheme.primary,
                    ),
                    onPressed: stop,
                    child: const Text('Остановить и изменить настройки'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
