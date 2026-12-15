import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../domain/p2p_policy.dart';
import '../../l10n/app_localizations.dart';
import 'data_folder_tile.dart';
import '../../state/app_controller.dart';
import '../../state/notifications.dart';
import '../../state/p2p_policy_controller.dart';
import '../../state/protected_screen_capture.dart';

/// Search over Settings, for the AppBar of the settings root.
///
/// Why it exists: the settings tree is six categories deep in places, and the
/// name a person knows a setting by is often not the name on its tile — they
/// look for «тема» and the tile says «Оформление», they look for "idioma" and
/// the page is called Appearance. So every entry carries the common RU/EN/ES
/// words for the same thing alongside its localized title, and matching is
/// forgiving about case, accents and «ё».
///
/// What it deliberately is NOT: a second map of the app. The catalogue below
/// lists only destinations that are on screen today, with the SAME visibility
/// conditions the owning screen uses (see [SettingsSearchVisibility]). An entry
/// that the UI hides stays hidden here — search must not become a way to reach
/// a screen the person was not offered. That rules out the profile switcher
/// (revealed by a deliberate gesture, not browsing), the identity-management
/// and decoy-master pages, and the local automation API with its bearer tokens:
/// none of them are things to find by typing a word.
///
/// The query lives in the [SearchDelegate] instance, which is created fresh on
/// every open and dropped on close: nothing is written to prefs, so what someone
/// looked for is not left behind for the next person holding the device.
class SettingsSearchButton extends ConsumerWidget {
  const SettingsSearchButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppL10n.of(context);
    return IconButton(
      icon: const Icon(Icons.search),
      tooltip: l.searchHint,
      onPressed: () => _open(context, ref, l),
    );
  }

  Future<void> _open(BuildContext context, WidgetRef ref, AppL10n l) async {
    final app = ref.read(appControllerProvider.notifier);
    final owner = app.leaseIdentity();
    final entries = settingsSearchCatalogue(
      l,
      ref.read(settingsSearchVisibilityProvider),
    );
    final hit = await showSearch<SettingsSearchEntry?>(
      context: context,
      // A NEW delegate each time — this is what keeps the query unpersisted.
      delegate: SettingsSearchDelegate(
        entries: entries,
        searchFieldLabel: l.searchHint,
        emptyLabel: l.searchNoResults,
      ),
    );
    if (hit == null || !context.mounted) return;
    // A policy or the owner can change while the search modal is open.
    if (!app.holdsIdentity(owner)) return;
    final visible = settingsSearchCatalogue(
      l,
      ref.read(settingsSearchVisibilityProvider),
    );
    if (!visible.any(
      (entry) => entry.route == hit.route && entry.title == hit.title,
    )) {
      return;
    }
    context.push(hit.route, extra: hit.advanced ? 'settings-search' : null);
  }
}

/// One findable destination.
///
/// [route] is a real go_router path — the same string the owning tile pushes.
/// [detail] is the localized line under the title: the category hint for a
/// category, the owning category's name for a control inside a page, so a hit
/// says where it lives. Controls that are switches or pickers rather than pages
/// point at the page that holds them; there is no route to a single switch.
class SettingsSearchEntry {
  const SettingsSearchEntry({
    required this.title,
    required this.detail,
    required this.route,
    required this.icon,
    this.synonyms = const <String>[],
    this.advanced = false,
  });

  final String title;
  final String detail;
  final String route;
  final IconData icon;
  final bool advanced;

  /// Everyday words for this setting in Russian, English and Spanish.
  final List<String> synonyms;
}

/// The conditions the owning screens use to show or hide their entries.
///
/// Mirrors, in one place, the gates in account/privacy/chats settings. Keeping
/// them as data means the catalogue can be checked without a running node.
class SettingsSearchVisibility {
  const SettingsSearchVisibility({
    this.identityAnonymous = false,
    this.selectedContactsOnly = false,
    this.notificationsEnabled = true,
  });

