# План обновления интерфейса xVeil

[Открыть карту](roadmap.html) · [Попробовать вход](login.html) · [Посмотреть рабочее пространство](workspace.html)

Откройте `roadmap.html` локально в браузере рядом с `screens.js` и `collections.js`. На GitHub HTML отображается как исходный код. Для сравнения интернет не нужен.

## Как выбирать

В [новой карте](roadmap.html) 69 решений. В 50 группах объединены связанные сценарии, ещё 19 оставлены отдельно. Все 206 исходных карточек доступны в [прежней карте](roadmap.html?single).

1. В блоке «Исходные варианты» показаны все исходные состояния группы. У каждого есть ссылка на исходник и прежнюю карточку. Для функций, которых ещё нет, стоит отдельная пометка.
2. Сравните пять предложений ниже. Переключатель сценария меняет все пять эскизов одновременно. Номер обозначает одно направление для всей группы. Для сравнения крупным планом выберите пару в списке. «Оставить как есть» сохраняет прежнюю структуру целиком.
3. Выберите вариант или запишите пожелания. Изменения хранятся в браузере. В «Решениях» можно импортировать ранее выгруженный JSON для соответствующей карты. Решения по старым карточкам хранятся отдельно и не заменяют групповой выбор. Экспортируйте обе карты перед переносом в другой браузер.
4. После согласования проверяем интерактивный макет и крайние случаи. Группировка не меняет права, обязательные подтверждения и маршруты приложения.

