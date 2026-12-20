import 'history.dart';
import 'channel_settings.dart';
import 'reaction_picker.dart';
import 'editor_dialogs.dart';
import 'network_problem.dart';
import 'dart:convert';
import 'profile.dart';
import 'communities.dart';
import 'cloud.dart';
import 'collections.dart';
import 'dart:js_interop';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

@JS('checkVeil')
external JSPromise<JSString> checkVeil(
  JSString name,
  JSString key,
  JSString address,
  JSString nodeId,
  JSBoolean fallback,
);

@JS('connectVeil')
external void startVeil(
  JSString name,
  JSString key,
  JSString address,
  JSString nodeId,
  JSFunction onStatus,
  JSBoolean fallback,
);
@JS('loginVeil')
external void loginVeil(
  JSString address,
  JSString pin,
  JSString password,
  JSFunction callback,
  JSString network,
  JSString key,
  JSFunction onIdentity,
  JSBoolean fallback,
);
@JS('clearVeilSelection')
external void clearVeilSelection();
@JS('veilContactId')
external JSString veilContactId(JSString value);
@JS('findVeil')
external void findVeil(JSString id);
@JS('openVeilMedia')
external void openVeilMedia(JSString peer);
@JS('dialVeil')
external void dialVeil(JSString target, JSBoolean video);
@JS('sendVeil')
external void sendVeil(JSString target, JSString action, JSString body);
@JS('pickVeilFile')
external JSPromise<JSString> pickVeilFile([JSBoolean channelImage]);
@JS('readVeilHistory')
external JSPromise<JSString> readVeilHistory(
  JSString owner,
  JSString peer,
  JSString password,
);
@JS('saveVeilFile')
external void saveVeilFile(JSString name, JSString data);
@JS('publishVeil')
external void publishVeil();
@JS('stopVeil')
external void stopVeil();