  /// An anonymous active identity: no public name, no device list (a public
  /// @name and a linked device are both linkability signals).
  final bool identityAnonymous;

  /// P2P policy is "Only selected" — the only policy under which the contact
  /// set page is offered.
  final bool selectedContactsOnly;

  /// Notifications on; previews are meaningless while they are off.
  final bool notificationsEnabled;
}

/// Reads [SettingsSearchVisibility] the way the owning screens compute it.
///
/// Anonymity comes off the notifier (roster flag / space setting), not off
/// [AppState] — the same reason account settings reads it there. A master with
/// no active identity counts as anonymous, as it does on that screen.
final settingsSearchVisibilityProvider = Provider<SettingsSearchVisibility>((
  ref,
) {
  final isMaster = ref.watch(appControllerProvider.select((s) => s.isMaster));
  final active = ref.watch(
    appControllerProvider.select((s) => s.activeIdentity),
  );
  final ctrl = ref.read(appControllerProvider.notifier);
  final anonymous = isMaster
      ? (active == null || ctrl.isIdentityAnonymous(active))
      : ctrl.singleIdentityAnonymous;
  return SettingsSearchVisibility(
    identityAnonymous: anonymous,
    selectedContactsOnly:
        ref.watch(p2pPolicyProvider) == P2PGlobalPolicy.selected,
    notificationsEnabled: ref.watch(notificationSettingsProvider).enabled,
  );
});

