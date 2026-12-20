import 'language.dart';
import 'package:flutter/material.dart';

String? networkReason(String code, {required bool pinned}) =>
    networkMessage(code, pinned: pinned)?.text;
UiMessage? networkMessage(
  String code, {
  required bool pinned,
}) => switch (code) {
  'empty' =>
    pinned
        ? UiMessage(
            'По указанным ID не найдено действующих адресов узлов. Проверьте имя сети и ключ или введите адрес WSS вручную.',
            'No active node addresses found for these IDs. Check the network name and key or enter a WSS address manually.',
          )
        : UiMessage(
            'В этой сети не найдено действующих адресов узлов. Проверьте имя сети и ключ или введите адрес WSS вручную.',
            'No active node addresses found on this network. Check the network name and key or enter a WSS address manually.',
          ),
  'relays' => UiMessage(
    'Реле Nostr не завершили поиск узлов. Проверьте доступ к интернету или введите адрес WSS вручную.',
    'Nostr relays did not finish searching for nodes. Check your internet connection or enter a WSS address manually.',
  ),
  'disconnected' => UiMessage(
    'Браузер сообщает, что устройство не в сети. Проверьте Wi-Fi, кабель или мобильный интернет.',
    'Your browser reports that you’re offline. Check Wi-Fi, Ethernet or mobile data.',
  ),
  'offline' => UiMessage(
    'Браузер не смог открыть соединение WSS. Проверьте доступ к интернету, попробуйте другой адрес узла или другую сеть.',
    'Could not open a WSS connection. Check your internet connection or try a different node address or network.',
  ),
  'silent' => UiMessage(
    'Соединение WSS открылось, но узел не ответил. Попробуйте другой адрес WSS или другую сеть.',
    'WSS connected but the node did not respond. Try another WSS address or network.',
  ),
  'interrupted' => UiMessage(
    'Обмен по WSS начался, затем ответы перестали приходить. Попробуйте другую сеть или другой адрес узла.',
    'WSS traffic started, then replies stopped. Try another network or node address.',
  ),
  'unverified' || 'rejected' =>
    pinned
        ? UiMessage(
            'Не удалось подтвердить подлинность узла. Сверьте его ID и адрес с владельцем узла.',
            'Could not verify the node’s identity. Confirm the ID and address with the node owner.',
          )
        : UiMessage(
            'Ответ по WSS не прошёл проверку протокола Veil. Проверьте адрес узла.',
            'The WSS response failed the Veil protocol check. Check the node address.',
          ),
  'retrying' => UiMessage(
    'Соединение с узлом прервалось. Если подключение не восстановится, попробуйте другую сеть или другой адрес WSS.',
    'Connection to the node lost. If it does not reconnect, try another network or WSS address.',
  ),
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
                    Expanded(
                      child: Text(
                        ui(
                          'Нет подключения к сети Veil',
                          'No connection to the Veil network',
                        ),
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(reason),
                if (stop != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    ui(
                      'xVeil попробует подключиться снова.',
                      'xVeil will try to reconnect.',
                    ),
                  ),
                  TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: theme.colorScheme.primary,
                    ),
                    onPressed: stop,
                    child: Text(
                      ui(
                        'Остановить и изменить настройки',
                        'Stop and change settings',
                      ),
                    ),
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