[Вход № 3](login.html#3) и [заставка № 5](splash.html) доступны отдельно. Для входа в макете подходят `1234`, `5678` и пустое поле. Графический ключ — 1 → 2 → 3 → 6 → 9. Биометрия имитируется.

## Что согласуем по очереди

| Этап | Задача | Как принять |
| --- | --- | --- |
| 1. Вход | Выбрать личность, войти, восстановить доступ | Пароль, биометрия и графический ключ доступны без раскрытия скрытой личности. Видны принятые риски. Удаление данных требует явного подтверждения. |
| 2. Навигация | Единое пространство активных личностей, лента по логотипу, поиск, контакты | Всегда понятен отправитель. Скрытые личности изолированы. Контакт можно добавить по имени или ссылке, сканер QR остаётся значком. Один контакт может входить в несколько папок. |
| 3. Диалоги | Переписка, вложения, реакции, отложенная отправка, звонки | Проверить выбор файлов, повтор, отмену, групповые действия и демонстрацию экрана. Из P2P возврат ведёт в настройки чата. |
| 4. Публикации | Группы, роли, каналы, лента, видео и музыка | В ленте есть видео и фильтр упоминаний по адресату, @all и ролям. Проверить отличия действий читателя, автора и модератора. |
| 5. Данные | Облако, документы, локальные файлы и устройства | Понятны место хранения, загрузка, разрешения, отзыв доступа и последствия удаления. |
| 6. Настройки | Основные действия на виду, редкие в расширенных разделах | Поиск находит обе группы. Доступны создание темы, статус сети, управление узлами и диагностика. Запрет снимков экрана включается по желанию. |
| 7. Проверка | Пройти выбранные сценарии на телефоне и компьютере | Проверить светлую и тёмную темы, клавиатуру, масштаб текста, системные отступы, пустые списки, потерю сети и восстановление. |

## Границы сравнения

Карта охватывает 206 сценариев в 12 разделах из 155 файлов `lib/features`. В [маршрутизаторе](../../lib/routing/router.dart) 54 объявления путей. Из них 53 связаны с карточками, включая предварительный просмотр первого запуска. Путь `/groups` перенаправляет на [главный экран](roadmap.html#chats_screen). Диалоги и части экранов могут не иметь собственного пути.

Три текущих вида показаны снимками из документации. Прочие примеры «Сейчас» схематически передают элементы из кода. Ссылка на исходник есть под каждой подборкой. Отложенная отправка в личном чате и отдельный фильтр упоминаний отмечены как новые предложения. Пять вариантов показывают направления компоновки, часть использует общие шаблоны. Отсутствие кнопки в миниатюре не означает отказ от функции. Отдельные платформенные диалоги ОС, все комбинации прав и промежуточные состояния не воспроизведены.

## Указатель решений

Ссылка в первой колонке открывает группу. В последней колонке перечислены все её исходные карточки с прямыми ссылками на прежнее сравнение.

| Экран | Сценариев | Исходные варианты |
| --- | ---: | --- |
| [Вход в xVeil](roadmap.html#lock_screen) | 6 | [Вход в xVeil](roadmap.html?single#lock_screen) · [Первый запуск](roadmap.html?single#onboarding_screen) · [Открыть имеющиеся данные](roadmap.html?single#onboarding_screen-3) · [Выбор личности](roadmap.html?single#identity_picker_screen) · [Графический ключ](roadmap.html?single#pattern_pad) · [Возврат после блокировки](roadmap.html?single#screen_lock_overlay) |
| [Запуск и подключение](roadmap.html#splash_screen) | 3 | [Заставка](roadmap.html?single#splash_screen) · [Подготовка узла](roadmap.html?single#preparing_screen) · [Первое подключение](roadmap.html?single#bundled_seeds_choice) |
| [Создание личности](roadmap.html#onboarding_screen-5) | 4 | [Создание личности](roadmap.html?single#onboarding_screen-5) · [Защита данных](roadmap.html?single#storage_protection_choice) · [Сохранение доступа](roadmap.html?single#recovery_certificate_step) · [Код восстановления](roadmap.html?single#recovery_certificate_step-2) |
| [Восстановление личности](roadmap.html#onboarding_screen-4) | 4 | [Способ восстановления](roadmap.html?single#onboarding_screen-4) · [Возврат из архива](roadmap.html?single#archive_restore_step) · [Вход по сертификату](roadmap.html?single#certificate_restore_input) · [Проверка секрета](roadmap.html?single#credential_check) |
| [Удаление данных](roadmap.html#storage_wipe_confirmation) | 1 | [Удаление данных](roadmap.html?single#storage_wipe_confirmation) |
| [Проблемы запуска](roadmap.html#startup_failed_app) | 4 | [Ошибка запуска](roadmap.html?single#startup_failed_app) · [Хранилище недоступно](roadmap.html?single#storage_unavailable_app) · [Права на файлы](roadmap.html?single#storage_acl_details) · [Принятие риска](roadmap.html?single#startup_failed_app-2) |
| [Завершение сброса](roadmap.html#profile_erasure_pending_app) | 2 | [Прерванный сброс](roadmap.html?single#profile_erasure_pending_app) · [Завершение сброса](roadmap.html?single#profile_erasure_recovery_screen) |
| [Навигация](roadmap.html#home_shell) | 3 | [Главная навигация](roadmap.html?single#home_shell) · [Верхняя панель](roadmap.html?single#home_section_scaffold) · [Меню разделов](roadmap.html?single#menu_tiles_screen) |
| [Меню в трее](roadmap.html#desktop_tray) | 1 | [Меню в трее](roadmap.html?single#desktop_tray) |
| [Чаты и папки](roadmap.html#chats_screen) | 4 | [Список чатов](roadmap.html?single#chats_screen) · [Папки чатов](roadmap.html?single#chats_screen-2) · [Общее пространство](roadmap.html?single#chats_screen-3) · [Группа в списке](roadmap.html?single#group_tile) |
| [Обмен контактами](roadmap.html#invite_exchange_sheet) | 3 | [Добавление контакта](roadmap.html?single#invite_exchange_sheet) · [Мой контакт](roadmap.html?single#invite_exchange_sheet-2) · [Сканирование QR](roadmap.html?single#qr_scan_screen) |
| [Помощь и диагностика](roadmap.html#help_screen) | 5 | [Справка](roadmap.html?single#help_screen) · [Контекстная помощь](roadmap.html?single#help_label) · [Ошибка загрузки](roadmap.html?single#async_error_view) · [Обновления приложения](roadmap.html?single#app_update_tile) · [Отчёт об ошибках](roadmap.html?single#error_report) |
| [Диалог](roadmap.html#chat_screen) | 9 | [Личный чат](roadmap.html?single#chat_screen) · [Запрос на общение](roadmap.html?single#chat_screen-5) · [Входящий запрос](roadmap.html?single#chat_screen-6) · [Сообщение](roadmap.html?single#chat_message_widgets) · [Закреплённое сообщение](roadmap.html?single#chat_screen-9) · [Поиск в диалоге](roadmap.html?single#chat_search) · [После разблокировки контакта](roadmap.html?single#held_while_blocked_banner) · [Групповой чат](roadmap.html?single#group_chat_screen) · [Текстовый канал](roadmap.html?single#group_chat_screen-3) |
| [Профиль собеседника](roadmap.html#chat_screen-3) | 6 | [Карточка собеседника](roadmap.html?single#chat_screen-3) · [Настройки чата](roadmap.html?single#chat_actions) · [Связь P2P](roadmap.html?single#chat_actions-2) · [Уведомления чата](roadmap.html?single#chat_actions-3) · [Состав папок](roadmap.html?single#chat_actions-4) · [Приватность переписки](roadmap.html?single#chat_actions-5) |
| [Ввод сообщения](roadmap.html#chat_composer) | 5 | [Редактор сообщения](roadmap.html?single#chat_composer) · [Ответ и цитата](roadmap.html?single#chat_screen-2) · [Отложенная отправка](roadmap.html?single#chat_screen-7) · [Упоминание при вводе](roadmap.html?single#mention_composer) · [Предпросмотр вложения](roadmap.html?single#attachment_preview) |
| [Действия с сообщением](roadmap.html#chat_screen-8) | 2 | [Действия с сообщением](roadmap.html?single#chat_screen-8) · [Пересылка](roadmap.html?single#chat_screen-4) |
| [Эмодзи, стикеры и реакции](roadmap.html#composer_expression_panel) | 5 | [Панель выражений](roadmap.html?single#composer_expression_panel) · [Эмодзи](roadmap.html?single#emoji_panel) · [Реакции](roadmap.html?single#reactors_sheet) · [Стикеры](roadmap.html?single#sticker_panel) · [Реакции на запись](roadmap.html?single#space_post_reactions) |
| [Запрос подписи](roadmap.html#signature_ask_host) | 1 | [Запрос подписи](roadmap.html?single#signature_ask_host) |
| [Камера](roadmap.html#camera_capture_screen) | 1 | [Съёмка](roadmap.html?single#camera_capture_screen) |
| [Вложения в диалоге](roadmap.html#cancelable_download_progress) | 5 | [Загрузка файла](roadmap.html?single#cancelable_download_progress) · [Миниатюра](roadmap.html?single#blurred_thumb) · [Фото в сообщении](roadmap.html?single#attachment_image) · [Видеосообщение](roadmap.html?single#vnote_preview) · [Голосовое сообщение](roadmap.html?single#voice_waveform) |
| [Просмотр фото и видео](roadmap.html#attachment_image_viewer) | 3 | [Просмотр фотографии](roadmap.html?single#attachment_image_viewer) · [Проигрыватель видео](roadmap.html?single#video_player_screen) · [Видео в публикации](roadmap.html?single#video_publication_media) |
| [Экспорт документа](roadmap.html#document_export_review) | 1 | [Экспорт документа](roadmap.html?single#document_export_review) |
| [История звонков](roadmap.html#call_log_screen) | 2 | [Журнал звонков](roadmap.html?single#call_log_screen) · [Звонок в чате](roadmap.html?single#call_timeline_row) |
| [Звонок](roadmap.html#call_overlay-2) | 5 | [Аудиозвонок](roadmap.html?single#call_overlay-2) · [Входящий вызов](roadmap.html?single#call_overlay) · [Видеозвонок](roadmap.html?single#call_overlay-3) · [Групповой звонок](roadmap.html?single#group_call_overlay) · [Демонстрация экрана](roadmap.html?single#screen_capture_permission) |
| [Звук и устройства](roadmap.html#call_device_picker) | 2 | [Устройства звонка](roadmap.html?single#call_device_picker) · [Звук во время разговора](roadmap.html?single#call_surface) |
| [Вызовы при блокировке](roadmap.html#call_screen_permission) | 1 | [Вызовы при блокировке](roadmap.html?single#call_screen_permission) |
| [Параметры группы](roadmap.html#group_chat_screen-2) | 2 | [Участники группы](roadmap.html?single#group_chat_screen-2) · [Срок жизни сообщений группы](roadmap.html?single#group_disappearing) |
| [Сообщества](roadmap.html#space_list_screen) | 3 | [Сообщества](roadmap.html?single#space_list_screen) · [Создание сообщества](roadmap.html?single#space_list_screen-2) · [Публичные сообщества](roadmap.html?single#public_space_discovery_sheet) |
| [Каналы сообщества](roadmap.html#space_screen) | 3 | [Пространство сообщества](roadmap.html?single#space_screen) · [Новый канал](roadmap.html?single#space_screen-2) · [Голосовой канал](roadmap.html?single#space_screen-3) |
| [Лента и упоминания](roadmap.html#space_feed_screen) | 4 | [Лента](roadmap.html?single#space_feed_screen) · [Видео в ленте](roadmap.html?single#space_feed_screen-2) · [Фильтр упоминаний в ленте](roadmap.html?single#space_feed_screen-3) · [Упоминания](roadmap.html?single#mentions_screen) |
| [Публикации](roadmap.html#space_posts_screen) | 4 | [Публикации сообщества](roadmap.html?single#space_posts_screen) · [Публичные публикации](roadmap.html?single#public_space_posts_screen) · [Меню публикации](roadmap.html?single#space_post_actions) · [Текст публикации](roadmap.html?single#space_post_body) |
| [Комментарии](roadmap.html#space_post_comments_screen) | 2 | [Обсуждение публикации](roadmap.html?single#space_post_comments_screen) · [Публичные комментарии](roadmap.html?single#public_space_post_comments_screen) |
| [Редактор публикации](roadmap.html#space_post_body_editor) | 3 | [Редактор публикации](roadmap.html?single#space_post_body_editor) · [Вложения публикации](roadmap.html?single#space_post_media) · [Отложенная публикация](roadmap.html?single#space_posts_screen-2) |
| [Настройки сообщества](roadmap.html#space_settings_screen) | 4 | [Настройки сообщества](roadmap.html?single#space_settings_screen) · [Описание сообщества](roadmap.html?single#space_settings_screen-4) · [Аватар сообщества](roadmap.html?single#space_avatar) · [Правила](roadmap.html?single#space_rules_screen) |
| [Участники и права](roadmap.html#space_settings_screen-2) | 2 | [Роли и права](roadmap.html?single#space_settings_screen-2) · [Группы участников](roadmap.html?single#space_settings_screen-3) |
| [Модерация](roadmap.html#space_moderation_screen) | 2 | [Модерация](roadmap.html?single#space_moderation_screen) · [Недавние действия](roadmap.html?single#space_recent_actions_screen) |
| [Видео](roadmap.html#media_library_screen) | 1 | [Видео](roadmap.html?single#media_library_screen) |
| [Музыка](roadmap.html#media_library_screen-2) | 3 | [Музыка](roadmap.html?single#media_library_screen-2) · [Редактор плейлиста](roadmap.html?single#media_library_screen-3) · [Очередь воспроизведения](roadmap.html?single#media_queue_dialog) |
| [Студия автора](roadmap.html#video_creator_channels_screen) | 1 | [Студия автора](roadmap.html?single#video_creator_channels_screen) |
| [Облако](roadmap.html#cloud_storage_screen) | 7 | [Хранилище](roadmap.html?single#cloud_storage_screen) · [Облачное вложение](roadmap.html?single#cloud_attachment) · [Общая коллекция](roadmap.html?single#cloud_collection_editor) · [Действия с объектом](roadmap.html?single#cloud_item_actions) · [Общий доступ](roadmap.html?single#cloud_storage_screen-2) · [Полученная папка](roadmap.html?single#cloud_storage_screen-4) · [Пустое облако](roadmap.html?single#cloud_storage_screen-5) |
| [Заметки и документы](roadmap.html#cloud_note_editor) | 3 | [Личная заметка](roadmap.html?single#cloud_note_editor) · [Несохранённая заметка](roadmap.html?single#cloud_note_discard_dialog) · [Совместный документ](roadmap.html?single#cloud_shared_document_editor) |
| [Синхронизация и версии](roadmap.html#folder_sync_screen) | 3 | [Синхронизация папок](roadmap.html?single#folder_sync_screen) · [Сохранность облака](roadmap.html?single#cloud_storage_screen-3) · [Сохранённые версии](roadmap.html?single#folder_saved_versions_dialog) |
| [Мой профиль](roadmap.html#account_settings_screen) | 3 | [Личность и аккаунт](roadmap.html?single#account_settings_screen) · [Фото профиля](roadmap.html?single#profile_avatar) · [Никнейм](roadmap.html?single#nickname_screen) |
| [Мои личности](roadmap.html#manage_identities_screen) | 2 | [Управление личностями](roadmap.html?single#manage_identities_screen) · [Добавить личность](roadmap.html?single#add_identity_screen) |
| [Ложный доступ](roadmap.html#decoy_master_screen) | 1 | [Ложный доступ](roadmap.html?single#decoy_master_screen) |
| [Восстановление настройки](roadmap.html#identity_damaged_screen) | 2 | [Повреждённая личность](roadmap.html?single#identity_damaged_screen) · [Незавершённая настройка](roadmap.html?single#identity_setup_recovery_screen) |
| [Незавершённое удаление](roadmap.html#identity_erase_recovery_screen) | 1 | [Незавершённое удаление](roadmap.html?single#identity_erase_recovery_screen) |
| [Мои устройства](roadmap.html#devices_screen) | 4 | [Мои устройства](roadmap.html?single#devices_screen) · [Привязка устройства](roadmap.html?single#devices_screen-2) · [Подключение при первом входе](roadmap.html?single#onboarding_screen-2) · [Запрос истории](roadmap.html?single#devices_screen-4) |
| [Подтверждение устройства](roadmap.html#devices_screen-3) | 1 | [Подтверждение нового устройства](roadmap.html?single#devices_screen-3) |
| [Сертификаты и восстановление](roadmap.html#devices_screen-5) | 4 | [Экспорт сертификата](roadmap.html?single#devices_screen-5) · [Импорт сертификата](roadmap.html?single#devices_screen-6) · [Продление сертификата](roadmap.html?single#device_delegation_renewal) · [Защита сертификата](roadmap.html?single#recovery_protection_picker) |
| [Подтверждение владения](roadmap.html#sovereign_secret_dialog) | 1 | [Подтверждение владения](roadmap.html?single#sovereign_secret_dialog) |
| [Перенос данных](roadmap.html#data_transfer_screen) | 2 | [Перенос данных](roadmap.html?single#data_transfer_screen) · [Объединение архива](roadmap.html?single#data_transfer_screen-2) |
| [Профиль приложения](roadmap.html#profile_screen) | 1 | [Профиль приложения](roadmap.html?single#profile_screen) |
| [Центр подключения](roadmap.html#network_screen) | 9 | [Оверлейная сеть](roadmap.html?single#network_screen) · [Безопасность и сеть](roadmap.html?single#security_center_sheet) · [Проблема соединения](roadmap.html?single#network_reach_banner) · [Лимитное подключение](roadmap.html?single#network_screen-2) · [Нет пути в сеть](roadmap.html?single#network_screen-3) · [Потеря связи с ядром](roadmap.html?single#network_screen-4) · [Имя и ключ сети](roadmap.html?single#rendezvous_settings_tile) · [Фоновая работа узла](roadmap.html?single#background_node_settings) · [Разрешение фоновой работы](roadmap.html?single#background_permission_offer) |
| [Узлы сети](roadmap.html#peers_screen) | 5 | [Подключённые узлы](roadmap.html?single#peers_screen) · [Сведения об узле](roadmap.html?single#peers_screen-2) · [Добавить пир](roadmap.html?single#add_peer_sheet) · [Поделиться узлами](roadmap.html?single#share_peers_sheet) · [Передача ссылки](roadmap.html?single#share_link_sheet) |
| [Маршрутизация](roadmap.html#proxy_routing_screen) | 2 | [Маршрутизация трафика](roadmap.html?single#proxy_routing_screen) · [Цепочка прокси](roadmap.html?single#oproxy_chain_summary) |
| [Мои серверы](roadmap.html#managed_nodes_screen) | 4 | [Мои узлы](roadmap.html?single#managed_nodes_screen) · [Управление сервером](roadmap.html?single#node_management_screen) · [Конфигурация узла](roadmap.html?single#node_config_screen) · [Обновление узлов](roadmap.html?single#node_fleet_update_screen) |
| [Подключение сервера](roadmap.html#node_connect_screen) | 5 | [Подключить сервер](roadmap.html?single#node_connect_screen) · [Установка узла](roadmap.html?single#node_provision_screen) · [Проверка SSH](roadmap.html?single#ssh_check_dialog) · [Приватный ключ](roadmap.html?single#ssh_private_key_field) · [Сохранённый ключ](roadmap.html?single#ssh_public_key_card) |
| [Команда на сервере](roadmap.html#ssh_command_dialog) | 1 | [Команда на сервере](roadmap.html?single#ssh_command_dialog) |
| [Подтверждение сервера SSH](roadmap.html#ssh_host_confirm) | 1 | [Подтверждение сервера](roadmap.html?single#ssh_host_confirm) |
| [Настройки](roadmap.html#settings_screen) | 2 | [Настройки](roadmap.html?single#settings_screen) · [Поиск настроек](roadmap.html?single#settings_search) |
| [Приватность и безопасность](roadmap.html#privacy_settings_screen) | 3 | [Приватность](roadmap.html?single#privacy_settings_screen) · [Выбранные контакты P2P](roadmap.html?single#p2p_selected_screen) · [Быстрая разблокировка](roadmap.html?single#quick_unlock_screen) |
| [Запросы на очистку](roadmap.html#clear_requests_screen) | 1 | [Запросы на очистку](roadmap.html?single#clear_requests_screen) |
| [Чаты и уведомления](roadmap.html#chats_settings_screen) | 1 | [Чаты и уведомления](roadmap.html?single#chats_settings_screen) |
| [Данные и хранилище](roadmap.html#storage_settings_screen) | 3 | [Настройки хранилища](roadmap.html?single#storage_settings_screen) · [Загрузка файлов](roadmap.html?single#file_settings_screen) · [Освобождение места](roadmap.html?single#compaction_offer_dialog) |
| [Изменение защиты](roadmap.html#hardening_sync_notice) | 1 | [Изменение защиты](roadmap.html?single#hardening_sync_notice) |
| [Оформление](roadmap.html#appearance_settings_screen) | 4 | [Оформление](roadmap.html?single#appearance_settings_screen) · [Выбор темы](roadmap.html?single#theme_picker_screen) · [Редактор темы](roadmap.html?single#theme_picker_screen-2) · [Полученная тема](roadmap.html?single#shared_theme_card) |
| [Перевод и распознавание](roadmap.html#translation_models_tile) | 6 | [Языки перевода](roadmap.html?single#translation_models_tile) · [Загрузка модели](roadmap.html?single#translation_github_sheet) · [Распознавание речи](roadmap.html?single#whisper_model_tile) · [Обмен моделями](roadmap.html?single#model_sharing_tile) · [Запрос модели](roadmap.html?single#ask_contacts_for_models_sheet) · [Модель в чате](roadmap.html?single#model_bundle_card) |
| [Происхождение модели](roadmap.html#model_provenance_dialog) | 1 | [Происхождение модели](roadmap.html?single#model_provenance_dialog) |