/// Everything search can offer right now, in the order the settings root lists
/// it. Titles and details come from the existing localizations — search adds no
/// strings of its own beyond the synonyms, which are never displayed.
List<SettingsSearchEntry> settingsSearchCatalogue(
  AppL10n l,
  SettingsSearchVisibility visibility,
) {
  return <SettingsSearchEntry>[
    SettingsSearchEntry(
      title: l.settingsCatAccount,
      detail: visibility.identityAnonymous
          ? l.settingsCatAccount
          : l.settingsCatAccountHint,
      route: '/settings/account',
      icon: Icons.manage_accounts_outlined,
      synonyms: const [
        'account',
        'identity',
        'identities',
        'profile',
        'anonymity',
        'anonymous',
        'аккаунт',
        'учетная запись',
        'личность',
        'идентичность',
        'профиль',
        'анонимность',
        'анонимный',
        'cuenta',
        'identidad',
        'perfil',
        'anonimato',
      ],
    ),
    if (!visibility.identityAnonymous)
      SettingsSearchEntry(
        title: l.settingsDevices,
        detail: l.settingsCatAccount,
        route: '/settings/devices',
        icon: Icons.devices_outlined,
        synonyms: const [
          'devices',
          'device',
          'link',
          'pair',
          'multidevice',
          'phone',
          'устройства',
          'устройство',
          'связать',
          'привязка',
          'телефон',
          'dispositivos',
          'dispositivo',
          'vincular',
          'enlazar',
          'telefono',
        ],
      ),
    if (!visibility.identityAnonymous)
      SettingsSearchEntry(
        title: l.settingsNickname,
        detail: l.settingsCatAccount,
        route: '/settings/nickname',
        icon: Icons.alternate_email,
        synonyms: const [
          'nickname',
          'nick',
          'username',
          'name',
          'handle',
          'никнейм',
          'ник',
          'имя',
          'псевдоним',
          'apodo',
          'alias',
          'nombre',
          'usuario',
        ],
      ),
    SettingsSearchEntry(
      title: l.transferTitle,
      detail: l.settingsCatAccount,
      route: '/settings/transfer',
      icon: Icons.import_export,
      synonyms: const [
        'transfer',
        'export',
        'import',
        'backup',
        'move',
        'migration',
        'перенос',
        'экспорт',
        'импорт',
        'резервная копия',
        'бэкап',
        'переезд',
        'transferir',
        'exportar',
        'importar',
        'copia de seguridad',
        'migracion',
      ],
    ),
    SettingsSearchEntry(
      title: l.settingsAnonymousRouting,
      detail: l.settingsCatAccount,
      route: '/settings/account',
      icon: Icons.shield_moon_outlined,
      synonyms: const ['onion', 'анонимность', 'anonymity', 'anonimato'],
    ),
    SettingsSearchEntry(
      title: l.settingsCatPrivacy,
      detail: l.settingsCatPrivacyHint,
      route: '/settings/privacy',
      icon: Icons.lock_person_outlined,
      synonyms: [
        if (supportsFocusPreference) ...[
          l.hideOnFocusLoss,
          'фокус',
          'скрытие',
          'focus',
          'foco',
        ],
        if (supportsCapturePreference) ...[
          l.protectedScreenCaptureTitle,
          'скриншот',
          'screenshot',
          'captura',
        ],
        'privacy',
        'security',
        'protection',
        'приватность',
        'безопасность',
        'защита',
        'конфиденциальность',
        'privacidad',
        'seguridad',
        'proteccion',
      ],
    ),
    SettingsSearchEntry(
      title: l.settingsCommunication,
      advanced: true,
      detail: l.settingsCatPrivacy,
      route: '/settings/privacy',
      icon: Icons.link_outlined,
      synonyms: const [
        'p2p',
        'direct',
        'connection',
        'communication',
        'peers',
        'policy',
        'п2п',
        'прямое соединение',
        'связь',
        'соединение',
        'политика',
        'conexion',
        'comunicacion',
        'directa',
        'politica',
      ],
    ),
    if (visibility.selectedContactsOnly)
      SettingsSearchEntry(
        title: l.p2pSelectedTitle,
        detail: l.settingsCatPrivacy,
        route: '/settings/p2p-selected',
        icon: Icons.checklist_outlined,
        synonyms: const [
          'selected',
          'contacts',
          'allowed',
          'whitelist',
          'trusted',
          'избранные',
          'выбранные',
          'контакты',
          'разрешенные',
          'доверенные',
          'seleccionados',
          'contactos',
          'permitidos',
          'confiables',
        ],
      ),
    SettingsSearchEntry(
      title: l.settingsScreenLock,
      detail: l.settingsCatPrivacy,
      route: '/settings/privacy',
      icon: Icons.lock_clock_outlined,
      synonyms: const [
        'lock',
        'screen lock',
        'timeout',
        'autolock',
        'password',
        'pin',
        'блокировка',
        'автоблокировка',
        'таймаут',
        'пароль',
        'пин',
        'bloqueo',
        'tiempo de espera',
        'contrasena',
        'pin',
      ],
    ),
    SettingsSearchEntry(
      title: l.settingsSignaturePolicy,
      advanced: true,
      detail: l.settingsCatPrivacy,
      route: '/settings/privacy',
      icon: Icons.draw_outlined,
      synonyms: const [
        'signature',
        'sign',
        'requests',
        'approve',
        'подпись',
        'подписи',
        'запросы',
        'подтверждение',
        'firma',
        'firmas',
        'solicitudes',
        'aprobar',
      ],
    ),
    SettingsSearchEntry(
      title: l.quickUnlockTitle,
      detail: l.settingsCatPrivacy,
      route: '/settings/privacy',
      icon: Icons.fingerprint,
      synonyms: const [
        'биометрия',
        'отпечаток',
        'графический ключ',
        'fingerprint',
        'biometrics',
        'pattern',
        'huella',
        'biometría',
      ],
    ),
    SettingsSearchEntry(
      title: l.identityCallsTitle,
      detail: l.settingsCatPrivacy,
      route: '/settings/privacy',
      icon: Icons.phone_callback_outlined,
      synonyms: const ['звонки', 'calls', 'llamadas'],
    ),
    SettingsSearchEntry(
      title: l.settingsCatChats,
      detail: l.settingsCatChatsHint,
      route: '/settings/chats',
      icon: Icons.chat_outlined,
      synonyms: const [
        'chats',
        'messages',
        'notifications',
        'conversation',
        'чаты',
        'чат',
        'сообщения',
        'переписка',
        'уведомления',
        'chats',
        'mensajes',
        'notificaciones',
        'conversacion',
      ],
    ),
    SettingsSearchEntry(
      title: l.notificationsEnabled,
      detail: l.settingsCatChats,
      route: '/settings/chats',
      icon: Icons.notifications_active_outlined,
      synonyms: const [
        'notifications',
        'notify',
        'alerts',
        'sound',
        'уведомления',
        'оповещения',
        'звук',
        'notificaciones',
        'avisos',
        'alertas',
        'sonido',
      ],
    ),
    if (visibility.notificationsEnabled)
      SettingsSearchEntry(
        title: l.notificationsPreview,
        detail: l.settingsCatChats,
        route: '/settings/chats',
        icon: Icons.preview_outlined,
        synonyms: const [
          'preview',
          'text',
          'hide',
          'show',
          'lock screen',
          'предпросмотр',
          'превью',
          'текст',
          'скрывать',
          'экран блокировки',
          'vista previa',
          'texto',
          'ocultar',
          'pantalla de bloqueo',
        ],
      ),
    SettingsSearchEntry(
      title: l.settingsChatPageSize,
      advanced: true,
      detail: l.settingsCatChats,
      route: '/settings/chats',
      icon: Icons.format_line_spacing_outlined,
      synonyms: const [
        'page size',
        'history',
        'load',
        'messages per page',
        'размер страницы',
        'история',
        'загрузка',
        'tamano de pagina',
        'historial',
        'cargar',
      ],
    ),
    SettingsSearchEntry(
      title: l.settingsShowReactions,
      detail: l.settingsCatChats,
      route: '/settings/chats',
      icon: Icons.emoji_emotions_outlined,
      synonyms: const [
        'reactions',
        'emoji',
        'likes',
        'реакции',
        'эмодзи',
        'смайлы',
        'reacciones',
        'emoji',
        'me gusta',
      ],
    ),
    SettingsSearchEntry(
      title: l.clearRequestsTitle,
      detail: l.clearRequestsHint,
      route: '/settings/clear-requests',
      icon: Icons.delete_sweep_outlined,
      synonyms: const [
        'clear',
        'requests',
        'delete',
        'wipe',
        'history',
        'очистка',
        'запросы',
        'удаление',
        'стереть',
        'история',
        'borrar',
        'solicitudes',
        'limpiar',
        'historial',
      ],
    ),
    SettingsSearchEntry(
      title: l.settingsCatData,
      detail: l.settingsCatDataHint,
      route: '/settings/storage',
      icon: Icons.sd_storage_outlined,
      synonyms: [
        if (hasDesktopFolders) ...[
          l.settingsOpenDataFolder,
          'folder',
          'папка',
          'папку',
          'carpeta',
          'finder',
          'проводник',
        ],
        'storage',
        'data',
        'container',
        'size',
        'compact',
        'space',
        'хранилище',
        'данные',
        'контейнер',
        'размер',
        'сжатие',
        'место',
        'almacenamiento',
        'datos',
        'contenedor',
        'tamano',
        'compactar',
        'espacio',
      ],
    ),
    SettingsSearchEntry(
      title: l.settingsFiles,
      detail: l.settingsCatData,
      route: '/file-settings',
      icon: Icons.download_outlined,
      synonyms: const [
        'files',
        'file',
        'downloads',
        'folder',
        'attachments',
        'save',
        'файлы',
        'файл',
        'загрузки',
        'папка',
        'вложения',
        'сохранение',
        'archivos',
        'archivo',
        'descargas',
        'carpeta',
        'adjuntos',
        'guardar',
      ],
    ),
    SettingsSearchEntry(
      title: l.settingsConnectionTitle,
      detail: l.settingsConnectionHint,
      route: '/network',
      icon: Icons.hub_outlined,
      synonyms: const [
        'vpn',
        'socks5',
        'nostr',
        'dht',
        'сеть',
        'узлы',
        'сиды',
        'прокси',
        'network',
        'peers',
        'proxy',
        'seeds',
        'red',
        'nodos',
      ],
    ),
    SettingsSearchEntry(
      title: l.peersTitle,
      detail: l.settingsConnectionTitle,
      route: '/peers',
      icon: Icons.people_outline,
      synonyms: const ['пиры', 'добавить пир', 'peers', 'pares'],
    ),
    SettingsSearchEntry(
      title: l.networkNodesTitle,
      detail: l.settingsConnectionTitle,
      route: '/nodes',
      icon: Icons.dns_outlined,
      synonyms: const ['добавить узел', 'сиды', 'seeds', 'nodos'],
    ),
    SettingsSearchEntry(
      title: l.networkRouteTitle,
      detail: l.settingsConnectionTitle,
      route: '/route',
      icon: Icons.vpn_lock_outlined,
      synonyms: const ['proxy', 'прокси', 'socks5', 'vpn'],
    ),
    SettingsSearchEntry(
      title: l.settingsAppearance,
      detail: l.settingsCatAppearanceHint,
      route: '/settings/appearance',
      icon: Icons.palette_outlined,
      synonyms: const [
        'appearance',
        'look',
        'design',
        'interface',
        'ui',
        'оформление',
        'вид',
        'интерфейс',
        'внешний вид',
        'apariencia',
        'aspecto',
        'interfaz',
        'diseno',
      ],
    ),
    SettingsSearchEntry(
      title: l.themeTitle,
      detail: l.themeSubtitle,
      route: '/settings/appearance/theme',
      icon: Icons.color_lens_outlined,
      synonyms: const [
        'theme',
        'themes',
        'dark',
        'light',
        'colour',
        'color',
        'background',
        'тема',
        'темы',
        'темная',
        'светлая',
        'цвет',
        'фон',
        'tema',
        'temas',
        'oscuro',
        'claro',
        'color',
        'fondo',
      ],
    ),
    SettingsSearchEntry(
      title: l.settingsLanguage,
      detail: l.settingsAppearance,
      route: '/settings/appearance',
      icon: Icons.language_outlined,
      synonyms: const [
        'language',
        'locale',
        'translation',
        'english',
        'russian',
        'spanish',
        'язык',
        'локаль',
        'перевод',
        'русский',
        'английский',
        'испанский',
        'idioma',
        'lengua',
        'traduccion',
        'espanol',
        'ingles',
        'ruso',
      ],
    ),
    SettingsSearchEntry(
      title: l.settingsFolderPanel,
      detail: l.settingsAppearance,
      route: '/settings/appearance',
      icon: Icons.folder_outlined,
      synonyms: const [
        'folders',
        'panel',
        'sidebar',
        'position',
        'left',
        'right',
        'папки',
        'панель',
        'положение',
        'слева',
        'справа',
        'carpetas',
        'panel',
        'posicion',
        'izquierda',
        'derecha',
      ],
    ),
  ];
}