void main() => runApp(
  MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xff1e8a7b),
        brightness: Brightness.dark,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 52),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
      cardTheme: CardThemeData(
        margin: const EdgeInsets.symmetric(vertical: 5),
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide.none,
        ),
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
  // Trust identities only. WSS endpoints come from signed announcements.
  static const publicPins = [
    '1c3ec09b53ddcd5c88b2642c14bd8cdd5f4ccf1e7df056e85b4143de4bff7d81',
    'caafde325c78562cadb7a964b099eb5b0862fc1b98fa382f1996f3201d3daa27',
    '5ac04540cd5979f61df1ba549ace3865837beea36846c724400c8ef2117f43ea',
  ];
  final network = TextEditingController(text: 'production');
  bool custom = false;
  bool diagnostics = false;
  String get trustedIds => custom ? pin.text.trim() : publicPins.join('\n');

  void resetNetwork() {
    setState(() {
      network.text = 'production';
      secret.clear();
      pin.clear();
      endpoint.clear();
      custom = fallback = diagnostics = false;
      status = problem = null;
    });
  }

  final secret = TextEditingController();
  final pin = TextEditingController();
  final endpoint = TextEditingController();
  bool fallback = false;
  final problemKey = GlobalKey();
  String? problem;

  void showProblem(String? reason) {
    if (reason != null && problem == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final card = problemKey.currentContext;
        if (mounted && card != null) Scrollable.ensureVisible(card);
      });
    }
    problem = reason;
  }

  bool busy = false;
  bool running = false;
  bool canPublish = false;
  bool linked = false;
  bool signedIn = false;
  bool checkingRoute = false;
  bool returnToLogin = false;
  int tab = 0;
  final screenScroll = ScrollController();

  void selectTab(int index) {
    FocusManager.instance.primaryFocus?.unfocus();
    if (screenScroll.hasClients) screenScroll.jumpTo(0);
    setState(() => tab = index);
  }

  bool searching = false;
  String? contactResult;
  final contact = TextEditingController();

  final draft = TextEditingController();
  String? chat;
  bool failed = false;

  /// The transport got no receipt after a few tries: the message may not have
  /// arrived. Distinct from `failed`, which means it could not be sent at all.
  final pending = <String>{};
  final peers = <String>{};
  final unread = <String>{};
  String? myId, myInvite;

  String? selected;
  String? communityOwner;
  int queuedMirrors = 0;
  String? mirrorDownload;
  bool cloudReady = false, cloudSaving = false;
  Map<String, dynamic>? cloudDraft;
  bool loadingNote = false;
  final cloud = <Map<String, dynamic>>[];
  final mirrors = <String, List<dynamic>>{};
  List<HistoryRow> archived = const [];
  bool archiveDamaged = false;
  bool importing = false;
  int conversationGeneration = 0;
  final documentDialogs = EditorDialogs();
  final communityDialogs = EditorDialogs();
  final documents = <Map<String, dynamic>>[];
  final spaces = <Map<String, dynamic>>[];
  final lines = <Map<String, dynamic>>[];
  final scroll = ScrollController();
  void resetChat() {
    conversationGeneration++;
    communityOwner = null;
    archived = const [];
    archiveDamaged = false;
    chat = null;
    documents.clear();
    documentDialogs.reconcile(documents);
    spaces.clear();
    communityDialogs.reconcile(spaces);
    lines.clear();
    failed = false;
    draft.clear();
  }

  Future<void> changeDocumentAccess(CollectionRowData doc) async {
    final peer = selected;
    final generation = conversationGeneration;
    if (peer == null || linked || !_collectionCurrent(doc)) return;
    final editor = doc['access'] == 'editor';
    final revoked = doc['access'] == 'revoke';
    final access = await documentDialogs.show<String>(
      context: context,
      matches: (item) =>
          item['id'] == doc['id'] && item['version'] == doc['version'],
      builder: (context) => SimpleDialog(
        title: const Text('Доступ собеседника'),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: SelectableText(peer),
          ),
          if (doc['waiting'] != true)
            SimpleDialogOption(
              onPressed: () =>
                  Navigator.pop(context, editor ? 'viewer' : 'editor'),
              child: Text(
                editor
                    ? 'Оставить только просмотр'
                    : 'Разрешить редактирование',
              ),
            ),
          if (revoked)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, 'viewer'),
              child: const Text('Разрешить только просмотр'),
            ),
          if (!revoked) ...[
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 24),
              child: Text(
                'После отзыва собеседник больше не получит обновлений. Уже сохранённые копии останутся у него.',
              ),
            ),
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, 'revoke'),
              child: Text(
                'Отозвать доступ',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          ],
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context),
            child: const Text('Отмена'),
          ),
        ],
      ),
    );
    if (access == null ||
        generation != conversationGeneration ||
        peer != selected ||
        linked ||
        !_collectionCurrent(doc, ignoreReceipt: access == 'revoke')) {
      return;
    }
    sendVeil(
      peer.toJS,
      'note'.toJS,
      jsonEncode({
        'id': doc['id'],
        'version': doc['version'],
        'access': access,
      }).toJS,
    );
  }

  Future<void> createDocument(String kind, String title) async {
    final peer = selected;
    final generation = conversationGeneration;
    if (peer == null || linked || chat != 'ready') return;
    final role = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text('Поделиться с собеседником · $title'),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: SelectableText(peer),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, 'viewer'),
            child: const Text('Только просмотр'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, 'editor'),
            child: const Text('Разрешить редактирование'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context),
            child: const Text('Отмена'),
          ),
        ],
      ),
    );
    if (!mounted ||
        generation != conversationGeneration ||
        selected != peer ||
        role == null ||
        linked ||
        chat != 'ready') {
      return;
    }
    sendVeil(
      peer.toJS,
      'note'.toJS,
      jsonEncode({
        'peer': peer,
        'create': {'kind': kind, 'role': role},
      }).toJS,
    );
  }

  Future<void> manageChannel(
    Map<String, dynamic> space,
    String action,
    Map? channel,
  ) async {
    final peer = selected;
    final generation = conversationGeneration;
    bool matches(Map current) =>
        current['gid'] == space['gid'] &&
        current['audience'] == space['audience'] &&
        current['manageChannels'] is List;
    if (peer == null || linked || chat != 'ready' || !spaces.any(matches)) {
      return;
    }
    final draft = await communityDialogs.show<Map>(
      matches: matches,
      context: context,
      builder: (_) => ChannelDialog(
        action: action,
        channel: channel,
        space: space['name'],
        channels: space['manageChannels'],
      ),
    );
    if (!mounted ||
        draft == null ||
        selected != peer ||
        generation != conversationGeneration ||
        linked ||
        chat != 'ready' ||
        !spaces.any(matches)) {
      return;
    }
    sendVeil(
      peer.toJS,
      'manageChannel'.toJS,
      jsonEncode({
        ...draft,
        'gid': space['gid'],
        'audience': space['audience'],
      }).toJS,
    );
  }

  Future<void> replyToChannel(Map<String, dynamic> space, Map channel) =>
      composeShared(space, channel: channel);

  Future<void> deletePublication(
    Map<String, dynamic> space,
    Map original, {
    Map? discussion,
  }) async {
    final peer = selected;
    if (peer == null || chat != 'ready') return;
    final binding = CommunityDraft(
      space,
      discussion: discussion,
      original: original,
      deleting: true,
    );
    if (!spaces.any(binding.matches)) return;
    final confirmed = await communityDialogs.show<bool>(
      matches: binding.matches,
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          discussion == null ? 'Удалить публикацию?' : 'Удалить комментарий?',
        ),
        content: Text(
          "${space['name']} · ${discussion != null || original['title'] == '' ? original['body'] : original['title']}",
          maxLines: 4,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (!mounted ||
        selected != peer ||
        chat != 'ready' ||
        confirmed != true ||
        !spaces.any(binding.ready)) {
      return;
    }
    sendVeil(
      peer.toJS,
      (discussion == null ? 'post' : 'channel').toJS,
      jsonEncode({
        'audience': space['audience'],
        if (discussion != null) 'comment': discussion['id'],
        if (discussion != null && original['public'] == true)
          'publicComment': true,
        'gid': space['gid'],
        'operation': 'delete',
        'target': original['id'],
        'revision': original['revision'],
        'title': '',
        'body': '',
      }).toJS,
    );
  }

  Future<void> composeShared(
    Map<String, dynamic> space, {
    Map? channel,
    bool post = false,
    Map? original,
    Map? discussion,
    Map? replyingTo,
  }) async {
    bool publicComment = original?['public'] == true;
    String title = original?['title'] ?? '';
    final peer = selected;
    if (peer == null || chat != 'ready') return;
    final note = !post && channel == null && discussion == null;
    String text = original?['body'] ?? '';
    Map<String, dynamic>? image;
    var picking = false;
    String? error;
    final binding = CommunityDraft(
      space,
      channel: channel,
      discussion: discussion,
      original: original,
      replyingTo: replyingTo,
    );
    if (!note && !spaces.any(binding.matches)) return;
    final answer = await (note ? documentDialogs : communityDialogs).show<String>(
      matches: note ? null : binding.matches,
      document: note ? space : null,
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, redraw) => AlertDialog(
          title: Text(
            discussion != null
                ? "Комментарий · ${space['name']}"
                : post
                ? "Публикация · ${space['name']}"
                : channel == null
                ? 'Добавить строку в заметку'
                : "${space['name']} · ${channelLabel(space, channel)}",
          ),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (discussion != null) ...[
                if (replyingTo != null)
                  Text(
                    "↪ ${replyingTo['body']}",
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  )
                else
                  Text(
                    discussion['title'] == ''
                        ? discussion['body']
                        : discussion['title'],
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                if (original == null &&
                    discussion['public'] == true &&
                    (replyingTo == null || replyingTo['public'] == true))
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Публичный комментарий'),
                    subtitle: Text(
                      publicComment
                          ? 'Текст и ваш ID смогут прочитать даже те, кто не состоит в сообществе.'
                          : 'Сейчас комментарий увидят только участники.',
                    ),
                    value: publicComment,
                    onChanged: (v) => redraw(() => publicComment = v),
                  )
                else
                  Text(
                    publicComment
                        ? 'Комментарий останется публичным.'
                        : 'Комментарий увидят только участники сообщества.',
                  ),
                const SizedBox(height: 12),
              ],
              if (post) ...[
                Text(
                  space['public'] == true
                      ? 'Запись будет видна всем'
                      : 'Только для участников сообщества',
                ),
                TextFormField(
                  initialValue: title,
                  maxLength: 60,
                  decoration: const InputDecoration(labelText: 'Заголовок'),
                  onChanged: (v) => title = v,
                ),
              ],
              TextFormField(
                initialValue: text,
                autofocus: true,
                maxLength: post ? 1000 : 240,
                maxLines: 4,
                decoration: InputDecoration(
                  labelText: discussion != null
                      ? "Комментарий"
                      : post
                      ? "Текст публикации"
                      : channel == null
                      ? 'Текст для владельца заметки'
                      : 'Ответ в канале',
                ),
                onChanged: (value) => redraw(() => text = value),
              ),
              if (channel != null && image == null)
                TextButton.icon(
                  onPressed: picking
                      ? null
                      : () async {
                          redraw(() {
                            picking = true;
                            error = null;
                          });
                          try {
                            final result = (await pickVeilFile(
                              true.toJS,
                            ).toDart).toDart;
                            if (!context.mounted || result.isEmpty) return;
                            image = jsonDecode(result) as Map<String, dynamic>;
                          } catch (_) {
                            error = 'Выберите PNG, JPEG или WebP до 16 МиБ.';
                          } finally {
                            if (context.mounted) redraw(() => picking = false);
                          }
                        },
                  icon: const Icon(Icons.add_photo_alternate_outlined),
                  label: const Text('Добавить сжатое фото'),
                ),
              if (error != null) Text(error!),
              if (image != null)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Image.memory(
                      base64Decode(image!['data'] as String),
                      height: 72,
                      width: 96,
                    ),
                    IconButton(
                      tooltip: 'Убрать фото',
                      onPressed: () => redraw(() => image = null),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: picking || (text.trim().isEmpty && image == null)
                  ? null
                  : () {
                      if (note &&
                          !documents.any(
                            (d) =>
                                d['id'] == space['id'] &&
                                d['version'] == space['version'] &&
                                d['editable'] == true &&
                                d['waiting'] != true,
                          )) {
                        redraw(
                          () => error =
                              'Заметка изменилась или доступ закрыт. Скопируйте текст и откройте заметку заново.',
                        );
                        return;
                      }
                      if (!note && !spaces.any(binding.ready)) {
                        redraw(
                          () => error =
                              'Не все участники доступны. Скопируйте черновик и проверьте подключение.',
                        );
                        return;
                      }
                      Navigator.pop(context, text.trim());
                    },
              child: Text(
                original != null
                    ? 'Сохранить'
                    : post
                    ? 'Опубликовать'
                    : 'Отправить',
              ),
            ),
          ],
        ),
      ),
    );
    if (!mounted ||
        selected != peer ||
        chat != 'ready' ||
        answer == null ||
        (note ? !_collectionCurrent(space) : !spaces.any(binding.ready))) {
      return;
    }
    sendVeil(
      peer.toJS,
      (post
              ? 'post'
              : channel == null && discussion == null
              ? 'note'
              : 'channel')
          .toJS,
      jsonEncode({
        if (!note) 'audience': space['audience'],
        if (post) ...{
          'gid': space['gid'],
          'title': title,
          if (original != null) ...{
            'operation': 'edit',
            'target': original['id'],
            'revision': original['revision'],
          },
        } else if (discussion != null) ...{
          'gid': space['gid'],
          'comment': discussion['id'],
          if (publicComment) 'publicComment': true,
          if (original != null) ...{
            'operation': 'edit',
            'target': original['id'],
            'revision': original['revision'],
          },
          if (replyingTo != null) ...{
            'operation': 'reply',
            'target': replyingTo['id'],
          },
        } else if (channel == null) ...{
          'id': space['id'],
          'version': space['version'],
        } else ...{
          'gid': space['gid'],
          'channel': channel['id'],
          'image': ?image,
        },
        'body': answer,
      }).toJS,
    );
  }

  Future<void> importHistory() async {
    final owner = myId;
    final peer = selected;
    final generation = conversationGeneration;
    if (importing || owner == null || peer == null || !linked) return;
    final password = await showDialog<String>(
      context: context,
      builder: (context) {
        var value = '';
        return AlertDialog(
          title: const Text('История из архива'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Экспортируйте архив этой личности без ключей на основном устройстве. Подойдёт зашифрованный файл до 32 МиБ. Можно читать сообщения этого чата и скачивать вложения, которые включены в архив. Зашифрованная копия в браузере заменит предыдущую копию этого чата. Текущая переписка сохранится.',
              ),
              TextField(
                obscureText: true,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'Пароль архива'),
                onChanged: (v) => value = v,
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () {
                if (value.isNotEmpty) Navigator.pop(context, value);
              },
              child: const Text('Выбрать архив'),
            ),
          ],
        );
      },
    );
    bool current() =>
        mounted &&
        generation == conversationGeneration &&
        selected == peer &&
        myId == owner &&
        linked &&
        chat == 'ready';
    if (!current() || password == null) return;
    setState(() => importing = true);
    var result = '';
    try {
      result = (await readVeilHistory(
        owner.toJS,
        peer.toJS,
        password.toJS,
      ).toDart).toDart;
    } catch (_) {
      result = '';
    } finally {
      if (mounted) setState(() => importing = false);
    }
    if (!mounted || !current() || result == 'cancel') return;
    if (result.isEmpty || result == '[]') {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result.isEmpty
                ? 'Проверьте пароль, личность и формат архива.'
                : 'В архиве нет сообщений этого чата.',
          ),
        ),
      );
      return;
    }
    sendVeil(peer.toJS, 'archive'.toJS, result.toJS);
  }

  Future<void> upload(String? parent, Map<String, dynamic>? replace) async {
    final owner = myId;
    if (owner == null || !cloudReady || cloudSaving) return;
    try {
      final result = (await pickVeilFile().toDart).toDart;
      if (!mounted || owner != myId || !cloudReady || result.isEmpty) return;
      if (result != 'size') {
        final file = jsonDecode(result);
        if (replace != null) {
          final confirmed = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('Заменить файл?'),
              content: Text(
                'Содержимое «${replace['name']}» будет заменено файлом «${file['name']}». Изменение передастся на другое устройство.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Отмена'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('Заменить'),
                ),
              ],
            ),
          );
          if (confirmed != true || !mounted || owner != myId) return;
        }
        publishCloud({
          'parent': parent,
          'data': file['data'],
          'name': replace?['name'] ?? file['name'],
          if (replace != null)
            'replace': {
              'id': replace['id'],
              'cid': replace['cid'],
              'revision': replace['revision'],
              'modified': replace['modified'],
            },
        });
        return;
      }
    } catch (_) {
      if (!mounted) return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Выберите доступный файл от 1 байта до 16 МиБ.'),
      ),
    );
  }

  void publishCloud(Map<String, dynamic> request) {
    if (!mounted || !cloudReady || cloudSaving || myId == null) return;
    setState(() => cloudSaving = true);
    sendVeil(myId!.toJS, 'cloudWrite'.toJS, jsonEncode(request).toJS);
  }

  Future<void> attach() async {
    final target = selected;
    if (target == null) return;
    try {
      final result = (await pickVeilFile().toDart).toDart;
      if (!mounted || selected != target || chat != 'ready' || result.isEmpty) {
        return;
      }
      if (result != 'size') {
        final large = jsonDecode(result)['large'] == true;
        sendVeil(target.toJS, (large ? 'offer' : 'file').toJS, result.toJS);
        return;
      }
    } catch (_) {
      if (!mounted) return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Выберите доступный файл от 1 байта до 16 МиБ.'),
      ),
    );
  }

  void send(String action) {
    sendVeil(
      contact.text.trim().toLowerCase().toJS,
      action.toJS,
      draft.text.toJS,
    );
  }

  void clearContact() {
    tab = 0;
    linked = false;
    myId = myInvite = selected = null;
    resetChat();
    pending.clear();
    peers.clear();
    mirrors.clear();
    cloud.clear();
    cloudReady = cloudSaving = false;
    cloudDraft = null;
    loadingNote = false;
    queuedMirrors = 0;
    mirrorDownload = null;
    unread.clear();
    signedIn = searching = false;
    contactResult = null;
    contact.clear();
  }

  Future<void> copyContact(String value, String success) async {
    final messenger = ScaffoldMessenger.of(context);
    var message = success;
    try {
      await Clipboard.setData(ClipboardData(text: value));
    } catch (_) {
      message = 'Не удалось скопировать';
    }
    if (mounted) messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  void findContact({String? returnToOwner}) {
    if (searching || !signedIn) return;
    setState(() {
      final next = veilContactId(contact.text.trim().toJS).toDart;
      if (next.isNotEmpty) contact.text = next;
      if (selected != next) resetChat();
      communityOwner = returnToOwner;
      selected = RegExp(r'^[a-f0-9]{64}$').hasMatch(next) ? next : null;
      chat = null;
      documents.clear();
      documentDialogs.reconcile(documents);
      spaces.clear();
      communityDialogs.reconcile(spaces);
      lines.clear();
      searching = true;
      contactResult = null;
    });
    findVeil((selected ?? '').toJS);
  }

  void toggle([String? password]) {
    if (running) {
      stopVeil();
      setState(() {
        clearContact();
        running = false;
        canPublish = false;
        problem = null;
        status = 'Соединение закрыто.';
      });
      return;
    }
    setState(() {
      running = true;
      problem = null;
      checkingRoute = true;
      returnToLogin = password != null;
      status = password == null
          ? 'Проверяем соединение…'
          : 'Открываем личность и ищем узел…';
    });
    final authenticated = password != null;
    final callback = ((JSString value) {
      if (!mounted || !running) return;
      setState(() {
        final state = value.toDart;
        if (state.startsWith('route:') || state.startsWith('seed:')) return;
        if (state == 'missing') returnToLogin = false;
        if (state.startsWith('unread:')) {
          if (signedIn) unread.add(state.substring(7));
          return;
        }
        if (state.startsWith('pending:')) {
          pending.clear();
          if (signedIn && state.length > 8) {
            pending.addAll(state.substring(8).split(','));
          }
          return;
        }
        if (state.startsWith('mirror-file:')) {
          mirrorDownload = null;
          if (state == 'mirror-file:failed') {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Не удалось скачать файл. Проверьте, что другое устройство на связи и файл доступен.',
                ),
              ),
            );
          }
          return;
        }
        if (state.startsWith('mirror-queue:')) {
          if (signedIn && linked) {
            queuedMirrors = int.tryParse(state.substring(13)) ?? 0;
          }
          return;
        }
        if (state.startsWith('cloud-note:')) {
          if (!signedIn || !linked || !cloudReady || !loadingNote) return;
          loadingNote = false;
          if (state == 'cloud-note:failed') {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Не удалось открыть заметку. Проверьте подключение обоих устройств.',
                ),
              ),
            );
          } else {
            cloudDraft =
                jsonDecode(state.substring(11)) as Map<String, dynamic>;
          }
          return;
        }
        if (state.startsWith('cloud-write:')) {
          if (!signedIn || !linked) return;
          if (state == 'cloud-write:ready' || state == 'cloud-write:locked') {
            cloudReady = state == 'cloud-write:ready';
            if (!cloudReady) {
              cloudSaving = false;
              loadingNote = false;
              cloudDraft = null;
            }
          } else {
            if (cloudSaving && state == 'cloud-write:saved') cloudDraft = null;
            cloudSaving = false;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  state == 'cloud-write:purged'
                      ? 'Копия удалена из корзины.'
                      : state == 'cloud-write:saved'
                      ? 'Сохранено в браузере. Оставьте вкладку открытой для синхронизации.'
                      : cloudDraft != null
                      ? 'Заметка не сохранена. Скопируйте свой текст и проверьте, нет ли более новой версии.'
                      : 'Не удалось сохранить. Проверьте подключение и актуальность файла или папки.',
                ),
              ),
            );
          }
          return;
        }
        if (state.startsWith('cloud:')) {
          if (signedIn && linked) {
            cloud
              ..clear()
              ..addAll(
                (jsonDecode(state.substring(6)) as List)
                    .cast<Map<String, dynamic>>(),
              );
          }
          return;
        }
        if (state.startsWith('mirrors:')) {
          if (signedIn && linked) {
            mirrors
              ..clear()
              ..addAll(
                (jsonDecode(state.substring(8)) as Map)
                    .cast<String, List<dynamic>>(),
              );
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
          } else if (event == 'archiveDamaged') {
            archived = const [];
            archiveDamaged = true;
          } else if (event.startsWith('archive:')) {
            archiveDamaged = false;
            if (chat != 'ready') return;
            archived = (jsonDecode(event.substring(8)) as List)
                .cast<HistoryRow>();
          } else if (event.startsWith('documents:')) {
            if (chat != 'ready') return;
            documents
              ..clear()
              ..addAll(
                (jsonDecode(event.substring(10)) as List)
                    .cast<Map<String, dynamic>>(),
              );
            documentDialogs.reconcile(documents);
          } else if (event.startsWith('spaces:')) {
            if (chat != 'ready') return;
            spaces
              ..clear()
              ..addAll(
                (jsonDecode(event.substring(7)) as List)
                    .cast<Map<String, dynamic>>(),
              );
            if (communityDialogs.reconcile(spaces)) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text(
                    'Состав сообщества, права или запись изменились. Действие отменено.',
                  ),
                ),
              );
            }
          } else if (event.startsWith('lines:')) {
            if (chat != 'ready') return;
            final items = jsonDecode(event.substring(6)) as List;
            final follow =
                lines.isEmpty ||
                !scroll.hasClients ||
                scroll.position.extentAfter < 48 ||
                (items.isNotEmpty &&
                    items.last['mine'] == true &&
                    items.last['i'] != lines.last['i']);
            lines.clear();
            lines.addAll(items.cast<Map<String, dynamic>>());
            if (!follow) return;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && scroll.hasClients) {
                scroll.jumpTo(scroll.position.maxScrollExtent);
              }
            });
          } else {
            chat = event;
            unread.remove(selected);
            if (event != 'available') {
              peers.add(contact.text.trim().toLowerCase());
            }
          }
          return;
        }
        if (state.startsWith('lookup:')) {
          final result = state.substring(7);
          final stale = result == 'expired' || result == 'changed';
          if (!signedIn || (!searching && !stale)) return;
          if (stale) {
            chat = null;
            documents.clear();
            documentDialogs.reconcile(documents);
            spaces.clear();
            communityDialogs.reconcile(spaces);
            lines.clear();
          }
          searching = false;
          contactResult = switch (result) {
            'badid' =>
              'Вставьте приглашение xVeil или полный ID из 64 символов.',
            'missing' => 'На этом узле нет документа. Попробуйте другой узел.',
            'registry' => 'Не удалось проверить список устройств собеседника.',
            'changed' =>
              'Не удалось подтвердить прежний список устройств. Проверьте ключ собеседника ещё раз.',
            'expired' => 'Срок действия ключей истёк. Проверьте их ещё раз.',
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
        final retrying = state == 'retrying' || state.startsWith('retrying:');
        checkingRoute = false;
        if (authenticated && state == 'online') {
          signedIn = true;
          searching = selected != null;
        } else if (authenticated && retrying) {
          signedIn = searching = false;
          chat = contactResult = null;
          documents.clear();
          documentDialogs.reconcile(documents);
          spaces.clear();
          communityDialogs.reconcile(spaces);
          lines.clear();
          pending.clear();
          mirrors.clear();
          cloud.clear();
          cloudReady = cloudSaving = false;
          cloudDraft = null;
          loadingNote = false;
          queuedMirrors = 0;
          mirrorDownload = null;
        } else if (state != 'published' && state != 'unconfirmed') {
          clearContact();
        }
        canPublish =
            authenticated && (state == 'online' || state == 'unconfirmed');
        running =
            canPublish || state == 'online' || retrying || state == 'published';
        showProblem(
          connectionReason(
            state.startsWith('retrying:') ? state.substring(9) : state,
            pinned: trustedIds.isNotEmpty,
          ),
        );
        status = problem != null
            ? null
            : switch (state) {
                'published' =>
                  linked
                      ? 'Узел подтвердил ключ шифрования браузера.'
                      : 'Узел подтвердил документ личности, список устройств и ключи шифрования.',
                'unconfirmed' =>
                  'Узел не подтвердил публикацию. Можно повторить попытку.',
                'closed' => 'Соединение закрыто.',
                'online' =>
                  authenticated
                      ? 'Вы в сети.'
                      : 'Зашифрованное соединение с узлом установлено.',
                'invalid' when authenticated =>
                  'Не удалось открыть ключ. Проверьте пароль.',
                'address' || 'invalid' =>
                  'Проверьте имя сети, ключ точки встречи или адрес WSS.',
                'epoch:refused' =>
                  'Не удалось проверить сохранённые ключи почты. Закройте другие вкладки xVeil и войдите снова. Данные сохранены.',
                'staleLink' =>
                  'Узел вернул устаревший документ личности. Выберите другой узел или повторите вход позже.',
                'revoked' =>
                  'Доступ этого браузера отозван. Для новой привязки используйте другой профиль браузера.',
                'delegation' =>
                  'Не удалось подтвердить привязку. Проверьте срок действия ключа и список устройств на основном устройстве.',
                'expired' => 'Срок сеанса истёк. Войдите снова.',
                'missing' => 'Сначала создайте ключ в этом браузере.',
                'storage' =>
                  'Не удалось прочитать или сохранить данные. Закройте другие вкладки xVeil и проверьте свободное место.',
                'badpin' =>
                  'Каждый ID содержит 64 шестнадцатеричных символа. Для ручного подключения введите один общий ID или по одному на каждый адрес.',
                _ => 'Проверьте имя сети и адрес WSS.',
              };
      });
    }).toJS;
    if (password != null) {
      loginVeil(
        endpoint.text.trim().toJS,
        trustedIds.toJS,
        password.toJS,
        callback,
        network.text.toJS,
        secret.text.toJS,
        ((JSString id, JSString invite, JSBoolean paired) {
          if (mounted && running) {
            setState(() {
              myId = id.toDart;
              myInvite = invite.toDart;
              linked = paired.toDart;
            });
          }
        }).toJS,
        fallback.toJS,
      );
    } else {
      startVeil(
        network.text.toJS,
        secret.text.toJS,
        endpoint.text.trim().toJS,
        trustedIds.toJS,
        callback,
        fallback.toJS,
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
    screenScroll.dispose();
    scroll.dispose();
    draft.dispose();
    contact.dispose();
    pin.dispose();
    super.dispose();
  }

  String? connectionReason(String code, {required bool pinned}) {
    if (!custom &&
        const {
          'empty',
          'relays',
          'offline',
          'silent',
          'interrupted',
          'retrying',
        }.contains(code)) {
      return 'Не удалось найти доступный узел. Проверьте интернет или попробуйте другую сеть.';
    }
    return networkReason(code, pinned: pinned);
  }

  Future<void> connect() async {
    setState(() {
      busy = true;
      status = null;
      problem = null;
    });
    String? reason;
    String result;
    try {
      final expectedId = trustedIds;
      final host = (await checkVeil(
        network.text.toJS,
        secret.text.toJS,
        endpoint.text.trim().toJS,
        expectedId.toJS,
        fallback.toJS,
      ).toDart).toDart;
      reason = connectionReason(host, pinned: expectedId.isNotEmpty);
      result =
          reason ??
          switch (host) {
            'badpin' =>
              'Каждый ID содержит 64 шестнадцатеричных символа. Для ручного подключения введите один общий ID или по одному на каждый адрес.',
            'verified' when expectedId.isNotEmpty =>
              'Узел подтвердил свой ID и ответил по зашифрованному каналу. Проверка завершена.',
            'invalid' =>
              'Проверьте имя сети или адрес вида wss://example.org/ws.',
            _ =>
              'Узел ответил по WSS. Для проверки подлинности укажите его ID.',
          };
    } catch (_) {
      result = 'Не удалось проверить соединение.';
    }
    if (mounted) {
      setState(() {
        busy = false;
        showProblem(reason);
        status = reason == null ? result : null;
      });
    }
  }

  bool _collectionCurrent(
    CollectionRowData doc, {
    bool ignoreReceipt = false,
  }) =>
      mounted &&
      chat == 'ready' &&
      documents.any(
        (other) =>
            other['id'] == doc['id'] &&
            other['version'] == doc['version'] &&
            (ignoreReceipt || other['waiting'] == doc['waiting']) &&
            other['editable'] == doc['editable'] &&
            other['conflict'] == doc['conflict'],
      );

  @override
  Widget build(BuildContext context) => Scaffold(
    bottomNavigationBar: signedIn
        ? NavigationBar(
            selectedIndex: tab,
            onDestinationSelected: selectTab,
            destinations: const [
              NavigationDestination(
                icon: Icon(Icons.chat_bubble_outline),
                selectedIcon: Icon(Icons.chat_bubble),
                label: 'Чаты',
              ),
              NavigationDestination(
                icon: Icon(Icons.cloud_outlined),
                selectedIcon: Icon(Icons.cloud),
                label: 'Облако',
              ),
              NavigationDestination(
                icon: Icon(Icons.apps_outlined),
                label: 'Меню',
              ),
            ],
          )
        : null,
    body: SafeArea(
      child: Align(
        alignment: signedIn ? Alignment.topCenter : Alignment.center,
        child: SingleChildScrollView(
          controller: screenScroll,
          padding: const EdgeInsets.all(24),
          child: SizedBox(
            width: signedIn ? 640 : 460,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(
                      signedIn
                          ? const [
                              Icons.forum_outlined,
                              Icons.cloud_outlined,
                              Icons.apps_outlined,
                            ][tab]
                          : Icons.shield_moon_outlined,
                      size: 38,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        signedIn
                            ? const ['Чаты', 'Облако', 'Меню'][tab]
                            : 'xVeil · Web',
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                    ),
                    if (signedIn && tab != 2)
                      IconButton(
                        onPressed: toggle,
                        tooltip: 'Выйти',
                        icon: const Icon(Icons.logout),
                      ),
                  ],
                ),
                const SizedBox(height: 18),
                if (problem case final reason?)
                  NetworkProblem(
                    key: problemKey,
                    reason: reason,
                    stop: running ? () => toggle() : null,
                  ),
                if (status != null && (!signedIn || tab != 1))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Semantics(liveRegion: true, child: Text(status!)),
                  ),
                if (!signedIn) ...[
                  if (running) ...[
                    if (problem == null) ...[
                      if (checkingRoute)
                        const LinearProgressIndicator()
                      else
                        const Text(
                          'Вы проверили узел. Отключитесь от него и вернитесь к выбору личности, чтобы открыть чаты.',
                        ),
                      const SizedBox(height: 12),
                      FilledButton(
                        onPressed: toggle,
                        child: Text(checkingRoute ? 'Отменить' : 'Отключиться'),
                      ),
                    ],
                  ] else if (diagnostics) ...[
                    TextButton.icon(
                      onPressed: busy
                          ? null
                          : () => setState(() {
                              diagnostics = false;
                              problem = status = null;
                            }),
                      icon: const Icon(Icons.arrow_back),
                      label: const Text('К выбору личности'),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Своя сеть'),
                      subtitle: const Text(
                        'Для своей сети получите имя сети, ID и адрес у владельца узла.',
                      ),
                      value: custom,
                      onChanged: busy
                          ? null
                          : (value) {
                              if (!value) {
                                resetNetwork();
                                return;
                              }
                              setState(() {
                                custom = true;
                                problem = status = null;
                              });
                            },
                    ),
                    if (custom) ...[
                      TextField(
                        controller: network,
                        enabled: !busy && !running,
                        decoration: const InputDecoration(
                          labelText: 'Имя сети',
                        ),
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
                        onChanged: (_) => setState(() {
                          fallback = false;
                          problem = null;
                        }),
                        minLines: 1,
                        maxLines: 4,
                        autocorrect: false,
                        enableSuggestions: false,
                        enabled: !busy && !running,
                        decoration: const InputDecoration(
                          labelText: 'Адреса WSS вручную',
                          hintText: 'wss://example.org/ws',
                          helperText:
                              'До четырёх адресов по одному на строку. Оставьте пустым для автопоиска.',
                          helperMaxLines: 3,
                        ),
                      ),
                      TextField(
                        controller: pin,
                        maxLines: 4,
                        minLines: 1,
                        autocorrect: false,
                        enableSuggestions: false,
                        enabled: !busy && !running,
                        decoration: const InputDecoration(
                          labelText: 'ID узла',
                          helperText:
                              'До четырёх доверенных ID. Для адресов одного узла введите один ID, для разных узлов — по ID в порядке адресов.',
                          helperMaxLines: 5,
                        ),
                      ),
                      const SizedBox(height: 16),
                    ],
                    if (endpoint.text.trim().isEmpty)
                      const Text(
                        'Браузер запросит адреса узлов у публичных реле Nostr. Они увидят ваш IP-адрес.',
                      )
                    else
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        value: fallback,
                        onChanged: busy || running
                            ? null
                            : (value) =>
                                  setState(() => fallback = value == true),
                        title: const Text('Искать запасной адрес через Nostr'),
                        subtitle: const Text(
                          'Только если ни один адрес не сработал. Ищем те же ID. Публичные реле увидят ваш IP-адрес.',
                        ),
                      ),
                    const SizedBox(height: 20),
                    FilledButton(
                      onPressed: busy ? null : connect,
                      child: Text(
                        busy ? 'Проверяем…' : 'Проверить подключение',
                      ),
                    ),
                    if (custom)
                      TextButton(
                        onPressed: busy ? null : () => toggle(),
                        child: const Text('Подключиться'),
                      ),
                    const Text(
                      'Проверка сети не открывает чаты. Для переписки вернитесь к выбору личности.',
                    ),
                  ] else ...[
                    if (custom)
                      Card(
                        child: ListTile(
                          title: Text('Своя сеть · ${network.text}'),
                          trailing: TextButton(
                            onPressed: resetNetwork,
                            child: const Text('Сбросить'),
                          ),
                        ),
                      ),
                    LocalProfile(
                      key: const ValueKey('profile'),
                      showLogin: returnToLogin,
                      onLogin: (password) => toggle(password),
                      publicDiscovery: endpoint.text.trim().isEmpty || fallback,
                      onSettings: () => setState(() {
                        returnToLogin = false;
                        diagnostics = true;
                        problem = status = null;
                      }),
                    ),
                  ],
                ] else if (tab == 2) ...[
                  if (myId case final id?)
                    Card(
                      child: ListTile(
                        leading: const Icon(Icons.account_circle_outlined),
                        title: const Text('Мой ID'),
                        subtitle: Text(
                          '${id.substring(0, 12)}…${id.substring(56)}',
                        ),
                        trailing: IconButton(
                          tooltip: 'Скопировать полный ID',
                          icon: const Icon(Icons.copy),
                          onPressed: () => copyContact(id, 'ID скопирован'),
                        ),
                      ),
                    ),
                  if (myInvite case final String invite)
                    TextButton.icon(
                      onPressed: () =>
                          copyContact(invite, 'Приглашение скопировано'),
                      icon: const Icon(Icons.share_outlined),
                      label: const Text('Скопировать приглашение'),
                    ),
                ],
                if (signedIn && tab == 0 && canPublish)
                  Card(
                    margin: const EdgeInsets.only(bottom: 20),
                    child: ListTile(
                      leading: const Icon(Icons.vpn_key_outlined),
                      title: const Text('Подготовить личность к переписке'),
                      subtitle: const Text(
                        'Опубликуйте открытые ключи, затем отправьте собеседнику приглашение.',
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => selectTab(2),
                    ),
                  ),
                if (canPublish && tab == 2) ...[
                  const SizedBox(height: 16),
                  Text(
                    'Чтобы вам могли написать',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  Text(
                    linked
                        ? 'Будет опубликован открытый ключ шифрования браузера. Список устройств обновляется на основном устройстве.'
                        : 'Будут опубликованы постоянный ID, список устройств и открытые ключи. Другие узлы смогут получить и сохранить эти данные.',
                  ),
                  const Text(
                    'До выхода браузер повторит публикацию при смене ключей и после переподключения.',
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
                if (signedIn && tab == 2) ...[
                  const BrowserLimits(),
                  OutlinedButton.icon(
                    onPressed: toggle,
                    icon: const Icon(Icons.logout),
                    label: const Text('Выйти из сеанса'),
                  ),
                ],
                if (signedIn)
                  Offstage(
                    key: const ValueKey('personal-cloud'),
                    offstage: tab != 1,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (!linked)
                          const Card(
                            child: ListTile(
                              leading: Icon(Icons.devices),
                              title: Text('Облако доступно после привязки'),
                              subtitle: Text(
                                'Откройте веб-версию в отдельном профиле браузера и выберите «Привязать устройство». Понадобится тестовая личность в приложении.',
                              ),
                            ),
                          )
                        else if (!loadingNote &&
                            cloudDraft == null &&
                            !cloudReady &&
                            cloud.isEmpty)
                          const Text(
                            'Откройте приложение на основном устройстве и отправьте данные привязки для синхронизации облака.',
                          ),
                        if (linked && queuedMirrors > 0)
                          ListTile(
                            leading: const Icon(Icons.sync),
                            title: const Text(
                              'Синхронизация с основным устройством',
                            ),
                            subtitle: Text(
                              'Ожидают подтверждения: $queuedMirrors. '
                              'Браузер повторит отправку автоматически.',
                            ),
                          ),
                        if (linked && loadingNote)
                          const LinearProgressIndicator(
                            semanticsLabel: 'Открываем заметку',
                          )
                        else if (linked && cloudDraft != null)
                          CloudNoteEditor(
                            key: ObjectKey(cloudDraft),
                            draft: cloudDraft!,
                            saving: cloudSaving,
                            publish: publishCloud,
                            close: () => setState(() => cloudDraft = null),
                          )
                        else if (linked && (cloudReady || cloud.isNotEmpty))
                          PersonalCloud(
                            key: ValueKey(myId),
                            rows: cloud,
                            saving: cloudSaving,
                            createNote: cloudReady && !cloudSaving
                                ? (parent) => setState(
                                    () => cloudDraft = {
                                      'parent': parent,
                                      'texts': [],
                                    },
                                  )
                                : null,
                            readNote: cloudReady && !cloudSaving
                                ? (id) {
                                    setState(() => loadingNote = true);
                                    sendVeil(
                                      myId!.toJS,
                                      'readNote'.toJS,
                                      id.toJS,
                                    );
                                  }
                                : null,
                            upload: cloudReady && !cloudSaving ? upload : null,
                            editEntry: cloudReady && !cloudSaving
                                ? publishCloud
                                : null,
                            createFolder: cloudReady && !cloudSaving
                                ? (parent, name) => publishCloud({
                                    'folder': true,
                                    'parent': parent,
                                    'name': name,
                                  })
                                : null,
                            downloading: mirrorDownload,
                            openMedia: cloudReady
                                ? () => openVeilMedia('cloud'.toJS)
                                : null,
                            saveTrash: (row) {
                              setState(() => mirrorDownload = row['cid']);
                              sendVeil(
                                myId!.toJS,
                                'trashDownload'.toJS,
                                jsonEncode(row).toJS,
                              );
                            },
                            download: (id, cid) {
                              setState(() => mirrorDownload = cid);
                              sendVeil(
                                'cloud:$id'.toJS,
                                'mirrorFile'.toJS,
                                cid.toJS,
                              );
                            },
                          ),
                      ],
                    ),
                  ),
                if (signedIn && tab == 0) ...[
                  if (myInvite case final String invite when !canPublish)
                    TextButton.icon(
                      onPressed: () =>
                          copyContact(invite, 'Приглашение скопировано'),
                      icon: const Icon(Icons.share_outlined),
                      label: const Text('Скопировать приглашение'),
                    ),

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
                  for (final id in unread)
                    ListTile(
                      leading: const Icon(Icons.mark_chat_unread_outlined),
                      title: Text('${id.substring(0, 12)}…${id.substring(56)}'),
                      subtitle: const Text('Новая активность в диалоге'),
                      enabled: !searching,
                      onTap: () {
                        contact.text = id;
                        findContact();
                      },
                    ),
                  if (linked && mirrors.isNotEmpty)
                    ExpansionTile(
                      leading: const Icon(Icons.devices),
                      title: const Text('История с других устройств'),
                      subtitle: const Text('Только для чтения'),
                      children: [
                        for (final entry in mirrors.entries)
                          ExpansionTile(
                            key: ValueKey('mirrors-${entry.key}'),
                            title: SelectableText(entry.key),
                            children: [
                              for (final row in entry.value)
                                ListTile(
                                  title: SelectableText(
                                    [
                                      if (row['name'] is String &&
                                          row['name'] != '')
                                        row['name'],
                                      if (row['b'] != '') row['b'],
                                    ].join('\n'),
                                  ),
                                  subtitle: Text(
                                    row['mine'] == true ? 'Вы' : 'Собеседник',
                                  ),
                                  trailing: row['cid'] == null
                                      ? null
                                      : mirrorDownload == row['cid']
                                      ? const SizedBox.square(
                                          dimension: 24,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            semanticsLabel: 'Скачивание файла',
                                          ),
                                        )
                                      : IconButton(
                                          tooltip:
                                              'Скачать с другого устройства',
                                          icon: const Icon(Icons.download),
                                          onPressed: mirrorDownload != null
                                              ? null
                                              : () {
                                                  final cid =
                                                      row['cid'] as String;
                                                  setState(
                                                    () => mirrorDownload = cid,
                                                  );
                                                  sendVeil(
                                                    entry.key.toJS,
                                                    'mirrorFile'.toJS,
                                                    cid.toJS,
                                                  );
                                                },
                                        ),
                                ),
                            ],
                          ),
                      ],
                    ),
                  if (peers.any((id) => !unread.contains(id)))
                    ExpansionTile(
                      title: const Text('Сохранённые диалоги'),
                      subtitle: const Text(
                        'Нажмите на ID, чтобы проверить ключи и открыть переписку.',
                      ),
                      children: [
                        for (final id in peers.where(
                          (id) => !unread.contains(id),
                        ))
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
                  Text(
                    'Новый чат',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: contact,
                    enabled: !searching,
                    autocorrect: false,
                    enableSuggestions: false,
                    onSubmitted: (_) => findContact(),
                    onChanged: (_) => setState(() {
                      selected = contactResult = null;
                      clearVeilSelection();
                      resetChat();
                    }),
                    decoration: const InputDecoration(
                      labelText: 'Приглашение или ID собеседника',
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
                  if (communityOwner case final String owner)
                    TextButton.icon(
                      icon: const Icon(Icons.arrow_back),
                      label: const Text('Вернуться к владельцу сообщества'),
                      onPressed: searching
                          ? null
                          : () {
                              contact.text = owner;
                              findContact();
                            },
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
                      Wrap(
                        alignment: WrapAlignment.center,
                        spacing: 12,
                        children: [
                          OutlinedButton.icon(
                            onPressed: () {
                              if (selected case final id?) {
                                openVeilMedia(id.toJS);
                              }
                            },
                            icon: const Icon(Icons.perm_media_outlined),
                            label: const Text('Медиа чата'),
                          ),
                          if (linked)
                            OutlinedButton.icon(
                              onPressed: importing ? null : importHistory,
                              icon: const Icon(Icons.archive_outlined),
                              label: Text(
                                importing ? 'Чтение архива…' : 'Из архива',
                              ),
                            ),
                          for (final video in [false, true])
                            OutlinedButton.icon(
                              onPressed: () {
                                if (selected case final id?) {
                                  dialVeil(id.toJS, video.toJS);
                                }
                              },
                              icon: Icon(
                                video
                                    ? Icons.videocam_outlined
                                    : Icons.call_outlined,
                              ),
                              label: Text(video ? 'Видео' : 'Позвонить'),
                            ),
                        ],
                      ),
                      if (linked && archiveDamaged)
                        ListTile(
                          title: const Text(
                            'Не удалось прочитать архивную копию. Откройте исходный файл ещё раз.',
                          ),
                          trailing: IconButton(
                            tooltip: 'Убрать архивную копию из чата',
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () => sendVeil(
                              selected!.toJS,
                              'archive'.toJS,
                              '[]'.toJS,
                            ),
                          ),
                        ),
                      if (linked && archived.isNotEmpty)
                        HistoryView(
                          key: ObjectKey(archived),
                          rows: archived,
                          download: (name, data) =>
                              saveVeilFile(name.toJS, data.toJS),
                          remove: () => sendVeil(
                            selected!.toJS,
                            'archive'.toJS,
                            '[]'.toJS,
                          ),
                        ),
                      if (!linked || documents.isNotEmpty)
                        ExpansionTile(
                          key: ValueKey(selected),
                          leading: const Icon(Icons.cloud_outlined),
                          title: const Text('Общие документы'),

                          children: [
                            if (!linked && documents.length < 8)
                              PopupMenuButton<String>(
                                tooltip: 'Создать общий документ',
                                onSelected: (kind) =>
                                    createDocument(kind, switch (kind) {
                                      'note' => 'Заметка',
                                      'taskList' => 'Список задач',
                                      _ => 'Календарь',
                                    }),
                                itemBuilder: (_) => const [
                                  PopupMenuItem(
                                    value: 'note',
                                    child: Text('Заметка'),
                                  ),
                                  PopupMenuItem(
                                    value: 'taskList',
                                    child: Text('Список задач'),
                                  ),
                                  PopupMenuItem(
                                    value: 'calendar',
                                    child: Text('Календарь'),
                                  ),
                                ],
                                child: const ListTile(
                                  leading: Icon(Icons.add),
                                  title: Text('Создать общий документ'),
                                ),
                              ),
                            for (final doc in documents) ...[
                              if (doc['access'] != null)
                                Align(
                                  alignment: Alignment.centerLeft,
                                  child: TextButton.icon(
                                    onPressed:
                                        (doc['waiting'] == true &&
                                                doc['access'] == 'revoke') ||
                                            doc['conflict'] == true
                                        ? null
                                        : () => changeDocumentAccess(doc),
                                    icon: Icon(
                                      doc['access'] == 'revoke'
                                          ? Icons.lock_outline
                                          : Icons.manage_accounts_outlined,
                                    ),
                                    label: Text(switch (doc['access']) {
                                      'viewer' =>
                                        'Собеседник может просматривать',
                                      'editor' =>
                                        'Собеседник может редактировать',
                                      _ =>
                                        doc['waiting'] == true
                                            ? 'Отзыв отправлен · Ждём подтверждения'
                                            : 'Доступ отозван · Пригласить снова',
                                    }),
                                  ),
                                ),
                              if (doc['kind'] != null)
                                SharedCollection(
                                  key: ValueKey(doc['id']),
                                  document: doc,
                                  dialogs: documentDialogs,
                                  current: () => _collectionCurrent(doc),
                                  send: (action) {
                                    final peer = selected;
                                    if (peer != null &&
                                        _collectionCurrent(doc)) {
                                      sendVeil(
                                        peer.toJS,
                                        'note'.toJS,
                                        jsonEncode({
                                          'id': doc['id'],
                                          'version': doc['version'],
                                          ...action,
                                        }).toJS,
                                      );
                                    }
                                  },
                                )
                              else
                                ListTile(
                                  key: ValueKey(doc['id']),
                                  title: SelectableText(
                                    doc['text'] == ''
                                        ? 'Пустая заметка'
                                        : doc['text'] as String,
                                  ),
                                  subtitle: doc['conflict'] == true
                                      ? const Text(
                                          'Два устройства изменили одну версию. Здесь сохранён ваш вариант. Скопируйте текст и сверьте его с владельцем заметки.',
                                        )
                                      : doc['waiting'] == true
                                      ? TextButton.icon(
                                          icon: const Icon(Icons.refresh),
                                          label: const Text(
                                            'Нет подтверждения · Повторить',
                                          ),
                                          onPressed: () {
                                            final peer = selected;
                                            if (peer != null &&
                                                chat == 'ready') {
                                              sendVeil(
                                                peer.toJS,
                                                'note'.toJS,
                                                jsonEncode({
                                                  'id': doc['id'],
                                                  'retry': true,
                                                }).toJS,
                                              );
                                            }
                                          },
                                        )
                                      : doc['editable'] == true
                                      ? TextButton.icon(
                                          onPressed: () => composeShared(doc),
                                          icon: const Icon(Icons.add),
                                          label: const Text('Добавить строку'),
                                        )
                                      : null,
                                ),
                            ],
                          ],
                        ),
                      if (spaces.isNotEmpty)
                        Communities(
                          spaces: spaces,
                          onReply: replyToChannel,
                          onManageChannel: manageChannel,
                          onOpenMember: (space, id) {
                            final owner = selected;
                            if (searching ||
                                !signedIn ||
                                owner == null ||
                                !spaces.contains(space) ||
                                !(space['missing'] as List).contains(id)) {
                              return;
                            }
                            contact.text = id;
                            findContact(returnToOwner: owner);
                          },
                          onReaction:
                              (space, kind, item, emoji, previous, publish) {
                                final peer = selected;
                                if (peer == null ||
                                    chat != 'ready' ||
                                    !spaces.contains(space)) {
                                  return;
                                }
                                sendVeil(
                                  peer.toJS,
                                  'groupReaction'.toJS,
                                  jsonEncode({
                                    'gid': space['gid'],
                                    'audience': space['audience'],
                                    'kind': kind,
                                    'target': item['id'],
                                    'emoji': emoji,
                                    'previous': previous,
                                    if (publish) 'publicReaction': true,
                                    'previousPublic': item['myPublicReaction'],
                                  }).toJS,
                                );
                              },
                          onCommentAction: (space, entry, item, action) {
                            if (action == 'delete') {
                              deletePublication(space, item, discussion: entry);
                            } else {
                              composeShared(
                                space,
                                discussion: entry,
                                original: action == 'edit' ? item : null,
                                replyingTo: action == 'reply' ? item : null,
                              );
                            }
                          },
                          onComment: (space, entry) =>
                              composeShared(space, discussion: entry),
                          onDelete: deletePublication,
                          onEdit: (space, original) => composeShared(
                            space,
                            post: true,
                            original: original,
                          ),
                          onPublish: (space) =>
                              composeShared(space, post: true),
                        ),
                      SizedBox(
                        height: (MediaQuery.sizeOf(context).height * .4).clamp(
                          180.0,
                          420.0,
                        ),
                        child: ListView.builder(
                          controller: scroll,
                          itemCount: lines.length,
                          itemBuilder: (_, index) {
                            final peer = selected;
                            return _Bubble(lines[index], (action, body) {
                              if (mounted && peer != null && peer == selected) {
                                sendVeil(peer.toJS, action.toJS, body.toJS);
                              }
                            });
                          },
                        ),
                      ),
                      TextField(
                        controller: draft,
                        maxLength: 800,
                        onSubmitted: (_) => send('message'),
                        decoration: InputDecoration(
                          labelText: 'Сообщение',
                          suffixIcon: IconButton(
                            onPressed: attach,
                            tooltip: 'Прикрепить файл до 16 МиБ',
                            icon: const Icon(Icons.attach_file),
                          ),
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
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class _Bubble extends StatelessWidget {
  const _Bubble(this.line, this.onAction);
  final void Function(String, String) onAction;
  final Map<String, dynamic> line;

  Future<void> reactions(BuildContext context) async {
    final current = line['ownEmoji'] as String? ?? '';
    final emoji = await pickReaction(context, current);
    if (emoji != null && context.mounted) {
      onAction('react', jsonEncode({'id': line['i'], 'emoji': emoji}));
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final mine = line['mine'] == true;
    final delivered = line['delivered'] == true;
    final time = TimeOfDay.fromDateTime(
      DateTime.fromMillisecondsSinceEpoch(line['s'] as int),
    );
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 330),
        margin: const EdgeInsets.symmetric(vertical: 3),
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 14),
        decoration: BoxDecoration(
          color: mine ? colors.primaryContainer : colors.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            if (line['size'] case final int size) ...[
              Text('${line['b']} · ${(size / 1024).ceil()} КиБ'),
              if (line['available'] == true)
                TextButton.icon(
                  onPressed: () => onAction('save', line['i']),
                  icon: const Icon(Icons.download),
                  label: const Text('Сохранить файл'),
                )
              else if (!mine && line['percent'] != null)
                TextButton(
                  onPressed: () => onAction('cancel', line['i']),
                  child: Text('Загрузка ${line['percent']}% · Отменить'),
                )
              else if (!mine)
                TextButton(
                  onPressed: () => onAction('fetch', line['i']),
                  child: const Text('Загрузить'),
                )
              else
                const Text('Файл больше не хранится в браузере'),
              if (mine && delivered) const Text('Предложение доставлено'),
            ] else if (line['data'] case final String data)
              TextButton.icon(
                onPressed: () =>
                    saveVeilFile((line['b'] as String).toJS, data.toJS),
                icon: const Icon(Icons.download),
                label: Text('Скачать ${line['b']}'),
              )
            else if (line['expired'] == true)
              Text('${line['b']} · файл больше не хранится в браузере')
            else
              SelectableText(
                line['b'] as String,
                style: const TextStyle(fontFamilyFallback: ['NotoEmoji']),
              ),
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 6,
              children: [
                if ((line['peerEmoji'] ?? '') != '')
                  Tooltip(
                    message: 'Собеседник',
                    child: Text(line['peerEmoji'], style: emojiStyle),
                  ),
                if ((line['ownEmoji'] ?? '') != '')
                  Tooltip(
                    message: 'Вы',
                    child: Text(line['ownEmoji'], style: emojiStyle),
                  ),
                IconButton(
                  iconSize: 18,
                  tooltip: 'Реакция',
                  onPressed: () => reactions(context),
                  icon: const Icon(Icons.add_reaction_outlined),
                ),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  MaterialLocalizations.of(
                    context,
                  ).formatTimeOfDay(time, alwaysUse24HourFormat: true),
                  style: Theme.of(context).textTheme.labelSmall,
                ),
                if (mine && !delivered && line['canRetry'] == true)
                  IconButton(
                    tooltip: 'Нет подтверждения доставки. Повторить отправку',
                    icon: const Icon(Icons.refresh, size: 18),
                    onPressed: () => onAction('resendText', line['i']),
                  )
                else if (mine) ...[
                  const SizedBox(width: 4),
                  Icon(
                    delivered ? Icons.done_all : Icons.done,
                    size: 16,
                    semanticLabel: delivered
                        ? 'Доставлено'
                        : 'Без подтверждения',
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}
