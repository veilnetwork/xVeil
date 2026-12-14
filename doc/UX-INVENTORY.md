# xVeil · Инвентаризация интерфейса (этап 1)

Дата: 2026-12-14. Снимок до текущего цикла. Только карта: экраны, маршруты, опасные действия, перенос настроек. Изменений кода нет.

Источники (фактический код, не план): `lib/routing/router.dart`, `lib/features/settings/*.dart`, `lib/features/home/home_shell.dart`, `lib/features/home/menu_tiles_screen.dart`, `lib/features/identity/*`, `lib/features/network/*`, `lib/features/chat/*`, `lib/features/spaces/*`.

Пометки: **[СЕЙЧАС]** — подтверждено в коде. **[БУДЕТ]** — целевая структура этапов 4 и 6, ещё не реализована; путь в правой колонке — предложение, не существующий маршрут.

---

## 1. Маршруты сегодня [СЕЙЧАС]

Единый `GoRouter`, плоский стек, `initialLocation: '/splash'`. Маршрутная защита — чистая функция `redirectForPhase(phase, location)` (`lib/routing/router.dart:67`). До фазы `ready` каждая фаза прикована к одному экрану, а при `preparingNode` разрешены `/preparing` и `/manage-identities` (строки 79–101). Экраны настроек, переживающие перезапуск узла, возвращаются автоматически (строки 143–211).

### Фазные экраны (до `ready`)

| Маршрут | Экран | Фаза |
|---|---|---|
| `/splash` | SplashScreen | bootstrapping |
| `/onboarding` (+ `/onboarding-preview`, только debug) | OnboardingScreen | onboarding |
| `/lock` | LockScreen | locked |
| `/pick-identity` | IdentityPickerScreen | pickingIdentity |
| `/identity-damaged` | IdentityDamagedScreen | identityDamaged |
| `/identity-setup-recovery` | IdentitySetupRecoveryScreen | identitySetupRecovery |
| `/profile-erasure-recovery` | ProfileErasureRecoveryScreen | profileErasureRecovery |
| `/identity-erase-recovery` | IdentityEraseRecoveryScreen | identityEraseRecovery |
| `/preparing` | PreparingScreen | preparingNode |

### Рабочая область (`ready`)

| Маршрут | Экран |
|---|---|
| `/home` | HomeShell — вкладки: Чаты, Сообщества, Лента, Ещё (`home_shell.dart:499–519`) |
| `/home` → «Ещё» | MenuTilesScreen: Сообщества, Звонки, Облако, Видео, Музыка, Сеть, Помощь, Настройки (`menu_tiles_screen.dart:37–72`) |
| `/chat/:peerHex` (+`?msg=`) | ChatScreen, ключ по собеседнику |
| `/mentions` | MentionsScreen |
| `/calls` | CallLogScreen |
| `/groups` | redirect → `/home` |
| `/group/:id` (+`?msg=`) | GroupChatScreen |
| `/spaces` | SpaceListScreen |
| `/space/:id` · `/space/:id/channel/:channelId` · `/space/:id/posts` · `/space/:id/public-posts` · `/space/:id/comments` · `/space/:id/public-comments` · `/space/:id/settings` · `/space/:id/rules` · `/space/:id/moderation` · `/space/:id/recent-actions` | экраны сообщества |
| `/storage` · `/storage/folder-sync` | CloudStorageScreen · FolderSyncScreen |
| `/video` · `/video/creator` · `/music` | MediaLibraryScreen · VideoCreatorChannelsScreen |
| `/network` · `/peers` · `/route` · `/nodes` | экраны сети |
| `/settings` + 12 подмаршрутов | см. раздел 3 |
| `/add-identity` · `/manage-identities` · `/decoy-master` | личности |
| `/file-settings` | настройки файлов |

Замечания по текущей навигации (для этапа 4): звонки и облако существуют только как плитки «Ещё» и как маршруты, но не как вкладки; избранного и устройств в «Ещё» нет — устройства доступны только из `/settings/account:229`; «Сообщества» дублируются вкладкой и плиткой меню; «Лента» — вкладка, которой нет в целевом списке этапа 4.

---

## 2. Ключевые экраны и опасные действия

Уровень: **A** — необратимо и вне восстановимой корзины; **B** — обратимо ценой потери данных/доступа; **C** — меняет сетевое поведение (перезапуск узла, `preparingNode`).