/// The entries that match [query], best first.
///
/// Every word of the query must match the start of some word of the entry, so
/// typing more narrows instead of widening; a hit on the title outranks one on
/// a synonym, which outranks one on the category line. An empty query returns
/// the whole catalogue in its own order, so the page is browsable before anyone
/// types. Ties keep catalogue order — the list must not jitter between frames.
List<SettingsSearchEntry> settingsSearchMatches(
  List<SettingsSearchEntry> entries,
  String query,
) {
  final normalizedQuery = _normalize(query);
  if (normalizedQuery.isEmpty) return List<SettingsSearchEntry>.of(entries);
  final tokens = normalizedQuery.split(' ');
  final scored = <({int index, int score})>[];
  for (var i = 0; i < entries.length; i++) {
    final entry = entries[i];
    final fields = <({List<String> words, int weight})>[
      (words: _normalize(entry.title).split(' '), weight: 4),
      for (final synonym in entry.synonyms)
        (words: _normalize(synonym).split(' '), weight: 2),
      (words: _normalize(entry.detail).split(' '), weight: 1),
    ];
    var score = 0;
    var matchedAll = true;
    for (final token in tokens) {
      var best = 0;
      for (final field in fields) {
        if (field.words.any((word) => word.startsWith(token))) {
          if (field.weight > best) best = field.weight;
        }
      }
      if (best == 0) {
        matchedAll = false;
        break;
      }
      score += best;
    }
    if (!matchedAll) continue;
    // "тема" should land on the theme, not on a page that merely mentions it.
    if (_normalize(entry.title).startsWith(normalizedQuery)) score += 8;
    scored.add((index: i, score: score));
  }
  scored.sort((a, b) {
    final byScore = b.score.compareTo(a.score);
    return byScore != 0 ? byScore : a.index.compareTo(b.index);
  });
  return [for (final hit in scored) entries[hit.index]];
}

