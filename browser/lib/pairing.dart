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
  const PairBrowser({super.key});
  @override
  State<PairBrowser> createState() => _PairBrowserState();
}

class _PairBrowserState extends State<PairBrowser> {
  final id = TextEditingController();
  final token = TextEditingController();
  final password = TextEditingController();
  final confirm = TextEditingController();
  bool busy = false;
  bool done = false;
  final invitation = GlobalKey();
  String? code;
  String? status;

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
      status = 'Время ожидания истекло. Создайте новый код.';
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
          status =
              'Нет доступа к камере. Разрешите его или вставьте код вручную.';
        case 'timeout':
          status =
              'Время сканирования истекло. Повторите попытку или вставьте код.';
        case 'unavailable':
          status = 'Камера недоступна. Вставьте код вручную.';
        default:
          (request == null ? id : token).text = result;
      }
    } catch (_) {
      if (mounted && request == code) {
        status = 'Не удалось открыть камеру. Вставьте код вручную.';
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
        () => status = 'Введите одинаковый пароль длиной от 12 символов.',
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
      done = result == 'linked';
      status = switch (result) {
        'linked' =>
          'Устройство добавлено. Выберите «Войти» и введите пароль браузера.',
        'exists' =>
          'В этом браузере уже есть ключ. Для теста откройте отдельный профиль браузера.',
        'expired' => 'Время ожидания истекло. Создайте новый код.',
        'invalid' =>
          code == null
              ? 'Проверьте ID или приглашение.'
              : 'Проверьте ответ основного устройства, выбранную личность и срок действия кода.',
        _ => 'Не удалось сохранить ключ в этом браузере.',
      };
      if (result != 'invalid') {
        code = null;
        token.clear();
      }
    } catch (_) {
      if (mounted) {
        status = 'Не удалось завершить привязку. Попробуйте ещё раз.';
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
      if (!done) ...[
        const Text(
          'Используйте тестовую личность. Браузер получит новые сообщения. Для переноса истории откройте чат и выберите «Из архива».',
        ),
        TextField(
          controller: id,
          // Leave space for the action below the field above a soft keyboard.
          scrollPadding: const EdgeInsets.fromLTRB(20, 20, 20, 96),
          enabled: !busy && code == null,
          autocorrect: false,
          decoration: const InputDecoration(
            labelText: 'Приглашение или ID своей личности',
          ),
        ),
        if (code == null) scanButton('Сканировать QR-код личности'),
        if (code case final value?) ...[
          Text(
            'В разделе «Мои устройства» нажмите «Связать новое устройство» и выберите «Сканировать».\nОтсканируйте QR-код или вставьте код браузера в течение 30 минут.',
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
                semanticsLabel: 'QR-код привязки браузера',
              ),
            ),
          ),
          SelectableText(value),
          TextButton.icon(
            icon: const Icon(Icons.copy),
            label: const Text('Скопировать код устройства'),
            onPressed: () async {
              try {
                await Clipboard.setData(ClipboardData(text: value));
              } catch (_) {
                if (mounted) {
                  setState(() => status = 'Выделите и скопируйте код вручную.');
                }
              }
            },
          ),
          TextField(
            controller: token,
            enabled: !busy,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(
              labelText: 'Ответ основного устройства',
            ),
          ),
          scanButton('Сканировать ответ'),
          const Text(
            'Задайте отдельный пароль для этого браузера. Не вводите код восстановления.',
          ),
          TextField(
            controller: password,
            enabled: !busy,
            obscureText: true,
            decoration: const InputDecoration(labelText: 'Пароль браузера'),
          ),
          TextField(
            controller: confirm,
            enabled: !busy,
            obscureText: true,
            decoration: const InputDecoration(labelText: 'Повторите пароль'),
          ),
        ],
        FilledButton(
          onPressed: busy ? null : run,
          child: Text(
            busy
                ? 'Подождите…'
                : code == null
                ? 'Получить код устройства'
                : 'Привязать браузер',
          ),
        ),
        if (code != null)
          TextButton(
            onPressed: busy
                ? null
                : () {
                    _cancel();
                    setState(() {
                      code = status = null;
                      token.clear();
                      password.clear();
                      confirm.clear();
                    });
                  },
            child: const Text('Отмена'),
          ),
      ],
      if (status case final text?)
        Semantics(liveRegion: true, child: Text(text)),
    ],
  );
}
