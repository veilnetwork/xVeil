import 'language.dart';
import 'dart:js_interop';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

@JS('beginVeilPairing')
external JSPromise<JSString> _begin(JSString id, JSFunction onExpired);

@JS('scanVeilPairing')
external JSPromise<JSString> _scan(JSBoolean reply);

@JS('cancelVeilPairing')
external void _cancel();

@JS('finishVeilPairing')
external JSPromise<JSString> _finish(JSString token, JSString password);

class PairBrowser extends StatefulWidget {
  const PairBrowser({super.key, required this.onLinked});
  final VoidCallback onLinked;
  @override
  State<PairBrowser> createState() => _PairBrowserState();
}

class _PairBrowserState extends State<PairBrowser> {
  final id = TextEditingController();
  final token = TextEditingController();
  final password = TextEditingController();
  final confirm = TextEditingController();
  bool busy = false;
  final invitation = GlobalKey();
  String? code;
  UiMessage? status;

  @override
  void dispose() {
    _cancel();
    for (final c in [id, token, password, confirm]) {
      c.dispose();
    }
    super.dispose();
  }

  void _expire() {
    if (!mounted || code == null) return;
    setState(() {
      code = null;
      token.clear();
      password.clear();
      confirm.clear();
      status = UiMessage(
        'Время ожидания истекло. Создайте новый код.',
        'Timed out. Create a new code.',
      );
    });
  }