| Действие | Где [СЕЙЧАС] | Уровень | Защита в коде |
|---|---|---|---|
| Удаление личности (форензическое стирание пространства) | `/manage-identities` → `appController.deleteIdentity` (`manage_identities_screen.dart:12,80`) | A | отдельная фаза ревью `identity_erase_recovery_screen.dart:80–118` (обзор + подтверждение), фаза `identityEraseRecovery` при сбое |
| Стирание профиля (wipe контейнера) | `/profile-erasure-recovery`, `lock/storage_wipe_confirmation.dart:5`, `bootstrap/profile_erasure_pending_app.dart` | A | область удаления фиксируется до показа диалога; повтор через `lockWipeRetry` |
| Ложный мастер (создание отдельного ложного доступа) | `/decoy-master`, вход из `/settings/account:347` | A | создаёт отдельный скрытый мастер и список выбранных личностей, не меняет разблокировку всего контейнера |
| Стирание переписки (локальное, собеседник не уведомляется) | `/chat/:peerHex`: «очистить сообщения» (`chat_screen.dart:2346`) и «удалить диалог и контакт» (`chat_screen.dart:2371`) | A | локальное отрицаемое стирание; opt-in раскрытие в общем диалоге |
| Стирание по запросу собеседника | `/settings/clear-requests` (`clear_requests_screen.dart:98–132`) | A | подтверждение дважды, групповые запросы трут только это устройство |
| Отзыв доверенного устройства | `/settings/devices` → `_revoke` (`devices_screen.dart:622,921,983`) | A | подтверждение, отдельные исходы «публикация не вышла» и «ключ ещё сертифицирован» (696–697), отдельная строка списка без кнопки отзыва (711) |
| Отзыв join-ссылки / кампании рекомендаций / полномочий модерации | `/space/:id/settings:875–960`, `/space/:id/moderation:115–152` | A/B | подтверждение с причиной; часть исходов необратима (`acknowledgedIrreversible`) |
| Отзыв API-токена | `/settings/privacy:312` | B | отзыв локального доступа к API |
| Уплотнение контейнера (compaction) | `/settings/storage:237,525–548` + `compaction_offer_dialog.dart:54` | A | требует пароли; при нескольких личностях автоматический прогон невозможен; уводит в `preparingNode` |
| Импорт / перенос данных, «перезапись» | `/settings/transfer` (`data_transfer_screen.dart:528,746–772`) | A | подтверждение импорта; опции включать файлы и личность |
| Сброс ACL профиля | `/settings/profiles` (`profile_screen.dart:125,285`) | A | экран скрыт: три нажатия на заголовок «Настройки» (`settings_screen.dart:36–82`), раскрытие запоминается |
| Смена сертификата/истечения, перезапуск узла | `/network`, `/route`, `/nodes`, `devices_screen.dart:542` | C | возврат на тот же экран настроек после `ready` (`router.dart:153`) |
| Блокировка сессии | меню «Ещё»/навигационныйDrawer («Lock now» вынесен из настроек, `settings_screen.dart:212`) | B | сразу убирает данные из интерфейса — инвариант ТЗ |

---

## 3. Настройки: текущий путь → предлагаемый путь

Таблица покрывает все переносимые пункты, найденные в коде. Правая колонка **[БУДЕТ]** — целевая таксономия этапа 6 (Профиль · Личности и устройства · Уведомления · Приватность · Чаты · Оформление · Данные · Подключение · Расширенные · Помощь).