/// Case, accents and «ё» are typing accidents, not different searches: someone
/// on a Spanish keyboard types "contrasena", someone on a Russian one types
/// "еще" without the dots. Punctuation becomes a space so "p2p-policy" and
/// "screen lock" tokenize like the words they contain.
String _normalize(String input) {
  final buffer = StringBuffer();
  for (final rune in input.toLowerCase().runes) {
    final char = _fold[String.fromCharCode(rune)] ?? String.fromCharCode(rune);
    buffer.write(_wordChar.hasMatch(char) ? char : ' ');
  }
  return buffer.toString().replaceAll(_spaces, ' ').trim();
}

final RegExp _wordChar = RegExp(r'[a-zа-я0-9]');
final RegExp _spaces = RegExp(r'\s+');

const Map<String, String> _fold = {
  'ё': 'е',
  'á': 'a',
  'à': 'a',
  'â': 'a',
  'ä': 'a',
  'ã': 'a',
  'å': 'a',
  'é': 'e',
  'è': 'e',
  'ê': 'e',
  'ë': 'e',
  'í': 'i',
  'ì': 'i',
  'î': 'i',
  'ï': 'i',
  'ó': 'o',
  'ò': 'o',
  'ô': 'o',
  'ö': 'o',
  'õ': 'o',
  'ú': 'u',
  'ù': 'u',
  'û': 'u',
  'ü': 'u',
  'ñ': 'n',
  'ç': 'c',
};