  Future<void> scan() async {
    if (busy) return;
    final request = code;
    setState(() {
      busy = true;
      status = null;
    });
    try {
      final result = (await _scan((request != null).toJS).toDart).toDart;
      if (!mounted || request != code || result.isEmpty) return;
      switch (result) {
        case 'expired':
          _expire();
        case 'denied':
          status = UiMessage(
            'Нет доступа к камере. Разрешите его или вставьте код вручную.',
            'Camera access denied. Allow access or paste the code manually.',
          );
        case 'timeout':
          status = UiMessage(
            'Время сканирования истекло. Повторите попытку или вставьте код.',
            'Scan timed out. Try again or paste the code.',
          );
        case 'unavailable':
          status = UiMessage(
            'Камера недоступна. Вставьте код вручную.',
            'Camera unavailable. Paste the code manually.',
          );
        default:
          (request == null ? id : token).text = result;
      }
    } catch (_) {
      if (mounted && request == code) {
        status = UiMessage(
          'Не удалось открыть камеру. Вставьте код вручную.',
          'Could not open the camera. Paste the code manually.',
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget scanButton(String label) => TextButton.icon(
    onPressed: busy ? null : scan,
    icon: const Icon(Icons.qr_code_scanner),
    label: Text(label),
  );

  Future<void> run() async {
    if (busy) return;
    if (code != null &&
        (password.text.runes.length < 12 || password.text != confirm.text)) {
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
    });
    try {
      final result =
          (await (code == null
                      ? _begin(id.text.trim().toJS, _expire.toJS)
                      : _finish(token.text.toJS, password.text.toJS))
                  .toDart)
              .toDart;
      if (!mounted) return;
      if (result.startsWith('veil:device?')) {
        code = result;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final target = invitation.currentContext;
          if (target != null) {
            Scrollable.ensureVisible(target, alignment: 0.1);
          }
        });
        return;
      }
      if (result == 'linked') {
        widget.onLinked();
        return;
      }
      status = switch (result) {
        'exists' => UiMessage(
          'В этом браузере уже есть ключ. Для теста откройте отдельный профиль браузера.',
          'This browser already has a key. Open a separate browser profile for testing.',
        ),
        'expired' => UiMessage(
          'Время ожидания истекло. Создайте новый код.',
          'Timed out. Create a new code.',
        ),
        'invalid' =>
          code == null
              ? UiMessage(
                  'Проверьте ID или приглашение.',
                  'Check the ID or invitation.',
                )
              : UiMessage(
                  'Проверьте ответ основного устройства, выбранную личность и срок действия кода.',
                  'Check the response from your main device, the selected identity and the code expiration time.',
                ),
        _ => UiMessage(
          'Не удалось сохранить ключ в этом браузере.',
          'Could not save the key in this browser.',
        ),
      };
      if (result != 'invalid') {
        code = null;
        token.clear();
      }
    } catch (_) {
      if (mounted) {
        status = UiMessage(
          'Не удалось завершить привязку. Попробуйте ещё раз.',
          'Could not finish linking. Try again.',
        );
      }
    } finally {
      if (mounted) {
        password.clear();
        confirm.clear();
        setState(() => busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(
        ui(
          'Используйте тестовую личность. Браузер получит новые сообщения. Для переноса истории откройте чат и выберите «Из архива».',
          'Use a test identity. This browser will receive new messages. To import history, open a chat and select “From archive”.',
        ),
      ),
      TextField(
        controller: id,
        // Leave space for the action below the field above a soft keyboard.
        scrollPadding: const EdgeInsets.fromLTRB(20, 20, 20, 96),
        enabled: !busy && code == null,
        autocorrect: false,
        decoration: InputDecoration(
          labelText: ui(
            'Приглашение или ID своей личности',
            'Your identity invitation or ID',
          ),
        ),
      ),
      if (code == null)
        scanButton(ui('Сканировать QR-код личности', 'Scan identity QR code')),
      if (code case final value?) ...[
        Text(
          ui(
            'В разделе «Мои устройства» нажмите «Связать новое устройство» и выберите «Сканировать».\nОтсканируйте QR-код или вставьте код браузера в течение 30 минут.',
            'Under “My devices”, select “Link new device” and then “Scan”.\nScan the QR code or paste the browser code within 30 minutes.',
          ),
          key: invitation,
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Center(
            child: QrImageView(
              data: value,
              size: 252,
              padding: const EdgeInsets.all(24),
              backgroundColor: Colors.white,
              semanticsLabel: ui(
                'QR-код привязки браузера',
                'Browser linking QR code',
              ),
            ),
          ),
        ),
        SelectableText(value),
        TextButton.icon(
          icon: const Icon(Icons.copy),
          label: Text(ui('Скопировать код устройства', 'Copy device code')),
          onPressed: () async {
            try {
              await Clipboard.setData(ClipboardData(text: value));
            } catch (_) {
              if (mounted) {
                setState(
                  () => status = UiMessage(
                    'Выделите и скопируйте код вручную.',
                    'Select and copy the code manually.',
                  ),
                );
              }
            }
          },
        ),
        TextField(
          controller: token,
          enabled: !busy,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            labelText: ui(
              'Ответ основного устройства',
              'Response from main device',
            ),
          ),
        ),
        scanButton(ui('Сканировать ответ', 'Scan response')),
        Text(
          ui(
            'Задайте отдельный пароль для этого браузера. Не вводите код восстановления.',
            'Set a separate password for this browser. Do not enter a recovery code.',
          ),
        ),
        TextField(
          controller: password,
          enabled: !busy,
          obscureText: true,
          decoration: InputDecoration(
            labelText: ui('Пароль браузера', 'Browser password'),
          ),
        ),
        TextField(
          controller: confirm,
          enabled: !busy,
          obscureText: true,
          decoration: InputDecoration(
            labelText: ui('Повторите пароль', 'Repeat password'),
          ),
        ),
      ],
      FilledButton(
        onPressed: busy ? null : run,
        child: Text(
          busy
              ? ui('Подождите…', 'Please wait…')
              : code == null
              ? ui('Получить код устройства', 'Get device code')
              : ui('Привязать браузер', 'Link browser'),
        ),
      ),
      if (code != null)
        TextButton(
          onPressed: busy
              ? null
              : () {
                  _cancel();
                  setState(() {
                    code = null;
                    status = null;
                    token.clear();
                    password.clear();
                    confirm.clear();
                  });
                },
          child: Text(ui('Отмена', 'Cancel')),
        ),
      if (status case final text?)
        Semantics(liveRegion: true, child: Text(text.text)),
    ],
  );
}