| Пункт (ключ l10n) | [СЕЙЧАС] | [БУДЕТ] | Комментарий |
|---|---|---|---|
| Профиль: аватар, имя, nodeId | карточка в `/settings` (`settings_screen.dart:101–118`) → `/settings/account` | `/settings/profile` | nodeId — технический идентификатор, в профиль, не в заголовок |
| Ник (`settingsNickname`) | `/settings/account:315` → `/settings/nickname` | `/settings/profile/nickname` | |
| Личности: добавить / управлять / сменить (`settingsAddIdentity`, `settingsManageIdentities`, `settingsSwitchIdentity`) | `/settings/account:296–340` → `/add-identity`, `/manage-identities` | `/settings/identities` | этап 4: тот же раздел должен давать режимы «Все»/личность/изоляция |
| Ложный мастер (`settingsDecoyMaster`) | `/settings/account:347` → `/decoy-master` | `/settings/advanced/decoy` | опасное действие, не в основном списке |
| Восстановительный сертификат (`settingsRecoveryTitle`) | `/settings/account:207`, `recovery_protection_picker.dart` | `/settings/security/recovery` | напоминание идёт из редиректа `/settings/devices?recovery=1` |
| Устройства, история/звонки/файлы, отзыв (`settingsDevices`, `devicesPull*`) | `/settings/account:229` → `/settings/devices` | `/settings/identities/devices` | «Ещё» должен давать прямой вход |
| Привязка устройства (`?link=1`) | `/settings/devices?link=1`, также из `chat/message_markdown.dart:821` | `/settings/identities/devices?link=1` | |
| Уведомления: вкл/выкл, превью | `/settings/chats:90–99` | `/settings/notifications` | сегодня лежат в «Чатах» |
| Показ реакций (`settingsShowReactions`) | `/settings/chats:139` | `/settings/chats/reactions` | |
| Размер страницы чата (`settingsChatPageSize`) | `/settings/chats:55,149` | `/settings/advanced/chats` | сетевой/производительный параметр |
| Закрывать в трей (`settingsCloseToTray`) | `/settings/chats:117` | `/settings/advanced/app-behaviour` | только десктоп |
| Держать узел в фоне (`settingsKeepNodeBackground`) | `/settings/chats:131` | `/settings/connection/background` | |
| Держать все личности в сети (`settingsKeepAllOnline`) | `/settings/account:352` | `/settings/connection/all-identities` | |
| Тема, язык, панель папок (`themeTitle`, `settingsLanguage`, `settingsFolderPanel`) | `/settings/appearance:74–126` → `/settings/appearance/theme` | `/settings/appearance` · `/settings/appearance/theme` | импорт/создание темы остаются в `/settings/appearance/theme` |
| Блокировка экрана, быстрый вход (`settingsScreenLock`, `quickUnlockTitle`) | `/settings/privacy:211–221` → `quick_unlock_screen` | `/settings/privacy/unlock` | нейтральная разблокировка без раскрытия скрытых — этап 7 |
| Защита от снимка экрана (`protectedScreenCaptureTitle`) | `/settings/privacy:444–485` | `/settings/privacy/screen-guard` | предупреждение о приватности не скрывать |
| P2P-политика (`settingsP2PPolicy`), избранные пиры | `/settings/privacy:59,182` → `/settings/p2p-selected` | `/settings/advanced/p2p` | |
| Политика подписей (`settingsSignaturePolicy`) | `/settings/privacy:96,191` | `/settings/advanced/signatures` | |
| Приём рекомендаций пространств (`spaceRecommendationReceive`) | `/settings/privacy:521` | `/settings/privacy/recommendations` | |
| API: токены, read-only, папки файлов (`settingsApiTitle`, `settingsApiFileFolders`) | `/settings/privacy:248–363` | `/settings/advanced/api` | по ТЗ — расширенный раздел |
| Анонимная маршрутизация (`settingsAnonymousRouting`) | `/settings/account:256` | `/settings/connection/routing` | состояние видно при свёрнутых деталях |
| Ленивая добыча / PoW (`settingsLazyMining`) | `/settings/account:281` | `/settings/advanced/work-proof` | |
| Данные: уплотнение, авто-компакт, предложение (`settingsStorageAutoCompactConfirmTitle`, `compactOfferTitle`, `settingsCompactOfferPeriod/Threshold`) | `/settings/storage:173–237,525–596` | `/settings/advanced/compaction` + краткий переключатель в `/settings/data` | опасное действие, объяснение последствий обязательно |
| Обзор ACL хранилища (`storageAclReview`) | `/settings/storage:483` | `/settings/data/access` | |
| Укрепление хранилища (`settingsStorageHardening`) | `/settings/storage:492` | `/settings/advanced/hardening` | |
| Паддинг, owned-cleanup (`storagePaddingBrief`, `storageOwnedCleanup`) | `/settings/storage:561–608` | `/settings/advanced/storage-tuning` | |
| Файлы: авторазмер, крупный режим (`fileAutoLimit`, `fileLargeMode`) | `/settings/storage:617` → `/file-settings:192–211` | `/settings/data/files` | текущий путь вне `/settings/*`, из-за чего не попадает в поиск настроек |
| Перенос/экспорт-импорт (`transferTitle`) | `/settings/account:324` → `/settings/transfer` | `/settings/data/transfer` | |
| Обновления (`updateCheckSwitch`, `AppUpdateTile`) | корень `/settings:191` | `/settings/app/updates` | |
| Сеть: узлы, маршруты, пиры | `/network` → `/nodes`, `/route`, `/peers`; плитки `/settings/devices` и `security_center_sheet.dart:98–113` | `/settings/connection/*` | ручные узлы, VPN, SOCKS5, обслуживание сети — расширенные |
| Сброс ACL профиля (`profileAclResetTitle`) | скрытый `/settings/profiles:285` (3 нажатия) | `/settings/advanced/diagnostics` | сохранить скрытый доступ, но сделать находимым через поиск с предупреждением |
| Помощь | `/help` (плитка «Ещё»), `help_screen.dart:118–125` → `/network`, `/settings` | `/settings/help` | |

Не найдено в коде (значит это **[БУДЕТ]**, этап 6): поиск по настройкам с синонимами на ru/en/es, разделы «Избранное» и «Устройства» в «Ещё», настраиваемый порядок разделов, единая страница «Личности и устройства», сводка состояния подключения при свёрнутых деталях.

---

## 4. Что не проверено

- Содержимое экранов сверх извлечённых заголовков/плиток: точный порядок контролов и подписей в `storage_settings_screen.dart`, `devices_screen.dart` (>2800 строк), `network_screen.dart`, `space_settings_screen.dart`, читались только строки-маркеры через поиск.
- Тексты русской локали: ключи l10n перечислены по именам, формулировки `l10n/app_ru.arb` не сверялись.
- Десктоп-вариант: есть `desktop/desktop_window.dart`, `desktop_tray.dart` и ветка вкладок в `home_shell.dart` (после строки 120 не читалась) — поведение NavigationRail вместо нижней панели не подтверждено.
- Виджет-скриншоты и реальные устройства не запускались (по условию задачи тестов нет).
- Скрытые debug-only пункты (например, `/onboarding-preview`) инвентаризированы по исходнику, не по рантайму.