/// Material's search page over the settings catalogue. Returns the chosen
/// entry to [showSearch]; navigation is the caller's job.
class SettingsSearchDelegate extends SearchDelegate<SettingsSearchEntry?> {
  SettingsSearchDelegate({
    required this.entries,
    required this.emptyLabel,
    required String searchFieldLabel,
  }) : super(
         searchFieldLabel: searchFieldLabel,
         textInputAction: TextInputAction.search,
       );

  final List<SettingsSearchEntry> entries;
  final String emptyLabel;

  @override
  ThemeData appBarTheme(BuildContext context) => Theme.of(context);

  @override
  List<Widget> buildActions(BuildContext context) => [
    if (query.isNotEmpty)
      IconButton(
        tooltip: MaterialLocalizations.of(context).clearButtonTooltip,
        icon: const Icon(Icons.clear),
        onPressed: () => query = '',
      ),
  ];

  @override
  Widget buildLeading(BuildContext context) => IconButton(
    tooltip: MaterialLocalizations.of(context).backButtonTooltip,
    icon: const Icon(Icons.arrow_back),
    onPressed: () => close(context, null),
  );

  @override
  Widget buildResults(BuildContext context) => _list(context);

  @override
  Widget buildSuggestions(BuildContext context) => _list(context);

  Widget _list(BuildContext context) {
    final matches = settingsSearchMatches(entries, query);
    if (matches.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(emptyLabel, textAlign: TextAlign.center),
        ),
      );
    }
    return ListView.builder(
      itemCount: matches.length,
      itemBuilder: (context, index) {
        final entry = matches[index];
        return ListTile(
          key: ValueKey('settings-search-result:${entry.route}'),
          leading: Icon(entry.icon),
          title: Text(entry.title),
          subtitle: Text(entry.detail),
          onTap: () => close(context, entry),
        );
      },
    );
  }
}
