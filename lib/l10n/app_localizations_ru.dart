// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Russian (`ru`).
class AppL10nRu extends AppL10n {
  AppL10nRu([String locale = 'ru']) : super(locale);

  @override
  String get loginHint =>
      'Создать первую личность или восстановить существующую';

  @override
  String get linkAutoHint => 'Узлы поиска увидят сетевой адрес устройства.';

  @override
  String get linkManualHint =>
      'Для подключения через интернет добавьте свой узел на следующем экране.';

  @override
  String get linkSetupTitle => 'Настройка устройства';

  @override
  String get loginPattern => 'Рисунок';

  @override
  String get loginBio => 'Биометрия';

  @override
  String get loginClear => 'Очистить';

  @override
  String get loginShow => 'Показать пароль';

  @override
  String get loginHide => 'Скрыть пароль';

  @override
  String get loginSetup => 'Создать или восстановить';

  @override
  String get loginSlow => 'Запуск занимает больше времени, чем обычно…';

  @override
  String get loginAuto => 'Автопоиск сети';

  @override
  String get loginOwn => 'Только свои узлы';

  @override
  String loginStage(int step) {
    return 'Этап $step из 3';
  }

  @override
  String get appName => 'xVeil';

  @override
  String get actionContinue => 'Продолжить';

  @override
  String get actionBack => 'Назад';

  @override
  String get actionCancel => 'Отмена';

  @override
  String get actionDone => 'Готово';

  @override
  String get actionCopy => 'Копировать';

  @override
  String get actionRemove => 'Удалить';

  @override
  String get preparingTitle => 'Настраиваем ваш узел';

  @override
  String get preparingBody =>
      'Создаём идентичность на этом устройстве. Это может занять некоторое время — пожалуйста, подождите.';

  @override
  String get preparingFirstRunTitle => 'Создаём личность';

  @override
  String get preparingFirstRunBody =>
      'Разовая настройка — proof-of-work, чтобы личность нельзя было подделать. На компьютере это секунды, на телефоне — от нескольких минут. Выполняется только при первом запуске; дальнейшие переключения мгновенны.';

  @override
  String get preparingUnlockTitle => 'Открываем хранилище';

  @override
  String get preparingUnlockBody =>
      'Выводим ключ и расшифровываем на этом устройстве — намеренно медленно, чтобы противостоять подбору. Подождите немного.';

  @override
  String get onboardWelcomeTitle => 'Добро пожаловать в xVeil';

  @override
  String get onboardWelcomeBody =>
      'Децентрализованный мессенджер, устойчивый к цензуре. Без номера телефона. Без центрального сервера. Ваша личность и переписка остаются только у вас.';

  @override
  String get onboardCreateIdentity => 'Создать новую личность';

  @override
  String get onboardCreateIdentitySub =>
      'Сгенерировать новый суверенный ключ на этом устройстве';

  @override
  String get onboardNoRecoveryPhrase =>
      'Это устройство не смогло выдать фразу восстановления, поэтому личность не создана. Без неё личность нельзя было бы восстановить — попробуйте ещё раз или восстановите существующую.';

  @override
  String get onboardRestoreIdentity => 'Восстановить личность';

  @override
  String get onboardRestoreIdentitySub =>
      'По сертификату восстановления, который вы для неё сохранили';

  @override
  String get onboardRestoreBody =>
      'Выберите файл сертификата или вставьте его текст.';

  @override
  String get onboardLinkDevice =>
      'Привязать к устройству, которым вы уже пользуетесь';

  @override
  String get onboardLinkDeviceSub =>
      'Фраза восстановления не нужна — подтвердите это устройство с того, что уже есть';

  @override
  String get onboardLinkDeviceBody =>
      'Это устройство получит собственную временную личность, чтобы выйти в сеть. Как только вы подтвердите его со старого устройства, оно войдёт в вашу личность, а временная перестанет что-либо значить. Фразу восстановления оставьте там, где она лежит — здесь её не спросят.';

  @override
  String get onboardSetupFailed =>
      'Не удалось создать зашифрованный контейнер. Проверьте, есть ли на устройстве свободное место, и попробуйте ещё раз.';

  @override
  String get sshConfirmHostTitle => 'Это тот самый сервер?';

  @override
  String sshConfirmHostBody(Object host) {
    return 'Это первое подключение к $host, поэтому сверить его личность пока не с чем. Сравните отпечаток ниже с тем, что показывает сам сервер — на сервере, а не по этому соединению. Если они разные, между вами кто-то есть.';
  }

  @override
  String get sshConfirmHostHint =>
      'Выполните на сервере: ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub';

  @override
  String get sshConfirmHostAccept => 'Совпадает, продолжить';

  @override
  String get sshHostNotConfirmed =>
      'Подключение отменено: личность сервера не подтверждена.';

  @override
  String get storageUnavailableTitle => 'Защищённое хранилище недоступно';

  @override
  String get storageUnavailableBody =>
      'xVeil не смог загрузить компонент, который шифрует всё, что хранит. Без него приложение не запустится: иначе пароль ничего не защищал бы, а данные исчезали бы при закрытии.';

  @override
  String get storageUnavailableAction =>
      'Сборка повреждена или неполна. Установите xVeil заново со страницы релизов. То, что уже сохранено на этом устройстве, не тронуто.';

  @override
  String get startupFailedTitle => 'xVeil не смог запуститься';

  @override
  String get startupFailedAction =>
      'Закройте xVeil и откройте снова. Если сбой повторится, приложите диагностический отчёт к обращению.';

  @override
  String get startupPreferencesBusy =>
      'Файл настроек занят. Подождите немного и попробуйте снова.';

  @override
  String get startupPreferencesFormatFailed =>
      'Настройки профиля повреждены или хранятся в неподдерживаемом формате. Исходный файл сохранён.';

  @override
  String get startupPreferencesUnsafeAncestor =>
      'xVeil не смог открыть настройки профиля. Одна из папок на пути к настройкам не прошла проверку безопасности.';

  @override
  String get startupPreferencesAncestorNotDirectory =>
      'xVeil не смог открыть настройки профиля. Один из элементов пути к настройкам оказался не папкой.';

  @override
  String get startupPreferencesAncestorOwner =>
      'xVeil не смог открыть настройки профиля. Владелец одной из папок на пути к настройкам не входит в список доверенных учётных записей.';

  @override
  String get startupPreferencesAncestorPermissions =>
      'xVeil не смог открыть настройки профиля. В правах одной из папок есть разрешение на изменение для другой учётной записи или группы.';

  @override
  String startupPreferencesAncestorDepth(int depth) {
    return 'Проверка остановилась на уровне $depth, где 0 — папка, с которой началась проверка.';
  }

  @override
  String get startupAclWarningTitle => 'Проверьте права доступа';

  @override
  String get startupAclWarningRisk =>
      'У других учётных записей есть права на указанные ниже папки. Право записи или удаления может позволить им изменить или подменить данные. Доступ к каждому файлу также зависит от его собственных прав.';

  @override
  String get startupAclFileWarningRisk =>
      'Другие учётные записи могут получить доступ к этому файлу в пределах указанных ниже прав.';

  @override
  String startupAclGrant(String account, String rights) {
    return '$account — $rights';
  }

  @override
  String startupAclOwner(String account) {
    return 'Владелец $account может менять права доступа';
  }

  @override
  String get startupAclEveryone => 'Остальные пользователи';

  @override
  String get startupAclDetails => 'Дополнительный список прав доступа';

  @override
  String get startupAclRead => 'чтение или просмотр';

  @override
  String get startupAclWrite => 'изменение';

  @override
  String get startupAclExecute => 'выполнение или проход по папке';

  @override
  String get startupAclDelete => 'удаление или переименование';

  @override
  String get startupAclDeleteChildren => 'удаление содержимого';

  @override
  String get startupAclChangePermissions => 'изменение прав';

  @override
  String get startupAclChangeOwner => 'смена владельца';

  @override
  String get startupAclFullControl => 'полный доступ';

  @override
  String get startupAclOther => 'прочие права';

  @override
  String get startupRuntimeDirectoryFailed =>
      'xVeil нужна защищённая папка для файлов управления подключением. Можно открыть локальные данные без сети, выбрать папку на локальном диске или обратиться к администратору.';

  @override
  String get startupRuntimeConsentTitle =>
      'Проверьте доступ к служебным файлам сети';

  @override
  String get startupRuntimeConsentRisk =>
      'Другие учётные записи могут изменять папки из списка. Они могут подменить служебные файлы или нарушить управление подключением. xVeil может запустить узел, если вы примете этот риск.';

  @override
  String get startupRuntimeConsentScope =>
      'Выбор относится к этой папке и указанным правам. xVeil может оставить временные файлы, если их нельзя безопасно удалить.';

  @override
  String get startupRuntimeConsentOnce =>
      'Запустить узел и разрешить до перезапуска';

  @override
  String get startupRuntimeConsentRemember =>
      'Запустить узел и запомнить выбор';

  @override
  String get startupAcceptedAccessTitle => 'Принятые предупреждения о доступе';

  @override
  String get startupRuntimeChecking =>
      'Проверяем доступ к папкам для служебных файлов…';

  @override
  String get startupRuntimeStillBlocked =>
      'Проверка завершена. Для подключения к сети по-прежнему нужна защищённая папка.';

  @override
  String get startupRuntimeOpenOffline => 'Открыть без сети';

  @override
  String get startupRuntimeChooseFolder => 'Выбрать другую папку';

  @override
  String get startupRuntimePickerFailed =>
      'Не удалось открыть окно выбора папки. Попробуйте ещё раз.';

  @override
  String get startupRuntimeInvalidPath =>
      'Этот путь не ведёт к поддерживаемой папке на локальном диске.';

  @override
  String get startupRuntimeUnsafeAncestor =>
      'Владелец или права доступа позволяют другой учётной записи изменить эту папку или её содержимое.';

  @override
  String get startupRuntimeInsufficientPrivacy =>
      'Нужна папка с закрытым доступом, принадлежащая вашей учётной записи.';

  @override
  String get startupRuntimeNameExhausted =>
      'Все имена временных папок здесь заняты. Выберите другую папку или повторите попытку позже.';

  @override
  String get startupRuntimeCannotWrite =>
      'Не удалось создать служебную папку или записать в неё данные. Проверьте права записи и свободное место на диске.';

  @override
  String get startupRuntimeCannotVerify =>
      'Windows не предоставила сведения, необходимые для проверки прав на папку.';

  @override
  String get preferencesStagingAccessRefused =>
      'xVeil не смог подтвердить закрытый доступ к временному файлу или файлу блокировки. Проверьте наследуемые права папки и повторите сохранение.';

  @override
  String get preferencesAccessPolicyNotPreserved =>
      'xVeil не смог сохранить настройки с текущим владельцем или правами файла. Проверьте права в свойствах файла или обратитесь к администратору.';

  @override
  String get profileAclContinueOnce => 'Продолжить один раз';

  @override
  String get profileAclRememberChoice => 'Продолжить и запомнить выбор';

  @override
  String get profileAclResetTitle => 'Сбросить сохранённые решения о правах';

  @override
  String get profileAclResetHint =>
      'Для всех профилей xVeil в этой системной учётной записи.';

  @override
  String get profileAclResetConfirm =>
      'Удалить сохранённые решения для всех профилей этой учётной записи? После перезапуска xVeil снова проверит права.';

  @override
  String get profileAclResetDone =>
      'Сохранённые решения удалены. Перезапустите xVeil, чтобы заново проверить права.';

  @override
  String get profileAclResetFailed =>
      'xVeil не смог удалить все сохранённые решения. Проверьте доступ к защищённому хранилищу своей учётной записи.';

  @override
  String get startupAclCorrectionHint =>
      'Проверьте права в свойствах файлов или папок либо обратитесь к администратору. Выбор относится к каждому объекту из списка и его текущим правам.';

  @override
  String get startupAclInvalidPath =>
      'Путь к профилю недопустим или находится вне локального диска. Проверьте, где указан профиль.';

  @override
  String get startupAclAccessDenied =>
      'Операционная система запретила доступ к части пути к профилю. Проверьте права своей учётной записи или обратитесь к администратору.';

  @override
  String get startupAclLinkedPath =>
      'На пути к профилю обнаружена ссылка или точка перенаправления Windows. Проверьте расположение профиля.';

  @override
  String get startupAclExpectedFolder =>
      'На месте ожидаемой папки профиля находится другой объект. Проверьте расположение профиля.';

  @override
  String get startupAclExpectedFile =>
      'На месте файла настроек обнаружена папка. Проверьте расположение профиля.';

  @override
  String get startupAclInsufficientPrivacy =>
      'xVeil не смог подтвердить владельца или нужные права профиля. Проверьте их в настройках системы или обратитесь к администратору.';

  @override
  String get startupAclPathChanged =>
      'Файл или папка изменились во время открытия. Закройте другие программы, работающие с профилем, и откройте xVeil снова.';

  @override
  String get startupAclFilesystemUnavailable =>
      'xVeil не смог открыть или прочитать часть пути к профилю. Проверьте доступность диска и права своей учётной записи.';

  @override
  String get startupAclLockInvalid =>
      'Служебный файл блокировки профиля недопустим. Закройте другие экземпляры xVeil. Если сбой повторится, скопируйте отчёт для администратора.';

  @override
  String get startupAclStorageRoleUnavailable =>
      'xVeil не смог открыть служебные данные хранилища профиля. Проверьте доступность диска и скопируйте отчёт, если сбой повторится.';

  @override
  String get startupProfileChoiceUnreadable =>
      'xVeil не смог прочитать сохранённый выбор профиля. Проверьте доступность диска и права своей учётной записи, затем откройте xVeil снова.';

  @override
  String get startupProfileChoiceInvalid =>
      'В сохранённом выборе профиля указано недопустимое имя. Выберите существующий профиль при запуске или обратитесь к администратору.';

  @override
  String get startupAclApprovalFailed =>
      'Не удалось сохранить выбор. Можно попробовать снова или закрыть xVeil.';

  @override
  String get startupAclClose => 'Не запускать';

  @override
  String get startupAclContinueOnce => 'Запустить и разрешить до перезапуска';

  @override
  String get startupAclRemember => 'Запустить и запомнить выбор';

  @override
  String get startupAclRecheck => 'Проверить права снова';

  @override
  String get startupRetry => 'Повторить';

  @override
  String get storageTitle => 'Как хранить ваши данные?';

  @override
  String get storageHiddenTitle => 'Скрытое пространство';

  @override
  String get storageHiddenBody =>
      'Переписка и ключи хранятся в зашифрованном контейнере с правдоподобным отрицанием. Противник, изъявший устройство, не сможет доказать, что данные вообще существуют.';

  @override
  String get storagePlainTitle => 'Открытое хранение';

  @override
  String get storagePlainBody =>
      'Быстрее настроить, но факт существования ваших данных виден любому, кто осмотрит устройство.';

  @override
  String get storagePlainWarning =>
      'Не рекомендуется пользователям с высоким риском. Выбирайте только если отрицаемость для вас не важна.';

  @override
  String get lockPasswordHint => 'Введите пароль';

  @override
  String get lockUnlock => 'Разблокировать';

  @override
  String get lockWrong => 'Неверный пароль';

  @override
  String get lockStorageBusy =>
      'Хранилище занято. Попробуйте ещё раз. Если это повторится, полностью закройте xVeil и откройте снова.';

  @override
  String get lockStorageOpenFailed =>
      'Не удалось открыть хранилище. Попробуйте ещё раз. Если ошибка повторится, сохраните диагностический отчёт.';

  @override
  String get lockTeardownIncomplete =>
      'Блокировка завершилась не полностью: узел или VPN-туннель могут работать, пока приложение не закрыто целиком. Закройте и откройте приложение заново.';

  @override
  String get lockNotificationClearIncomplete =>
      'Некоторые системные уведомления xVeil могли остаться на экране. Их можно закрыть вручную.';

  @override
  String get lockWipe => 'Удалить все данные';

  @override
  String get lockWipeBody =>
      'Это безвозвратно удалит контейнер и ВСЕ личности внутри него — включая скрытые и ложные. Действие необратимо: без контейнера данные восстановить невозможно даже с верным паролем.';

  @override
  String get profileWipeBody =>
      'Безвозвратно удалит все личности в этом профиле: скрытые, зашифрованные и незашифрованные. Их данные, настройки, быстрый вход и загруженные модели тоже удалятся. Другие профили и внешние папки сохранятся.';

  @override
  String get lockWipeTypePrompt =>
      'Чтобы подтвердить безвозвратное удаление, введите точно эту фразу:';

  @override
  String get lockWipePhrase => 'я понимаю последствия';

  @override
  String get lockWipeConfirm => 'Удалить навсегда';

  @override
  String get lockWipeLeftTitle => 'Часть данных осталась на устройстве';

  @override
  String get lockWipeLeftContainer =>
      'Контейнер удалить не удалось — он всё ещё на этом устройстве.';

  @override
  String get lockWipeLeftFiles =>
      'Крупные файлы, которые хранились рядом с контейнером, удалить не удалось — они всё ещё на этом устройстве.';

  @override
  String get lockWipeLeftBoth =>
      'Ни контейнер, ни крупные файлы рядом с ним удалить не удалось — они всё ещё на этом устройстве.';

  @override
  String get lockWipeLeftSpeechModel =>
      'Загруженную модель распознавания речи удалить не удалось — она всё ещё на этом устройстве.';

  @override
  String get lockWipeLeftRewrite =>
      'Не удалось удалить временные копии хранилища.';

  @override
  String get lockWipeLeftRewriteUnknown =>
      'Не удалось проверить, остались ли временные копии хранилища.';

  @override
  String get lockWipeLeftSpeechModelUnknown =>
      'Модель распознавания речи проверить не удалось — устройство не ответило, где она хранится.';

  @override
  String get lockWipeLeftTranslationsUnknown =>
      'Модели перевода проверить не удалось — устройство не ответило, где они хранятся.';

  @override
  String get lockWipeLeftNetwork =>
      'Сетевая часть не подтвердила остановку — туннель или узел могут работать, пока приложение не закрыто.';

  @override
  String get lockWipeLeftTranslations =>
      'Загруженные языки перевода удалить не удалось — их названия всё ещё на этом устройстве.';

  @override
  String get lockWipeLeftRest =>
      'Всё остальное уничтожено. Повторите попытку — если снова не выйдет, значит, файл удерживает что-то ещё на этом компьютере: например, программа резервного копирования или диск только для чтения.';

  @override
  String get lockWipeMissingPlan =>
      'xVeil не нашёл план удаления и не может продолжить эту попытку. Часть данных может оставаться на устройстве. Полностью закройте xVeil и откройте снова. Если профиль доступен, проверьте его и заново подтвердите удаление.';

  @override
  String get lockWipeStopped =>
      'Удаление прервалось на середине, поэтому часть данных может оставаться на этом устройстве. Повторите попытку.';

  @override
  String get lockWipeRetry => 'Повторить';

  @override
  String get navChats => 'Чаты';

  @override
  String get navCommunities => 'Сообщества';

  @override
  String get navFeed => 'Лента';

  @override
  String get navNetwork => 'Сеть';

  @override
  String get navHelp => 'Справка';

  @override
  String get helpIntro =>
      'Короткие ответы на вопросы, которые вызывает это приложение. Никаких технических знаний не нужно.';

  @override
  String get helpWhatTitle => 'Что это такое?';

  @override
  String get helpWhatBody =>
      'Мессенджер, за которым не стоит компания. Нет сервера, который хранил бы ваши сообщения, нет учётной записи, и никто не спросил ни номера телефона, ни почты — потому что их некуда отправлять.\n\nВаши сообщения идут напрямую тому, кому вы пишете, или их передают дальше чужие копии этого же приложения, пока сообщение не дойдёт. Они запираются на вашем устройстве и открываются на устройстве собеседника, и никто по пути прочитать их не может.\n\nОтсюда одно следствие, о котором лучше знать сразу: раз никто ничего для вас не хранит, то и вернуть вам ничего не сможет. Существует то, что лежит на ваших устройствах.';

  @override
  String get helpIdentityTitle => 'Кто я здесь?';

  @override
  String get helpIdentityBody =>
      'При первом запуске приложение создало вам личность — длинную строку символов, это ваш адрес в сети. Себе вы можете дать имя; другие видят то имя, которое дали вам они.\n\nЕщё вы выбрали пароль. Он открывает не учётную запись где-то, а хранилище на ЭТОМ устройстве. Сбросить его никто не может, потому что ни у кого его нет.\n\nЕсли вам предлагали фразу для восстановления — запишите её на бумаге и держите в надёжном месте. Это единственный способ снова стать тем же человеком на новом устройстве.';

  @override
  String get helpContactsTitle => 'Как добавить человека?';

  @override
  String get helpContactsBody =>
      'Меню → Добавить контакт. Вы получите ссылку (и QR-код). Передайте её как угодно — другим мессенджером, фотографией экрана, запиской на бумаге.\n\nКогда человек её откроет, он сможет вам написать. Вы увидите запрос и решите, принимать ли.\n\nСсылка — это приглашение, а не номер телефона: новую можно сделать в любой момент, а старая, которой не воспользовались, ничем не вредит.';

  @override
  String get helpOfflineTitle => 'Написано «офлайн», или ничего не доходит';

  @override
  String get helpOfflineBody =>
      'Приложению нужен хотя бы один чужой узел, чтобы дотянуться до остальной сети. Если ни одного не нашлось, сверху появляется серая полоска, а ваши сообщения ждут — они не потеряны и уйдут, как только появится путь.\n\nОбычные причины:\n\n• Вы в сети, которая многое блокирует, — Wi-Fi в гостинице или на работе. Мобильный интернет обычно работает.\n• Телефон усыпил приложение. Откройте его и подождите немного.\n• Вы отключили общие входные узлы и не добавили своих. Тогда полоска красная и говорит именно об этом, а включить обратно можно в разделе «Сеть».\n\nСобеседник тоже должен быть достижим — хотя бы иногда. Сообщение человеку с выключенным телефоном дождётся его.';

  @override
  String get helpCallsTitle => 'Звонки';

  @override
  String get helpCallsBody =>
      'Голос и видео, в том же окне, что и переписка. Оба собеседника должны быть в сети одновременно — между вами нет никого, кто подержал бы звонок на потом.\n\nЗвонок, на который не ответили, оставляет строку в переписке, так что видно: вам звонили.\n\nЕсли звонок не соединяется, причина почти всегда та же, что и у недоходящих сообщений: сейчас нет пути до собеседника.';

  @override
  String get helpFilesTitle => 'Файлы и общие папки';

  @override
  String get helpFilesBody =>
      'Файл можно отправить в переписке, как сообщение. Большие идут по частям и продолжаются с того места, где прервались, — потеря связи не означает потерю файла.\n\nОбщая папка — это папка на ВАШЕМ устройстве, которую вы разрешили читать определённым людям. Никакого облака за ней нет: пока ваше устройство выключено, забрать из неё ничего нельзя.\n\nСсылку на папку можно отозвать. После этого она перестаёт работать даже у того, кто её сохранил.';

  @override
  String get helpIdentitiesTitle => 'Несколько личностей, несколько устройств';

  @override
  String get helpIdentitiesBody =>
      'В приложении может быть больше одной личности — отдельные имена, отдельные контакты, отдельное хранилище. Друг о друге они не знают, и со стороны нельзя понять, что они принадлежат одному человеку.\n\nК одной личности можно привязать и второе устройство: например, телефон и компьютер. Они передают сообщения друг другу, чтобы оба были в курсе.\n\nПереключение личности меняет всё сразу — переписки, файлы, настройки. Если не уверены, от кого пишете, посмотрите на имя вверху экрана.';

  @override
  String get helpPrivacyTitle =>
      'Что на самом деле делают настройки приватности';

  @override
  String get helpPrivacyBody =>
      'Анонимная маршрутизация ведёт ваш трафик через несколько чужих узлов, так что ни собеседник, ни наблюдатель не узнают ваш адрес. Это медленнее. Когда она включена, сверху видна полоска.\n\nПрямое соединение (P2P) — обратный размен: быстро, но собеседник узнаёт ваш адрес. Настраивается для каждого контакта и каждой личности.\n\nИсчезающие сообщения убирают сообщение у обеих сторон через заданное время. Это удобство, а не гарантия: тот, кто захочет сохранить написанное, всегда может сфотографировать экран.';

  @override
  String get helpLossTitle => 'Если потеряли устройство или забыли пароль';

  @override
  String get helpLossBody =>
      'Восстановления нет. Ни у нас, ни у кого-либо ещё — пароль нигде не хранится, и нет учётной записи, которую можно было бы сбросить.\n\nЗащищает подготовка: запишите фразу восстановления на бумаге и привяжите второе устройство, пока это возможно. На втором устройстве та же личность, поэтому потеря одного — неудобство, а не конец.\n\nЭто цена того самого, ради чего приложение и нужно: если бы мы могли вернуть ваши сообщения вам, мы могли бы отдать их и кому-то другому.';

  @override
  String get helpStuckTitle => 'Что-то не работает';

  @override
  String get helpStuckBody =>
      'Начните с раздела «Сеть». Там словами написано, запущен ли узел, со сколькими другими узлами вы соединены и что именно не так, если что-то не так.\n\nЕсли узлов ноль — посмотрите на полоску вверху экрана: она говорит, никого не нашлось или путь в сеть отключён.\n\nЕсли сообщение не уходит — оно ждёт, а не потерялось. Уйдёт, как только появится путь.';

  @override
  String get helpGoNetwork => 'Запущен ли узел и с кем вы соединены';

  @override
  String get helpGoSettings => 'Пароли, приватность, уведомления и внешний вид';

  @override
  String get navSettings => 'Настройки';

  @override
  String get navCalls => 'Звонки';

  @override
  String get callLogEmpty => 'Пока нет звонков';

  @override
  String get callLogLoadFailed => 'Не удалось загрузить историю звонков';

  @override
  String get callLogEmptyHint =>
      'Здесь появятся звонки, сделанные и принятые на любом из ваших устройств';

  @override
  String get callOutcomeMissed => 'Пропущенный';

  @override
  String get callKindVoice => 'Голосовой звонок';

  @override
  String get callKindVideo => 'Видеозвонок';

  @override
  String get callOutcomeCompleted => 'Звонок,';

  @override
  String get callOutcomeAnsweredElsewhere => 'Принят на другом устройстве';

  @override
  String get callOutcomeDeclined => 'Отклонён';

  @override
  String get callOutcomeCancelled => 'Отменён';

  @override
  String get callOutcomeBusy => 'Занято';

  @override
  String get callOutcomeFailed => 'Не удался';

  @override
  String get spaceCreateTitle => 'Новое сообщество';

  @override
  String get spaceCreateAction => 'Создать';

  @override
  String get spaceNameHint => 'Название сообщества';

  @override
  String get spaceDescriptionLabel => 'Описание';

  @override
  String get spaceDescriptionHint => 'Для чего создано это сообщество';

  @override
  String get spaceDescriptionEditTitle => 'Изменить описание';

  @override
  String get spaceProfileMediaTitle => 'Изображения сообщества';

  @override
  String get spaceProfileMediaEmpty => 'Аватар и обложка не заданы';

  @override
  String get spaceProfileMediaSet => 'Аватар и обложка доступны участникам';

  @override
  String get spaceAvatarChange => 'Изменить аватар';

  @override
  String get spaceCoverChange => 'Изменить обложку';

  @override
  String get spaceProfileMediaClear => 'Убрать изображения';

  @override
  String get spaceDescriptionSave => 'Сохранить описание';

  @override
  String get spaceVisibilityLabel => 'Видимость';

  @override
  String get spaceVisibilityPublic => 'Публичное';

  @override
  String get spaceVisibilityPrivate => 'Приватное';

  @override
  String get spaceVisibilitySecret => 'Секретное';

  @override
  String get spaceVisibilityPublicHint =>
      'Публикациями можно делиться публично.';

  @override
  String get spaceSearchListing => 'Показывать в публичном поиске';

  @override
  String get spaceSearchConsent =>
      'Другие узлы смогут распространять профиль, публичную ленту и ссылку для вступления без одобрения. После создания этот выбор изменить нельзя.';

  @override
  String get spaceActionAppointed => 'Назначил преемника';

  @override
  String get spaceActionRevoked => 'Отозвал назначение преемника';

  @override
  String get spaceActionApproved => 'Подтвердил передачу преемнику';

  @override
  String get spaceContinuity => 'Преемственность сообщества';

  @override
  String get spaceSuccessionHint =>
      'Оба доверенных участника должны подтвердить передачу, затем преемник принимает права. Это возможно и при активном владельце. В публичном поиске доказательство передачи содержит ID подписантов и ссылки на записи журнала управления.';

  @override
  String get spaceSuccessor => 'Преемник';

  @override
  String get spaceWitness => 'Доверенный участник';

  @override
  String get spaceAppoint => 'Назначить преемника';

  @override
  String get spaceCancelPlan => 'Отозвать назначение';

  @override
  String get spaceApprovePlan => 'Подтвердить передачу';

  @override
  String get spaceClaimPlan => 'Принять управление';

  @override
  String get spaceFork => 'Создать продолжение';

  @override
  String get spaceForkHint =>
      'Будет создано отдельное закрытое сообщество со ссылкой на оригинал. Участники, сообщения и файлы останутся в исходном сообществе.';

  @override
  String get spaceOrigin => 'Исходное сообщество';

  @override
  String get spacePlanMissing =>
      'Преемник не назначен. Для назначения владельцу нужны ещё три участника.';

  @override
  String get spaceChannelList => 'Показать канал в поиске';

  @override
  String get spaceChannelUnlist => 'Убрать канал из поиска';

  @override
  String get spaceChannelListHint =>
      'Любой сможет найти сообщество по названию канала. Подписчики и участники смогут раздавать до 8 подписанных названий. Сообщения канала доступны только участникам.';

  @override
  String get spaceChannelUnlistHint =>
      'Это устройство опубликует отзыв. Другие узлы могут раздавать прежнее объявление до семи дней.';

  @override
  String get spaceChannelListingFailed =>
      'Канал создан. Не удалось сохранить настройку поиска. Проверьте название и лимит в 8 каналов.';

  @override
  String get spaceChannelListed =>
      'Название появится в поиске после распространения объявления.';

  @override
  String get spaceChannelUnlisted => 'Публикация названия остановлена.';

  @override
  String spaceChannelMatches(String names) {
    return 'Каналы в сообществе — $names. Для чтения вступите в сообщество.';
  }

  @override
  String get spaceSingleSource =>
      'Один источник. Если он не в сети, лента может быть недоступна.';

  @override
  String get spaceSearchEnabled =>
      'Поиск включён. Для публикации названий каналов откройте меню нужного канала.';

  @override
  String get spaceSearchDisabled =>
      'Поиск выключен при создании. Поделитесь ссылкой или приглашением.';

  @override
  String get spaceVisibilityPrivateHint =>
      'Вступление — по приглашению, содержимое шифруется для текущих участников.';

  @override
  String get spaceVisibilitySecretHint =>
      'В приглашениях скрывается название; содержимое зашифровано, а сообщество никогда не появляется в поиске.';

  @override
  String get spaceEmpty => 'Пока нет сообществ';

  @override
  String get spaceOperationFailed =>
      'Не удалось изменить сообщество. Проверьте сеть и повторите попытку.';

  @override
  String get spaceChannelsEmpty => 'В сообществе пока нет каналов';

  @override
  String get spaceChannelCreateTitle => 'Новый канал';

  @override
  String get spaceChannelNameHint => 'Название канала';

  @override
  String get spaceChannelDescriptionHint => 'Описание (необязательно)';

  @override
  String get spaceChannelKind => 'Тип канала';

  @override
  String get spaceChannelText => 'Текстовый канал';

  @override
  String get spaceChannelVoice => 'Голосовой канал';

  @override
  String get spaceChannelCategory => 'Категория';

  @override
  String get spaceChannelCategoryLabel => 'Разместить в категории';

  @override
  String get spaceChannelNoCategory => 'Корень сообщества';

  @override
  String get spaceChannelAccess => 'Доступ';

  @override
  String get spaceChannelAccessSpace => 'Все участники сообщества';

  @override
  String get spaceChannelAccessRestricted =>
      'Закрытый · сначала только администраторы';

  @override
  String get spaceChannelAccessSecret =>
      'Секретный · сначала только администраторы; ПОКА НЕ СКРЫТ — защита как у закрытого';

  @override
  String get spaceChannelHistory => 'История для новых участников';

  @override
  String get spaceChannelHistoryFromJoin => 'Только с момента вступления';

  @override
  String get spaceChannelHistoryFull => 'Вся история канала';

  @override
  String get spaceChannelHistorySinceNow => 'Сообщения с текущего момента';

  @override
  String get spaceChannelManage => 'Управление каналом';

  @override
  String get spaceChannelEdit => 'Изменить канал';

  @override
  String get spaceChannelSave => 'Сохранить канал';

  @override
  String get spaceChannelArchive => 'Архивировать канал';

  @override
  String get spaceChannelRestore => 'Восстановить канал';

  @override
  String get spaceChannelMakeDefault => 'Сделать каналом по умолчанию';

  @override
  String get spaceChannelArchived => 'В архиве';

  @override
  String get spaceChannelArchiveCategoryBlocked =>
      'Сначала перенесите или архивируйте активные каналы этой категории.';

  @override
  String get spaceVoiceStartFailed =>
      'Не удалось начать голосовую сессию или присоединиться к ней.';

  @override
  String get spacePostsTitle => 'Публикации';

  @override
  String get spacePostsEmpty => 'Публикаций пока нет';

  @override
  String get spacePostCreateTitle => 'Новая публикация';

  @override
  String get spacePostTitleHint => 'Заголовок (необязательно)';

  @override
  String get spacePostBodyHint => 'Поделитесь новостью с сообществом…';

  @override
  String get spacePostBlocks => 'Блоки';

  @override
  String get spacePostBlockParagraph => 'Абзац';

  @override
  String get spacePostBlockHeading1 => 'Крупный заголовок';

  @override
  String get spacePostBlockHeading2 => 'Средний заголовок';

  @override
  String get spacePostBlockHeading3 => 'Малый заголовок';

  @override
  String get spacePostBlockBulletList => 'Маркированный список';

  @override
  String get spacePostBlockOrderedList => 'Нумерованный список';

  @override
  String get spacePostBlockCode => 'Блок кода';

  @override
  String get spacePostBlockDivider => 'Разделитель';

  @override
  String get spacePostPreview => 'Предпросмотр публикации';

  @override
  String get spacePostContinueEditing => 'Продолжить редактирование';

  @override
  String get spacePostPublish => 'Опубликовать';

  @override
  String get spacePostDraftHint =>
      'Черновик зашифрован и сохранён на этом устройстве. До публикации он никуда не отправляется.';

  @override
  String get spacePostDraftWriteFailed =>
      'Не удалось сохранить черновик на этом устройстве. Попробуйте ещё раз.';

  @override
  String get spacePostSubmitFailed =>
      'Не удалось сохранить публикацию. Можно повторить попытку прямо в редакторе.';

  @override
  String get spacePostDraftCleanupFailed =>
      'Публикация сохранена. Не удалось удалить её локальный черновик.';

  @override
  String get spacePostSchedule => 'Запланировать';

  @override
  String get spacePostScheduleClear => 'Опубликовать сразу';

  @override
  String get spacePostScheduleFuture => 'Выберите время в будущем.';

  @override
  String get spacePostScheduleDeviceHint =>
      'Зашифровано на этом устройстве и не отправляется до публикации. Если в выбранное время xVeil закрыт или заблокирован, публикация выйдет после следующей разблокировки.';

  @override
  String get spacePostScheduledSuccess => 'Публикация запланирована';

  @override
  String get spacePostScheduledPublications => 'Запланированные публикации';

  @override
  String get spacePostScheduledFailed =>
      'Не опубликовано. Проверьте и повторите либо отмените.';

  @override
  String get spacePostScheduledReadFailed =>
      'Не удалось загрузить отложенные публикации.';

  @override
  String get spacePostPublishNow => 'Опубликовать сейчас';

  @override
  String get spacePostPublishedNow => 'Публикация опубликована';

  @override
  String get spacePostCancelSchedule => 'Отменить публикацию';

  @override
  String get spacePostCancelScheduleTitle =>
      'Отменить запланированную публикацию?';

  @override
  String get spacePostCancelScheduleBody =>
      'Зашифрованная локальная копия этой публикации будет удалена.';

  @override
  String get spacePostScheduleCancelled =>
      'Запланированная публикация отменена';

  @override
  String get spacePostMediaAttach => 'Добавить медиа или файл';

  @override
  String get spacePostMediaRejected => 'Некоторые файлы не удалось прикрепить';

  @override
  String get spacePostRecordVoice => 'Записать голосовое сообщение';

  @override
  String get spacePostRecordShortVideo => 'Записать короткое видео';

  @override
  String get spacePostUseRecording => 'Добавить запись';

  @override
  String get spacePostEdit => 'Редактировать публикацию';

  @override
  String get spacePostEdited => 'Изменено';

  @override
  String get spacePostPin => 'Закрепить';

  @override
  String get spacePostUnpin => 'Открепить';

  @override
  String get spacePostPinned => 'Закреплено';

  @override
  String get spacePostCommentsTitle => 'Комментарии';

  @override
  String get spacePostCommentsOpen => 'Открыть комментарии';

  @override
  String get spacePostCommentsEmpty => 'Комментариев пока нет';

  @override
  String get spacePostCommentsEmptyHint =>
      'Начните обсуждение этой публикации.';

  @override
  String spacePostCommentsCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count комментария',
      many: '$count комментариев',
      few: '$count комментария',
      one: '$count комментарий',
      zero: 'Нет комментариев',
    );
    return '$_temp0';
  }

  @override
  String get spacePostCommentHint => 'Напишите комментарий…';

  @override
  String get spacePostCommentSend => 'Отправить комментарий';

  @override
  String get spacePostCommentReply => 'Ответить';

  @override
  String get spacePostCommentEdit => 'Изменить';

  @override
  String get spacePostCommentEditing => 'Редактирование комментария';

  @override
  String get spacePostCommentCancelEdit => 'Отменить редактирование';

  @override
  String get spacePostCommentSaveEdit => 'Сохранить изменения';

  @override
  String get spacePostCommentEdited => 'изменено';

  @override
  String get spacePostCommentEditFailed =>
      'Не удалось сохранить изменения комментария';

  @override
  String get spacePostCommentDelete => 'Удалить';

  @override
  String get spacePostCommentDeleteTitle => 'Удалить комментарий?';

  @override
  String get spacePostCommentDeleteBody =>
      'Комментарий исчезнет у участников и, если он был публичным, из публичной ленты. Это действие нельзя отменить.';

  @override
  String get spaceModerationDeleteComment => 'Скрыть комментарий';

  @override
  String get spacePostCommentBlockAuthor => 'Заблокировать автора';

  @override
  String get spacePostCommentBlockAuthorTitle => 'Заблокировать этого автора?';

  @override
  String get spacePostCommentBlockAuthorBody =>
      'Его публикации, комментарии, упоминания и личные сообщения будут скрыты для этой личности. Автор не узнает о блокировке.';

  @override
  String get spacePostCommentParentUnavailable =>
      'Исходный комментарий удалён или скрыт';

  @override
  String spacePostCommentReplyingTo(String author) {
    return 'Ответ для $author';
  }

  @override
  String get spacePostCommentCancelReply => 'Отменить ответ';

  @override
  String get spacePostCommentFailed => 'Не удалось опубликовать комментарий';

  @override
  String get spacePostCommentTooLong =>
      'Комментарий слишком большой для шифрования и отправки.';

  @override
  String get spacePostCommentReadOnly =>
      'Обсуждение доступно только для чтения.';

  @override
  String get spacePostCommentPublic => 'Виден в публичной ленте';

  @override
  String get spacePostCommentPublicHint =>
      'Создаёт отдельно подписанную автором публичную копию. Её увидят пользователи без членства.';

  @override
  String get spacePostPublicReaction => 'Добавить публичную реакцию';

  @override
  String get spacePostPublicDiscussionReadOnly =>
      'Показаны только комментарии и реакции, которые их авторы явно сделали публичными.';

  @override
  String get feedPinnedTitle => 'Закреплённые';

  @override
  String get feedRecentTitle => 'Последние';

  @override
  String get spacePostDelete => 'Удалить публикацию';

  @override
  String get spacePostDeleteTitle => 'Удалить эту публикацию?';

  @override
  String get spacePostDeleteBody =>
      'Подписанный tombstone уберёт её из ленты сообщества на всех синхронизированных устройствах участников. Отменить это действие нельзя.';

  @override
  String get spacePostTypePost => 'Публикация';

  @override
  String get spacePostTypeArticle => 'Статья';

  @override
  String get spacePostTypeVideo => 'Видео';

  @override
  String get spacePostTypeShortVideo => 'Короткое видео';

  @override
  String get spacePostTypeAudio => 'Аудио';

  @override
  String get spacePostTypeVoiceMessage => 'Голосовое сообщение';

  @override
  String get spaceFeedEnable => 'Показывать сообщество в ленте';

  @override
  String get spaceFeedDisable => 'Скрыть сообщество из ленты';

  @override
  String get spaceSubscriptionSettings => 'Лента и уведомления';

  @override
  String get spaceFeedSetting => 'Публикации в общей ленте';

  @override
  String get spaceFeedSettingHint =>
      'Меняется только ваша общая лента — вы остаётесь участником сообщества.';

  @override
  String get spaceNotificationsSetting => 'Уведомления о публикациях';

  @override
  String get spaceNotificationsSettingHint =>
      'Уведомлять на этом устройстве о новых публикациях сообщества.';

  @override
  String get spacePublicReadOnly => 'Публичная подписка · только чтение';

  @override
  String get spacePublicSnapshotStale =>
      'Показан последний проверенный снимок. Для обновления нужен доступный проверенный распространитель.';

  @override
  String get spacePublicUnsubscribe => 'Отписаться';

  @override
  String get spacePublicUnsubscribeConfirm =>
      'Удалить публичную подписку и её офлайн-снимок с этого устройства?';

  @override
  String get spaceDiscoveryAction => 'Найти публичные сообщества';

  @override
  String get spaceDiscoveryTitle => 'Публичные сообщества';

  @override
  String get spaceDiscoveryHint =>
      'Название сообщества, канала или точный node_id';

  @override
  String get spaceDiscoveryIdle =>
      'Введите название сообщества или канала от двух символов либо точный node_id сообщества.';

  @override
  String get spaceDiscoverySearching => 'Ищу проверенные публичные сообщества';

  @override
  String spaceDiscoveryResults(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count проверенного сообщества',
      many: '$count проверенных сообществ',
      few: '$count проверенных сообщества',
      one: '$count проверенное сообщество',
    );
    return '$_temp0';
  }

  @override
  String get spaceDiscoveryNoVerifiedResults =>
      'Подходящих публичных объявлений не найдено.';

  @override
  String get spaceDiscoveryUnavailable =>
      'Публичный поиск недоступен. Проверьте соединение и повторите попытку.';

  @override
  String get spaceDiscoveryPartialQuorum =>
      'Найдено подходящее объявление, но у него пока недостаточно независимых проверенных распространителей.';

  @override
  String spaceDiscoveryPosts(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count публикации',
      many: '$count публикаций',
      few: '$count публикации',
      one: '$count публикация',
      zero: 'Нет публикаций',
    );
    return '$_temp0';
  }

  @override
  String spaceDiscoverySources(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count проверенного источника',
      many: '$count проверенных источников',
      few: '$count проверенных источника',
      one: '$count проверенный источник',
    );
    return '$_temp0';
  }

  @override
  String get spacePublicSubscribe => 'Подписаться';

  @override
  String get spaceCommentNotificationsSetting => 'Уведомления об обсуждениях';

  @override
  String get spaceCommentNotificationsSettingHint =>
      'Выберите, о каких новых комментариях уведомлять на этом устройстве.';

  @override
  String get spaceCommentNotificationsAll => 'Все комментарии';

  @override
  String get spaceCommentNotificationsReplies =>
      'Ответы мне и комментарии к моим публикациям';

  @override
  String get spaceCommentNotificationsNone => 'Выключены';

  @override
  String get spaceHideRecommendationsSetting =>
      'Не рекомендовать мне это сообщество';

  @override
  String get spaceHideRecommendationsSettingHint =>
      'Не показывать это сообщество в рекомендациях на этом устройстве.';

  @override
  String get spaceSettingsTitle => 'Участники и настройки';

  @override
  String get spaceMembersTooltip => 'Участники и настройки';

  @override
  String get spaceChannelRotateKey => 'Сменить ключ';

  @override
  String get spaceChannelRotateKeyHint =>
      'Те же участники, дальше — новый ключ';

  @override
  String get spaceChannelRotateKeyDone => 'У канала новый ключ';

  @override
  String get spaceRetentionTitle => 'Хранение истории';

  @override
  String get spaceRetentionSafetyHint =>
      'Политика сообщества и локальная история этого устройства независимы.';

  @override
  String get spaceRetentionGlobal => 'Политика сообщества';

  @override
  String get spaceRetentionGlobalHint =>
      'Подписывается владельцем и применяется у всех участников.';

  @override
  String get spaceRetentionLocal => 'На этом устройстве';

  @override
  String get spaceRetentionLocalHint =>
      'Скрывает только локальную историю и ничего не удаляет у других участников.';

  @override
  String get spaceRetentionMediaOnly => 'Удалять только медиа';

  @override
  String get spaceRetentionMediaOnlyHint =>
      'Сохранять текст сообщений и публикаций, удаляя вложения после выбранного срока.';

  @override
  String get spaceRetentionMediaExpired => 'Медиа удалено по политике хранения';

  @override
  String get spaceActiveTitle => 'Сообщество активно';

  @override
  String get spaceActiveHint =>
      'Участники могут публиковать материалы, писать в каналах и входить в голосовые комнаты.';

  @override
  String get spaceArchivedTitle => 'Сообщество в архиве';

  @override
  String get spaceArchivedHint =>
      'История доступна для чтения, но сообщения, публикации, реакции, голосовые комнаты и настройки закрыты для изменений.';

  @override
  String get spaceDeletedTitle => 'Сообщество ожидает удаления';

  @override
  String get spaceDeletedHint =>
      'Содержимое скрыто, вся активность остановлена. Владелец может восстановить сообщество до окончания периода восстановления.';

  @override
  String get spaceDeleteTitle => 'Удалить сообщество?';

  @override
  String get spaceDeleteConfirm =>
      'Сообщество можно будет восстановить в течение 7 дней. После этого локальные зашифрованные копии удалятся фоновой задачей, а старые снимки не смогут их воскресить.';

  @override
  String get spaceDeleteAction => 'Удалить сообщество';

  @override
  String get spaceDeleteHint =>
      'Запускает 7-дневный период восстановления перед физической очисткой.';

  @override
  String spaceRecoveryUntil(String date) {
    return 'Восстановление доступно до $date';
  }

  @override
  String get spaceArchiveTitle => 'Архивировать сообщество?';

  @override
  String get spaceArchiveConfirm =>
      'Будет создана подписанная владельцем граница, после которой сообщество станет доступно только для чтения на всех устройствах. Его можно восстановить позже.';

  @override
  String get spaceArchiveAction => 'Архивировать';

  @override
  String get spaceRestoreTitle => 'Восстановить сообщество?';

  @override
  String get spaceRestoreConfirm =>
      'Новый контент начнёт отдельную подписанную эпоху. Архивная история останется доступна.';

  @override
  String get spaceRestoreAction => 'Восстановить';

  @override
  String spaceMembers(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count участников',
      few: '$count участника',
      one: '$count участник',
    );
    return '$_temp0';
  }

  @override
  String get spaceMemberAdd => 'Пригласить участника';

  @override
  String get spaceNoContactsToAdd => 'Все принятые контакты уже участвуют';

  @override
  String get spaceInviteSent =>
      'Приглашение отправлено. Состав и ключи останутся закрыты до принятия.';

  @override
  String get spaceInvitesTitle => 'Приглашения';

  @override
  String get spaceSecretInviteTitle => 'Секретное сообщество';

  @override
  String spaceInviteFrom(String peer) {
    return 'От $peer';
  }

  @override
  String get spaceInviteAccept => 'Принять';

  @override
  String get spaceInviteDecline => 'Отклонить';

  @override
  String get spaceInviteJoining => 'Принято · ожидается проверенное членство';

  @override
  String get spaceJoinAction => 'Вступить по ссылке';

  @override
  String get spaceJoinDialogTitle => 'Вступить в сообщество';

  @override
  String get spaceJoinCodeHint => 'Вставьте ссылку xveil://space';

  @override
  String get spaceJoinSafetyHint =>
      'В публичное сообщество можно вступить без одобрения. Для завершения подключения администратор сообщества должен быть в сети.';

  @override
  String get spaceJoinRequestSent =>
      'Подключаемся к сообществу. Оно появится в списке автоматически.';

  @override
  String get spaceJoinRequestsTitle => 'Подключение к сообществу';

  @override
  String spaceJoinRequestFrom(String peer) {
    return 'Подключается $peer';
  }

  @override
  String get spaceJoinRequestPending => 'Подключаемся к сообществу';

  @override
  String get spaceJoinRequestApproved => 'Получаем данные сообщества';

  @override
  String get spaceJoinRequestDeclined => 'Отклонено';

  @override
  String get spaceMembershipStatusTitle => 'Статус участия';

  @override
  String get spaceMembershipPending => 'Вступление ожидает подтверждения';

  @override
  String get spaceMembershipActive => 'Участие активно';

  @override
  String get spaceMembershipSuspended => 'Участие приостановлено';

  @override
  String spaceMembershipSuspendedUntil(String until) {
    return 'Участие приостановлено до $until';
  }

  @override
  String get spaceMembershipLeft => 'Вы больше не участник';

  @override
  String get spaceMembershipBanned => 'Участие заблокировано';

  @override
  String get spaceJoinDismiss => 'Скрыть';

  @override
  String get spaceJoinRetry => 'Повторить подключение';

  @override
  String get spaceJoinLinkTitle => 'Публичная ссылка для вступления';

  @override
  String get spaceJoinLinkHint =>
      'По этой ссылке можно вступить без одобрения. Вы можете отозвать её. Для завершения подключения администратор должен быть в сети.';

  @override
  String get spaceJoinLinkCreate => 'Создать ссылку';

  @override
  String get spaceJoinLinkCopy => 'Копировать ссылку';

  @override
  String get spaceJoinLinkRevoke => 'Отозвать ссылку';

  @override
  String get spaceJoinLinkCopied => 'Ссылка для вступления скопирована';

  @override
  String get spaceJoinLinkRevoked => 'Ссылка для вступления отозвана';

  @override
  String get spaceRecommendationsTitle => 'Рекомендации';

  @override
  String get spaceRecommendationsHint =>
      'Создайте подписанную публичную кампанию. После этого участники смогут рекомендовать сообщество только явно выбранным контактам.';

  @override
  String get spaceRecommendationCreate => 'Создать кампанию';

  @override
  String get spaceRecommendationTextHint =>
      'Текст, который участники отправят вместе с карточкой сообщества';

  @override
  String get spaceRecommendationShare => 'Рекомендовать сообщество';

  @override
  String get spaceRecommendationSelectCampaign => 'Выберите кампанию';

  @override
  String get spaceRecommendationSelectContact => 'Выберите получателя';

  @override
  String get spaceRecommendationRevoke => 'Отозвать кампанию';

  @override
  String get spaceRecommendationSent => 'Рекомендация отправлена';

  @override
  String get spaceRecommendationDuplicate =>
      'Эта кампания уже отправлялась этому контакту';

  @override
  String get spaceRecommendationRateLimited =>
      'Лимит рекомендаций исчерпан. Повторите позже.';

  @override
  String get spaceRecommendationAlreadyMember =>
      'Этот контакт уже участвует в сообществе';

  @override
  String get spaceRecommendationEmpty => 'Нет активных кампаний рекомендаций';

  @override
  String get spaceRecommendationReceive => 'Рекомендации сообществ';

  @override
  String get spaceRecommendationReceiveHint =>
      'Разрешить принятым контактам отправлять карточки сообществ. При отключении новые рекомендации будут молча отбрасываться.';

  @override
  String get spaceRecommendationPolicyEnabled =>
      'Разрешить рекомендации сообщества';

  @override
  String get spaceRecommendationPolicyDisabled =>
      'Рекомендации сообщества отключены';

  @override
  String get spaceRecommendationPolicyHint =>
      'Подписанная настройка для всего сообщества. Антиспам-лимиты фиксированы, их нельзя ослабить.';

  @override
  String get spaceRecommendationSentAuditTitle => 'Отправленные рекомендации';

  @override
  String get spaceRecommendationSentAuditHint =>
      'Локальный зашифрованный аудит. Отзыв удалит выбранную карточку у обеих сторон.';

  @override
  String get spaceRecommendationSentAuditEmpty =>
      'С этого устройства рекомендаций не отправляли';

  @override
  String spaceRecommendationSentTo(String recipient) {
    return 'Отправлено: $recipient';
  }

  @override
  String get spaceRecommendationSentRevoked => 'отозвано';

  @override
  String get spaceRecommendationSentRevoke =>
      'Отозвать отправленную рекомендацию';

  @override
  String get spacePolicyAuditRecommendations => 'Политика рекомендаций';

  @override
  String get spaceRoleLabel => 'Роль в сообществе';

  @override
  String get spaceRoleOwner => 'Владелец';

  @override
  String get spaceRoleAdmin => 'Администратор';

  @override
  String get spaceRoleMember => 'Участник';

  @override
  String get spaceAccessTitle => 'Роли и доступ';

  @override
  String get spaceAccessHint =>
      'Переиспользуемые наборы прав, группы участников и прямые роли. Каждое изменение подписано и доступно для аудита.';

  @override
  String get spacePolicyAuditTitle => 'Аудит политик';

  @override
  String get spacePolicyAuditHint =>
      'Подписанные изменения доступа и хранения. Записи нельзя изменить или удалить.';

  @override
  String get spaceSealHistoryTitle => 'Запечатать раннюю историю';

  @override
  String get spaceSealHistoryHint =>
      'Подтвердить как владелец операции, которые сообщество уже применило, — чтобы порядок перестал решать за них заново.';

  @override
  String get spaceSealHistoryConfirm =>
      'Журнал управления упорядочен без часов: дату ставит тот, кто пишет строку. У строк, написанных до этого порядка, нет ссылки на повышение, которое их разрешило, — и действие модератора может быть прочитано как неразрешённое.\n\nПечать записывает ваше слово владельца обо всём, что это устройство приняло к настоящему моменту. Она не отменяет уже вынесенных здесь решений и никому не даёт новых прав: подписи, цепочки и отозванные полномочия действуют по-прежнему. Она лишь прекращает задавать этот вопрос снова.';

  @override
  String get spaceSealHistoryAction => 'Запечатать';

  @override
  String get spaceSealHistoryDone => 'Ранняя история запечатана.';

  @override
  String get spacePolicyAuditEmpty => 'Подписанных изменений политик пока нет.';

  @override
  String get spacePolicyAuditAccess => 'Политика доступа';

  @override
  String get spacePolicyAuditRetention => 'Политика хранения';

  @override
  String spacePolicyAuditAccessSummary(
    int revision,
    int roles,
    int groups,
    int assignments,
  ) {
    return 'Ревизия $revision · ролей: $roles · групп: $groups · прямых назначений: $assignments';
  }

  @override
  String spacePolicyAuditSignedBy(String author) {
    return 'Подписал: $author';
  }

  @override
  String get spacePolicyAuditScopeSpace => 'Всё сообщество';

  @override
  String spacePolicyAuditScopeChannel(String channel) {
    return 'Канал $channel';
  }

  @override
  String get spacePolicyAuditRetentionInherit =>
      'наследует политику сообщества';

  @override
  String get spacePolicyAuditRetentionForever => 'хранит историю';

  @override
  String get spacePolicyAuditMediaOnly => 'только медиа';

  @override
  String get spaceRecentActionsTitle => 'Последние действия';

  @override
  String get spaceRecentActionsHint =>
      'Подписанная история управления. Видно ровно то, что позволяют ваши права.';

  @override
  String get spaceRecentActionsEmpty => 'Здесь пока ничего не делали.';

  @override
  String get spaceRecentActionsWithheld => 'Событие недоступно';

  @override
  String get spaceRecentActionsWithheldHint =>
      'Здесь что-то произошло, но ваших прав на это не хватает.';

  @override
  String spaceRecentActionsBy(String author) {
    return 'автор: $author';
  }

  @override
  String spaceActionMemberAdded(String member) {
    return 'Участник добавлен: $member';
  }

  @override
  String spaceActionMemberRemoved(String member) {
    return 'Участник удалён: $member';
  }

  @override
  String spaceActionMemberLeft(String member) {
    return 'Выход из сообщества: $member';
  }

  @override
  String spaceActionRoleChanged(String member) {
    return 'Изменена роль: $member';
  }

  @override
  String spaceActionOwnershipTransferred(String member) {
    return 'Передано владение: $member';
  }

  @override
  String spaceActionMemberMuted(String member) {
    return 'Участник заглушён: $member';
  }

  @override
  String spaceActionMemberUnmuted(String member) {
    return 'Заглушение снято: $member';
  }

  @override
  String spaceActionMemberBanned(String member) {
    return 'Участник забанен: $member';
  }

  @override
  String spaceActionModerationApplied(String member) {
    return 'Модерация: $member';
  }

  @override
  String spaceActionModerationRevoked(String member) {
    return 'Мера модерации снята: $member';
  }

  @override
  String get spaceActionChannelCreated => 'Создан канал';

  @override
  String get spaceActionChannelUpdated => 'Изменён канал';

  @override
  String get spaceActionSpaceRenamed => 'Сообщество переименовано';

  @override
  String get spaceActionSpaceDescriptionChanged => 'Изменено описание';

  @override
  String get spaceActionSpaceProfileMediaChanged =>
      'Изменены аватар или обложка';

  @override
  String get spaceActionRulesPublished => 'Опубликованы новые правила';

  @override
  String spaceActionRulesAccepted(String member) {
    return 'Правила приняты: $member';
  }

  @override
  String get spaceActionAccessPolicyChanged => 'Изменены роли и доступ';

  @override
  String get spaceActionRetentionChanged => 'Изменена политика хранения';

  @override
  String get spaceActionSpaceArchived => 'Сообщество архивировано';

  @override
  String get spaceActionSpaceDeleted => 'Сообщество удалено';

  @override
  String get spaceActionSpaceRestored => 'Сообщество восстановлено';

  @override
  String get spaceActionPostPinChanged => 'Изменена закреплённая публикация';

  @override
  String get spaceActionRecommendationCampaignChanged =>
      'Изменена кампания рекомендаций';

  @override
  String get spaceActionRecommendationPolicyChanged =>
      'Изменена политика рекомендаций';

  @override
  String get spaceActionEncryptionRotated => 'Ключ шифрования обновлён';

  @override
  String get spaceActionCheckpointRecorded => 'Записана контрольная точка';

  @override
  String spaceActionAuthorityWithdrawn(String member) {
    return 'Права участника $member отозваны задним числом';
  }

  @override
  String spaceActionAuthorityReturned(String member) {
    return 'Права участника $member возвращены';
  }

  @override
  String get spaceActionOther => 'Административное действие';

  @override
  String spaceActionDetailChannel(String channel) {
    return 'Канал «$channel»';
  }

  @override
  String spaceActionDetailNewName(String name) {
    return 'Новое название: $name';
  }

  @override
  String spaceActionDetailRole(String role) {
    return 'Роль: $role';
  }

  @override
  String spaceActionDetailModeration(String action) {
    return 'Мера: $action';
  }

  @override
  String get spaceAccessDelegatedHint =>
      'Можно управлять только ролями ниже текущего потолка прав. Собственные роли и равные управляющие защищены.';

  @override
  String get spaceAccessEmpty =>
      'Пользовательских ролей пока нет. Встроенные роли сообщества продолжают действовать.';

  @override
  String get spaceAccessRoles => 'Пользовательские роли';

  @override
  String get spaceAccessGroups => 'Группы участников';

  @override
  String get spaceAccessRoleAdd => 'Добавить роль';

  @override
  String get spaceAccessRoleEdit => 'Изменить роль';

  @override
  String get spaceAccessRoleDelete => 'Удалить роль';

  @override
  String spaceAccessRoleDeleteConfirm(Object name) {
    return 'Удалить роль «$name»? Все её назначения будут сняты в том же подписанном изменении.';
  }

  @override
  String get spaceAccessRoleName => 'Название роли';

  @override
  String spaceAccessRoleGrantSummary(num areas, num permissions) {
    String _temp0 = intl.Intl.pluralLogic(
      permissions,
      locale: localeName,
      other: '$permissions прав',
      few: '$permissions права',
      one: '1 право',
    );
    String _temp1 = intl.Intl.pluralLogic(
      areas,
      locale: localeName,
      other: '$areas областей',
      few: '$areas области',
      one: '1 область',
    );
    return '$_temp0 · $_temp1';
  }

  @override
  String get spaceAccessPermissionAreas => 'Области прав';

  @override
  String get spaceAccessAddArea => 'Добавить область';

  @override
  String get spaceAccessAddDenyArea => 'Запретить область';

  @override
  String get spaceAccessDenyScopeLabel => 'Запрещённая область';

  @override
  String get spaceAccessScopeLabel => 'Область';

  @override
  String get spaceAccessScopeTarget => 'Категория или канал';

  @override
  String get spaceAccessScopeSpace => 'Всё сообщество';

  @override
  String get spaceAccessScopeCategory => 'Категория';

  @override
  String get spaceAccessScopeChannel => 'Канал';

  @override
  String get spaceAccessScopePosts => 'Публикации';

  @override
  String get spaceAccessScopeModeration => 'Модерация';

  @override
  String get spaceAccessScopeMembers => 'Участники';

  @override
  String get spaceAccessScopeRoles => 'Роли';

  @override
  String get spaceAccessScopeSettings => 'Настройки';

  @override
  String get spaceAccessScopeEncryption => 'Шифрование';

  @override
  String get spaceAccessScopeStorage => 'Хранение';

  @override
  String get spaceAccessGroupAdd => 'Добавить группу';

  @override
  String get spaceAccessGroupEdit => 'Изменить группу';

  @override
  String get spaceAccessGroupDelete => 'Удалить группу';

  @override
  String spaceAccessGroupDeleteConfirm(Object name) {
    return 'Удалить группу участников «$name»?';
  }

  @override
  String get spaceAccessGroupName => 'Название группы';

  @override
  String spaceAccessGroupSummary(num members, num roles) {
    String _temp0 = intl.Intl.pluralLogic(
      members,
      locale: localeName,
      other: '$members участников',
      few: '$members участника',
      one: '1 участник',
    );
    String _temp1 = intl.Intl.pluralLogic(
      roles,
      locale: localeName,
      other: '$roles ролей',
      few: '$roles роли',
      one: '1 роль',
    );
    return '$_temp0 · $_temp1';
  }

  @override
  String get spaceAccessDirectRoles => 'Назначить пользовательские роли';

  @override
  String get spaceAccessNoRoles => 'Сначала создайте пользовательскую роль.';

  @override
  String get spacePermissionView => 'Просмотр сообщества';

  @override
  String get spacePermissionDistributeContent => 'Раздача контента';

  @override
  String get spacePermissionPublishMessages => 'Публикация сообщений';

  @override
  String get spacePermissionPublishPosts => 'Публикация записей';

  @override
  String get spacePermissionManagePosts => 'Управление записями';

  @override
  String get spacePermissionManageRecommendations =>
      'Управление рекомендациями';

  @override
  String get spacePermissionEnterVoice => 'Вход в голосовые каналы';

  @override
  String get spacePermissionManageMembers => 'Управление участниками';

  @override
  String get spacePermissionManageRoles => 'Управление ролями';

  @override
  String get spacePermissionModerate => 'Модерация';

  @override
  String get spacePermissionManageSettings => 'Управление настройками';

  @override
  String get spacePermissionManageEncryption => 'Управление шифрованием';

  @override
  String get spacePermissionManageStorage => 'Управление хранением';

  @override
  String get spacePermissionManageChannels => 'Управление каналами';

  @override
  String get spaceMemberMuted => 'Публикации запрещены до снятия ограничения';

  @override
  String get spaceMemberUnmute => 'Разрешить публикации';

  @override
  String get spaceMemberPromote => 'Сделать администратором';

  @override
  String get spaceMemberDemote => 'Сделать участником';

  @override
  String get spaceMemberRemove => 'Исключить из сообщества';

  @override
  String spaceMemberRemoveConfirm(String member) {
    return 'Исключить $member и сменить ключи доступа?';
  }

  @override
  String get spaceMemberBan => 'Заблокировать в сообществе';

  @override
  String spaceMemberBanConfirm(String member) {
    return 'Бессрочно заблокировать $member? Участие будет отозвано, а ключи защищённого доступа сменены. Подписанное действие останется в истории модерации, и его можно обжаловать.';
  }

  @override
  String get spaceMemberTransferOwnership => 'Передать владение';

  @override
  String spaceMemberTransferOwnershipConfirm(String member) {
    return 'Передать владение пользователю $member? Вы станете администратором, и вернуть владение сможет только новый владелец.';
  }

  @override
  String get spaceAuthorityWithdraw => 'Отозвать права задним числом';

  @override
  String get spaceAuthorityReturn => 'Вернуть права';

  @override
  String spaceAuthorityWithdrawConfirm(String member) {
    return 'С какого момента решения участника $member перестают действовать? Блокировки и заглушения, применённые после него, отменяются. Удалённое содержимое и смены ключей вернуть нельзя.';
  }

  @override
  String spaceAuthorityWithdrawSinceHours(int hours) {
    String _temp0 = intl.Intl.pluralLogic(
      hours,
      locale: localeName,
      other: 'За последние $hours часа',
      many: 'За последние $hours часов',
      few: 'За последние $hours часа',
      one: 'За последний час',
    );
    return '$_temp0';
  }

  @override
  String spaceAuthorityWithdrawSinceDays(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'За последние $days дня',
      many: 'За последние $days дней',
      few: 'За последние $days дня',
      one: 'За последний день',
    );
    return '$_temp0';
  }

  @override
  String get spaceAuthorityWithdrawSinceAlways => 'Все решения за всё время';

  @override
  String get spaceRenameTitle => 'Переименовать сообщество';

  @override
  String get spaceRenameAction => 'Переименовать';

  @override
  String get spaceRenameDenied => 'Нет прав переименовать это сообщество';

  @override
  String get spaceLeave => 'Выйти из сообщества';

  @override
  String get spaceLeaveConfirm =>
      'Вы потеряете доступ к каналам и публикациям. Для оставшихся участников ключи защищённых данных будут сменены.';

  @override
  String get spaceOwnerLeaveHint =>
      'Перед выходом из сообщества передайте владение другому участнику.';

  @override
  String get spaceReplicationTitle => 'Распространение копий';

  @override
  String spaceReplicationNeighbors(int count) {
    return 'Распространять через $count ближайших участников';
  }

  @override
  String get spaceReplicationHint =>
      'Копии хранят участники с правом распространять содержимое. Чем их больше, тем выше доступность и надёжность восстановления, но и трафика больше.';

  @override
  String get spaceYou => 'Вы';

  @override
  String get feedEmpty => 'Лента пока пуста';

  @override
  String get feedEmptyHint =>
      'Публикации включённых сообществ появятся здесь в хронологическом порядке.';

  @override
  String get feedPostHide => 'Скрыть из ленты';

  @override
  String get feedPostHidden => 'Публикация скрыта из вашей ленты';

  @override
  String get feedPostUndo => 'Вернуть';

  @override
  String get feedPostHideFailed => 'Не удалось изменить настройку ленты';

  @override
  String get feedFilterTitle => 'Фильтр публикаций';

  @override
  String get feedFilterAll => 'Все';

  @override
  String get feedFilterApply => 'Применить';

  @override
  String get feedFilterEmptyHint =>
      'Нет публикаций, подходящих под выбранные фильтры.';

  @override
  String get feedFilterUpdateFailed => 'Не удалось изменить фильтр ленты';

  @override
  String get feedFilterMentionsOnly => 'Только публикации с упоминанием меня';

  @override
  String get feedFilterMentionsOnlyHint =>
      'Поиск идёт по каноническому node_id, даже если показано имя контакта или логин DHT.';

  @override
  String get feedFilterTypesTitle => 'Тип публикации';

  @override
  String get feedFilterTimeTitle => 'Время публикации';

  @override
  String get feedFilterTimeAll => 'За всё время';

  @override
  String get feedFilterTimeHour => 'За последний час';

  @override
  String get feedFilterTimeDay => 'За последний день';

  @override
  String get feedFilterTimeWeek => 'За последнюю неделю';

  @override
  String get feedFilterTimeMonth => 'За последний месяц';

  @override
  String get feedFilterTimeCustom => 'Произвольные дата и время';

  @override
  String get feedFilterCommunitiesTitle => 'Сообщества';

  @override
  String get feedFilterAllCommunities => 'Все сообщества';

  @override
  String get chatsEmpty => 'Пока нет переписок';

  @override
  String get chatsEmptyHint => 'Начните новый чат, чтобы написать сообщение';

  @override
  String get chatNewMessageHint => 'Сообщение';

  @override
  String get chatSend => 'Отправить';

  @override
  String get notificationNewMessage => 'Новое сообщение';

  @override
  String get notificationMention => 'Вас упомянули';

  @override
  String get notificationReply => 'Ответить';

  @override
  String get notificationReplyHint => 'Сообщение…';

  @override
  String get notificationsTitle => 'Уведомления';

  @override
  String get notificationsEnabled => 'Показывать уведомления';

  @override
  String get notificationsPreview => 'Превью сообщения';

  @override
  String get notificationsPreviewHidden =>
      'Скрытое («новое сообщение», без отправителя и текста)';

  @override
  String get notificationsPreviewFull => 'Полное (отправитель и текст)';

  @override
  String get mentionsTitle => 'Упоминания';

  @override
  String get mentionsOpenTooltip => 'Все упоминания';

  @override
  String get mentionsEmpty => 'Упоминаний пока нет';

  @override
  String get mentionsEmptyHint =>
      'Здесь появятся сообщения, публикации и комментарии сообществ, в которых упомянули вас.';

  @override
  String get mentionsLoadFailed => 'Не удалось загрузить упоминания';

  @override
  String get chatRequestSent =>
      'Запрос ожидает ответа — доставка может занять время';

  @override
  String get chatRequestResent => 'Отправлено ещё раз — ожидание одобрения';

  @override
  String get chatRequestNotDelivered =>
      'Запрос сохранён на этом устройстве. Доставка через реле пока не подтверждена.';

  @override
  String get chatRequestResend => 'Отправить снова';

  @override
  String get chatRequestCancel => 'Отменить';

  @override
  String get chatRequestCancelTitle => 'Отменить запрос?';

  @override
  String get chatRequestCancelBody =>
      'Удаляет этот запрос и переписку с вашего устройства. Если он уже дошёл, собеседник мог его увидеть.';

  @override
  String get chatBlockedContact => 'Вы заблокировали этот контакт';

  @override
  String chatHeldWhileBlocked(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count сообщения пришли, пока контакт был заблокирован',
      many: '$count сообщений пришли, пока контакт был заблокирован',
      few: '$count сообщения пришли, пока контакт был заблокирован',
      one: '1 сообщение пришло, пока контакт был заблокирован',
    );
    return '$_temp0';
  }

  @override
  String get chatHeldShow => 'Показать';

  @override
  String get chatHeldDiscard => 'Удалить';

  @override
  String get chatHeldLoadFailed =>
      'Не удалось загрузить сообщения, сохранённые во время блокировки контакта.';

  @override
  String get chatRequestHint => 'Напишите запрос на связь…';

  @override
  String get chatAttachTooltip => 'Прикрепить файл';

  @override
  String get chatVoiceMicDenied => 'Доступ к микрофону запрещён';

  @override
  String get chatVoiceTooltip => 'Голосовое сообщение';

  @override
  String get chatVnoteTooltip => 'Видео-сообщение';

  @override
  String get attachmentPreviewPhoto => 'Фото';

  @override
  String get attachmentPreviewVideo => 'Видео';

  @override
  String get attachmentPreviewSticker => 'Стикер';

  @override
  String get stickerTitle => 'Стикеры';

  @override
  String get stickerImport => 'Импорт из фото';

  @override
  String get groupCreateTitle => 'Новый групповой чат';

  @override
  String get groupCreateAction => 'Создать';

  @override
  String get groupOperationFailed =>
      'Не удалось изменить группу. Проверьте сеть и повторите попытку.';

  @override
  String get groupEncrypted => 'Сквозное шифрование включено';

  @override
  String get groupEncryptionPending => 'Ожидается обновление шифрования';

  @override
  String get groupNameHint => 'Название группового чата';

  @override
  String get groupNoMessages => 'Пока нет сообщений';

  @override
  String get groupMembersTooltip => 'Участники';

  @override
  String get groupSyncSettingsTooltip => 'Синхронизация чата';

  @override
  String get groupConvertToCommunity => 'Преобразовать в сообщество';

  @override
  String get groupHideAfterReadTitle => 'Скрывать после прочтения';

  @override
  String get groupHideAfterReadLocalTitle =>
      'Скрывать после прочтения (у меня)';

  @override
  String get groupHideAfterReadSubtitle =>
      'Просит устройство каждого участника скрыть сообщение через этот срок после первого показа там. Журнал сообщение сохраняет — сокрытие про экран, и устройство вправе просьбу не исполнить.';

  @override
  String get groupHideAfterReadLocalSubtitle =>
      'Только это устройство. Если группа тоже просит окно — побеждает меньшее из двух.';

  @override
  String get groupDisappearingTooltip => 'Исчезающие сообщения';

  @override
  String get groupDisappearingTitle => 'Исчезающие сообщения';

  @override
  String get groupDisappearingSubtitle =>
      'Сообщения этой группы стираются У ВСЕХ, когда срок выходит. Менять может только владелец, а у участников со старой сборкой копии останутся.';

  @override
  String get groupDisappearingOff => 'Не удалять';

  @override
  String get groupDisappearingCustom => 'Своё время';

  @override
  String get groupDisappearingCustomTitle => 'Своё время';

  @override
  String get groupDisappearingMinutesSuffix => 'мин';

  @override
  String get groupDisappearingFailed => 'Не удалось изменить срок';

  @override
  String get groupConvertConfirm =>
      'Чат станет сообществом с каналами, публикациями и лентой. Участники и история сохранятся. Он переедет в «Сообщества». Отменить нельзя.';

  @override
  String get groupConvertAction => 'Преобразовать';

  @override
  String get groupSyncNeighborsTitle => 'Синхронизация чата';

  @override
  String groupSyncNeighborsLabel(int count) {
    return 'Соседей: $count';
  }

  @override
  String get groupRouteSyncPending =>
      'Синхронизация группы ещё идёт. В очереди есть обновления или квитанции. Сообщения уже могли дойти до получателей.';

  @override
  String get communityRouteSyncPending =>
      'Синхронизация сообщества ещё идёт. В очереди есть обновления или квитанции. Сообщения уже могли дойти до получателей.';

  @override
  String get groupRouteCheck => 'Проверить связь с участниками';

  @override
  String groupRouteDirect(int count, int ygg) {
    return 'Участников на прямой связи — $count, из них через Yggdrasil — $ygg.';
  }

  @override
  String groupRouteMediaDenied(int count) {
    return 'Участников на связи, с которыми запрещена прямая передача звука и видео в групповом звонке, — $count. Нужны подтверждённый контакт и разрешение в настройках P2P.';
  }

  @override
  String groupRouteMediaUnknown(int count) {
    return 'Участников на связи, для которых не удалось проверить разрешение P2P на групповой звонок, — $count.';
  }

  @override
  String groupRouteFilesDenied(int count) {
    return 'Участников на связи, у которых настройки P2P запрещают скачивать вложения напрямую, — $count. Копия может быть у другого участника, с которым разрешена передача.';
  }

  @override
  String groupRouteFilesUnknown(int count) {
    return 'Участников на связи, для которых не удалось проверить разрешение на прямое скачивание вложений, — $count.';
  }

  @override
  String groupRouteNostr(int count) {
    return 'Остальных участников с недавним ответом реле Nostr — $count. Доставку подтверждают сами получатели.';
  }

  @override
  String groupRouteDisabled(int count) {
    return 'Чатов, где у вас отключён обмен группами через Nostr, — $count. Оба контакта должны включить его в личном чате.';
  }

  @override
  String groupRouteRefreshNeeded(int count) {
    return 'Участников без подтверждённых сертификатов для Nostr — $count. Установите прямую связь с ними в Veil, чтобы xVeil попробовал обновить сертификаты.';
  }

  @override
  String groupRouteWaiting(int count) {
    return 'Участников без недавнего ответа реле Nostr — $count.';
  }

  @override
  String groupRouteRejected(int count) {
    return 'Чатов, где все ответившие реле Nostr отклонили последнюю публикацию, — $count. Проверьте выбор реле в этих личных чатах.';
  }

  @override
  String groupRouteUnconfirmed(int count) {
    return 'Чатов, где ни одно реле Nostr не подтвердило последнюю публикацию, — $count.';
  }

  @override
  String groupRoutePreparationFailed(int count) {
    return 'Чатов, где xVeil не удалось подготовить последнюю публикацию для Nostr, — $count.';
  }

  @override
  String groupRoutePaused(int count) {
    return 'Обмен через Nostr приостановлен. Для части участников ($count) в настройках чата он разрешён только при отсутствии подключённых реле Veil.';
  }

  @override
  String groupRoutePartial(int count) {
    return 'Участников без прямого соединения — $count.';
  }

  @override
  String get groupRouteLimit =>
      'Через Nostr можно передавать сообщения групп и каналов, запросы вложений и сведения об их доступности. Для звонков и передачи файлов нужно отдельное соединение. Чтобы найти прямой путь через Nostr, оба контакта должны разрешить P2P и обмен адресами. Нужен также доступный адрес. xVeil автоматически повторит отправку сообщений из очереди.';

  @override
  String get groupSyncNeighborsHint =>
      'Со сколькими участниками это устройство обменивается историей чата. Больше соседей повышает надёжность, но расходует больше трафика. Настройка локальна для этого устройства.';

  @override
  String get groupRenameTitle => 'Переименовать группу';

  @override
  String get groupRenameAction => 'Переименовать';

  @override
  String get groupRenameDenied => 'Нет прав переименовать эту группу';

  @override
  String groupMembers(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count участников',
      few: '$count участника',
      one: '$count участник',
    );
    return '$_temp0';
  }

  @override
  String get groupReply => 'Ответить';

  @override
  String get groupAddMember => 'Добавить';

  @override
  String get groupMute => 'Заглушить';

  @override
  String get groupUnmute => 'Разглушить';

  @override
  String get groupPromote => 'Сделать админом';

  @override
  String get groupDemote => 'Снять админа';

  @override
  String get groupRemove => 'Убрать из группы';

  @override
  String get groupLeave => 'Выйти из группы';

  @override
  String get groupLeaveConfirm =>
      'Вы перестанете получать сообщения этой группы.';

  @override
  String get groupNoContactsToAdd => 'Нет контактов для добавления';

  @override
  String get groupImageOnly => 'Выберите файл изображения';

  @override
  String get groupImageTooLarge => 'Картинка слишком большая для инлайна';

  @override
  String get reactorsTitle => 'Реакции';

  @override
  String get reactorsYou => 'Вы';

  @override
  String get settingsShowReactions => 'Показывать реакции';

  @override
  String get settingsShowReactionsHint =>
      'Чипы реакций под сообщениями и быстрые реакции в меню сообщения. Скрытие локально — реакции продолжают синхронизироваться.';

  @override
  String get stickerEmpty => 'Пока нет стикеров — импортируйте свои картинки';

  @override
  String get stickerSharePack => 'Поделиться паком';

  @override
  String get stickerPackTitle => 'Пак стикеров';

  @override
  String get stickerPackDownload => 'Скачать';

  @override
  String get stickerPackInstall => 'Установить';

  @override
  String stickerImported(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Добавлено $count стикеров',
      few: 'Добавлено $count стикера',
      one: 'Добавлен $count стикер',
    );
    return '$_temp0';
  }

  @override
  String get stickerPackChooseTarget => 'В какой пак добавить?';

  @override
  String get stickerPackNew => 'Новый пак…';

  @override
  String get stickerPackNameHint => 'Название пака';

  @override
  String get stickerPackRename => 'Переименовать';

  @override
  String get stickerPackDelete => 'Удалить пак';

  @override
  String stickerPackDeleteConfirm(String name) {
    return 'Удалить «$name» и его стикеры?';
  }

  @override
  String get stickerPackUnsigned => 'Пак без подписи';

  @override
  String stickerPackSignedBy(String author) {
    return 'Подписал $author';
  }

  @override
  String get stickerPackBadSignature =>
      'Подпись не сошлась — пак не установлен';

  @override
  String get chatVnoteDenied => 'Нет доступа к камере или микрофону';

  @override
  String get chatVoiceRecordFailed =>
      'Не удалось записать — попробуйте ещё раз';

  @override
  String get chatVoiceTranscribe => 'Расшифровать';

  @override
  String get chatVoiceTranscribing => 'Расшифровка…';

  @override
  String get chatVoiceTranscribeAs => 'Прочитать на другом языке…';

  @override
  String get chatVoiceTranscribeLanguage => 'Язык';

  @override
  String get chatVoiceTranscribeFailed => 'Не удалось расшифровать';

  @override
  String get chatFileSave => 'Сохранить';

  @override
  String get chatFileSaved => 'Файл сохранён';

  @override
  String get chatFileSaveFailed => 'Не удалось сохранить файл';

  @override
  String get chatFileIntegrityFailed =>
      'Не удалось проверить целостность вложения. Получите файл заново.';

  @override
  String get chatFileTooLarge => 'Файл слишком большой';

  @override
  String get chatFileUnreadable => 'Не удалось прочитать файл';

  @override
  String get chatAttachmentSendFailed =>
      'Не удалось отправить вложение. Попробуйте ещё раз.';

  @override
  String get chatDraftSaveFailed =>
      'Не удалось сохранить сообщение. Попробуйте ещё раз.';

  @override
  String get chatRequestQueueFailed =>
      'Приветствие сохранено в чате. Не удалось поставить запрос в очередь.';

  @override
  String get chatMsgEdit => 'Изменить';

  @override
  String get chatMsgDeleteForEveryone => 'Удалить у всех';

  @override
  String get chatMsgDeleteForMe => 'Удалить у себя';

  @override
  String get chatMsgCopy => 'Копировать текст';

  @override
  String get chatMsgCopied => 'Скопировано';

  @override
  String get chatLoadEarlier => 'Загрузить ранние сообщения';

  @override
  String get settingsChatPageSize => 'Сообщений на страницу';

  @override
  String get settingsChatPageSizeHint =>
      'Сколько последних сообщений загружает чат; более ранние — по запросу';

  @override
  String get settingsCloseToTray => 'Сворачивать в трей';

  @override
  String get settingsCloseToTrayHint =>
      'Закрытие окна прячет его в системный трей и не выключает приложение — сообщения и уведомления продолжают приходить. Выключено — закрытие завершает работу.';

  @override
  String get navStorage => 'Хранилище';

  @override
  String get navVideo => 'Видео';

  @override
  String get navMusic => 'Музыка';

  @override
  String get mediaAll => 'Все';

  @override
  String get mediaDevice => 'На устройстве';

  @override
  String get mediaCloud => 'Облако';

  @override
  String get mediaChannels => 'Каналы';

  @override
  String get mediaFavorites => 'Избранное';

  @override
  String get mediaHistory => 'История';

  @override
  String get mediaImport => 'Импортировать локальные копии';

  @override
  String get mediaImportFailed =>
      'Не удалось импортировать часть файлов. Проверьте доступность файлов и свободное место.';

  @override
  String get mediaPlaylistName => 'Название плейлиста';

  @override
  String get mediaNewPlaylist => 'Новый плейлист';

  @override
  String get mediaPlaylists => 'Плейлисты';

  @override
  String get mediaAddToPlaylist => 'Добавить в плейлист';

  @override
  String get mediaAddedToPlaylist => 'Добавлено в плейлист';

  @override
  String get mediaRemoveLocal => 'Удалить локальную копию';

  @override
  String get mediaRemoveLocalBody =>
      'Будет удалена импортированная копия из медиатеки этой личности. Оригинал, файлы облака и каналов не затрагиваются.';

  @override
  String get mediaUnavailable => 'Медиафайл недоступен';

  @override
  String get mediaUpdateFailed => 'Не удалось обновить медиатеку.';

  @override
  String get mediaPlayAll => 'Воспроизвести плейлист';

  @override
  String get mediaEditPlaylist => 'Редактировать плейлист';

  @override
  String get mediaSomeUnavailable =>
      'Некоторые записи сейчас недоступны или ещё не загружены.';

  @override
  String get mediaImporting => 'Импорт локальной копии';

  @override
  String get mediaPreparing => 'Подготовка медиафайла';

  @override
  String get mediaStopWaiting => 'Прекратить ожидание';

  @override
  String get mediaSourceError => 'Не удалось прочитать часть источников.';

  @override
  String get mediaRetry => 'Повторить';

  @override
  String get mediaEmpty => 'В этой категории медиафайлов пока нет.';

  @override
  String get mediaLoadOlder => 'Загрузить более ранние публикации';

  @override
  String get mediaAddFavorite => 'Добавить в избранное';

  @override
  String get mediaRemoveFavorite => 'Убрать из избранного';

  @override
  String get mediaDeletePlaylist => 'Удалить плейлист';

  @override
  String get mediaDeletePlaylistBody =>
      'Будет удалён только список. Медиафайлы останутся.';

  @override
  String get mediaPlaybackSettings => 'Настройки воспроизведения';

  @override
  String get mediaPlaybackSpeed => 'Скорость';

  @override
  String get mediaPlaybackVolume => 'Громкость';

  @override
  String get mediaAudioTrack => 'Звуковая дорожка';

  @override
  String mediaTrackNumber(int number) {
    return 'Дорожка $number';
  }

  @override
  String get mediaSubtitles => 'Субтитры';

  @override
  String get mediaSubtitlesOff => 'Выключены';

  @override
  String get mediaLoadSubtitles => 'Открыть субтитры (SRT, VTT)';

  @override
  String get mediaSubtitleFailed =>
      'Не удалось прочитать субтитры. Нужен файл SRT или VTT в UTF-8 до 2 МБ.';

  @override
  String get mediaPlaybackSettingFailed =>
      'Проигрыватель не смог применить настройку.';

  @override
  String get mediaFullView => 'Развернуть проигрыватель';

  @override
  String get mediaExitFullView => 'Свернуть проигрыватель';

  @override
  String get mediaShuffle => 'Случайный порядок';

  @override
  String get mediaShuffleBody =>
      'Перемешивает следующие записи, не прерывая текущую.';

  @override
  String get mediaRepeat => 'Повтор';

  @override
  String get mediaRepeatOff => 'Выключен';

  @override
  String get mediaRepeatAll => 'Вся очередь';

  @override
  String get mediaRepeatOne => 'Текущая запись';

  @override
  String get mediaSort => 'Сортировка медиатеки';

  @override
  String get mediaSortRecent => 'Сначала новые';

  @override
  String get mediaSortTitle => 'По названию';

  @override
  String get mediaSortSize => 'По размеру';

  @override
  String get mediaLibrarySettings => 'Настройки медиатеки';

  @override
  String get mediaQueue => 'Очередь воспроизведения';

  @override
  String get mediaNowPlaying => 'Сейчас воспроизводится';

  @override
  String get mediaPlayNow => 'Воспроизвести сейчас';

  @override
  String get mediaPrevious => 'Предыдущая запись';

  @override
  String get mediaNext => 'Следующая запись';

  @override
  String get mediaResumeQueue => 'Продолжить очередь';

  @override
  String get mediaClearQueue => 'Очистить очередь';

  @override
  String get mediaAddToQueue => 'Добавить в очередь';

  @override
  String get mediaPlayNext => 'Воспроизвести следующим';

  @override
  String get mediaAddedToQueue => 'Добавлено в очередь';

  @override
  String get mediaQueueSelected => 'Выбранная запись';

  @override
  String mediaQueueLimit(int number) {
    return 'В одной очереди может быть до $number записей. Уточните выбор или используйте плейлист.';
  }

  @override
  String get mediaCreatorStudio => 'Студия автора';

  @override
  String get mediaPublishVideo => 'Опубликовать видео';

  @override
  String get mediaCreatorAdvanced => 'Расширенные настройки видео';

  @override
  String get mediaAddCover => 'Добавить обложку';

  @override
  String get mediaReplaceCover => 'Заменить обложку';

  @override
  String get mediaCover => 'Обложка';

  @override
  String get mediaAddSubtitleTrack => 'Добавить субтитры (SRT, VTT)';

  @override
  String mediaSubtitleTrackCount(int number) {
    return 'Дорожек субтитров: $number';
  }

  @override
  String get mediaVideoTags => 'Рубрики и теги';

  @override
  String get mediaVideoTagsHint =>
      'До 12 тегов через запятую. Они попадут в описание как хештеги.';

  @override
  String get mediaTagInvalid =>
      'Проверьте теги: не более 12, буквы, цифры, подчёркивания или дефисы.';

  @override
  String get mediaSupplementFailed =>
      'Не удалось прикрепить обложку или субтитры. Проверьте формат, размер и доступ к файлу.';

  @override
  String get mediaVideoRequired => 'Выберите один основной видеофайл.';

  @override
  String get mediaInvalidVideoSupplements =>
      'Обложка и субтитры относятся к одной видеопубликации. Выберите одно видео или удалите дополнительные материалы.';

  @override
  String get mediaCreatorAudioHint =>
      'Для нескольких языков звука загрузите видеофайл с соответствующими дорожками. Зритель сможет выбрать их на поддерживаемом проигрывателе.';

  @override
  String get mediaCreatorChannelHint =>
      'Выберите канал для управления своими видео. Его правила определяют, кто может публиковать и просматривать их.';

  @override
  String get mediaCreatorNoChannels =>
      'У вас пока нет каналов, в которых вы состоите.';

  @override
  String get mediaMembersOnly => 'Только участники';

  @override
  String get mediaAudienceUnknown => 'Аудитория неизвестна';

  @override
  String get mediaCreatorCanPublish => 'Можно публиковать';

  @override
  String get mediaCreatorManageOnly => 'Свои публикации';

  @override
  String get mediaSubtitleUnavailable =>
      'Не удалось загрузить эту дорожку субтитров.';

  @override
  String get mediaLoadingSubtitles => 'Загрузка субтитров';

  @override
  String get mediaVideoComments => 'Комментарии';

  @override
  String get mediaOpenChannel => 'Открыть канал';

  @override
  String get mediaAllTopics => 'Все рубрики';

  @override
  String get mediaVideoDetails => 'О видео';

  @override
  String get navMenuTiles => 'Меню';

  @override
  String get cloudTitle => 'Личное облако';

  @override
  String get cloudUnavailable =>
      'Облачная синхронизация станет доступна после запуска узла';

  @override
  String get cloudEmpty => 'Ваше облако пусто';

  @override
  String get cloudEmptyHint =>
      'Файлы и заметки шифруются локально и реплицируются только между вашими связанными устройствами.';

  @override
  String get cloudAdd => 'Добавить в облако';

  @override
  String get cloudAddFile => 'Добавить файл';

  @override
  String get cloudAddNote => 'Новая заметка';

  @override
  String get cloudImported => 'Файл добавлен в облако';

  @override
  String get cloudImportFailed => 'Не удалось импортировать файл';

  @override
  String get cloudLoadFailed => 'Не удалось загрузить индекс облака';

  @override
  String get cloudIndexUnreadable =>
      'Сохранённый индекс неполный или содержит записи, которые эта версия не может прочитать.';

  @override
  String get cloudReplication => 'Хранить на этом устройстве';

  @override
  String get cloudModeAll => 'Всё';

  @override
  String get cloudModeSelected => 'Выбранное';

  @override
  String get cloudModeIndex => 'Только индекс';

  @override
  String get cloudModeAllHint =>
      'Автоматически загружать всё содержимое облака';

  @override
  String get cloudModeSelectedHint =>
      'Автоматически загружать на это устройство только файлы и заметки, отмеченные в их меню';

  @override
  String get cloudModeIndexHint =>
      'Показывать индекс, содержимое загружать по запросу';

  @override
  String get cloudLocal => 'на устройстве';

  @override
  String get cloudRemote => 'в облаке';

  @override
  String get cloudChangedElsewhere => 'изменено на другом устройстве';

  @override
  String get cloudUsage => 'Занятое место';

  @override
  String get cloudUsageOnThisDevice => 'На этом устройстве';

  @override
  String get cloudUsageInCloud => 'Всё в индексе';

  @override
  String get cloudUsageByDevice => 'По устройствам';

  @override
  String get cloudUsageThisDevice => 'это устройство';

  @override
  String cloudUsageItems(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count объектов',
      few: '$count объекта',
      one: '$count объект',
      zero: 'нет объектов',
    );
    return '$_temp0';
  }

  @override
  String cloudUsageNotHeldHere(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count объектов здесь не хранятся',
      few: '$count объекта здесь не хранятся',
      one: '$count объект здесь не хранится',
      zero: 'всё здесь',
    );
    return '$_temp0';
  }

  @override
  String cloudReplicas(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count проверенных копий',
      few: '$count проверенные копии',
      one: '$count проверенная копия',
      zero: 'нет проверенных копий',
    );
    return '$_temp0';
  }

  @override
  String get cloudDownload => 'Загрузить на устройство';

  @override
  String get cloudExport => 'Сохранить в файл…';

  @override
  String get cloudExportDone => 'Файл сохранён';

  @override
  String get cloudExportFailed => 'Не удалось сохранить файл';

  @override
  String get cloudShare => 'Поделиться с контактом';

  @override
  String get cloudShareTitle => 'Поделиться с';

  @override
  String get cloudNoContacts => 'Нет принятых контактов для отправки';

  @override
  String get cloudShared => 'Файл отправлен';

  @override
  String get cloudShareFailed => 'Не удалось отправить файл';

  @override
  String get cloudPublicLink => 'Приватная ссылка';

  @override
  String get cloudPublicCopy => 'Копировать ссылку';

  @override
  String get cloudPublicCopied => 'Приватная ссылка скопирована';

  @override
  String get cloudPublicRevoke => 'Отозвать ссылку';

  @override
  String get cloudPublicRevoked =>
      'Ссылка отозвана; уже скачанные копии удалить нельзя';

  @override
  String get cloudPublicFailed => 'Не удалось создать приватную ссылку';

  @override
  String get cloudShareLookupFailed =>
      'Не удалось загрузить существующие ссылки общего доступа. Новая ссылка не создана.';

  @override
  String get cloudFolderShareRefreshFailed =>
      'Не удалось подтвердить обновление папки. Предыдущее содержимое по ссылке может оставаться доступным.';

  @override
  String get cloudShareCreatedCopyUnconfirmed =>
      'Ссылка создана, но копирование не подтверждено. Откройте общий доступ снова, чтобы скопировать или отозвать её.';

  @override
  String get cloudShareHistoryUnconfirmed =>
      'Ссылка сохранена на этом устройстве, но запись для восстановления и синхронизации не подтверждена. Откройте общий доступ снова, чтобы повторить сохранение.';

  @override
  String get cloudShareCleanupPending =>
      'Очистка локальных служебных записей ещё не подтверждена. Приложение повторит попытку при следующей синхронизации.';

  @override
  String get cloudShareHostingPending =>
      'Ссылка сохранена, но сетевой обработчик на этом устройстве пока не готов. Доступность с других устройств не проверена.';

  @override
  String get cloudShareHostingNeedsRefresh =>
      'Сохранённое содержимое общей папки пока не выдаётся по ссылке. Обновите общую папку.';

  @override
  String get cloudShareHostingExpired =>
      'Срок действия ссылки истёк. Отзовите её и создайте новую.';

  @override
  String get cloudPublicImport => 'Открыть приватную ссылку';

  @override
  String get cloudPublicPasteHint => 'Вставьте ссылку xveil://cloud';

  @override
  String get cloudPublicOpenFailed =>
      'Не удалось открыть или проверить приватную ссылку';

  @override
  String get cloudSelect => 'Автозагружать на это устройство';

  @override
  String get cloudUnselect => 'Не автозагружать на это устройство';

  @override
  String get cloudSelectHelp =>
      'Действует в режиме «Выбранное». Снятие отметки не удаляет уже загруженное.';

  @override
  String get cloudVerify => 'Проверить и восстановить';

  @override
  String get cloudVerifyOk => 'Локальные файлы облака прошли проверку';

  @override
  String cloudVerifyFailed(String reason) {
    return 'Не удалось проверить файлы в облаке. $reason';
  }

  @override
  String get cloudManifestUnavailable =>
      'Данные для проверки локального файла отсутствуют или повреждены.';

  @override
  String cloudRepairStarted(int count) {
    return 'Запрошено восстановление повреждённых файлов: $count';
  }

  @override
  String get cloudDelete => 'Удалить';

  @override
  String get cloudDeleteTitle => 'Удалить из облака?';

  @override
  String get cloudDeleteBody =>
      'Элемент исчезнет со всех связанных устройств. На этом устройстве он останется в корзине, пока вы её не очистите.';

  @override
  String cloudStorageUpdateFailed(String reason) {
    return 'Не удалось обновить облачное хранилище. $reason';
  }

  @override
  String get cloudTrash => 'Корзина';

  @override
  String get cloudTrashEmptyState => 'Корзина пуста';

  @override
  String get cloudTrashHint =>
      'Удалённое остаётся на этом устройстве, пока корзина не очищена. На других устройствах этого уже нет.';

  @override
  String get cloudTrashRestore => 'Восстановить';

  @override
  String get cloudTrashDeleteForever => 'Удалить навсегда';

  @override
  String get cloudTrashEmptyAction => 'Очистить корзину';

  @override
  String cloudTrashRestored(String name) {
    return 'Восстановлено: «$name»';
  }

  @override
  String get cloudTrashEmptied => 'Корзина очищена';

  @override
  String get cloudSharedEmpty => 'В общей папке пока нет файлов';

  @override
  String get cloudSharedAddFile => 'Добавить файл из облака';

  @override
  String get cloudSharedAddEmpty =>
      'Нет локальных файлов облака для добавления';

  @override
  String get cloudSharedFetch => 'Скачать';

  @override
  String get cloudSharedFetchFailed => 'Не удалось скачать файл';

  @override
  String get cloudPublicDirPublish => 'Опубликовать под ником';

  @override
  String get cloudPublicDirWarning =>
      'Любой, кто знает ваш ник, увидит эту папку и то, что она принадлежит вам. Это публично и привязано к вашей личности — в отличие от разовой ссылки. Новые файлы, добавленные в папку, тоже станут видны.';

  @override
  String get cloudPublicDirConfirm => 'Опубликовать публично';

  @override
  String get cloudPublicDirPublished => 'Папка опубликована под вашим ником';

  @override
  String get cloudPublicDirFailed => 'Не удалось опубликовать директорию';

  @override
  String get cloudPublicDirOpen => 'Открыть публичную папку';

  @override
  String get cloudPublicDirNicknameHint => 'ник';

  @override
  String get cloudPublicDirResolve => 'Открыть';

  @override
  String get cloudPublicDirNotFound => 'У этого ника нет публичной директории';

  @override
  String get cloudPublicDirUnpublish => 'Снять с публикации';

  @override
  String get cloudPublicDirUnpublished => 'Директория снята с публикации';

  @override
  String get cloudPublicDirStateUnavailable =>
      'Не удалось прочитать сохранённую публичную директорию. Новые настройки публикации не записаны.';

  @override
  String get cloudPublicDirWithdrawPending =>
      'Снятие публичной директории с публикации пока не подтверждено. Повторите попытку перед удалением папки.';

  @override
  String get cloudPublicDirPublishPending =>
      'Публикация пока не подтверждена. Ссылка сохранена, приложение повторит попытку.';

  @override
  String get cloudPublicDirCleanupPending =>
      'Отзыв прежней ссылки директории ещё не подтверждён. Приложение повторит попытку.';

  @override
  String get cloudNewFolder => 'Новая папка';

  @override
  String get cloudFolderNameHint => 'Название папки';

  @override
  String get cloudFolderCreate => 'Создать';

  @override
  String get cloudFolderRename => 'Переименовать папку';

  @override
  String get cloudFolderDelete => 'Удалить папку';

  @override
  String cloudFolderDeleteTitle(String name) {
    return 'Удалить папку «$name»?';
  }

  @override
  String get cloudFolderDeleteBody =>
      'Всё вложенное поднимется к ближайшей оставшейся папке. Из облака ничего не удалится.';

  @override
  String get cloudMoveFolder => 'Переместить папку';

  @override
  String get cloudStorageRoot => 'Хранилище';

  @override
  String get cloudFolderShare => 'Ссылка на папку';

  @override
  String get cloudFolderShareCreated => 'Ссылка на папку скопирована';

  @override
  String get cloudFolderShareEmpty =>
      'В папке пока нет скачанных файлов для шаринга';

  @override
  String get cloudFolderShareFailed => 'Не удалось создать ссылку на папку';

  @override
  String get cloudFolderShareExisting => 'Ссылка на папку';

  @override
  String get cloudFolderShareRevoke => 'Отозвать ссылку';

  @override
  String get cloudFolderShareRevoked => 'Ссылка на папку отозвана';

  @override
  String get cloudFolderShareRefresh => 'Обновить содержимое';

  @override
  String get cloudFolderShareRefreshed => 'Общая папка обновлена';

  @override
  String get cloudFolderOpen => 'Открыть ссылку на папку';

  @override
  String get cloudFolderOpenHint => 'Вставьте ссылку xveil://cloud на папку';

  @override
  String get cloudFolderOpenTitle => 'Общая папка';

  @override
  String get cloudFolderOpenFailed => 'Не удалось открыть ссылку на папку';

  @override
  String get cloudFolderFileDownload => 'Скачать';

  @override
  String get cloudFolderFileDownloaded => 'Сохранено в облако';

  @override
  String get cloudFolderFileFailed => 'Не удалось скачать файл';

  @override
  String get cloudFolderEmpty => 'Папка пуста';

  @override
  String cloudFolderItems(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count объектов',
      few: '$count объекта',
      one: '$count объект',
      zero: 'пусто',
    );
    return '$_temp0';
  }

  @override
  String get cloudMoveToFolder => 'Переместить в папку';

  @override
  String get cloudMoveToRoot => 'Корень хранилища';

  @override
  String get cloudFolderMoved => 'Документ перемещён';

  @override
  String get cloudRename => 'Переименовать';

  @override
  String get cloudRenameHint => 'Имя файла';

  @override
  String get cloudSearch => 'Поиск';

  @override
  String get cloudSearchHint => 'Поиск в хранилище';

  @override
  String get cloudSearchEmpty => 'Ничего не найдено';

  @override
  String get cloudSettings => 'Настройки облака';

  @override
  String get cloudSyncRouteHint =>
      'Для передачи содержимого файлов и заметок нужна прямая связь или реле Veil. Nostr помогает привязанным устройствам найти друг друга. Чтобы проверить связь, откройте меню другого устройства.';

  @override
  String get cloudSort => 'Сортировка';

  @override
  String get cloudSortByName => 'По имени';

  @override
  String get cloudSortByDate => 'По дате';

  @override
  String get cloudSortBySize => 'По размеру';

  @override
  String cloudSelectedCount(int count) {
    return 'Выбрано: $count';
  }

  @override
  String cloudBulkDeleteTitle(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count объектов',
      few: '$count объекта',
      one: '$count объект',
    );
    return 'Удалить из облака $_temp0?';
  }

  @override
  String get cloudFolderEmptyHint =>
      'Созданные здесь заметки и файлы останутся в этой папке.';

  @override
  String get cloudSingleCopy => 'единственная копия';

  @override
  String get cloudNoteNew => 'Новая заметка';

  @override
  String get cloudNoteEdit => 'Редактировать заметку';

  @override
  String get cloudNoteTitleHint => 'Название';

  @override
  String get cloudNotePreview => 'Предпросмотр';

  @override
  String get cloudNoteEditAction => 'Править';

  @override
  String get cloudNoteBodyHint => 'Напишите приватную заметку…';

  @override
  String get cloudNoteSave => 'Сохранить';

  @override
  String get cloudNoteDiscardTitle => 'Отменить изменения?';

  @override
  String get cloudNoteDiscardBody =>
      'Несохранённые изменения в этой заметке будут потеряны.';

  @override
  String get cloudNoteDiscard => 'Отменить изменения';

  @override
  String get cloudNoteLoadFailed =>
      'Не удалось загрузить или проверить заметку';

  @override
  String get cloudNoteSaveFailed => 'Не удалось сохранить заметку';

  @override
  String get cloudNoteTitleRequired => 'Введите название';

  @override
  String get cloudNoteTooLarge => 'Заметка слишком большая (максимум 1 МиБ)';

  @override
  String get cloudNoteConflictTitle =>
      'Заметка изменилась на другом устройстве';

  @override
  String get cloudNoteConflictBody =>
      'Сверьте текущую облачную версию с черновиком и объедините их перед сохранением.';

  @override
  String get cloudNoteRemoteVersion => 'Текущая версия в облаке';

  @override
  String get cloudNoteYourDraft => 'Ваш объединённый черновик';

  @override
  String get cloudNoteUseRemote => 'Использовать версию из облака';

  @override
  String get cloudNoteSaveMerged => 'Сохранить объединённую версию';

  @override
  String cloudNoteBranches(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Сохранено $count офлайн-версий',
      few: 'Сохранены $count офлайн-версии',
      one: 'Сохранена $count версия',
    );
    return '$_temp0';
  }

  @override
  String get cloudNoteReviewBranches => 'Сверить версии';

  @override
  String cloudNoteVersion(int number) {
    return 'Сохранённая версия $number';
  }

  @override
  String get cloudNoteBranchesUnavailable =>
      'Перед объединением загрузите все сохранённые версии';

  @override
  String get cloudNoteMergeReady =>
      'Объединение подготовлено — сохраните заметку, чтобы разрешить все версии';

  @override
  String get cloudAttachment => 'Вложение';

  @override
  String get cloudAttachmentMissing => 'Вложение недоступно';

  @override
  String get cloudAttachmentGone => 'Этого вложения больше нет в облаке';

  @override
  String get cloudAttachmentInsert => 'Прикрепить файл';

  @override
  String get cloudAttachmentPick => 'Прикрепить из облака';

  @override
  String get cloudAttachmentUpload => 'Загрузить новый файл…';

  @override
  String get cloudAttachmentEmpty => 'В облаке пока нечего прикрепить';

  @override
  String get cloudAttachmentFetched => 'Вложение загружено на устройство';

  @override
  String get cloudAttachmentFetchFailed => 'Не удалось загрузить вложение';

  @override
  String get settingsCatAccount => 'Личности и аккаунт';

  @override
  String get settingsCatAccountHint => 'Профиль, устройства и восстановление';

  @override
  String get spaceCallsTitle => 'Для всего пространства';

  @override
  String get identityCallsInherit => 'Как в пространстве';

  @override
  String get identityCallsTitle => 'Входящие звонки для этой личности';

  @override
  String get identityCallsDirect => 'Личные звонки';

  @override
  String get identityCallsDirectHint => 'При отключении вызов отклоняется.';

  @override
  String get identityCallsGroup => 'Групповые звонки';

  @override
  String get identityCallsGroupHint =>
      'Можно присоединиться вручную даже без вызова.';

  @override
  String get identityCallsRetry =>
      'Не удалось загрузить настройки звонков. Повторить';

  @override
  String get identityCallsSaveFailed =>
      'Не удалось сохранить изменения. Действуют прежние настройки.';

  @override
  String get settingsCatPrivacy => 'Приватность';

  @override
  String get settingsCatPrivacyHint => 'Блокировка, быстрый вход и звонки';

  @override
  String get settingsCatChats => 'Чаты и уведомления';

  @override
  String get settingsCatChatsHint => 'Уведомления, реакции и работа в фоне';

  @override
  String get settingsOpenDataFolder => 'Открыть расположение файлов';

  @override
  String get settingsOpenDataFolderHint =>
      'Папка текущего профиля xVeil на этом компьютере';

  @override
  String get settingsDataFolderError =>
      'Не удалось открыть папку данных xVeil.';

  @override
  String get settingsCatData => 'Данные и хранилище';

  @override
  String get settingsCatDataHint => 'Файлы и свободное место';

  @override
  String get settingsCatAppearanceHint => 'Темы, язык и папки';

  @override
  String get searchHint => 'Поиск';

  @override
  String get searchMessagesSection => 'Сообщения';

  @override
  String get searchNoResults => 'Ничего не найдено';

  @override
  String get chatMsgPin => 'Закрепить';

  @override
  String get chatMsgUnpin => 'Открепить';

  @override
  String get chatPinnedLabel => 'Закреплённое сообщение';

  @override
  String get savedMessages => 'Избранное';

  @override
  String get savedNoteHint => 'Заметка себе…';

  @override
  String get chatFormatTooltip => 'Форматирование';

  @override
  String get chatFormatBold => 'Жирный';

  @override
  String get chatFormatItalic => 'Курсив';

  @override
  String get chatFormatUnderline => 'Подчёркнутый';

  @override
  String get chatFormatStrike => 'Зачёркнутый';

  @override
  String get chatFormatCode => 'Код';

  @override
  String get chatFormatSpoiler => 'Спойлер';

  @override
  String get chatFormatQuote => 'Цитата';

  @override
  String get chatLinkCopied => 'Ссылка скопирована';

  @override
  String get chatCodeCopied => 'Код скопирован';

  @override
  String get linkDialogTitle => 'Открыть ссылку?';

  @override
  String get linkOpen => 'Открыть';

  @override
  String get linkCopy => 'Копировать';

  @override
  String get clipboardCopyUnconfirmed =>
      'Не удалось подтвердить копирование в буфер обмена. Попробуйте снова.';

  @override
  String get chatLinkInviteTitle => 'Приглашение в контакты';

  @override
  String get chatLinkInviteAction => 'Добавить контакт';

  @override
  String get chatLinkPeersTitle => 'Входные узлы сети';

  @override
  String get chatLinkPeersAction => 'Добавить узлы';

  @override
  String get chatLinkDeviceTitle => 'Привязка устройства';

  @override
  String get chatLinkDeviceBody =>
      'Эта ссылка привязывает устройство к личности. Из чата её не применяют: откройте «Устройства» и вставьте её там сами.';

  @override
  String get chatLinkDeviceAction => 'Открыть «Устройства»';

  @override
  String get chatLinkProxyTitle => 'Общий выход';

  @override
  String get chatLinkProxyAction => 'Добавить выход';

  @override
  String get chatLinkProxyBody =>
      'Трафик, пущенный через этот выход, ему виден: он знает, куда вы идёте, хотя и не знает, кто вы. Добавляйте, только если доверяете тому, кто его держит.';

  @override
  String chatLinkProxyAdded(Object name) {
    return 'Выход добавлен: $name';
  }

  @override
  String get chatLinkProxyKnown => 'Этот выход уже есть в вашем списке';

  @override
  String get linkOpenFailed => 'Не удалось открыть ссылку';

  @override
  String get p2pSelectedTitle => 'Избранные контакты';

  @override
  String get p2pSelectedHint =>
      'Кому разрешён прямой P2P при политике «Только выбранные». Включите тумблер, чтобы разрешить; выключено — по глобальной политике.';

  @override
  String get p2pSelectedEmpty => 'Пока нет принятых контактов';

  @override
  String get trayShow => 'Показать';

  @override
  String get trayHide => 'Скрыть';

  @override
  String get trayIdentities => 'Личности';

  @override
  String get trayLock => 'Заблокировать';

  @override
  String get trayQuit => 'Выход';

  @override
  String trayUnread(String count) {
    return 'Непрочитанных: $count';
  }

  @override
  String get chatDeleteChatTitle => 'Удалить этот чат?';

  @override
  String get chatDeleteChatBody =>
      'Переписка и все сообщения удаляются с этого устройства. Собеседник не уведомляется.';

  @override
  String get chatDeleteNotifyPeer => 'Уведомить собеседника';

  @override
  String get chatDeletedByPeer => 'Собеседник удалил этот чат у себя';

  @override
  String get chatDisappearingTitle => 'Исчезающие сообщения';

  @override
  String get chatDisappearingSubtitle =>
      'Сообщения этого чата стираются на ОБОИХ устройствах, когда срок выходит. Менять может любой из вас.';

  @override
  String get chatDisappearingOff => 'Выключено';

  @override
  String get chatHideAfterReadTitle => 'Скрывать после прочтения';

  @override
  String get chatHideAfterReadSubtitle =>
      'Отсчёт от момента, когда КАЖДОЕ устройство впервые показало сообщение, поэтому моменты разные. Сообщение скрывается, а не удаляется, и устройство вправе не подчиниться — отметок о прочтении здесь нет, и заставить нечем.';

  @override
  String chatDisappearingSetNotice(String window) {
    return 'Исчезающие сообщения: $window';
  }

  @override
  String chatHideAfterReadNotice(String window) {
    return 'Скрывать после прочтения: $window';
  }

  @override
  String chatDisappearingAndHideNotice(String window, String readWindow) {
    return 'Исчезающие сообщения: $window · скрывать после прочтения: $readWindow';
  }

  @override
  String get chatDisappearingOffNotice => 'Исчезающие сообщения выключены';

  @override
  String chatDisappearingSeconds(int n) {
    return '$n с';
  }

  @override
  String chatDisappearingMinutes(int n) {
    return '$n мин';
  }

  @override
  String chatDisappearingHours(int n) {
    return '$n ч';
  }

  @override
  String chatDisappearingDays(int n) {
    return '$n д';
  }

  @override
  String get chatEditTitle => 'Изменить сообщение';

  @override
  String get chatEditSave => 'Сохранить';

  @override
  String get chatDeleteTitle => 'Удалить сообщение?';

  @override
  String get chatDeleteForMeBody =>
      'Оно будет безвозвратно стёрто здесь и на ваших других устройствах.';

  @override
  String get chatDeleteForEveryoneBody =>
      'Оно стирается здесь, а собеседнику отправляется запрос на удаление — но он мог уже увидеть или скопировать его.';

  @override
  String get chatDeleteConfirm => 'Удалить';

  @override
  String chatDeleteIncomplete(int count) {
    return 'Не удалось подтвердить завершение удаления сообщений: $count. Локальные копии могли быть уже удалены, а очистка или синхронизация ещё не завершена.';
  }

  @override
  String get chatEditUnconfirmed =>
      'Не удалось подтвердить сохранение и постановку правки в очередь. Проверьте сообщение перед повтором.';

  @override
  String get chatEdited => 'изменено';

  @override
  String get chatMenuRetention => 'Автоудаление';

  @override
  String get retentionUnlimited => 'Никогда';

  @override
  String get retention7 => 'Через 1 неделю';

  @override
  String get retention30 => 'Через 1 месяц';

  @override
  String get retention90 => 'Через 3 месяца';

  @override
  String get retention365 => 'Через 1 год';

  @override
  String get retentionCustom => 'Произвольно…';

  @override
  String retentionCustomN(int days) {
    return 'Произвольно ($days дн.)';
  }

  @override
  String get retentionCustomTitle => 'Удалять через (дней)';

  @override
  String get retentionDaysSuffix => 'дн.';

  @override
  String get retentionApplied => 'Старые сообщения будут удалены';

  @override
  String get chatMenuRename => 'Переименовать';

  @override
  String get chatRenameTitle => 'Локальное имя';

  @override
  String get chatMenuPin => 'Закрепить сверху';

  @override
  String get chatMenuUnpin => 'Открепить';

  @override
  String get chatMenuMute => 'Отключить уведомления';

  @override
  String get chatMenuUnmute => 'Включить уведомления';

  @override
  String get notificationMuteModeTitle => 'Какие уведомления оставить?';

  @override
  String get notificationMuteMentionsOnly => 'Только упоминания';

  @override
  String get notificationMuteMentionsOnlyHint =>
      'Не уведомлять о новых сообщениях, но уведомлять, когда упомянули вас';

  @override
  String get notificationMuteNone => 'Ничего';

  @override
  String get notificationMuteNoneHint =>
      'Не уведомлять ни о чём, включая упоминания';

  @override
  String notificationMuteCurrentMentionsOnly(String until) {
    return 'Только упоминания до $until';
  }

  @override
  String notificationMuteCurrentNone(String until) {
    return 'Без уведомлений до $until';
  }

  @override
  String get chatMenuMarkRead => 'Пометить прочитанным';

  @override
  String get chatMenuArchive => 'В архив';

  @override
  String get chatMenuUnarchive => 'Из архива';

  @override
  String get chatsArchiveSection => 'Архив';

  @override
  String get chatMenuFolders => 'Папки';

  @override
  String get chatsFolderAll => 'Все';

  @override
  String get chatsFolderNew => 'Новая папка';

  @override
  String get chatsFolderName => 'Название папки';

  @override
  String get chatsFolderRename => 'Переименовать папку';

  @override
  String get chatsFolderDelete => 'Удалить папку';

  @override
  String get chatsFolderUnnamed => 'Без названия';

  @override
  String get chatsFolderEmpty => 'В этой папке нет чатов';

  @override
  String get chatsFolderNoneYet => 'Папок пока нет';

  @override
  String get chatMsgRequestSignature => 'Запросить подпись';

  @override
  String get chatSignatureRequested => 'Подпись запрошена';

  @override
  String get chatSignaturePending => 'Ожидание подписи автора';

  @override
  String get chatSignatureVerified => 'Авторство подтверждено';

  @override
  String get chatSignatureRefused => 'Автор отказался подписывать';

  @override
  String get chatSignatureFailed => 'Подпись не прошла проверку';

  @override
  String signatureAskTitle(String who) {
    return '$who просит подтвердить, что сообщение ниже написали вы';
  }

  @override
  String get signatureAskConfirm => 'Подписать';

  @override
  String get settingsSignaturePolicy => 'Запросы подписи';

  @override
  String get settingsSignaturePolicyHint =>
      'Как отвечать, когда контакт просит подтвердить, что вы написали сообщение';

  @override
  String get screenLockTitle => 'Заблокировано';

  @override
  String screenLockWait(int seconds) {
    return 'Слишком много попыток. Повторите через $seconds с';
  }

  @override
  String get settingsScreenLock => 'Блокировать экран в фоне';

  @override
  String get settingsScreenLockSaveFailed =>
      'Не удалось сохранить настройку блокировки экрана. Прежняя настройка всё ещё действует.';

  @override
  String get settingsScreenLockHint =>
      'Снова спрашивать пароль, если приложение было свёрнуто. Сообщения продолжают приходить, уведомления работают — закрыт только экран.';

  @override
  String get screenLockOff => 'Выключено';

  @override
  String get screenLockImmediately => 'Сразу';

  @override
  String get screenLockOneMinute => 'Через 1 минуту';

  @override
  String get screenLockFiveMinutes => 'Через 5 минут';

  @override
  String get screenLockFifteenMinutes => 'Через 15 минут';

  @override
  String get settingsApiTitle => 'API автоматизации';

  @override
  String get settingsApiHint =>
      'Выкл. Локальный REST API для ботов/скриптов (только localhost)';

  @override
  String get settingsApiReadOnly => 'Только чтение';

  @override
  String get settingsApiReadOnlyHint =>
      'Только чтение и события — запись (отправка, звонки) запрещена';

  @override
  String get settingsApiAddToken => 'Добавить токен';

  @override
  String get settingsApiTokenName => 'Имя токена (напр. бот)';

  @override
  String get settingsApiFileFolders => 'Разрешённые папки';

  @override
  String get settingsApiFileFoldersHint =>
      'Этот токен может отправлять файлы только из этих папок. Если папок нет, отправка локального файла запрещена.';

  @override
  String get settingsApiFileFoldersNone =>
      'Папок нет — отправка локальных файлов выключена';

  @override
  String get settingsApiAddFolder => 'Добавить папку';

  @override
  String get settingsApiRevoke => 'Отозвать';

  @override
  String get settingsApiCopyToken => 'Копировать токен';

  @override
  String get settingsCommunication => 'Связь';

  @override
  String get settingsP2PPolicy => 'Политика P2P';

  @override
  String get inviteYggShare => 'Добавить мой адрес Yggdrasil';

  @override
  String get inviteYggShareHint =>
      'Любой, у кого есть этот QR-код или ссылка, увидит ваш адрес и сможет подключиться напрямую.';

  @override
  String get inviteYggConnect => 'Подключиться через Yggdrasil?';

  @override
  String get inviteYggConnectHint =>
      'Собеседник увидит ваш адрес Yggdrasil. Продолжайте, только если доверяете источнику приглашения. Пока запрос не принят, xVeil может повторять подключение по этому адресу до семи дней.';

  @override
  String get yggdrasilP2PDenied =>
      'В этом профиле запрещён P2P. xVeil не сообщает адрес Yggdrasil.';

  @override
  String get yggdrasilSystemReady =>
      'xVeil может сообщить системный адрес Yggdrasil контактам с разрешением P2P. Этот адрес общий для всех личностей на узле. Доступность соединения не проверялась.';

  @override
  String get yggdrasilSystemUnavailable =>
      'Нет активного системного адреса Yggdrasil в xVeil. Проверьте системный узел и заново откройте профиль.';

  @override
  String get yggdrasilSystemRestart =>
      'Чтобы закрыть порт xVeil на системном адресе Yggdrasil и завершить текущие соединения, перезапустите профиль.';

  @override
  String get meshNeighbours => 'Соседи Yggdrasil';

  @override
  String get meshAutomatic => 'Автоматически';

  @override
  String get meshOnly => 'Только свои';

  @override
  String get meshMixed => 'Сначала свои';

  @override
  String get meshDisclosure =>
      'Если включена Mainline DHT, предложить соседа может любой. Ключ запоминается при первом подключении. Узлы DHT и соседи видят ваш IP.';

  @override
  String get meshPrivate =>
      'Только ваши соседи с заданными ключами, без публичного поиска. После сохранения перезапустите xVeil.';

  @override
  String get meshAddress =>
      'До 8 публичных TCP-адресов, по одному в строке. Формат IPv4:порт#ключ. Открытый ключ — 64 шестнадцатеричных символа в нижнем регистре.';

  @override
  String get meshInvalid => 'Проверьте адрес, порт и открытый ключ.';

  @override
  String get yggdrasilSystemOnly => 'Использовать системный Yggdrasil';

  @override
  String get yggdrasilEmbeddedHint =>
      'Встроенный узел запускается вместе с профилем при разрешённом P2P. Соседний узел видит ваш IP-адрес. Контакты с разрешением P2P видят адрес Yggdrasil этого профиля. После изменения режима перезапустите xVeil.';

  @override
  String get yggdrasilConnected =>
      'Сосед Yggdrasil подключён. После перезапуска устройства собеседника связь с ним может восстанавливаться дольше минуты.';

  @override
  String get yggdrasilWaiting =>
      'xVeil автоматически повторяет попытки подключения к соседу Yggdrasil. До подключения адрес узла не отправляется.';

  @override
  String get yggdrasilStopped =>
      'Встроенный узел остановлен. Проверьте разрешения P2P и заново откройте профиль.';

  @override
  String get yggdrasilEmbeddedMissing =>
      'В этой сборке встроенный узел недоступен. Можно выбрать системный Yggdrasil, тогда контактам будет виден адрес системного узла.';

  @override
  String get inviteYggUnavailable =>
      'Проверьте приглашение, Yggdrasil и разрешение P2P для этого контакта.';

  @override
  String get yggdrasilHint =>
      'Нужны системный Yggdrasil и разрешение P2P. Контакты с разрешением P2P увидят адрес узла Yggdrasil. У разных личностей xVeil на одном узле адрес общий. После изменения перезапустите xVeil.';

  @override
  String get yggdrasilError =>
      'Не удалось прочитать или сохранить настройку Yggdrasil.';

  @override
  String get settingsP2PPolicyNotSaved =>
      'Сейчас применено, но сохранить не удалось — после перезапуска вернётся прежнее';

  @override
  String get settingsP2PPolicyHint =>
      'Разрешает прямой транспорт для звонков, больших медиа, файлов и обмена между устройствами, когда обе стороны согласны.';

  @override
  String get settingsP2PPolicyAnonymousHint =>
      'P2P отключён, пока эта личность использует анонимную маршрутизацию.';

  @override
  String get p2pPolicyAllowAll => 'Разрешить всем';

  @override
  String get p2pPolicyContacts => 'Разрешить контактам';

  @override
  String get p2pPolicySelected => 'Только указанным';

  @override
  String get p2pPolicyDenied => 'Запретить';

  @override
  String get signaturePolicyAsk => 'Спрашивать каждый раз';

  @override
  String get signaturePolicyAuto => 'Подписывать автоматически';

  @override
  String get signaturePolicyRefuse => 'Всегда отказывать';

  @override
  String get settingsKeepNodeBackground => 'Работать в фоне';

  @override
  String get settingsKeepNodeBackgroundHint =>
      'Доставляет сообщения при закрытом окне. Сеанс остаётся в памяти, а при повторном открытии приложение проверяет вход. Появляется постоянное уведомление, расход батареи может вырасти.';

  @override
  String get settingsFolderPanel => 'Панель папок';

  @override
  String get settingsFolderPanelHint => 'Где показывать папки чатов';

  @override
  String get folderPanelLeft => 'Слева (выдвижная)';

  @override
  String get folderPanelRight => 'Справа (выдвижная)';

  @override
  String get folderPanelTop => 'Сверху (полоса)';

  @override
  String get mute30m => '30 минут';

  @override
  String get mute1h => '1 час';

  @override
  String get mute8h => '8 часов';

  @override
  String get mute3d => '3 дня';

  @override
  String get mute1w => 'Неделя';

  @override
  String get mute1mo => 'Месяц';

  @override
  String get muteForever => 'Пока не включу обратно';

  @override
  String get muteCustom => 'Своё время…';

  @override
  String get muteCustomTitle => 'На сколько отключить?';

  @override
  String get muteHoursSuffix => 'часов';

  @override
  String get chatMenuCommunicationSettings => 'Настройки общения';

  @override
  String get chatRouteTitle => 'Связь с собеседником';

  @override
  String get chatRouteRefresh => 'Проверить ещё раз';

  @override
  String get chatRouteOffline =>
      'Нет основной сети. Локальная связь может работать.';

  @override
  String get chatRouteInternet => 'Система подтвердила доступ в интернет.';

  @override
  String get chatRouteUnverified =>
      'Система не подтвердила доступ в интернет через эту сеть.';

  @override
  String get chatRouteAttached =>
      'Сеть подключена. Доступ в интернет неизвестен.';

  @override
  String get chatRouteUnknown => 'Состояние сети неизвестно.';

  @override
  String get chatRouteDirect => 'Есть прямое соединение с собеседником.';

  @override
  String get chatRouteFilesDenied =>
      'Ваши настройки P2P запрещают прямую передачу файлов в этом чате.';

  @override
  String get chatRouteFilesUnknown =>
      'Не удалось проверить разрешение P2P для прямой передачи файлов.';

  @override
  String get chatRouteYgg => 'Есть прямая связь через Yggdrasil.';

  @override
  String get chatRouteNoDirect => 'Прямого соединения с собеседником нет.';

  @override
  String get chatRoutePeersUnknown =>
      'Не удалось проверить прямую связь и реле Veil.';

  @override
  String get chatRouteRelay => 'Есть соединение с реле Veil.';

  @override
  String get chatRouteNoRelay => 'Нет подключения к реле Veil.';

  @override
  String get chatRouteRelayUnknown => 'Роль подключённого узла неизвестна.';

  @override
  String get chatRouteNostrOff =>
      'Запасная связь через Nostr для чата выключена.';

  @override
  String get chatRouteNostrScope =>
      'Через Nostr можно передавать личные сообщения, подтверждения и приглашения временных реле. Для звонков и передачи файлов нужно отдельное соединение.';

  @override
  String get chatRouteGroupsOn =>
      'Вы разрешили передавать через Nostr сообщения групп и каналов, запросы вложений и сведения об их доступности. Собеседнику тоже нужно включить эту настройку. Файлы передаются отдельно.';

  @override
  String get chatRouteGroupsOff =>
      'Для этого контакта вы отключили обмен сообщениями групп и каналов через Nostr.';

  @override
  String get chatRouteEndpointUnknown =>
      'Не удалось проверить разрешение P2P для обмена адресами через Nostr.';

  @override
  String get chatRouteEndpointsOn =>
      'Вы разрешили обмен адресами через Nostr. Для прямого соединения нужны согласие обеих сторон на P2P и доступный адрес.';

  @override
  String get chatRouteEndpointsOff =>
      'Обмен адресами через Nostr выключен. Для прямого соединения нужен другой способ найти адрес собеседника.';

  @override
  String get chatRouteNostrWaiting =>
      'Nostr настроен. За последнюю минуту успешных ответов не было.';

  @override
  String get chatRouteNostrRejected =>
      'Все выбранные реле Nostr отклонили последнюю публикацию. Проверьте настройки реле в этом чате.';

  @override
  String get chatRouteNostrPreparationFailed =>
      'xVeil не удалось подготовить последнюю публикацию для Nostr. Она не отправлена на реле.';

  @override
  String get chatRouteNostrUnconfirmed =>
      'Ни одно реле Nostr не подтвердило последнюю публикацию. xVeil автоматически повторит отправку сообщений из очереди.';

  @override
  String get chatRouteNostrReply =>
      'Реле Nostr успешно ответило за последнюю минуту.';

  @override
  String get chatRouteNostrPausedDirect =>
      'Обмен через Nostr приостановлен, пока есть прямая связь с собеседником.';

  @override
  String get chatRouteNostrPausedRelay =>
      'Обмен через Nostr приостановлен. В этом чате он разрешён только при отсутствии подключённых реле Veil.';

  @override
  String get chatRouteNostrPausedUnknown =>
      'Обмен через Nostr приостановлен, пока xVeil не подтвердит отсутствие подключённых реле Veil. Параллельная отправка в этом чате выключена.';

  @override
  String get chatRouteNostrUnknown =>
      'Не удалось проверить запасную связь через Nostr.';

  @override
  String get chatRouteNoPath =>
      'xVeil повторит отправку сообщений из очереди автоматически. Попросите приглашение временного реле у того, кому доверяете.';

  @override
  String get chatRouteReceipt =>
      'Доставку подтверждает только получатель. xVeil повторит отправку сообщений из очереди автоматически.';

  @override
  String get deviceRouteTitle => 'Связь для синхронизации';

  @override
  String get deviceRouteDirect => 'Есть прямое соединение с этим устройством.';

  @override
  String get deviceRouteAbsent => 'Прямого соединения с этим устройством нет.';

  @override
  String get deviceRouteOff =>
      'Обмен адресами через Nostr для этого устройства выключен.';

  @override
  String get deviceRouteUnverified =>
      'Не удалось подтвердить разрешение на обмен адресами с этим устройством.';

  @override
  String get deviceRouteDenied =>
      'Для обмена адресами нужно разрешить P2P. Проверьте настройки приватности.';

  @override
  String get deviceRouteMesh =>
      'Yggdrasil недоступен. Проверьте сеть. Если меняли настройки узла, заново откройте профиль.';

  @override
  String get deviceRoutePaused =>
      'Обмен адресами через Nostr приостановлен. Уже установленное соединение имеет приоритет.';

  @override
  String get deviceRouteRejected =>
      'Реле Nostr отклонили последнюю публикацию адреса. Проверьте реле, выбранные для этого устройства.';

  @override
  String get deviceRouteUnconfirmed =>
      'Ни одно реле Nostr не подтвердило последнюю публикацию адреса для этого устройства.';

  @override
  String get deviceRoutePreparationFailed =>
      'xVeil не удалось подготовить подписанный адрес для публикации через Nostr.';

  @override
  String get deviceRouteScope =>
      'Для этой пары Nostr служит только для обмена подписанными адресами. Для передачи содержимого файлов и заметок нужна прямая связь или маршрут через Veil. Наличие связи ещё не означает, что синхронизация завершена.';

  @override
  String get deviceRouteWaiting =>
      'Сейчас не видно пути для передачи содержимого файлов и заметок. Проверьте, в сети ли второе устройство.';

  @override
  String get nostrDeviceTitle => 'Адреса устройств через Nostr';

  @override
  String get nostrDeviceHelp =>
      'Включите P2P и Yggdrasil на обоих устройствах. Создайте код на одном и вставьте на другом. Укажите хотя бы одно общее реле wss://. Через Nostr передаются только зашифрованные подписанные адреса. Файлы и заметки идут напрямую.';

  @override
  String get nostrDevicePrivacy =>
      'Передайте код по защищённому каналу. С ним можно прочитать адреса пары, включая IP и порты. Реле видит ваш IP, время и размер событий.';

  @override
  String get nostrDeviceCode => 'Секретный код пары';

  @override
  String get nostrDeviceAllow => 'Разрешить обмен адресами';

  @override
  String get nostrDeviceConflict =>
      'Для этого устройства уже настроен чат Nostr. Сначала удалите его настройку в чате.';

  @override
  String get nostrChatTitle => 'Запасная связь через Nostr';

  @override
  String get nostrChatNoCache =>
      'Срок действия сертификатов контакта истёк или их наличие не подтверждено. Установите прямую связь с собеседником в Veil. xVeil автоматически попробует обновить сертификаты.';

  @override
  String get volTitle => 'Временное реле';

  @override
  String get volReusable => 'Многоразовая личность реле';

  @override
  String get volSingle => 'Одноразовая личность · новый ID при каждом запуске';

  @override
  String get volReuseHelp =>
      'Ключ хранится в зашифрованном профиле на этом устройстве. Повторный запуск быстрее. По ID другие узлы смогут связать ваши сеансы и IP-адреса. При выключении режима ключ сохранится.';

  @override
  String get volCreate => 'Создать и использовать';

  @override
  String get volRotate => 'Заменить личность реле';

  @override
  String get volRotateHelp =>
      'После замены изменится ID реле. Передайте новое приглашение тем, кто подключался по старому. При отмене подготовки прежний ключ сохранится.';

  @override
  String get volSaveHelp =>
      'Подключите питание. Создание ключа может занять больше 15 минут. Реле останется выключенным.';

  @override
  String get volSaved => 'Используется сохранённый ID. Реле выключено.';

  @override
  String get volModeFailed => 'Не удалось прочитать режим реле.';

  @override
  String get volIdle =>
      'Подключитесь по приглашению или помогите другим при сбое сети.';

  @override
  String get volPrepare => 'Подготовить заранее';

  @override
  String get volPrepareHelp =>
      'Создание личности может занять больше 15 минут. Подключите питание и подготовьте её, пока Veil доступен. Порт останется закрытым. Личность хранится в памяти до часа или до закрытия профиля.';

  @override
  String get volReady => 'Личность готова для одного запуска. Реле выключено.';

  @override
  String get volDiscard => 'Удалить подготовленную личность';

  @override
  String get volStarting => 'Запускаем реле…';

  @override
  String get volPreparing =>
      'Создаём личность реле. После отмены вычисления могут продолжаться до завершения подготовки.';

  @override
  String get volRunning =>
      'Реле работает. Передайте приглашение обоим собеседникам.';

  @override
  String get volReturning =>
      'Штатное реле доступно. Остановимся через 30 секунд устойчивой связи.';

  @override
  String get volStopping => 'Останавливаем…';

  @override
  String get volPower =>
      'Реле выключено. Подключите питание и отключите энергосбережение.';

  @override
  String get volRestored => 'Штатное реле доступно.';

  @override
  String get volExpired => 'Срок работы реле истёк.';

  @override
  String get volFailed =>
      'Не удалось выполнить действие. Проверьте сеть и повторите.';

  @override
  String get volStopFailed =>
      'Не удалось подтвердить остановку. Закройте xVeil.';

  @override
  String get volStop => 'Остановить реле';

  @override
  String get volShare =>
      'Адрес должен быть доступен получателям. Через 45 секунд после копирования буфер обмена очистится целиком.';

  @override
  String get volHandover => 'Связать реле при восстановлении сети';

  @override
  String get volHandoverHelp =>
      'Только для этого запуска. Временное реле подключится к одному вернувшемуся штатному реле для передачи сообщений. Оно увидит ваш IP и ID реле.';

  @override
  String get volHost =>
      'Выберите доступный другим IP. Его увидят участники. Требуется внешнее питание. До 8 соединений. В среднем до 1024 кбит/с в каждую сторону без учёта служебного трафика. Возможны краткие превышения. Работает DHT Veil без хранения почты и выхода в интернет.';

  @override
  String get volNoAddress => 'Нет подходящего адреса. Откройте раздел ещё раз.';

  @override
  String get volStart => 'Запустить на срок до 15 минут';

  @override
  String get volTrust =>
      'Вставьте приглашение из доверенного источника. Сверьте IP и ID. Реле увидит ваш IP. До перезапуска узла возможны повторные подключения.';

  @override
  String get volLink => 'Приглашение реле';

  @override
  String get volInvalid => 'Некорректное приглашение';

  @override
  String get volBridge => 'Связать два временных реле';

  @override
  String get volBridgeHelp =>
      'Если у каждой группы своё реле, свяжите их с одной стороны. Второе реле увидит ваш IP и ID реле. До остановки возможны повторные подключения к одному выбранному реле.';

  @override
  String get volBridgeRegistered =>
      'Приглашение передано вашему реле. Проверьте доставку сообщения в другую группу.';

  @override
  String get volJoin => 'Подключиться к этому реле';

  @override
  String get volFind => 'Найти реле собеседника';

  @override
  String get volSend => 'Передать адрес моего реле собеседнику';

  @override
  String get volDisclosure =>
      'Собеседник увидит ваш IP и ID реле. Приглашение действует до конца сеанса, максимум 15 минут. Реле Nostr могут хранить зашифрованную копию дольше.';

  @override
  String get volSent =>
      'Nostr принял зашифрованное приглашение. Попросите собеседника нажать «Найти реле собеседника».';

  @override
  String get volNone =>
      'Действующего приглашения нет. Проверьте настройки Nostr или повторите поиск.';

  @override
  String get volCheck =>
      'Перед подключением сверьте IP и ID. Реле увидит ваш IP. До перезапуска узла возможны повторные подключения.';

  @override
  String get volUnreachable =>
      'Передайте прямое приглашение из настроек временного реле и дождитесь подключения участника с другим ID.';

  @override
  String get volConnected => 'Подключено к проверенному временному реле.';

  @override
  String get volPending =>
      'Соединение пока не подтверждено. Узел может повторять попытки до перезапуска.';

  @override
  String get nostrChatHelp =>
      'Пока Veil доступен, создайте код и передайте его собеседнику в защищённом чате. На обоих устройствах сохраните один код и хотя бы одно общее реле. Нужны действующие сертификаты контактов.';

  @override
  String get nostrChatGroups => 'Группы и сообщества через Nostr';

  @override
  String get nostrChatGroupsHelp =>
      'Включите с обеих сторон. Реле передают зашифрованные обновления групп и каналов, запросы вложений и сведения о доступных копиях. Между вашими связанными устройствами они также передают зашифрованные метаданные облака. Реле видят время и объём обмена. Сами файлы передаются отдельно. Для получения ответов xVeil может держать дополнительное соединение с каждым реле до 30 секунд.';

  @override
  String get nostrChatEndpoints => 'Согласовать P2P через Nostr';

  @override
  String get nostrChatEndpointsHelp =>
      'Разрешите P2P и включите эту настройку у обоих участников. Контакт сможет узнать ваши IP-адреса и порты. Реле получит зашифрованное объявление. Для соединения нужен доступный адрес. При разрешённом обмене xVeil может поддерживать соединение с каждым выбранным реле между опросами для приёма запросов адреса.';

  @override
  String get nostrChatAlongside =>
      'Использовать Nostr и при доступных реле Veil';

  @override
  String get nostrChatAlongsideHelp =>
      'Включите с обеих сторон, если реле Veil доступны, но сообщения не доходят. Пока нет прямой связи с собеседником, xVeil будет также отправлять и получать сообщения через Nostr.';

  @override
  String get nostrChatPrivacy =>
      'При использовании Nostr выбранные реле увидят ваш IP, время, размер и метку переписки. Они могут сохранять зашифрованные данные. Код содержит ID обоих участников.';

  @override
  String get nostrChatCode => 'Код этого чата';

  @override
  String get nostrChatCreate => 'Создать код';

  @override
  String get nostrChatRelays => 'До четырёх адресов wss://, по одному в строке';

  @override
  String get nostrChatError =>
      'Не удалось сохранить настройку. Проверьте код, адреса реле и свободное место в настройках.';

  @override
  String get chatMenuP2P => 'Связь P2P';

  @override
  String get contactP2PFollowGlobal => 'Следовать общей политике';

  @override
  String get contactP2PAllow => 'Разрешить';

  @override
  String get contactP2PDeny => 'Запретить';

  @override
  String get contactP2PHint =>
      '«Разрешить» — сообщения и звонки с этим контактом идут напрямую: намного быстрее, но он видит ваш IP-адрес. Остальные варианты оставляют переписку на релейном пути. Сообщения доходят в любом случае.';

  @override
  String get chatMenuAllowPeerDelete => 'Разрешить собеседнику удалять у меня';

  @override
  String get chatMenuAllowPeerDeleteHint =>
      'Когда включено, их отзыв убирает и вашу копию того сообщения. Очистка всего чата — отдельная настройка.';

  @override
  String get chatMenuUnblock => 'Разблокировать';

  @override
  String get chatMenuClearHistory => 'Очистить историю';

  @override
  String get chatMenuDeleteConversation => 'Удалить переписку';

  @override
  String get chatClearHistoryTitle => 'Очистить историю?';

  @override
  String get chatClearHistoryBody =>
      'Все сообщения этого чата будут стёрты здесь и на ваших других устройствах, а собеседнику уйдёт запрос стереть его копию. Контакт останется, переписку можно продолжить.';

  @override
  String get chatClearHistoryConfirm => 'Очистить';

  @override
  String get chatMsgInfo => 'Сведения о сообщении';

  @override
  String get chatMsgHistory => 'История изменений';

  @override
  String get chatHistoryEmpty => 'Прежних версий нет';

  @override
  String get chatHistoryOriginal => 'Оригинал';

  @override
  String get chatHistoryEdited => 'Изменено';

  @override
  String get msgInfoId => 'Идентификатор';

  @override
  String get msgInfoTime => 'Время';

  @override
  String get msgInfoClaimedSentAt => 'По часам отправителя (не проверено)';

  @override
  String get msgInfoReceivedAt => 'Получено на этом устройстве';

  @override
  String get msgInfoDirection => 'Направление';

  @override
  String get msgInfoStatus => 'Статус';

  @override
  String get msgInfoFile => 'Файл';

  @override
  String get msgInfoSize => 'Размер';

  @override
  String get msgInfoAuthor => 'Автор';

  @override
  String get msgInfoSeq => 'Порядковый номер';

  @override
  String get msgInfoEdited => 'Изменено';

  @override
  String get msgInfoYes => 'Да';

  @override
  String get chatMsgCopyMeta => 'Скопировать с метаданными';

  @override
  String get chatMsgReply => 'Ответить';

  @override
  String get chatMsgForward => 'Переслать';

  @override
  String get chatMsgSelect => 'Выбрать';

  @override
  String get chatMsgDelete => 'Удалить';

  @override
  String get chatMsgDeleteTitle => 'Удалить сообщения?';

  @override
  String get chatReplyingTo => 'Ответ на';

  @override
  String get chatQuoteUnavailable => 'Цитируемое сообщение';

  @override
  String get chatFileLabel => 'Файл';

  @override
  String get chatForwarded => 'Переслано';

  @override
  String chatForwardResult(int retained, int total, int unconfirmed) {
    return 'В целевом чате сохранено $retained из $total. Отправка в сеть не подтверждена для $unconfirmed.';
  }

  @override
  String get chatForwardPrepareFailed =>
      'Не удалось подготовить пересылку. Ничего не переслано.';

  @override
  String get chatYou => 'вы';

  @override
  String chatForwardedFrom(String name) {
    return 'Переслано от $name';
  }

  @override
  String get chatForwardTo => 'Переслать в';

  @override
  String chatMsgDeleteSelectedBody(int count) {
    return 'Удалить $count выбранных сообщений?';
  }

  @override
  String get dirIncoming => 'Получено';

  @override
  String get dirOutgoing => 'Отправлено';

  @override
  String get msgStatusSending => 'Отправляется…';

  @override
  String get msgStatusSent => 'Отправлено';

  @override
  String get msgStatusDelivered => 'Доставлено';

  @override
  String get msgStatusFailed => 'Не доставлено';

  @override
  String get identityPickerTitle => 'Выберите личность';

  @override
  String get identityPickerSubtitle =>
      'В этом хранилище несколько личностей — выберите, от какой действовать.';

  @override
  String get networkTitle => 'Оверлей-сеть';

  @override
  String get networkMeteredEconomyTitle => 'Экономить трафик в лимитной сети';

  @override
  String get networkMeteredEconomyDescription =>
      'Останавливает дополнительный фоновый поиск, когда три ретранслятора готовы принимать ваши данные. Выключите, чтобы искать узлы в обычном режиме.';

  @override
  String get reachOffline => 'Нет соединения с другими узлами Veil';

  @override
  String get reachCannotBeReached =>
      'В сети · Приглашения могут приходить с задержкой';

  @override
  String get localIpcFailureTitle =>
      'Связь приложения с локальным узлом прервана';

  @override
  String get localIpcFailureDetail =>
      'Узлы сети могут оставаться подключёнными, но один или несколько локальных каналов приложения недоступны.';

  @override
  String get localIpcRecover => 'Переподключить локальный узел';

  @override
  String get localIpcRecoverConfirm =>
      'Перезапуск локального узла может прервать активные звонки и передачи. Сохранённые сообщения и файлы останутся.';

  @override
  String get localIpcRecoveryFailed =>
      'Не удалось переподключить локальный узел. Повторите попытку позже.';

  @override
  String get localIpcChat => 'Чаты';

  @override
  String get localIpcCalls => 'Сигнализация звонков';

  @override
  String get localIpcMailbox => 'Офлайн-почта';

  @override
  String get localIpcCloud => 'Доступ к облаку';

  @override
  String get localIpcMedia => 'Звук и видео звонков';

  @override
  String get localIpcSibling => 'Синхронизация устройств';

  @override
  String get localIpcIdle => 'истёк срок неактивности';

  @override
  String get localIpcCapacity =>
      'достигнут лимит прямых потоков, используется другой способ передачи';

  @override
  String get localIpcFiles => 'Передача файлов';

  @override
  String get localIpcEof => 'локальный канал закрыт';

  @override
  String get localIpcIo => 'ошибка локального ввода-вывода';

  @override
  String get localIpcProtocol => 'ошибка локального протокола';

  @override
  String get localIpcWriter => 'локальный отправитель остановлен';

  @override
  String get localIpcQueue => 'локальная очередь отклонила надёжные данные';

  @override
  String get reachNodeDown =>
      'Узел не запущен — нажмите, чтобы увидеть причину';

  @override
  String get reachNoRoute => 'Нет пути в сеть — нажмите, чтобы выбрать';

  @override
  String get networkStatusConnected => 'Подключено';

  @override
  String get networkStatusConnecting => 'Подключение…';

  @override
  String get networkStatusOffline => 'Не в сети';

  @override
  String networkPeers(int count) {
    return '$count узлов';
  }

  @override
  String get settingsTitle => 'Настройки';

  @override
  String get settingsStorage => 'Хранилище и пространства';

  @override
  String get settingsStorageCompact => 'Сжать хранилище';

  @override
  String get settingsStorageCompactBody =>
      'Освободить неиспользуемое место — приложение переоткроется. Сжатие сохраняет только те личности, чьи пароли вы ему дадите, поэтому на следующем шаге нужно назвать каждую в этом контейнере. Неназванное будет отброшено.';

  @override
  String settingsStorageReclaimable(String size) {
    return 'из них $size вернёт сжатие';
  }

  @override
  String settingsStorageBloatTitle(String size) {
    return 'Сжатие освободит примерно $size';
  }

  @override
  String get settingsStorageBloatBody =>
      'Большая часть файла — padding от прошлых записей. Для этого хранилища это нормально, но сам по себе файл не уменьшится. Сожмите его, когда будет удобно.';

  @override
  String get settingsStorageCompactDone => 'Освобождено';

  @override
  String get settingsStorageCompactFailed => 'Не удалось сжать хранилище';

  @override
  String get settingsStorageCompactRepairIncomplete =>
      'Хранилище не сжато: не удалось проверить личности и обновить их список. Исходное хранилище не изменено. Попробуйте ещё раз.';

  @override
  String get settingsStorageAutoCompact => 'Авто-сжатие при разблокировке';

  @override
  String get settingsStorageAutoCompactBody =>
      'Сжимать автоматически, когда контейнер раздувается. Сохраняется только та личность, которой вы разблокировали, — включайте, пока она здесь одна; если появится ещё одна, настройка выключится сама.';

  @override
  String get settingsStorageAutoCompactConfirmTitle =>
      'Здесь только эта личность?';

  @override
  String get settingsStorageAutoCompactConfirmBody =>
      'Автоматическое сжатие перезаписывает контейнер, сохраняя только ту личность, которой вы разблокировали. Всё остальное, что в нём есть — вторая личность, ложный мастер-пароль, пространство под другим паролем — этой перезаписью удаляется: без вопроса и без возврата.\n\nПриложение не может это проверить: контейнер с отрицаемостью устроен так, чтобы не видеть того, к чему ему не дали пароль. Знаете только вы.';

  @override
  String get settingsStorageAutoCompactConfirmAction =>
      'Она здесь одна — включить';

  @override
  String get settingsCompactOffer => 'Предлагать сжатие';

  @override
  String get settingsCompactOfferHint =>
      'Замечать, когда большая часть контейнера — мёртвая набивка, и предлагать её вернуть. Предложение сначала спрашивает пароли всех личностей, поэтому ничего скрытого не теряется.';

  @override
  String get settingsCompactOfferPeriod => 'Спрашивать не чаще';

  @override
  String get settingsCompactOfferThreshold => 'Только если вернётся хотя бы';

  @override
  String get compactOfferTitle => 'Освободить место в хранилище?';

  @override
  String compactOfferBody(String now, String after) {
    return 'Контейнер занимает $now, из них живых данных примерно $after. Сжатие перепишет его без мёртвой набивки.';
  }

  @override
  String get compactOfferApprox =>
      'Не менее этого — другие личности контейнера считаются мёртвыми, пока вы не откроете их ниже.';

  @override
  String get compactOfferPasswordsHint =>
      'Введите пароль КАЖДОЙ личности в этом контейнере. Всё, что здесь не открыто, сжатие удалит.';

  @override
  String get compactOfferPassword => 'Пароль личности';

  @override
  String get compactOfferAdd => 'Открыть и сохранить';

  @override
  String get compactOfferUnknown => 'Этот пароль здесь ничего не открывает';

  @override
  String get compactOfferAlready => 'Уже в списке';

  @override
  String get compactOfferKeeping => 'Будут сохранены';

  @override
  String compactOfferMasterOnly(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count личностей',
      one: 'личности',
    );
    return 'Этот пароль сохраняет только это пространство. У $_temp0 под ним свои пароли — введите каждый, иначе они будут удалены.';
  }

  @override
  String get compactOfferStillNeeded => 'Ещё не открыты — иначе будут удалены:';

  @override
  String get compactOfferRun => 'Сжать';

  @override
  String settingsCompactOfferDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count дней',
      few: '$count дня',
      one: '$count день',
    );
    return '$_temp0';
  }

  @override
  String get settingsStorageLeanPadding => 'Экономить место';

  @override
  String get settingsStorageLeanPaddingBody =>
      'Включено по умолчанию: будущие записи используют меньше padding, поэтому контейнер растет намного меньше. Отключите для более сильной маскировки изменения размера. Применится после переоткрытия приложения.';

  @override
  String get settingsStoragePasswordHint => 'Ваш пароль';

  @override
  String get settingsAppearance => 'Оформление';

  @override
  String get settingsAbout => 'О приложении';

  @override
  String chatSenderIdentity(String name) {
    return 'Отправитель · $name';
  }

  @override
  String get settingsConnectionTitle => 'Подключение';

  @override
  String get settingsConnectionHint => 'Состояние сети, поиск узлов и маршруты';

  @override
  String get settingsLocalSection => 'На этом устройстве';

  @override
  String get settingsIdentitySection => 'Выбранная личность';

  @override
  String get settingsPeerPrivacy => 'Прямые соединения и подписи';

  @override
  String get settingsStorageTuning =>
      'Напоминания об очистке и заполнение контейнера';

  @override
  String get settingsAdvanced => 'Дополнительно';

  @override
  String get settingsAdvancedHint => 'Узлы, маршруты и диагностика';

  @override
  String get updateSectionTitle => 'Обновления';

  @override
  String get desktopChannel => 'Обновления xVeil';

  @override
  String get desktopLauncher =>
      'Для автообновлений запускайте xVeil через xveil-start.';

  @override
  String get desktopTrust =>
      'GitHub увидит ваш IP. Устанавливаются только сборки с подписью разработчика. Перезапуск по кнопке «Обновить».';

  @override
  String get desktopDht =>
      'Разрешить загрузку архивов от пиров через публичную DHT (виден ваш IP)';

  @override
  String get desktopAuto => 'Автоматически скачивать обновления с GitHub';

  @override
  String get desktopRestart => 'Обновить';

  @override
  String get desktopBusy =>
      'Перед перезапуском завершите звонки и передачу файлов.';

  @override
  String get desktopPaused => 'Обновления приостановлены в анонимном режиме';

  @override
  String get updateCheckSwitch => 'Проверять обновления';

  @override
  String get updateCheckHint =>
      'Раз в сутки спрашивает у github.com, есть ли версия новее. Запрос сообщает GitHub, что на этом устройстве стоит xVeil, и с какого адреса.';

  @override
  String get updateCheckChoiceNotSaved =>
      'Выбор не удалось сохранить — после перезапуска он вернётся к прежнему.';

  @override
  String get updateCheckNow => 'Проверить сейчас';

  @override
  String get updateChecking => 'Проверяю…';

  @override
  String get updateUpToDate => 'Установлена последняя версия';

  @override
  String get updateCouldNotCheck => 'Не удалось проверить обновления';

  @override
  String updateAvailable(Object version) {
    return 'Доступна версия $version';
  }

  @override
  String get updateOpenRelease => 'Открыть страницу релиза';

  @override
  String get updateNotChecked => 'Ещё не проверялось';

  @override
  String get settingsLanguage => 'Язык';

  @override
  String get settingsLockNow => 'Заблокировать';

  @override
  String get settingsSwitchIdentity => 'Сменить личность';

  @override
  String get identitySelectionUnreadable =>
      'Не удалось прочитать профиль выбранной личности. Повторите попытку.';

  @override
  String get identitySelectionDamaged =>
      'Профиль выбранной личности повреждён.';

  @override
  String get settingsAddIdentity => 'Добавить личность';

  @override
  String get settingsFiles => 'Файлы';

  @override
  String get settingsFilesHint => 'Лимит авто-загрузки и заблокированные типы';

  @override
  String get fileSettingsTitle => 'Загрузка файлов';

  @override
  String get fileAutoLimit => 'Авто-загрузка до';

  @override
  String get fileAutoLimitHint =>
      'Файлы крупнее — по запросу: вы решаете, загружать ли.';

  @override
  String get fileAlwaysAsk => 'Всегда спрашивать';

  @override
  String get fileBlockedTitle => 'Не загружать автоматически эти типы';

  @override
  String get fileBlockedHint =>
      'Такие всегда ждут вашего нажатия (напр. apk, exe), даже маленькие.';

  @override
  String get fileAddType => 'Добавить тип';

  @override
  String get fileTypeHint => 'Расширение, напр. apk';

  @override
  String get fileDownloadTitle => 'Загрузить файл';

  @override
  String get fileSaveEncrypted => 'Зашифрованное хранилище';

  @override
  String get fileSaveEncryptedHint =>
      'Хранится в приложении, зашифрован на диске';

  @override
  String get fileSavePlain => 'Сохранить на диск (без шифрования)';

  @override
  String get fileSavePlainHint => 'Обычный файл по вашему выбору — без защиты';

  @override
  String get fileSavePlainWarn =>
      'Файл будет сохранён НЕЗАШИФРОВАННЫМ на диске. Его сможет прочитать любой, у кого есть доступ к устройству. Продолжить?';

  @override
  String get fileSavePlainConfirm => 'Сохранить без шифрования';

  @override
  String get fileLargeMode => 'Большие файлы';

  @override
  String get fileLargeModeHint =>
      'Когда загружаете файл, не помещающийся в скрытый том';

  @override
  String get fileLargeModeAsk => 'Спрашивать каждый раз';

  @override
  String get fileCustomSize => 'Свой размер…';

  @override
  String get fileSizeMb => 'Размер в МБ';

  @override
  String get fileDownloading => 'Загрузка';

  @override
  String get fileRequestingResend => 'Запрашиваем файл у отправителя…';

  @override
  String get fileResuming => 'Догрузка…';

  @override
  String get fileDownloadPaused => 'Загрузка приостановлена';

  @override
  String get fileDownloadResumeAction => 'Продолжить загрузку';

  @override
  String get fileDownloadCancelSaveFailed =>
      'Загрузка остановлена. Не удалось сохранить отмену. После перезапуска загрузка может возобновиться.';

  @override
  String get fileGoneAskResend =>
      'У отправителя больше нет этого файла — попросите отправить его заново.';

  @override
  String get addTabNew => 'Новая';

  @override
  String get addTabExisting => 'Существующая';

  @override
  String get addTabCertificate => 'Из сертификата';

  @override
  String get addExistingInfo =>
      'Откройте личность на этом устройстве её паролем. Чаты и настройки останутся на месте.';

  @override
  String get addSpaceLabel => 'Имя в пространстве';

  @override
  String get addSpaceAttach => 'Добавить в пространство';

  @override
  String get addDifferentPasswords =>
      'Задайте разные пароли для личности и пространства.';

  @override
  String get addIdentityTitle => 'Добавить личность';

  @override
  String get addIdentitySubtitle =>
      'Создайте личность с отдельным паролем. Пароль пространства открывает все его личности.';

  @override
  String get addIdentityCurrentName => 'Имя текущей личности';

  @override
  String get addIdentityNewName => 'Имя новой личности';

  @override
  String get addIdentityNewPassword => 'Пароль новой личности';

  @override
  String get addIdentityMasterPassword => 'Пароль пространства';

  @override
  String get addIdentityMasterHint =>
      'При первом добавлении задайте общий пароль пространства. Затем вводите его при добавлении других личностей. Он должен отличаться от паролей личностей.';

  @override
  String get addIdentityCreate => 'Создать';

  @override
  String get addIdentityIncomplete => 'Заполните все поля.';

  @override
  String get addIdentityClash =>
      'Не удалось добавить личность. Проверьте имена и пароли личностей и пространства.';

  @override
  String get addIdentityWorking => 'Добавляем личность…';

  @override
  String get addIdentityAnonymous => 'Анонимная маршрутизация';

  @override
  String get addIdentityAnonymousHint =>
      'Скрыть сетевую активность этой личности через overlay veil, чтобы её нельзя было связать с другими вашими личностями. Медленнее.';

  @override
  String get settingsKeepAllOnline => 'Держать все личности онлайн';

  @override
  String get settingsKeepAllOnlineHint =>
      'Запускать узлы всех личностей сразу: переключение мгновенно, никто не уходит в оффлайн (по умолчанию). Выключите для строгой несвязываемости — всегда-онлайн личности можно связать по общему устройству. Чувствительные личности отмечайте для анонимной маршрутизации.';

  @override
  String get themeTitle => 'Оформление';

  @override
  String get themeSubtitle => 'Выберите вид или принесите свой';

  @override
  String get themeBuiltIn => 'Идут с xVeil';

  @override
  String get themeYours => 'Ваши';

  @override
  String get themeImport => 'Добавить тему, которую прислали';

  @override
  String get themeImportHint =>
      'Вставьте текст, начинающийся с xveil-theme:v1:';

  @override
  String get themeImportBad => 'Это не тема xVeil.';

  @override
  String get themeShare => 'Скопировать эту тему, чтобы поделиться';

  @override
  String get themeShared =>
      'Скопировано. Вставьте в переписку — придёт темой, которую включают одним касанием.';

  @override
  String get themeMake => 'Создать свою';

  @override
  String get themeMakeName => 'Название';

  @override
  String get themeMakeDark => 'Тёмная';

  @override
  String get themeMakeColour => 'Цвет';

  @override
  String get themeMakeSave => 'Использовать эту тему';

  @override
  String get themeMakeBackground => 'Фон';

  @override
  String get themeMakeBackgroundFromSeed => 'Из цвета темы';

  @override
  String get themeBackgroundSafety =>
      'Фон выбирайте любой. Текст и предупреждения сдвинутся ровно настолько, чтобы остаться читаемыми на нём — это не задаёте ни вы, ни тот, кто прислал тему.';

  @override
  String get themeRemove => 'Удалить';

  @override
  String get themeSafety =>
      'Тема задаёт цвет и светлое или тёмное — и больше ничего. Она не может решать, как выглядит предупреждение: остальные цвета выводятся из вашего, поэтому чужая тема сделает приложение непривычным, но не обманчивым.';

  @override
  String get themeInChat => 'Тема оформления';

  @override
  String get themeInChatUse => 'Включить эту тему';

  @override
  String get themeInChatInUse => 'Сейчас включена';

  @override
  String get themeInChatSafety =>
      'Только цвета. Тема не может изменить то, как выглядит предупреждение.';

  @override
  String get themeInChatSampleTheirs => 'Как тебе такое?';

  @override
  String get themeInChatSampleMine => 'Вот так.';

  @override
  String get themeInChatSampleWarning => 'Так выглядит предупреждение';

  @override
  String get avatarHelpTitle => 'Фото профиля';

  @override
  String get settingsRecoverySaved => 'Сертификат сохраняли на этом устройстве';

  @override
  String get settingsRecoveryCheck => 'Сохранение сертификата не подтверждено';

  @override
  String get settingsRecoveryNeedsCopy => 'Одних 24 слов недостаточно';

  @override
  String get settingsRecoveryWords => 'Восстановление по 24 словам';

  @override
  String get settingsRecoveryBackupNeeded => 'Нужна резервная копия';

  @override
  String get settingsRecoveryUnknown =>
      'Не удалось проверить способ восстановления';

  @override
  String get batteryWarning => 'Повышенный расход батареи';

  @override
  String get batteryMining =>
      'Отключим фоновое усиление защиты этой личности. Узел перезапустится, связь ненадолго прервётся.';

  @override
  String get batteryNickname =>
      'Остановим расчёт для никнейма. Чтобы завершить его, запустите расчёт снова в настройках никнейма.';

  @override
  String get batteryOptimize => 'Оптимизировать';

  @override
  String get batteryWaitForCall =>
      'Дождитесь окончания звонка и повторите оптимизацию.';

  @override
  String get batteryFailed =>
      'Не удалось отключить фоновые вычисления. Попробуйте ещё раз.';

  @override
  String get settingsMiningConfirm => 'Включить фоновые вычисления?';

  @override
  String get settingsMiningDetails =>
      'Устройство будет искать более сильное доказательство работы для этой личности. Для обычного общения в xVeil это не требуется и не гарантирует более быстрой связи.\n\nУзел перезапустится. Вычисления нагружают процессор и быстрее разряжают батарею.';

  @override
  String get settingsMiningEnable => 'Включить';

  @override
  String get settingsRecoveryTitle => 'Восстановление этой личности';

  @override
  String get settingsRecoveryByCertificate =>
      'Для восстановления этой личности сохраните сертификат и, если требуется, код восстановления или пароль.';

  @override
  String get settingsRecoveryCertificateMissing =>
      'На этом устройстве нет отметки о сохранении сертификата в файл. Если вы уже сохранили его при создании или на другом устройстве, проверьте, что файл и отдельный код доступны. Если файла нет, сохраните сертификат в разделе «Устройства».';

  @override
  String get settingsRecoveryBundleNoCopy =>
      'Ваши 24 слова открывают ключ этой личности, но не воспроизводят его: половина ключа существует только внутри этого устройства. Выпустите сертификат восстановления, чтобы копия появилась.';

  @override
  String get settingsRecoveryPhraseOnly =>
      'Эта личность выведена из ваших 24 слов, и они восстанавливают её в точности.';

  @override
  String get settingsRecoveryNothing =>
      'Вне этого устройства эту личность не восстановит ничто. Держите архив с личностью или выпустите сертификат восстановления.';

  @override
  String get settingsRecoveryUnavailable =>
      'Не удалось проверить данные восстановления этой личности. Не удаляйте личность и не полагайтесь на одну фразу восстановления. Проверьте наличие сохранённого архива или сертификата восстановления и его секрета.';

  @override
  String get settingsAnonymousRouting => 'Анонимная маршрутизация (onion)';

  @override
  String get settingsAnonymousEnabledHint =>
      'теперь через onion — применится при следующем запуске';

  @override
  String get settingsAnonymousDisabledHint =>
      'больше не через onion — применится при следующем запуске';

  @override
  String get settingsLazyMining => 'Фоновые вычисления (PoW)';

  @override
  String get settingsLazyMiningEnabledHint =>
      'Узел ищет более сильное доказательство работы. Это нагружает процессор и увеличивает расход батареи.';

  @override
  String get settingsLazyMiningDisabledHint =>
      'Увеличивают расход батареи. Для сообщений и звонков не нужны.';

  @override
  String get settingsManageIdentities => 'Управление личностями';

  @override
  String get manageTitle => 'Управление личностями';

  @override
  String get manageActive => 'активна';

  @override
  String get manageAnonOn => 'Анонимная маршрутизация';

  @override
  String get manageAnonOff => 'Выключить анонимность';

  @override
  String get manageBind => 'Привязать существующую';

  @override
  String get manageBindHint =>
      'Добавить уже имеющуюся личность к этому мастеру';

  @override
  String get manageBindBody =>
      'Введите собственный пароль личности, чтобы добавить её к этому мастеру. Личность шерится, а не копируется — она остаётся доступной и по своему паролю.';

  @override
  String get manageBindPassword => 'Пароль личности';

  @override
  String get manageBindLabel => 'Имя в этом мастере';

  @override
  String get manageBindError =>
      'Не удалось привязать — неверный пароль, это мастер, либо такое имя/личность уже здесь.';

  @override
  String get manageUnbind => 'Отвязать от мастера';

  @override
  String get manageUnbindBody =>
      'Убирает личность только из этого мастера. Её пространство НЕ удаляется — она по-прежнему открывается своим паролем и из других мастеров, где числится.';

  @override
  String get manageUnbindLastError =>
      'Нельзя отвязать последнюю личность. Удалите её или очистите все данные.';

  @override
  String get manageDelete => 'Удалить личность';

  @override
  String get manageDeleteBody =>
      'Безвозвратно стирает личность — её ключи, контакты, сообщения и файлы вычищаются из контейнера. Действие необратимо.';

  @override
  String get manageDeleteLastError =>
      'Нельзя удалить последнюю личность. Используйте «Удалить все данные».';

  @override
  String get settingsDecoyMaster => 'Настроить ложный доступ';

  @override
  String get decoyTitle => 'Ложный доступ (под принуждением)';

  @override
  String get decoySubtitle =>
      'Отдельный пароль для доступа только к выбранным ниже личностям.';

  @override
  String get decoyWarning =>
      'Тот, кому вы выдадите этот пароль, увидит ВСЁ содержимое каждой отмеченной личности. Включайте только действительно безопасные.';

  @override
  String get decoyPassword => 'Пароль под принуждением';

  @override
  String get decoyInclude => 'Какие личности показывать под принуждением';

  @override
  String get decoyCreate => 'Создать ложный доступ';

  @override
  String get decoyCreated => 'Ложный доступ создан.';

  @override
  String get decoyPickOne => 'Выберите хотя бы одну личность.';

  @override
  String get decoyClash =>
      'Не удалось создать маскировочный мастер. Повторите попытку или выберите другой пароль.';

  @override
  String get languageSystem => 'Системный';

  @override
  String get chatRequestTitle => 'Контакт хочет связаться с вами';

  @override
  String get actionAccept => 'Принять';

  @override
  String get actionBlock => 'Заблокировать';

  @override
  String get actionOpen => 'Открыть';

  @override
  String get inviteAddContact => 'Добавить контакт';

  @override
  String get inviteShowToContact => 'Покажите это собеседнику';

  @override
  String get inviteTooLarge => 'инвайт слишком большой';

  @override
  String get inviteCopied => 'Инвайт скопирован';

  @override
  String get inviteIsSelf =>
      'Это ваш собственный инвайт — нельзя добавить себя.';

  @override
  String get inviteCopyMine => 'Скопировать мой инвайт';

  @override
  String get identityDetails => 'Детали личности';

  @override
  String get identityPublicKey => 'публичный ключ';

  @override
  String get identityAlgo => 'алгоритм';

  @override
  String get invitePasteTheirs => 'Вставьте инвайт собеседника';

  @override
  String get inviteScanTooltip => 'Сканировать QR камерой';

  @override
  String get scanTitle => 'Сканировать инвайт';

  @override
  String get scanHint => 'Наведите камеру на QR-код инвайта собеседника';

  @override
  String get scanUnavailable => 'Камера недоступна — вставьте инвайт вручную';

  @override
  String get scanNotInvite => 'Этот QR не является инвайтом xVeil';

  @override
  String get scanTorchOn => 'Включить подсветку';

  @override
  String get scanTorchOff => 'Выключить подсветку';

  @override
  String get inviteAddButton => 'Добавить контакт';

  @override
  String get inviteInvalid => 'Это не похоже на инвайт xVeil';

  @override
  String get networkRouteTitle => 'Маршрутизация трафика (Proxy / VPN)';

  @override
  String get networkRouteSubActive => 'Маршрутизация включена';

  @override
  String get networkRouteSubIdle => 'Пустить трафик через veil';

  @override
  String get routeTitle => 'Маршрутизация трафика';

  @override
  String get routeSocks5Title => 'Маршрутизировать мой трафик (SOCKS5)';

  @override
  String get routeSocks5Hint =>
      'Поднять локальный SOCKS5-прокси и пустить его трафик через veil на выходной узел. Направьте на него браузер или системный прокси, чтобы обходить цензуру и скрывать своё местоположение.';

  @override
  String get routeListenLabel => 'Локальный адрес SOCKS5';

  @override
  String get routeListenHint =>
      'Только loopback (например 127.0.0.1:1080) — прокси остаётся приватным для этого устройства.';

  @override
  String get routeListenInvalid =>
      'Укажите loopback host:port, например 127.0.0.1:1080';

  @override
  String get routeExitNodeLabel => 'Node id выходного узла (64-hex)';

  @override
  String get routeExitNodeHint =>
      'node_id выходного узла, которому вы доверяете — например, ваш собственный узел из «Мои узлы».';

  @override
  String get routeExitNodeInvalid => 'Нужен node id из 64 hex-символов';

  @override
  String get routeNeedExit =>
      'Укажите node id выходного узла для маршрутизации';

  @override
  String routeProxyAddress(String addr) {
    return 'Направьте приложения / браузер на $addr';
  }

  @override
  String get routeServeTitle => 'Быть выходным узлом';

  @override
  String get routeServeHint =>
      'Разрешить другим узлам выходить в интернет через этот узел. Больше выходных узлов — устойчивее сеть к цензуре, но трафик будет выглядеть исходящим с этого устройства.';

  @override
  String get routeAllowPrivate => 'Разрешить приватные сети (продвинутое)';

  @override
  String get routeAllowPrivateHint =>
      'Позволить выходному узлу обращаться к loopback / RFC1918 / link-local адресам. На публичном выходном узле держите ВЫКЛ — иначе открывается доступ к внутренним сервисам и облачным metadata-эндпоинтам.';

  @override
  String get routeAppliesNextStart =>
      'Изменения применятся при следующем запуске узла.';

  @override
  String get vpnTitle => 'Системный VPN';

  @override
  String get vpnHint =>
      'Маршрутизирует трафик устройства через выход veil. VPN сам запускает локальный SOCKS5-транспорт; отдельный переключатель SOCKS5 нужен только для прямого доступа к прокси.';

  @override
  String get vpnStatusRunning => 'Пакетный туннель активен';

  @override
  String get vpnStatusStarting => 'Пакетный туннель запускается…';

  @override
  String get vpnStatusStopping => 'Пакетный туннель останавливается…';

  @override
  String get vpnStatusStopped => 'Пакетный туннель остановлен';

  @override
  String get vpnStatusError => 'Ошибка пакетного туннеля';

  @override
  String get vpnStatusUnsupported =>
      'Пакетный туннель недоступен в этой сборке';

  @override
  String get vpnUnsupportedDetail =>
      'В этой сборке платформы ещё нет нативного packet-tunnel engine. SOCKS5 доступен, но xVeil не будет ложно показывать VPN активным.';

  @override
  String get vpnRouteMode => 'Выбор трафика';

  @override
  String get vpnRouteAll => 'Весь трафик';

  @override
  String get vpnRouteInclude => 'Только выбранные подсети';

  @override
  String get vpnRouteExclude => 'Всё, кроме выбранных подсетей';

  @override
  String get vpnApplicationRouting => 'Приложения через VPN';

  @override
  String get vpnApplicationAll => 'Все приложения';

  @override
  String get vpnApplicationOnlySelected => 'Только выбранные приложения';

  @override
  String get vpnApplicationOnlySelectedHint =>
      'Только выбранные Android-приложения входят в туннель; остальные используют обычную сеть.';

  @override
  String get vpnApplicationUnsupported =>
      'Маршрутизация по приложениям доступна на Android. Обычный VPN на iOS/macOS не сообщает исходное приложение; для Linux и Windows потребуется отдельный процессный backend.';

  @override
  String get vpnApplicationSelect => 'Выбрать приложения';

  @override
  String get vpnApplicationNoneSelected => 'Выберите хотя бы одно приложение';

  @override
  String vpnApplicationSelectedCount(Object count) {
    return 'Выбрано приложений: $count';
  }

  @override
  String get vpnApplicationPickerTitle => 'Приложения через VPN';

  @override
  String get vpnApplicationPickerEmpty =>
      'Android не показывает доступных запускаемых приложений.';

  @override
  String get vpnApplicationSearchEmpty =>
      'По этому запросу приложения не найдены.';

  @override
  String vpnApplicationLoadError(Object error) {
    return 'Не удалось получить список приложений: $error';
  }

  @override
  String get oproxyCatalogTitle => 'Выходы oproxy';

  @override
  String get oproxyAddTitle => 'Добавить oproxy';

  @override
  String get oproxyEditTitle => 'Изменить oproxy';

  @override
  String oproxyShareTitle(Object name) {
    return 'Поделиться: $name';
  }

  @override
  String get oproxyShareAdmissionHint =>
      'Ссылка говорит, через какой узел идти. Пустят ли — решается на сервере: добавьте node_id получателя в список разрешённых выхода, иначе по ссылке ему откажут.';

  @override
  String get oproxyShareSend => 'Отправить контакту';

  @override
  String oproxyShareSent(Object name) {
    return 'Отправлено: $name';
  }

  @override
  String get oproxyShareNoContacts => 'Пока некому отправить — нет контактов';

  @override
  String get oproxyShareNotAccepted =>
      'Контакт ещё не подтвердил, поэтому ничего не отправлено';

  @override
  String get oproxyShareSendRefused =>
      'Ссылка не отправлена и не сохранена. Попробуйте снова.';

  @override
  String get oproxyShareSendUnconfirmed =>
      'Ссылка сохранена в чате, но отправка в сеть не подтверждена. Проверьте чат перед повторной отправкой.';

  @override
  String get oproxyName => 'Название';

  @override
  String get oproxyEmpty => 'Сначала добавьте хотя бы один выход oproxy.';

  @override
  String get oproxyNoDefault => 'Дефолтный oproxy не настроен';

  @override
  String oproxyDefaultSummary(Object count) {
    return 'Дефолтная цепочка: выходов — $count';
  }

  @override
  String get oproxyDefaultOrderTitle => 'Дефолтный oproxy и запасные';

  @override
  String get oproxyDefaultOrderAction => 'Настроить основной и запасные';

  @override
  String get oproxyPrimary => 'Основной oproxy';

  @override
  String get oproxyUseDefault => 'Использовать дефолтную цепочку';

  @override
  String get oproxyVpnRouteTitle => 'Цепочка oproxy основного VPN';

  @override
  String oproxyRouteSummary(Object fallbacks, Object primary) {
    return '$primary + запасных: $fallbacks';
  }

  @override
  String oproxyRouteSummaryNoFailover(Object primary) {
    return '$primary — запасные отключены';
  }

  @override
  String get oproxyAutoFailover => 'Автосмена oproxy';

  @override
  String get oproxyAutoFailoverHint =>
      'Новые соединения пробуют следующий выход, если основной не может открыть маршрут. Работающие соединения остаются на текущем выходе.';

  @override
  String get oproxyApplicationRoutesTitle => 'Маршруты приложений через oproxy';

  @override
  String get oproxyApplicationRoutesEmpty =>
      'Для этого VPN не выбраны приложения.';

  @override
  String oproxyApplicationRoutesCount(Object count) {
    return 'Переопределений для приложений: $count';
  }

  @override
  String get vpnIncludedCidrs => 'Включённые подсети';

  @override
  String get vpnExcludedCidrs => 'Исключённые подсети';

  @override
  String get vpnCidrsHint =>
      'Один IPv4- или IPv6-CIDR в строке, например 10.20.0.0/16';

  @override
  String get vpnCidrsInvalid =>
      'Каждый маршрут должен быть корректным IPv4- или IPv6-CIDR';

  @override
  String get vpnIncludedCountries => 'Страны через VPN (GeoIP)';

  @override
  String get vpnExcludedCountries => 'Страны в обход VPN (GeoIP)';

  @override
  String get vpnCountriesHint =>
      'Двухбуквенные коды через пробел или запятую, например KZ, RU. Используется встроенный снимок IPdeny; GeoIP приблизителен.';

  @override
  String get vpnCountriesInvalid =>
      'Используйте двухбуквенные коды стран, например KZ';

  @override
  String get vpnRouteDns => 'Маршрутизировать DNS через VPN';

  @override
  String get vpnRouteDnsHint =>
      'Назначить выбранные DNS-серверы интерфейсу туннеля, чтобы не допустить утечек резолвера.';

  @override
  String get vpnDnsServers => 'DNS-серверы';

  @override
  String get vpnDnsHint => 'Один IPv4- или IPv6-адрес в строке';

  @override
  String get vpnDnsInvalid => 'Каждый DNS-сервер должен быть IP-адресом';

  @override
  String get vpnAllowLan => 'Разрешить локальную сеть';

  @override
  String get vpnAllowLanHint =>
      'Оставить приватные и link-local подсети доступными в обход туннеля.';

  @override
  String get vpnMtu => 'MTU туннеля';

  @override
  String get vpnMtuHint =>
      '1280–9000; 1280 безопасно для маршрутов IPv4 и IPv6';

  @override
  String get vpnMtuInvalid => 'MTU должен быть от 1280 до 9000';

  @override
  String get vpnNeedsListen =>
      'Локальный адрес SOCKS5 должен быть loopback host:port, например 127.0.0.1:1080. VPN слушает на нём сам.';

  @override
  String get vpnStartAlreadyRunning =>
      'Туннель прошлого запуска ещё закрывается. Повторите через мгновение.';

  @override
  String get vpnStartInvalidArgument =>
      'Пакетный движок отверг одну из настроек — проверьте локальный адрес SOCKS5, DNS-серверы и MTU.';

  @override
  String get vpnStartClosed =>
      'Пакетный движок остановлен. Перезапустите приложение и повторите.';

  @override
  String get vpnStartRefused => 'Пакетный движок отказался запускаться.';

  @override
  String get vpnStartWorkersStranded =>
      'Слишком много зависших потоков движка от прежних запусков — новый запуск только добавит. Перезапустите приложение.';

  @override
  String get vpnStartStoppedDuringStartup =>
      'Туннель поднялся и сразу остановился, не пропустив ни байта.';

  @override
  String get vpnStartSelectorMissing =>
      'Android не выдал то, что нужно для маршрутизации по приложениям. Пустите весь трафик или повторите.';

  @override
  String get vpnStartEngineMissing =>
      'В этой сборке нет пакетного движка — системный VPN работать не сможет.';

  @override
  String get vpnNeedsProxy =>
      'Сначала выберите корректный выходной узел. VPN запустит SOCKS5-транспорт автоматически.';

  @override
  String get vpnStart => 'Запустить VPN';

  @override
  String get vpnStop => 'Остановить VPN';

  @override
  String get networkNodesTitle => 'Мои узлы';

  @override
  String get networkNodesSub => 'Добавить узел по SSH, запустить ogate/oproxy';

  @override
  String networkNodesSubCount(int count) {
    return 'Узлов: $count';
  }

  @override
  String get nodesTitle => 'Мои узлы';

  @override
  String get nodesEmpty => 'Пока нет узлов';

  @override
  String get nodesEmptyHint =>
      'Добавьте сервер, который держите как выходной узел / реле — и пускайте через него трафик из «Маршрутизация трафика».';

  @override
  String get nodesAdd => 'Добавить узел';

  @override
  String get nodesAddChoiceTitle => 'Какой узел добавить?';

  @override
  String get nodesAddExisting => 'Добавить готовый узел';

  @override
  String get nodesAddExistingHint =>
      'Сохранить уже установленный узел с известным node id.';

  @override
  String get nodesAddExistingFieldsHint =>
      'Обязательно: название и Node ID. SSH-поля необязательны и нужны только для управления сервером. Пароль или ключ можно сохранить ниже в зашифрованном хранилище xVeil.';

  @override
  String get nodesBootstrapNew => 'Забутстрапить новый узел';

  @override
  String get nodesBootstrapNewHint =>
      'Установить veil на Linux-сервер; node id сохранится автоматически.';

  @override
  String get nodesBootstrapFieldsHint =>
      'Обязательно: название, SSH-хост и SSH-пользователь. Порт по умолчанию — 22. Пароль или ключ можно сохранить ниже; Node ID сохранится после развёртывания.';

  @override
  String get nodesBootstrapContinue => 'Перейти к развёртыванию';

  @override
  String get nodeEdit => 'Изменить узел';

  @override
  String get nodeLabelLabel => 'Название *';

  @override
  String get nodeLabelRequired => 'Введите название';

  @override
  String get nodeIdLabel => 'Node ID (64 hex, необязательно)';

  @override
  String get nodeIdRequiredLabel => 'Node ID (64 hex) *';

  @override
  String get nodeIdHintText =>
      'veil-id узла — чтобы маршрутизировать через него ваш трафик.';

  @override
  String get nodeIdInvalid => 'Нужен node id из 64 hex-символов';

  @override
  String get nodeIdRequired => 'Укажите 64-символьный node id готового узла';

  @override
  String get nodeSshHostLabel => 'SSH-хост (необязательно)';

  @override
  String get nodeSshHostRequiredLabel => 'SSH-хост *';

  @override
  String get nodeSshHostRequired => 'Укажите SSH-хост нового сервера';

  @override
  String get nodeSshPortLabel => 'SSH-порт (по умолчанию 22)';

  @override
  String get nodeSshUserLabel => 'SSH-пользователь (необязательно)';

  @override
  String get nodeSshUserRequiredLabel => 'SSH-пользователь *';

  @override
  String get nodeSshUserRequired => 'Укажите SSH-пользователя нового сервера';

  @override
  String get actionSave => 'Сохранить';

  @override
  String get nodeRemove => 'Удалить узел';

  @override
  String get nodeRemoveConfirm =>
      'Убрать узел из списка? Сам сервер не затрагивается.';

  @override
  String get nodeUseAsExit => 'Использовать как выходной узел';

  @override
  String get nodeUseAsExitDone => 'Назначен выходным узлом SOCKS5';

  @override
  String get nodeNeedsNodeId =>
      'Добавьте node id, чтобы маршрутизировать через этот узел';

  @override
  String get nodeProvision => 'Развернуть узел veil по SSH';

  @override
  String get nodeManage => 'Управление узлом';

  @override
  String get nodeInventory => 'Проверить установку и состояние';

  @override
  String get nodeShareEntry => 'Поделиться входом в сеть';

  @override
  String get nodeShareEntryHint =>
      'Спрашивает узел, как до него достучаться, и отдаёт это. По ссылке узел добавится как ТОЧКА ВХОДА: без контакта, без чата и без сведений о том, кто поделился.';

  @override
  String nodeShareEntryTitle(Object name) {
    return 'Точка входа: $name';
  }

  @override
  String get nodeShareEntryNone =>
      'Узел не назвал адреса, до которого можно дозвониться';

  @override
  String get fleetUpdateTitle => 'Обновление узлов';

  @override
  String get fleetUpdateCheck => 'Проверить узлы';

  @override
  String fleetUpdateApply(Object count) {
    return 'Обновить узлов: $count';
  }

  @override
  String get fleetUpdateCurrent => 'Актуален';

  @override
  String get fleetUpdateUnreachable => 'Не ответил';

  @override
  String get fleetUpdateNothing => 'Обновлять нечего';

  @override
  String get fleetUpdateNotChecked =>
      'Спросите узлы, что на них стоит, и решайте';

  @override
  String get fleetUpdateUnreachableNote =>
      'До них не достучались, поэтому в обновление они не входят:';

  @override
  String get nodeAutoUpdate => 'Обновлять этот узел автоматически';

  @override
  String get nodeAutoUpdateHint =>
      'Сервер раз в сутки проверяет новый релиз veil и ставит его от root, без присмотра. Рекомендуем обновлять осознанно: это доверие тому, кто может выпустить релиз, — отпечаток, который сверяется, публикуется рядом с файлом. Прежний файл сохраняется и возвращается, если узел не поднялся.';

  @override
  String get nodeExitRefusesThisDevice =>
      'Этот выход пока не пускает никого: добавьте node_id этого устройства в proxy.exit.allowed_node_ids на сервере, иначе после обновления узла он будет отказывать всем.';

  @override
  String get nodeInstallUpdate => 'Установить или обновить ПО';

  @override
  String get nodeServices => 'Сервисы';

  @override
  String get nodeAdvancedConfig => 'Расширенная конфигурация';

  @override
  String get nodeServiceStatus => 'Состояние';

  @override
  String get nodeServiceStart => 'Запустить';

  @override
  String get nodeServiceStop => 'Остановить';

  @override
  String get nodeServiceRestart => 'Перезапустить';

  @override
  String get nodeServiceEnable => 'Включить и запустить';

  @override
  String get nodeServiceDisable => 'Остановить и отключить';

  @override
  String get nodeConfigLoad => 'Загрузить с сервера';

  @override
  String get nodeConfigApply => 'Проверить, применить и перезапустить';

  @override
  String get exitAdmissionTitle => 'Кто может выходить через этот узел';

  @override
  String get exitAdmissionNobody =>
      'Никто. Выход включён, а список пуст — он откажет каждому.';

  @override
  String get exitAdmissionOpen =>
      'Открытый выход — им может пользоваться любой узел';

  @override
  String get exitAdmissionAddHint => 'node id (64 шестнадцатеричных знака)';

  @override
  String get exitAdmissionAdd => 'Допустить';

  @override
  String get exitAdmissionInvalid => 'node id — это 64 шестнадцатеричных знака';

  @override
  String get exitAdmissionUnsaved =>
      'Изменено здесь. Нажмите «Применить», чтобы отправить на сервер.';

  @override
  String get exitAdmissionUnreadable =>
      'Конфигурацию не удалось разобрать: список выхода занимает несколько строк или таблица встречается дважды. Отредактируйте текст ниже.';

  @override
  String get nodeConfigNotLoaded =>
      'Перед редактированием загрузите текущий конфиг с сервера.';

  @override
  String get nodeUninstallSoftware => 'Удалить ПО (сохранить данные)';

  @override
  String get nodeDebootstrap => 'Дебутстрап ноды (стереть всё)';

  @override
  String get nodeDebootstrapConfirm =>
      'Это навсегда удалит удалённую личность ноды, состояние, конфиги и всё ПО veil/ogate/oproxy. Введите DELETE для продолжения.';

  @override
  String get nodeDebootstrapType => 'Введите DELETE';

  @override
  String get nodeOperationOutput => 'Вывод сервера';

  @override
  String get nodeOperationRun => 'Выполнить команду';

  @override
  String get nodeSelectServices => 'Выберите сервисы';

  @override
  String get provisionTitle => 'Развёртывание по SSH';

  @override
  String get provisionReleaseSection => 'Релиз veil-cli';

  @override
  String get provisionReleaseTarget => 'Архитектура сервера';

  @override
  String get provisionReleaseTargetX64 => 'x86_64 Linux (переносимый musl)';

  @override
  String get provisionReleaseTargetArm64 => 'ARM64 Linux (переносимый musl)';

  @override
  String get provisionReleaseRefresh => 'Обновить поля с GitHub';

  @override
  String get provisionSourceGithub => 'GitHub-релиз';

  @override
  String get provisionSourceCustom => 'Своя ссылка';

  @override
  String get provisionReleaseLoading => 'Загружаю последний релиз с GitHub…';

  @override
  String provisionReleaseLoaded(String tag) {
    return 'Загружен GitHub-релиз $tag';
  }

  @override
  String provisionReleaseError(String error) {
    return 'Не удалось заполнить с GitHub: $error. Оба значения можно указать вручную.';
  }

  @override
  String get provisionReleaseUrl => 'URL релиза veil-cli';

  @override
  String get provisionReleaseHint =>
      'Заполняется автоматически из официального GitHub-релиза veilnetwork/veil. Для замены выберите «Своя ссылка».';

  @override
  String get provisionCustomReleaseHint =>
      'Укажите прямую HTTPS-ссылку на свой бинарник и его SHA-256 в поле ниже.';

  @override
  String get provisionSha256 => 'SHA-256 для veil-cli';

  @override
  String get provisionSha256Hint =>
      'Обязательно. 64-символьный hex SHA-256, опубликованный вместе с бинарём. Установка на сервере прерывается, если загрузка не совпадает — именно это не даёт подменённому бинарю выполниться от root.';

  @override
  String get provisionRunExit =>
      'Запустить как выходной узел (маршрутизировать через него)';

  @override
  String get provisionComponents => 'Компоненты';

  @override
  String get provisionTransports => 'Входящие транспорты';

  @override
  String get provisionTransportObfs4TcpHint =>
      'Обфусцированный TCP-листенер для устойчивых к блокировкам соединений с пирами.';

  @override
  String get provisionTransportTcpHint =>
      'Обычный TCP-листенер без шифрования на уровне транспорта.';

  @override
  String get provisionTransportTlsHint =>
      'TCP-листенер, защищённый общим TLS-сертификатом ниже.';

  @override
  String get provisionTransportQuicHint =>
      'QUIC-листенер поверх UDP, защищённый общим TLS-сертификатом ниже.';

  @override
  String get provisionTransportWsHint =>
      'Обычный WebSocket. Без сертификата: проходит через HTTP-прокси, но не скрывает содержимое от наблюдателя — ставьте за TLS-фронтом либо берите wss.';

  @override
  String get provisionTransportWssHint =>
      'Защищённый WebSocket-листенер с общим TLS-сертификатом ниже.';

  @override
  String provisionTransportPort(String transport) {
    return 'Порт $transport';
  }

  @override
  String provisionTransportNetwork(String protocol) {
    return 'Сетевой протокол: $protocol';
  }

  @override
  String get provisionTransportCommon => 'Общие настройки транспортов';

  @override
  String get provisionTransportCommonHint =>
      'Эти значения относятся ко всем выбранным входящим транспортам.';

  @override
  String get provisionAdvertiseHost => 'Публичный хост / IP (необязательно)';

  @override
  String get provisionAdvertiseHostHint =>
      'Один публичный адрес объявляется для всех выбранных транспортов; порт у каждого свой.';

  @override
  String get provisionTlsShared => 'TLS-сертификат';

  @override
  String provisionTlsSharedHint(String transports) {
    return 'Используется для: $transports. Выберите, как предоставить сертификат всем выбранным TLS-транспортам.';
  }

  @override
  String get provisionTlsMode => 'Источник сертификата';

  @override
  String get provisionTlsModeExisting => 'Существующие файлы';

  @override
  String get provisionTlsModeAutomatic => 'Автоматически';

  @override
  String get provisionTlsModeSelfSigned => 'Самоподписанный';

  @override
  String get provisionTlsAutomaticName =>
      'Домен или IP (необязательная замена)';

  @override
  String get provisionTlsAutomaticNameHint =>
      'Оставьте пустым, чтобы использовать публичный хост / IP выше. Для домена выпускается Let\'s Encrypt, для IP — самоподписанный сертификат с IP SAN.';

  @override
  String get provisionTlsLetsEncryptHint =>
      'Сертификат Let\'s Encrypt будет запрошен на сервере. Домен должен указывать на этот сервер, а входящий TCP-порт 80 — быть открыт. Продление настраивается автоматически.';

  @override
  String get provisionTlsIpHint =>
      'Для IP здесь недоступен стандартный сценарий Let\'s Encrypt. На сервере будет создан самоподписанный сертификат с этим IP в SAN.';

  @override
  String get provisionTlsUnknownHint =>
      'Укажите домен или IP здесь либо заполните публичный хост / IP выше.';

  @override
  String get provisionTlsEmail => 'Email аккаунта Let\'s Encrypt';

  @override
  String get provisionTlsAgreeTerms =>
      'Я принимаю условия использования Let\'s Encrypt';

  @override
  String get provisionTlsSelfSignedName => 'Домен или IP в сертификате';

  @override
  String get provisionTlsSelfSignedNameHint =>
      'Значение записывается в DNS- или IP-поле Subject Alternative Name сертификата.';

  @override
  String get provisionTlsSelfSignedDays => 'Срок действия в днях (1–3650)';

  @override
  String get provisionTlsSelfSignedHint =>
      'Клиенты должны явно доверять этому самоподписанному сертификату. Приватный ключ создаётся и остаётся на сервере.';

  @override
  String get provisionTlsCert => 'Путь TLS-сертификата на сервере';

  @override
  String get provisionTlsKey => 'Путь приватного TLS-ключа на сервере';

  @override
  String get provisionTlsCa => 'Путь TLS CA на сервере (необязательно)';

  @override
  String provisionComponentUrl(String component) {
    return 'URL релиза $component';
  }

  @override
  String provisionComponentSha(String component) {
    return 'SHA-256 для $component';
  }

  @override
  String get provisionScriptLabel =>
      'Выполнится на сервере под root — проверьте перед запуском:';

  @override
  String get provisionPskMissing =>
      'PSK развёртывания не вшит в эту сборку — узел не сможет войти в сеть. Развёртывание недоступно.';

  @override
  String get provisionRun => 'Выполнить по SSH';

  @override
  String get provisionRunning =>
      'Развёртывание… (майнинг личности может занять время)';

  @override
  String get provisionNeedUrl => 'Укажите https-ссылку на релиз';

  @override
  String get provisionInvalidConfig =>
      'Проверьте обязательные поля релиза, транспортов, портов и TLS';

  @override
  String get provisionAddedPeer => 'Сервер добавлен в список пиров';

  @override
  String provisionPeerFailed(String reason) {
    return 'Не удалось добавить сервер в пиры: $reason';
  }

  @override
  String get provisionAddedProxy => 'oproxy-выход добавлен в список прокси';

  @override
  String get provisionProxyNeedsNodeId =>
      'oproxy установлен, но сервер не сообщил node id — в список прокси его не добавить';

  @override
  String get provisionSavedNodeId => 'node id, сообщённый сервером, сохранён';

  @override
  String get nodeSshConnect => 'Подключиться по SSH';

  @override
  String sshDialogTitle(String host) {
    return 'SSH к $host';
  }

  @override
  String get sshUsePassword => 'Пароль';

  @override
  String get sshUseKey => 'Приватный ключ';

  @override
  String get sshPasswordLabel => 'Пароль';

  @override
  String get sshRemoteConfigEmpty => 'Сервер не вернул читаемый конфиг.';

  @override
  String get sshKeyLabel => 'Приватный ключ (PEM)';

  @override
  String get sshKeyPassphraseLabel => 'Пароль ключа (необязательно)';

  @override
  String get sshCredsNotSaved =>
      'Введённые здесь данные используются один раз. Сохранённые реквизиты меняются в карточке узла.';

  @override
  String get sshCredentialsTitle => 'SSH-аутентификация';

  @override
  String get sshSavedPasswordLabel => 'Сохранённый SSH-пароль (необязательно)';

  @override
  String get sshSavedPasswordHint =>
      'Оставьте поле пустым, чтобы удалить сохранённый пароль.';

  @override
  String get sshCredentialsEncryptedHint =>
      'Пароль и приватный ключ хранятся только внутри зашифрованного контейнера xVeil.';

  @override
  String get sshCredentialsEndpointCleared =>
      'SSH-адрес изменён — сохранённые пароль и ключ очищены для безопасности.';

  @override
  String get sshGenerateEd25519 => 'Сгенерировать ключ Ed25519';

  @override
  String get sshRegenerateEd25519 => 'Сгенерировать новый ключ Ed25519';

  @override
  String get sshSavedEd25519Title => 'Сохранённый ключ Ed25519';

  @override
  String get sshPublicKeyLabel =>
      'Добавьте эту строку в ~/.ssh/authorized_keys на сервере:';

  @override
  String get sshCopyPublicKey => 'Копировать публичный ключ';

  @override
  String get sshPublicKeyCopied => 'Публичный ключ скопирован';

  @override
  String get sshRemoveSavedKey => 'Удалить сохранённый ключ';

  @override
  String get sshUseSavedKeyHint =>
      'Оставьте поле пустым, чтобы использовать сохранённый ключ Ed25519.';

  @override
  String get sshOtherKeyLabel => 'Другой приватный ключ (PEM, только сейчас)';

  @override
  String get sshCredentialRequired => 'Введите пароль или приватный ключ';

  @override
  String get sshCredentialsSaving => 'Сохранение…';

  @override
  String sshCredentialsSaveFailed(String error) {
    return 'Не удалось сохранить SSH-реквизиты: $error';
  }

  @override
  String nodeRegistrySaveFailed(String error) {
    return 'Не удалось сохранить список узлов: $error';
  }

  @override
  String nodeHostKeyNotRemembered(String error) {
    return 'Ключ узла не удалось сохранить: $error. При следующем подключении его снова спросят подтвердить.';
  }

  @override
  String nodeRemoteChangedLocalNot(String error) {
    return 'Сервер изменён, но приложение не смогло это записать: $error';
  }

  @override
  String sshKeyGenerationFailed(String error) {
    return 'Не удалось сгенерировать ключ: $error';
  }

  @override
  String get sshConnectRun => 'Подключиться и проверить';

  @override
  String get sshConnecting => 'Подключение…';

  @override
  String sshDone(String code) {
    return 'Готово (код $code)';
  }

  @override
  String sshError(String err) {
    return 'Ошибка: $err';
  }

  @override
  String get nodeCheckReachable => 'Проверить доступность';

  @override
  String get nodeChecking => 'Проверяем…';

  @override
  String get nodeReachable => 'Доступен';

  @override
  String get nodeUnreachable => 'Недоступен';

  @override
  String get networkExtTitle => 'Расширения (Lua)';

  @override
  String get networkExtSub => 'Загрузка изолированных дополнений';

  @override
  String get networkComingLater => 'Появится в следующих версиях';

  @override
  String get networkFileLimit =>
      'Узел не запустился. xVeil достиг лимита открытых файлов и соединений. Полностью закройте приложение и откройте его снова.';

  @override
  String get networkStatusError => 'Ошибка';

  @override
  String get networkBackgroundTitle => 'Работать в фоне';

  @override
  String get networkBackgroundHint =>
      'Только Android. Узел, прокси и доставка сообщений работают при закрытом окне. Сеанс остаётся в памяти. При повторном открытии приложение проверяет вход. Android показывает постоянное уведомление, расход батареи может вырасти.';

  @override
  String get networkBackgroundAllowTitle => 'Разрешить работу в фоне';

  @override
  String get networkBackgroundAllowBody =>
      'Чтобы сообщения приходили, пока xVeil в фоне, разреши работу без ограничений батареи. На некоторых телефонах (например Xiaomi, Samsung) нужно ДОПОЛНИТЕЛЬНО включить «Автозапуск» / снять ограничения батареи в настройках приложения.';

  @override
  String get networkBackgroundAllowGrant => 'Разрешить';

  @override
  String get networkBackgroundOpenSettings => 'Настройки приложения';

  @override
  String get callBatteryAllowTitle => 'Не прерывать звонки в фоне?';

  @override
  String get callBatteryAllowBody =>
      'Некоторые телефоны останавливают звонок, когда вы уходите из xVeil. Разрешите игнорировать оптимизацию батареи, чтобы звонки продолжались в фоне.';

  @override
  String get networkBackgroundLater => 'Позже';

  @override
  String get peersTitle => 'Подключённые узлы';

  @override
  String get peersSectionActive => 'Активные';

  @override
  String get peersSectionInactive => 'Неактивные';

  @override
  String get peersEmpty => 'Пока нет узлов';

  @override
  String get peersEmptyHint =>
      'Когда ваш узел подключится к другим, они появятся здесь.';

  @override
  String get peerActiveNow => 'активен сейчас';

  @override
  String get peerNeverSeen => 'ещё не подключался';

  @override
  String get peerLastSeenLabel => 'был активен';

  @override
  String get peerDetailsTitle => 'Сведения об узле';

  @override
  String get peerFieldNodeId => 'node_id';

  @override
  String get peerFieldTransport => 'транспорт';

  @override
  String get peerFieldState => 'состояние';

  @override
  String get peerFieldDirection => 'направление';

  @override
  String get peerFieldLastSeen =>
      'последняя активность (по данным этого устройства)';

  @override
  String get peerStateActive => 'Активен';

  @override
  String get peerStateConnecting => 'Подключается';

  @override
  String get peerStateClosed => 'Отключён';

  @override
  String get peerStateUnknown => 'Неизвестно';

  @override
  String get peerDirInbound => 'Входящее';

  @override
  String get peerDirOutbound => 'Исходящее';

  @override
  String get peerDirUnknown => 'Неизвестно';

  @override
  String get timeJustNow => 'только что';

  @override
  String timeMinutesAgo(int n) {
    return '$n мин назад';
  }

  @override
  String timeHoursAgo(int n) {
    return '$n ч назад';
  }

  @override
  String timeDaysAgo(int n) {
    return '$n дн назад';
  }

  @override
  String get peersAddAction => 'Добавить пир';

  @override
  String get peersAddTitle => 'Добавление пира по ссылке';

  @override
  String get peersAddHint =>
      'Вставьте ссылку veil:bootstrap. Узел выдаёт свою командой `veil-cli bootstrap invite`; развёрнутый сервер сохраняется сюда сам.';

  @override
  String get peersAddFieldLabel => 'Ссылка bootstrap';

  @override
  String get peersAddPaste => 'Вставить';

  @override
  String peersAddInvalid(String reason) {
    return 'Это не ссылка bootstrap: $reason';
  }

  @override
  String get peersAddNoTransport =>
      'В ссылке есть личность, но нет адреса — набирать нечего. Такую ссылку добавляют как контакт.';

  @override
  String get peersAddNoNode => 'Узел ещё не запущен';

  @override
  String get peersAddDone => 'Пир добавлен';

  @override
  String peersAddFailed(String reason) {
    return 'Не удалось добавить пир: $reason';
  }

  @override
  String peersAddResolved(String nodeId, String transport) {
    return 'узел $nodeId… через $transport';
  }

  @override
  String get peersShareAction => 'Поделиться узлами входа';

  @override
  String get peersShareTitle => 'Поделиться узлами входа';

  @override
  String get peersShareSubtitle =>
      'Выберите узлы, чтобы дать другу рабочие точки входа в сеть — пригодится, если у него заблокированы узлы по умолчанию. Передаются ТОЛЬКО эти узлы, а не ваша личность.';

  @override
  String get peersShareNone =>
      'Нет известных узлов входа, которыми можно поделиться';

  @override
  String get peersShareSelectOne => 'Выберите хотя бы один узел';

  @override
  String get peersShareGenerate => 'Сформировать ссылку';

  @override
  String get peersShareScanHint =>
      'Пусть собеседник отсканирует это или откроет ссылку в xVeil';

  @override
  String get peerActiveBadge => 'активен';

  @override
  String peersImported(int n) {
    return 'Добавлено узлов входа: $n';
  }

  @override
  String get onboardRepeatPassword => 'Повторите пароль';

  @override
  String get onboardPasswordTitle => 'Придумайте пароль';

  @override
  String get onboardPasswordSubtitle =>
      'Этот пароль открывает ваше пространство на этом устройстве.\nСброса нет.';

  @override
  String get onboardPasswordTooShort => 'Минимум 6 символов';

  @override
  String get onboardPasswordMismatch => 'Пароли не совпадают';

  @override
  String get securityCenterTooltip => 'Безопасность';

  @override
  String get securityCenterAnonymousOn => 'Эта личность работает через onion';

  @override
  String get securityCenterAnonymousOff =>
      'Эта личность работает не через onion';

  @override
  String get securityCenterTitle => 'Безопасность и сеть';

  @override
  String get callStartTooltip => 'Позвонить';

  @override
  String get callAudio => 'Аудиозвонок';

  @override
  String get callVideo => 'Видеозвонок';

  @override
  String get callScreen => 'Демонстрация экрана';

  @override
  String get callIncoming => 'Входящий звонок';

  @override
  String get callDialing => 'Вызов…';

  @override
  String get callConnecting => 'Соединение…';

  @override
  String get callActive => 'В звонке';

  @override
  String get callAccept => 'Принять';

  @override
  String get callDecline => 'Отклонить';

  @override
  String get callEnd => 'Завершить';

  @override
  String get callCancel => 'Отменить';

  @override
  String get callEnded => 'Звонок завершён';

  @override
  String get callMicOn => 'Микрофон вкл';

  @override
  String get callMicOff => 'Микрофон выкл';

  @override
  String get callPeerMicOff => 'Выключил микрофон';

  @override
  String get callCameraOn => 'Камера вкл';

  @override
  String get callCameraOff => 'Камера выкл';

  @override
  String get callDevices => 'Устройства';

  @override
  String get callSettingsAudio => 'Аудио';

  @override
  String get callSettingsVideo => 'Видео';

  @override
  String get callAudioOutput => 'Вывод звука';

  @override
  String get callSpeaker => 'Громкоговоритель';

  @override
  String get callEarpiece => 'Динамик телефона';

  @override
  String get callCameras => 'Камеры';

  @override
  String get callSpeakers => 'Устройства вывода';

  @override
  String get callSystemAudioInput => 'Системный микрофон';

  @override
  String get callSystemAudioOutput => 'Системный выход';

  @override
  String get callMicrophones => 'Микрофоны';

  @override
  String get callDisplays => 'Дисплеи';

  @override
  String get callWindows => 'Окна';

  @override
  String get callNoAudioDevices => 'Аудиоустройства недоступны';

  @override
  String get callNoCaptureDevices => 'Устройства захвата недоступны';

  @override
  String get callDeviceSwitchFailed => 'Не удалось переключить устройство';

  @override
  String get callConnectionFailed => 'Не удалось установить звонок.';

  @override
  String get callSwitchCamera => 'Переключить камеру';

  @override
  String get callScreenOn => 'Показ экрана';

  @override
  String get callScreenOff => 'Показать экран';

  @override
  String get callScreenWaiting => 'Ожидание показа экрана…';

  @override
  String get callScreenPermissionRequired =>
      'Разрешите запись экрана для xveil в Системных настройках и попробуйте снова';

  @override
  String get callOpenScreenSettings => 'Открыть настройки';

  @override
  String get groupCallOngoing => 'Идёт групповой звонок';

  @override
  String get groupCallJoinAction => 'Присоединиться';

  @override
  String get callVideoPaused => 'Видео приостановлено';

  @override
  String get callVideoWaiting => 'Ожидание видео…';

  @override
  String get callPathOnion => 'Анонимно (onion)';

  @override
  String get callPathRelay => 'Через реле';

  @override
  String get callPathP2P => 'Напрямую (P2P)';

  @override
  String get callPathNoDirectSession => 'нет прямой связи';

  @override
  String get groupCallTitle => 'Групповой звонок';

  @override
  String get groupCallIncoming => 'Входящий групповой звонок';

  @override
  String get groupCallPlatformUnavailable =>
      'На этой платформе недоступны групповые звонки и голосовые каналы.';

  @override
  String get groupCallStartAudio => 'Начать групповой аудиозвонок';

  @override
  String get groupCallConnectionFailed =>
      'Не удалось подключиться к групповому звонку.';

  @override
  String get groupCallStartVideo => 'Начать групповой видеозвонок';

  @override
  String get callRequireP2P =>
      'Разрешите P2P для этого контакта в настройках чата.';

  @override
  String get callLocalBusy => 'Уже активен другой звонок';

  @override
  String get callMediaStopping =>
      'xVeil ещё освобождает микрофон и камеру после предыдущего звонка. Попробуйте ещё раз через несколько секунд.';

  @override
  String get groupCallLeave => 'Выйти из звонка';

  @override
  String get groupCallEndEveryone => 'Завершить для всех';

  @override
  String get groupCallMinimize => 'Свернуть групповой звонок';

  @override
  String get groupCallExpand => 'Открыть групповой звонок';

  @override
  String get settingsNickname => 'Никнейм';

  @override
  String get settingsNicknameHint => 'Занять @имя, по которому вас найдут';

  @override
  String get videoPlayError => 'Не удалось воспроизвести видео';

  @override
  String get videoPlayUnsupported =>
      'Встроенный декодер не поддерживает этот формат. В Linux системные кодеки GStreamer могут добавить поддержку других форматов.';

  @override
  String get emojiSearchHint => 'Поиск эмодзи';

  @override
  String get chatEmojiTooltip => 'Эмодзи';

  @override
  String get chatMoreActions => 'Дополнительные действия';

  @override
  String get composerCamera => 'Камера';

  @override
  String get composerUploadPhoto => 'Загрузить фото';

  @override
  String get composerUploadVideo => 'Загрузить видео';

  @override
  String get composerUploadFile => 'Загрузить файл';

  @override
  String get composerPoll => 'Опрос';

  @override
  String get composerLocation => 'Местоположение';

  @override
  String get composerPlanned => 'Планируется';

  @override
  String get composerGif => 'GIF';

  @override
  String get composerGifLocal => 'Выбрать GIF с устройства';

  @override
  String get composerGifPrivacy =>
      'Без внешнего GIF-поиска: запрос не покидает xVeil.';

  @override
  String get composerCameraUnavailable =>
      'Съёмка камерой недоступна на этом устройстве';

  @override
  String get nicknameTitle => 'Никнейм';

  @override
  String get nicknameIntro =>
      'Никнейм — публичное @имя в сети veil, указывающее на эту личность. Занятие имени требует доказательства работы: короткие имена стоят заметно дороже. Имя можно перехватить строго бо́льшей работой, поэтому своё можно усиливать в любой момент.';

  @override
  String get nicknameFieldLabel => 'Имя (a–z, 0–9, _)';

  @override
  String get nicknameCheck => 'Проверить доступность';

  @override
  String get nicknameFree => 'Свободно';

  @override
  String get nicknameMineVerdict => 'Уже ваше';

  @override
  String nicknameTakenWeight(String weight) {
    return 'Занято — вес защиты $weight';
  }

  @override
  String get nicknameClaim => 'Занять имя';

  @override
  String get nicknameNoIdentityKeyHere =>
      'На этом устройстве нет копии ключа личности, поэтому занять имя для неё отсюда нельзя. Займите с устройства, которое держит личность, или сначала перенесите сюда её сертификат восстановления.';

  @override
  String get nicknameMiningLabel => 'Майнинг доказательства работы…';

  @override
  String nicknameMiningStats(String weight, String target, String hashes) {
    return 'вес $weight / $target · $hashes хешей';
  }

  @override
  String get nicknamePublishing => 'Публикация…';

  @override
  String get nicknameWeightExplain =>
      'Вес защиты — суммарное доказательство работы (PoW), закреплённое за именем: показан актуальный вес из сети. Чтобы перехватить имя, нужно вычислить строго больше — «Усилить» повышает цену перехвата.';

  @override
  String nicknameOwnedTakenOver(String weight) {
    return 'Имя перехвачено более тяжёлой работой (вес соперника $weight). «Усилить» вернёт имя, намайнив строго больше.';
  }

  @override
  String nicknameOwnedWeight(String weight) {
    return 'Вес защиты $weight';
  }

  @override
  String get nicknameTopUp => 'Усилить (майнить ещё)';

  @override
  String get nicknameClaimed => 'Имя опубликовано';

  @override
  String get nicknameNotFound => 'Имя не найдено в сети';

  @override
  String get nicknameIsSelf => 'Это имя указывает на вас';

  @override
  String get nicknameOwnerChanged =>
      'Имя сменило владельца в сети. Контакт по-прежнему указывает на человека, которого вы добавили.';

  @override
  String get settingsDevices => 'Мои устройства';

  @override
  String get settingsDevicesHint =>
      'Связать, проверить или отозвать устройства этой личности';

  @override
  String get devicesThisDevice => 'Это устройство';

  @override
  String get devicesNoGroup => 'Другие устройства пока не связаны';

  @override
  String get devicesLinkNew => 'Связать новое устройство';

  @override
  String get devicesJoinExisting => 'Присоединиться к существующему';

  @override
  String get devicesPairQrHint =>
      'На новом устройстве выберите «Сканировать».\nОтсканируйте этот QR-код или вставьте код привязки.';

  @override
  String get devicesPairLanUnavailable =>
      'Код недоступен. Откройте экран заново или выберите «Сканировать».';

  @override
  String get devicesPairCannotReach =>
      'Устройство не отвечает. Проверьте подключение к Veil или общей локальной сети и отсканируйте QR-код снова.';

  @override
  String get devicesPairQrExpires =>
      'Код действует 10 минут. Если срок истёк, откройте экран заново.';

  @override
  String devicesPairRequest(String device, String code) {
    return 'Телефон $device просит доступ. Сверочный код: $code';
  }

  @override
  String get devicesPairCompare =>
      'Сравните коды на обоих устройствах. Если они совпадают, подтвердите привязку.';

  @override
  String get devicesPairCodesMatch => 'Коды на обоих устройствах совпадают';

  @override
  String get devicesPairTabShow => 'Показать QR';

  @override
  String get devicesPairTabScan => 'Сканировать';

  @override
  String get devicesPairReplyHint =>
      'Когда другое устройство подтвердит привязку, отсканируйте его ответный QR-код или вставьте код ниже.';

  @override
  String get devicesPairReplyScan => 'Сканировать ответный QR-код';

  @override
  String get devicesPairSending =>
      'Добавление подтверждено. Ждём, пока телефон получит настройку, затем отправим зашифрованную историю.';

  @override
  String get devicesPairManualFallback => 'Если телефон не получил настройку';

  @override
  String get devicesPairScanHint =>
      'На другом устройстве откройте\n«Мои устройства» → «Связать новое устройство».\nОтсканируйте QR-код или вставьте код привязки.';

  @override
  String get devicesPairScan => 'Сканировать QR-код устройства';

  @override
  String devicesPairWait(String code) {
    return 'Сверочный код — $code. Сравните его на обоих устройствах и подтвердите привязку на другом устройстве.';
  }

  @override
  String get devicesPhrase => 'Фраза восстановления';

  @override
  String get devicesPhraseHint =>
      'Фраза расшифрует суверенный ключ только для этого действия и не сохранится.';

  @override
  String get devicesRecoveryCode => 'Код восстановления';

  @override
  String get devicesRecoveryCodeHint =>
      'Код расшифрует сертификат восстановления только для этого действия и не сохранится.';

  @override
  String get devicesTargetInvite => 'Приглашение нового устройства';

  @override
  String get devicesTargetInviteHint =>
      'На новом устройстве выберите «Показать QR».\nОтсканируйте его QR-код или вставьте приглашение.';

  @override
  String get devicesShowMyInvite =>
      'На другом устройстве откройте\n«Мои устройства» → «Связать новое устройство».\nВыберите «Сканировать» и отсканируйте этот QR-код или вставьте скопированное приглашение.';

  @override
  String get devicesPrepare => 'Подготовить защищённую связку';

  @override
  String get devicesHistoryHeavyMedia =>
      'Загрузить также тяжёлые медиа из истории';

  @override
  String get devicesHistoryHeavyMediaHint =>
      'Файлы больше порога автозагрузки придут вместе с историей в ближайшие 24 часа. Если выключено — останутся ссылками и скачаются при открытии.';

  @override
  String get devicesAdoptionQrTitle => 'Отсканируйте на новом устройстве';

  @override
  String get devicesAdoptionQrHint =>
      'Оставьте этот экран открытым. На новом устройстве отсканируйте или вставьте этот код. Когда новое устройство будет готово, отправьте зашифрованную настройку отсюда.';

  @override
  String get browserLinkQr => 'Показать серию QR-кодов для браузера';

  @override
  String get browserLinkQrHint =>
      'В браузере нажмите «Сканировать ответ». Держите камеру перед экраном, пока она не считает все части.';

  @override
  String get devicesQrTooLarge =>
      'Этот код слишком длинный для QR-кода. Скопируйте его и вставьте на другом устройстве или отправьте зашифрованную настройку по сети.';

  @override
  String get devicesSendSetup => 'Новое устройство готово — отправить';

  @override
  String get devicesSetupSent => 'Зашифрованная настройка отправлена';

  @override
  String get devicesJoinToken => 'Код привязки';

  @override
  String get devicesWaitTitle => 'Готово к приёму';

  @override
  String get devicesWaitHint =>
      'На существующем устройстве нажмите «отправить». Этот экран завершится автоматически.';

  @override
  String get devicesJoined => 'Устройство связано';

  @override
  String get devicesInvalidToken =>
      'Некорректный или чужой код настройки устройства';

  @override
  String get devicesExpiredToken => 'Срок действия кода истёк';

  @override
  String get devicesRevoke => 'Отозвать устройство';

  @override
  String get devicesSecretDidNotFit =>
      'Этот секрет не открыл личность. Проверьте, не пропущено ли слово и нет ли опечатки — пробелы и заглавные буквы значения не имеют.';

  @override
  String devicesPhraseWordCount(int count, int total) {
    return '$count из $total слов';
  }

  @override
  String get onboardCertFreshTitle => 'Сохраните доступ к личности';

  @override
  String get onboardCodeRandom => 'Случайный';

  @override
  String get onboardCodeCustom => 'Свой код';

  @override
  String get onboardCodeNone => 'Без кода';

  @override
  String get onboardCodeRepeat => 'Повторите код восстановления';

  @override
  String get onboardCodeMismatch => 'Коды не совпадают';

  @override
  String get onboardCodeRules =>
      'Не менее 12 символов, до 256 байт. Сбросить код нельзя.';

  @override
  String get onboardCodeSaved =>
      'Сертификат защищён вашим кодом восстановления.';

  @override
  String get onboardUseFile => 'Использовать сертификат без кода';

  @override
  String get onboardLocalPassword =>
      'Этот пароль открывает приложение на этом устройстве.\nОн не заменяет код восстановления.';

  @override
  String get onboardCertFreshWhy =>
      'Сохраните сертификат. Если выберете код восстановления, храните его отдельно от файла.';

  @override
  String get onboardCertFreshFailed =>
      'Создать личность на этом устройстве не удалось, поэтому она и не создана. Ничего не записано. Вернитесь и попробуйте снова; если повторяется — эта сборка не может добраться до компонента, который делает ключи.';

  @override
  String get onboardCertFreshMustSave =>
      'Сначала сохраните сертификат в файл. Он существует только на этом экране, и больше ничто эту личность не восстановит.';

  @override
  String get onboardCertTitle => 'Путь назад, если потеряны все устройства';

  @override
  String get onboardCertWhy =>
      'Эта личность названа ключом из двух половин. Ваши 24 слова задают одну; вторая берётся случайно и существует только в сертификате восстановления. Одни слова этот адрес НЕ вернут: восстановление без сертификата даёт другую личность, и никто из знающих вас до неё не достучится. Сделайте сертификат сейчас.';

  @override
  String get onboardCertRolePhrase =>
      '24 слова — половина ключа и пароль к сертификату. Сами по себе они восстанавливают ДРУГУЮ личность, не эту.';

  @override
  String get onboardCertRoleFile =>
      'Сертификат — единственная полная копия ключа. Только он возвращает тот адрес, который есть у ваших контактов.';

  @override
  String get onboardCertRoleCode =>
      'Код отпирает сертификат. Храните его ОТДЕЛЬНО от файла: вместе они — вся личность целиком.';

  @override
  String get onboardCertCreate => 'Создать сертификат';

  @override
  String get onboardCertSkip => 'Не сейчас';

  @override
  String get onboardCertContinue => 'Готово — дальше';

  @override
  String get onboardCertLater =>
      'Это можно сделать позже: Настройки → Устройства → «Создать сертификат восстановления». Там спросят те 24 слова, которые вы сохранили. Пока сертификата нет, потеря всех устройств — это потеря этой личности — одни слова её не вернут.';

  @override
  String get onboardCertFailed =>
      'Сертификат создать не удалось. Его можно сделать позже: Настройки → Устройства.';

  @override
  String get onboardCertNotSavedYet =>
      'Сохраните файл, прежде чем идти дальше. Он существует только на этом экране, и это единственная копия половины вашего ключа.';

  @override
  String get onboardRestoreCertificateBody =>
      'Вы вернёте прежний адрес личности. Для переноса истории чатов нужен архив или другое устройство.';

  @override
  String get onboardRestorePickCertificate => 'Выбрать файл сертификата';

  @override
  String get onboardRestoreCertificateFromFile => 'Выбран из файла';

  @override
  String get onboardRestoreCertificateAnother => 'Выбрать другой';

  @override
  String onboardRestoreCertificateChosen(String id) {
    return 'Сертификат личности $id…';
  }

  @override
  String get onboardRestoreCodeLabel => 'Код восстановления';

  @override
  String get onboardRestoreCodeHint =>
      'Введите свой код или код, который создал xVeil.';

  @override
  String get onboardRestorePasteCertificate => 'Или вставьте сертификат';

  @override
  String get onboardRestorePasteCertificateHint =>
      'Текст, начинающийся с xveil-recovery:v1: или xveil-recovery:v2: — переносы строк и подпись перед ним не мешают.';

  @override
  String get onboardRestoreCodeRefused =>
      'Код не подошёл. Проверьте код и выбранный сертификат.';

  @override
  String get onboardRestoreCertificateSubmit => 'Восстановить по сертификату';

  @override
  String get onboardRestoreCertificateBad =>
      'Этот файл не сертификат восстановления xVeil или повреждён.';

  @override
  String get onboardContainerInUse =>
      'Этот пароль открывает контейнер, который уже есть на этом устройстве, и в нём есть личность. Вернитесь и выберите «Открыть контейнер, который уже на этом устройстве» — настройка поверх заменила бы эту личность, и вернуть её было бы нельзя.';

  @override
  String get onboardOpenExisting =>
      'Открыть контейнер, который уже на этом устройстве';

  @override
  String get onboardOpenExistingSub =>
      'Если настройка была начата заново, данные никуда не делись и открываются своим паролем';

  @override
  String get onboardOpenExistingBody =>
      'Переход к созданию или восстановлению личности не удаляет данные.\nВведите пароль контейнера, который уже есть на этом устройстве.\nЕсли контейнера нет или пароль неверный, ничего не откроется.\nЭтот экран не говорит, есть ли личность и можно ли её открыть.';

  @override
  String get onboardOpenExistingSubmit => 'Открыть';

  @override
  String get onboardOpenExistingFailed =>
      'Этот пароль ничего не открыл на этом устройстве.';

  @override
  String get onboardRestoreFromArchive => 'Восстановить из архива';

  @override
  String get onboardRestoreFromArchiveSub =>
      'Файл, записанный этой личностью на другом устройстве, вместе с личностью';

  @override
  String get onboardArchiveTitle => 'Снова стать этим устройством';

  @override
  String get onboardArchiveBody =>
      'Выберите архив, записанный с галочкой «Включить личность». Личность эта установка возьмёт из него сейчас; переписка и файлы вольются потом, из того же файла.';

  @override
  String get onboardArchivePick => 'Выбрать архив';

  @override
  String onboardArchiveChosen(String id, String when) {
    return 'Личность $id…, записан $when';
  }

  @override
  String get onboardArchiveNoIdentity =>
      'В этом архиве нет личности. Восстановитесь сертификатом или 24 словами, а затем влейте этот файл в Настройках → Перенос данных.';

  @override
  String get onboardArchiveBad => 'Этот файл не архив xVeil или повреждён.';

  @override
  String get onboardArchivePasswordLabel => 'Пароль архива';

  @override
  String get onboardArchiveSecretPhrase => '24 слова этой личности';

  @override
  String get onboardArchiveSecretWhy =>
      'Архив везёт ключ личности запертым. Это секрет, который его открывает, — не пароль архива: тот распаковывает только файл.';

  @override
  String get onboardArchiveNoCredential =>
      'В этом архиве есть только ключ устройства. Если у прежнего устройства был отдельный ключ личности, архив её не восстановит. Проверьте, что это нужный адрес, или восстановитесь из сертификата восстановления личности.';

  @override
  String get onboardArchiveIdentityMismatch =>
      'Адрес в архиве не совпадает с конфигурацией устройства или данными восстановления. Такой архив не восстановит указанную личность. Выберите другой архив или восстановитесь из сертификата восстановления.';

  @override
  String onboardArchiveLegacyOwner(String address) {
    return 'Этот старый архив указывает адрес устройства, а не личности. Данные восстановления открывают личность с адресом $address. Продолжайте только если это та личность, которую вы хотите восстановить.';
  }

  @override
  String get onboardArchiveUnlock => 'Открыть этот архив';

  @override
  String get onboardArchiveContinue => 'Взять личность из этого архива';

  @override
  String get onboardArchiveMergeLater =>
      'Переписки здесь пока нет. Откройте Настройки → Аккаунт → Перенос данных → Импорт и выберите тот же архив, чтобы влить её.';

  @override
  String devicesRevokeTitle(String device) {
    return 'Отозвать $device?';
  }

  @override
  String get devicesRelinkRevoked =>
      'Это устройство было отозвано. Его старому ключу больше нет доверия — сбросьте устройство и привяжите его с новым ключом.';

  @override
  String get devicesRevokeKeyStillCertified =>
      'Не отозвано: документ личности всё ещё заверяет ключ этого устройства. Повторите с удостоверением, которому принадлежит личность.';

  @override
  String get devicesRevokeFailed => 'Не удалось завершить отзыв устройства.';

  @override
  String get devicesRevokePublishFailed =>
      'Устройство удалено локально. Публикация отзыва в сети ещё не подтверждена.';

  @override
  String get devicesIdentityRefreshTimedOut =>
      'Истекло время ожидания подтверждения документа личности от узла. Повторите попытку.';

  @override
  String get devicesDocumentNotAmended =>
      'Не связано: документ личности не удалось обновить, поэтому устройство не добавлено. Повторите с удостоверением, которому принадлежит эта личность.';

  @override
  String get devicesOperationFailed =>
      'Не удалось завершить привязку устройства';

  @override
  String get devicesCancelPending => 'Отменить ожидание';

  @override
  String get devicesRecoverySection => 'Если потеряны все устройства';

  @override
  String get devicesCreateRecovery => 'Создать сертификат восстановления';

  @override
  String get devicesCreateRecoveryHint =>
      'Сохранит тот же суверенный node ID при потере всех связанных устройств';

  @override
  String get devicesRecover => 'Восстановить реестр устройств';

  @override
  String get devicesRecoverHint =>
      'На чистом реестре используйте сертификат и отдельно сохранённый код';

  @override
  String get devicesCertificate => 'Сертификат восстановления';

  @override
  String get devicesCertificateHint =>
      'Вставьте полный сертификат восстановления (v1 или v2).';

  @override
  String get devicesCertificateReady => 'Сертификат восстановления создан';

  @override
  String get devicesCertificateWarning =>
      'Тот, у кого есть оба значения, управляет вашей суверенной идентичностью устройств. Храните сертификат и код раздельно. Код показан только сейчас.';

  @override
  String get devicesCopyCertificate => 'Копировать сертификат';

  @override
  String get devicesSaveCertificateInFolder =>
      'Выбрать папку и сохранить .xvrc';

  @override
  String get devicesSaveCertificate => 'Сохранить в файл';

  @override
  String get devicesNoBackupTitle => 'Проверьте копию сертификата';

  @override
  String get devicesRosterUnavailable =>
      'Не удалось загрузить список устройств.';

  @override
  String get deviceDelegationExpiredHeadline =>
      'Срок свидетельства истёк по часам устройства';

  @override
  String get deviceDelegationExpiredDetail =>
      'По часам этого устройства срок свидетельства о принадлежности к личности истёк. Сначала проверьте дату и время. Если они верны, даже доступные узлы отклонят просроченное свидетельство. Для его продления введите секрет восстановления личности, а не пароль разблокировки приложения.';

  @override
  String get deviceDelegationClockChangedTitle => 'Проверьте дату и время';

  @override
  String get deviceDelegationClockChangedBody =>
      'Дата на устройстве могла быть неверной уже при запуске. Проверьте показания перед продлением. Если дата или время неверны, отмените продление, исправьте часы и перезапустите xVeil.';

  @override
  String get deviceDelegationClockConfirm => 'Подтвердить дату и время';

  @override
  String get deviceDelegationNotYetValidHeadline =>
      'Свидетельство ещё не действует по часам устройства';

  @override
  String get deviceDelegationNotYetValidDetail =>
      'По времени этого устройства подписанное свидетельство ещё не вступило в действие. Проверьте дату и время; включите автоматическую синхронизацию часов, если она доступна. Исправьте часы перед продлением свидетельства.';

  @override
  String get deviceDelegationUnavailableHeadline =>
      'Не удалось проверить свидетельство устройства';

  @override
  String get deviceDelegationTimeUnavailableHeadline =>
      'Время для проверки сертификата не подтверждено';

  @override
  String get deviceDelegationTimeUnavailableDetail =>
      'Veil ждёт подтверждённый интервал времени для проверки сертификата устройства. Проверка повторится автоматически.';

  @override
  String get deviceDelegationUnavailableDetail =>
      'Не удалось прочитать или подтвердить свидетельство для этой личности и устройства. Это не означает, что узлы сети недоступны. Проверьте раздел «Мои устройства».';

  @override
  String get identityMaterialUnavailableDetail =>
      'Не удалось восстановить сохранённые данные личности для запуска узла. Узел не запущен, чтобы не подключаться под другим адресом. Сохраните локальные данные и восстановите личность из сохранённого архива или сертификата восстановления.';

  @override
  String get deviceDelegationRecoveryUnavailable =>
      'Не удалось прочитать данные восстановления личности. Проверьте их перед повторным продлением свидетельства.';

  @override
  String get deviceDelegationRenewedRestart =>
      'Продлённое свидетельство сохранено, но работающий узел его не подтвердил. Перезапустите xVeil, чтобы применить изменения.';

  @override
  String get devicesDelegationExpiringTitle => 'Это устройство пора продлить';

  @override
  String get devicesDelegationExpiringBody =>
      'Его свидетельство о принадлежности скоро истечёт. Введите секрет один раз — устройство сохранит и ключ, и адрес.';

  @override
  String get devicesRenewNow => 'Продлить';

  @override
  String get devicesRenewed => 'Продлено. За устройство снова ручаются.';

  @override
  String get devicesRenewFailed =>
      'Продлить не удалось. Проверьте секрет и попробуйте ещё раз.';

  @override
  String get devicesNoBackupBody =>
      'На этом устройстве нет отметки о сохранении сертификата в файл. Если файл уже есть, проверьте его и отдельно сохранённый код. Иначе нажмите здесь, чтобы сохранить сертификат.';

  @override
  String get devicesCertificateSaved =>
      'Сохранено. Храните код восстановления или пароль отдельно от сертификата.';

  @override
  String get devicesLoadCertificate => 'Загрузить из файла';

  @override
  String get devicesCopyCode => 'Копировать код восстановления';

  @override
  String devicesCertificateCopiedClears(int seconds) {
    return 'Сертификат скопирован. Буфер обмена очистится через $seconds с.';
  }

  @override
  String devicesCodeCopiedClears(int seconds) {
    return 'Код восстановления скопирован. Буфер обмена очистится через $seconds с.';
  }

  @override
  String devicesTokenCopiedClears(int seconds) {
    return 'Токен настройки скопирован. Буфер обмена очистится через $seconds с.';
  }

  @override
  String get devicesRecovered =>
      'Реестр устройств восстановлен с прежним суверенным node ID';

  @override
  String get devicesFreshRegistryRequired =>
      'Для восстановления нужен чистый реестр устройств';

  @override
  String get actionReject => 'Отклонить';

  @override
  String cloudDocumentInvites(int count) {
    return 'Приглашения в общие документы ($count)';
  }

  @override
  String cloudDocumentInviteFrom(String sender) {
    return 'Приглашение от $sender';
  }

  @override
  String cloudDocumentInviteKind(String kind) {
    return 'Зашифрованный документ $kind · неактивен до принятия';
  }

  @override
  String get cloudDocumentAdopted => 'Общий документ добавлен';

  @override
  String get cloudDocumentReplaceHistoryTitle => 'Заменить локальную версию?';

  @override
  String get cloudDocumentReplaceHistoryBody =>
      'Приглашение не содержит всех изменений, сохранённых на этом устройстве. Отмените действие, чтобы сохранить локальную версию и скопировать нужные данные перед принятием. При замене эти локальные изменения будут потеряны.';

  @override
  String get cloudDocumentReplaceHistory => 'Заменить локальную версию';

  @override
  String get cloudRichGrantSuspended =>
      'Доступ или сохранённое состояние изменились. Несохранённый черновик остался здесь; скопируйте его перед закрытием.';

  @override
  String get cloudDocumentAdoptFailed => 'Не удалось проверить приглашение';

  @override
  String get cloudDocumentRejected => 'Приглашение удалено';

  @override
  String get cloudSharedNew => 'Новый общий документ';

  @override
  String cloudSharedDocuments(int count) {
    return 'Общие документы ($count)';
  }

  @override
  String cloudSharedDocument(String kind, String id) {
    return 'Общий документ $kind · $id';
  }

  @override
  String cloudSharedMembers(int count, int epoch, String role) {
    return 'Участников: $count · эпоха $epoch · $role';
  }

  @override
  String get cloudSharedPickContact => 'Пригласить принятый контакт';

  @override
  String get cloudSharedRole => 'Роль в документе';

  @override
  String get cloudSharedRoleOwner => 'Владелец';

  @override
  String get cloudSharedRoleEditor => 'Редактор';

  @override
  String get cloudSharedRoleViewer => 'Читатель';

  @override
  String get cloudSharedCreated =>
      'Общий документ создан, приглашение поставлено в отправку';

  @override
  String get cloudSharedRecoveredSnapshot =>
      'Не удалось подтвердить актуальное сохранённое состояние. Доступная сохранённая версия показана только для чтения. Повторите попытку.';

  @override
  String get cloudSharedReadFailed =>
      'Не удалось прочитать сохранённые общие документы. Повторите попытку.';

  @override
  String get cloudSharedFailed => 'Не удалось изменить общий документ';

  @override
  String get cloudSharedPartial =>
      'Локально сохранено, но доставка поставлена в очередь не для всех';

  @override
  String get cloudSharedAddMember => 'Добавить участника';

  @override
  String get cloudSharedRevoke => 'Отозвать доступ';

  @override
  String cloudSharedRevokeTitle(String member) {
    return 'Отозвать доступ у $member?';
  }

  @override
  String get cloudSharedRotate => 'Сменить ключ шифрования';

  @override
  String get cloudSharedRotateTitle =>
      'Сменить ключ документа для всех участников?';

  @override
  String get cloudSharedCompact => 'Сжать историю';

  @override
  String get cloudSharedCompactTitle =>
      'Запросить у текущих редакторов подтверждение точного синхронизированного состояния, а затем автоматически заменить старую зашифрованную историю подписанной контрольной точкой? Офлайн-редактор безопасно отложит сжатие. Содержимое, доступ и непрерывность правок сохранятся.';

  @override
  String get cloudSharedResend => 'Повторить приглашение';

  @override
  String get cloudSharedQueued => 'Изменение поставлено в отправку';

  @override
  String get cloudRichTitle => 'Общая заметка';

  @override
  String get cloudRichCollaborative =>
      'Совместное редактирование с шифрованием';

  @override
  String get cloudRichReadOnly => 'Доступ только для чтения';

  @override
  String get cloudRichManage => 'Участники и доступ';

  @override
  String get cloudRichSave => 'Сохранить';

  @override
  String get cloudRichSaved =>
      'Общая заметка сохранена и поставлена в отправку';

  @override
  String get cloudRichFailed => 'Не удалось изменить общую заметку';

  @override
  String get cloudRichHint => 'Пишите вместе…';

  @override
  String get cloudRichRemotePending =>
      'Во время редактирования пришло удалённое изменение. При сохранении обе версии останутся целы.';

  @override
  String get cloudRichRecovered =>
      'Офлайн-правка пережила одновременное удаление и восстановлена здесь.';

  @override
  String get cloudRichInvalid =>
      'Подписанная, но некорректная правка оставлена неактивной.';

  @override
  String get cloudRichDelete => 'Удалить видимую версию';

  @override
  String get cloudRichDeleteTitle => 'Удалить видимую здесь версию?';

  @override
  String get cloudRichDeleteBody =>
      'Удаление охватит только уже видимые на этом устройстве изменения. Одновременная офлайн-правка сохранится и снова появится для проверки, а не потеряется.';

  @override
  String get cloudRichDeleted =>
      'Видимая версия удалена; одновременные правки можно восстановить';

  @override
  String get cloudRichBold => 'Полужирный';

  @override
  String get cloudRichItalic => 'Курсив';

  @override
  String get cloudRichUnderline => 'Подчёркивание';

  @override
  String get cloudRichStrike => 'Зачёркивание';

  @override
  String get cloudRichCode => 'Код в строке';

  @override
  String get cloudRichParagraph => 'Абзац';

  @override
  String get cloudRichHeading1 => 'Заголовок 1';

  @override
  String get cloudRichHeading2 => 'Заголовок 2';

  @override
  String get cloudRichQuote => 'Цитата';

  @override
  String get cloudRichBullet => 'Список';

  @override
  String get cloudRichCodeBlock => 'Блок кода';

  @override
  String get cloudSharedPickKind => 'Тип общего документа';

  @override
  String get cloudKindNote => 'Заметка';

  @override
  String get cloudKindTasks => 'Список задач';

  @override
  String get cloudKindCalendar => 'Календарь';

  @override
  String get cloudKindFiles => 'Общая папка';

  @override
  String get cloudTasksTitle => 'Общие задачи';

  @override
  String get cloudCalendarTitle => 'Общий календарь';

  @override
  String get cloudCollectionCollaborative =>
      'Совместная коллекция с шифрованием';

  @override
  String get cloudCollectionEmptyTasks => 'Задач пока нет';

  @override
  String get cloudCollectionEmptyEvents => 'Событий пока нет';

  @override
  String get cloudTaskAdd => 'Добавить задачу';

  @override
  String get cloudTaskEdit => 'Изменить задачу';

  @override
  String get cloudTaskTitle => 'Задача';

  @override
  String get cloudTaskNotes => 'Заметки';

  @override
  String get cloudTaskDue => 'Срок';

  @override
  String get cloudTaskNoDue => 'Без срока';

  @override
  String get cloudEventAdd => 'Добавить событие';

  @override
  String get cloudEventEdit => 'Изменить событие';

  @override
  String get cloudEventTitle => 'Событие';

  @override
  String get cloudEventStart => 'Начало';

  @override
  String get cloudEventEnd => 'Окончание';

  @override
  String get cloudEventAllDay => 'Весь день';

  @override
  String get cloudEventLocation => 'Место';

  @override
  String get cloudCollectionDelete => 'Удалить';

  @override
  String cloudCollectionDeleteTitle(String title) {
    return 'Удалить «$title»?';
  }

  @override
  String get cloudCollectionSaved =>
      'Изменение сохранено и поставлено в отправку';

  @override
  String get cloudCollectionFailed => 'Не удалось изменить общую коллекцию';

  @override
  String get cloudCollectionInvalidRange =>
      'Событие должно закончиться после начала';

  @override
  String get cloudCollectionInvalid =>
      'Подписанное, но некорректное изменение оставлено неактивным.';

  @override
  String get spaceRulesTitle => 'Правила сообщества';

  @override
  String get spaceRulesEmpty => 'Сообщество пока не опубликовало правила.';

  @override
  String get spaceRulesPublish => 'Опубликовать правила';

  @override
  String spaceRulesPublishVersion(int version) {
    return 'Опубликовать правила, версия $version';
  }

  @override
  String get spaceRulesFullText => 'Полный текст правил';

  @override
  String get spaceRulesSummary => 'Краткая сводка';

  @override
  String get spaceRulesEffectiveDate => 'Дата вступления в силу';

  @override
  String spaceRulesEffective(String date) {
    return 'Вступают в силу $date';
  }

  @override
  String spaceRulesVersion(int version) {
    return 'Версия $version';
  }

  @override
  String get spaceRulesAccept => 'Принять правила';

  @override
  String get spaceRulesAccepted => 'Правила приняты';

  @override
  String get spaceRulesAcceptanceRequired =>
      'Ознакомьтесь и примите актуальные правила';

  @override
  String get spaceRulesHistory => 'Предыдущие версии';

  @override
  String get spaceModerationTitle => 'Модерация';

  @override
  String get spaceModerationEmpty => 'Действий модерации пока нет.';

  @override
  String get spaceModerationAdd => 'Новое действие модерации';

  @override
  String get spaceModerationTarget => 'Участник';

  @override
  String get spaceModerationAction => 'Действие';

  @override
  String get spaceModerationReason => 'Причина';

  @override
  String get spaceModerationDuration => 'Срок';

  @override
  String get spaceModerationNoExpiry => 'До отмены';

  @override
  String get spaceModerationOneHour => '1 час';

  @override
  String get spaceModerationOneDay => '24 часа';

  @override
  String get spaceModerationOneWeek => '7 дней';

  @override
  String get spaceModerationActive => 'Действует';

  @override
  String get spaceModerationExpired => 'Срок истёк';

  @override
  String get spaceModerationRevoked => 'Отменено';

  @override
  String get spaceModerationRevoke => 'Снять ограничение';

  @override
  String get spaceModerationRevokeReason => 'Причина снятия';

  @override
  String get spaceModerationWarning => 'Предупреждение';

  @override
  String get spaceModerationDeleteMessage => 'Удалить сообщение';

  @override
  String get spaceModerationDeletePost => 'Удалить публикацию';

  @override
  String get spaceModerationRestrictPublishing =>
      'Временно запретить публикации';

  @override
  String get spaceModerationRestrictMessages => 'Запретить отправку сообщений';

  @override
  String get spaceModerationRestrictVoice =>
      'Запретить вход в голосовые каналы';

  @override
  String get spaceModerationMute => 'Отключить сообщения и голос';

  @override
  String get spaceModerationTimeout => 'Тайм-аут';

  @override
  String get spaceModerationTemporaryBan => 'Временная блокировка';

  @override
  String get spaceModerationPermanentBan => 'Бессрочная блокировка';

  @override
  String spaceModerationUntil(String date) {
    return 'До $date';
  }

  @override
  String get spaceModerationAppealsTitle => 'Апелляции по модерации';

  @override
  String get spaceModerationAppealAction => 'Обжаловать';

  @override
  String get spaceModerationAppealDialogTitle =>
      'Обжаловать действие модерации';

  @override
  String get spaceModerationAppealText =>
      'Объясните, почему действие нужно пересмотреть';

  @override
  String get spaceModerationAppealSent => 'Апелляция отправлена';

  @override
  String get spaceModerationAppealPending => 'Ожидает рассмотрения';

  @override
  String get spaceModerationAppealRejected => 'Апелляция отклонена';

  @override
  String get spaceModerationAppealRevoked =>
      'Действие отменено после рассмотрения';

  @override
  String get spaceModerationAppealAcknowledged =>
      'Апелляция принята; удалённый материал восстановить нельзя';

  @override
  String spaceModerationAppealFrom(String node) {
    return 'Апелляция от $node';
  }

  @override
  String get spaceModerationAppealReview => 'Рассмотреть апелляцию';

  @override
  String get spaceModerationAppealDecisionReason => 'Обоснование решения';

  @override
  String get spaceModerationAppealDecisionReject => 'Оставить действие в силе';

  @override
  String get spaceModerationAppealDecisionRevoke => 'Отменить действие';

  @override
  String get spaceModerationAppealDecisionAcknowledge =>
      'Принять без восстановления';

  @override
  String get spaceAbuseReportAction => 'Пожаловаться';

  @override
  String get spaceAbuseReportDialogTitle => 'Сообщить о нарушении';

  @override
  String get spaceAbuseReportCategory => 'Причина жалобы';

  @override
  String get spaceAbuseReportCategorySpam => 'Спам или мошенничество';

  @override
  String get spaceAbuseReportCategoryHarassment => 'Травля или оскорбления';

  @override
  String get spaceAbuseReportCategoryViolence => 'Насилие или угрозы';

  @override
  String get spaceAbuseReportCategorySexualContent =>
      'Материалы сексуального характера';

  @override
  String get spaceAbuseReportCategoryIllegalContent => 'Незаконный контент';

  @override
  String get spaceAbuseReportCategoryMisinformation => 'Опасная дезинформация';

  @override
  String get spaceAbuseReportCategoryOther => 'Другое';

  @override
  String get spaceAbuseReportDetails => 'Подробности (необязательно)';

  @override
  String get spaceAbuseReportDetailsRequired =>
      'Для категории «Другое» добавьте пояснение';

  @override
  String get spaceAbuseReportSent => 'Жалоба отправлена модераторам';

  @override
  String get spaceAbuseReportsTitle => 'Жалобы';

  @override
  String spaceAbuseReportFrom(String node) {
    return 'Жалоба от $node';
  }

  @override
  String get spaceAbuseReportPost => 'Публикация';

  @override
  String get spaceAbuseReportComment => 'Комментарий';

  @override
  String get spaceAbuseReportOpenContent => 'Открыть материал';

  @override
  String get spaceAbuseReportReview => 'Рассмотреть жалобу';

  @override
  String get spaceAbuseReportDecisionReason => 'Обоснование решения';

  @override
  String get spaceAbuseReportDecisionDismiss => 'Отклонить жалобу';

  @override
  String get spaceAbuseReportDecisionResolve => 'Отметить решённой';

  @override
  String get spaceAbuseReportDecisionRemove => 'Удалить материал';

  @override
  String get spaceAbuseReportPending => 'Ожидает рассмотрения';

  @override
  String get spaceAbuseReportDismissed => 'Нарушение не подтверждено';

  @override
  String get spaceAbuseReportResolved => 'Решено';

  @override
  String get spaceAbuseReportRemoved => 'Материал удалён';

  @override
  String get profileTitle => 'Профили';

  @override
  String get profileSettingsHint => 'Отдельная установка со своим контейнером';

  @override
  String get profileExplainer =>
      'Профиль — это отдельная установка: свой контейнер, свой пароль, свои личности. Между профилями не делится ничего. Пригодится, чтобы держать тестовую сборку в стороне от настоящих данных.';

  @override
  String get profileDefaultName => 'Основной (рабочий)';

  @override
  String get profileRunningNow => 'Сейчас запущен';

  @override
  String get profileChoiceNotSaved => 'Не удалось сохранить выбор профиля.';

  @override
  String get profileRestartRequired =>
      'Перезапустите xVeil, чтобы сменить профиль';

  @override
  String get profileSwitchNote =>
      'Выбранный профиль запоминается и применяется при следующем запуске. На десктопе можно также передать --profile <имя>; на телефоне — задать XVEIL_PROFILE перед запуском.';

  @override
  String get profileCreateTitle => 'Новый профиль';

  @override
  String get profileCreateFailed => 'Не удалось создать профиль.';

  @override
  String get profileNameHint => 'например: testing';

  @override
  String get profileNameRule =>
      'Строчные буквы, цифры, точка, дефис, подчёркивание. До 32 символов.';

  @override
  String get profileRevealed => 'Профили открыты';

  @override
  String get commonCreate => 'Создать';

  @override
  String get folderSyncTitle => 'Синхронизация папки';

  @override
  String get folderSyncHint =>
      'Зеркалировать папку на этом компьютере с папкой в Хранилище';

  @override
  String get folderSyncEmpty => 'Пока ни одна папка не зеркалируется.';

  @override
  String get folderSyncRegistryLoading =>
      'Читаем сохранённые настройки синхронизации…';

  @override
  String get folderSyncRegistryUnreadable =>
      'Не удалось прочитать сохранённый список папок синхронизации. Изменения не записаны. Повторите попытку.';

  @override
  String get folderSyncHistoryUnreadable =>
      'Не удалось прочитать историю синхронизации этой папки. Синхронизация приостановлена до восстановления доступа к истории.';

  @override
  String get folderSyncChangeFailed =>
      'Не удалось сохранить изменение синхронизации папок. Проверьте хранилище и повторите попытку.';

  @override
  String get folderSyncAdd => 'Добавить папку';

  @override
  String get folderSyncRunNow => 'Синхронизировать';

  @override
  String get folderSyncStopUnreadable =>
      'Остановить синхронизацию этой папки? Это действие не удалит локальные файлы и файлы в облаке. Нечитаемая история синхронизации будет сохранена. Папку можно добавить заново как новую пару.';

  @override
  String get folderSyncRemove => 'Прекратить зеркалирование';

  @override
  String get folderSyncNever => 'Ещё не синхронизировалась';

  @override
  String folderSyncRefused(String reason) {
    return 'Остановлено: $reason';
  }

  @override
  String get folderSyncConflictsTitle => 'Нужно ваше решение';

  @override
  String get folderSyncConflictExplain =>
      'Этот файл изменился и здесь, и в Хранилище. Ничего не перезаписано. Выберите, какую копию оставить, и синхронизируйте снова.';

  @override
  String get folderSyncKeepLocal => 'Оставить копию на компьютере';

  @override
  String get folderSyncKeepCloud => 'Оставить копию в Хранилище';

  @override
  String get folderSyncCloudRoot => 'Корень Хранилища';

  @override
  String get folderSyncBusy => 'Синхронизация…';

  @override
  String get folderSyncDeleteWarning =>
      'Удаление файла здесь удалит его и в Хранилище.';

  @override
  String get folderSyncNotAddedTitle => 'Папка не добавлена';

  @override
  String folderSyncNotAdded(String reason) {
    return '$reason. Ничего не скопировано, и на этом компьютере ничего не изменилось. Выберите другую папку — внутри своей домашней папки, куда может писать только ваша учётная запись.';
  }

  @override
  String get folderSyncRefusedOverlap =>
      'она пересекается с папкой, которая уже синхронизируется';

  @override
  String folderSyncRefusedUnresolvable(String path, String detail) {
    return 'не удалось определить, где на самом деле находится $path ($detail)';
  }

  @override
  String folderSyncRefusedUnreadable(String path) {
    return 'не удалось прочитать права доступа к $path';
  }

  @override
  String get folderSyncAclReadRisk =>
      'У указанных учётных записей есть доступ к этой папке. Проверьте, кто сможет увидеть файлы, загруженные из облака.';

  @override
  String folderSyncWriteAccessDenied(String path) {
    return 'Операционная система запретила запись или удаление $path. Проверьте права на папку и файл.';
  }

  @override
  String folderSyncWriteCannotVerify(String path) {
    return 'xVeil не смог сохранить или удалить $path. Проверьте, доступна ли папка и есть ли у вашей учётной записи право записи.';
  }

  @override
  String get folderSyncScanAccessDenied =>
      'Операционная система запретила доступ к этой папке или служебным файлам синхронизации. Проверьте права или обратитесь к администратору.';

  @override
  String get folderSyncScanUnavailable =>
      'Не удалось открыть или проверить эту папку для синхронизации. Проверьте, доступна ли папка и подключён ли диск, затем повторите попытку.';

  @override
  String get folderSyncScanBusy =>
      'Папку использует другая операция. Повторите попытку после её завершения.';

  @override
  String get folderSyncScanRootChanged =>
      'Папка изменилась во время проверки. Проверьте путь и повторите попытку.';

  @override
  String folderSyncReadAccessDenied(String path) {
    return 'Операционная система запретила чтение файла $path. Проверьте права на файл или обратитесь к администратору.';
  }

  @override
  String folderSyncReadCannotVerify(String path) {
    return 'xVeil не смог подтвердить безопасное чтение файла $path. Проверьте, что папка доступна и файл находится внутри неё.';
  }

  @override
  String get folderSyncAclRisk =>
      'Указанные учётные записи могут менять файлы в этой папке. Их изменения могут попасть в облако. Удаления для этой папки синхронизироваться не будут.';

  @override
  String get folderSyncAclAccept => 'Разрешить синхронизацию с этими правами';

  @override
  String get folderSyncAclReview => 'Проверить права папки';

  @override
  String get folderSyncRefusedPathChanged =>
      'По этому пути находится другая папка. Чтобы синхронизировать её, удалите эту пару и добавьте папку заново.';

  @override
  String folderSyncRefusedWritable(String path) {
    return 'в $path могут писать другие учётные записи этого компьютера, поэтому то, что копируется в эту папку, может быть перенаправлено в другое место';
  }

  @override
  String get settingsCopyDiagnostics => 'Скопировать диагностический отчёт';

  @override
  String get settingsCopyDiagnosticsHint =>
      'Диагностическая сборка. Этапы запуска и счётчики сети и звонков хранятся до закрытия приложения. В отчёт включается текущее системное время. Без текста сообщений, ключей, адресов и имён файлов. Отправка только вручную.';

  @override
  String get settingsSaveDiagnostics => 'Сохранить диагностический отчёт';

  @override
  String get settingsDiagnosticsSaved => 'Диагностический отчёт сохранён';

  @override
  String get settingsDiagnosticsSaveFailed =>
      'Не удалось сохранить отчёт. Его можно скопировать.';

  @override
  String get settingsCopyErrors => 'Скопировать отчёт об ошибках';

  @override
  String get settingsCopyErrorsHint =>
      'Сводка последних сбоев в JSON: только типы ошибок и места в коде — без текста ошибок, контактов и личности.';

  @override
  String settingsCopyErrorsDone(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count сбоев',
      few: '$count сбоя',
      one: '$count сбой',
      zero: 'сбоев не записано',
    );
    return 'Отчёт скопирован ($_temp0)';
  }

  @override
  String get errorLoadFailed => 'Не удалось загрузить';

  @override
  String get errorLoadFailedHint =>
      'Подробности — в Настройках, «Скопировать отчёт об ошибках».';

  @override
  String get firstModelsTitle => 'Распознавание речи и перевод';

  @override
  String firstModelsBody(String settings, String data) {
    return 'Скачайте нужные модели, чтобы превращать голосовые сообщения в текст и переводить переписку на устройстве.\n\nМодели можно скачать и позже в разделе «$settings» → «$data».';
  }

  @override
  String get firstModelsLater => 'Позже';

  @override
  String get voiceModelDownload => 'Скачать модель распознавания';

  @override
  String get voiceModelSize => '57 МБ, один раз на всё приложение';

  @override
  String get voiceModelDownloading => 'Скачиваем модель распознавания…';

  @override
  String get voiceModelFailed =>
      'Скачать не удалось — нажмите, чтобы повторить';

  @override
  String get voiceModelInstalled => 'Модель распознавания установлена';

  @override
  String get voiceModelRemove => 'Удалить модель распознавания';

  @override
  String get voiceModelRemoveHint =>
      'Освободит 57 МБ. Расшифровка перестанет работать, пока не скачаете снова.';

  @override
  String get modelBundleTranslate => 'Модель перевода';

  @override
  String get modelBundleSpeech => 'Модель распознавания речи';

  @override
  String get modelBundleDownload => 'Скачать';

  @override
  String get modelBundleInstall => 'Установить';

  @override
  String get modelBundleInstalling => 'Устанавливается…';

  @override
  String get modelBundleInstalled => 'Установлена';

  @override
  String get modelBundleFailed => 'Установить не удалось';

  @override
  String get modelBundleMissing => 'файла нет на этом устройстве';

  @override
  String get modelBundleTooLarge => 'файл не установить: он слишком велик';

  @override
  String get modelBundleTrust =>
      'Модель решает, что приложение скажет о чужих словах. Ставьте её только от того, кому доверяете.';

  @override
  String get voiceModelImport => 'Установить из файла…';

  @override
  String get voiceModelImportHint =>
      'Файл .veilaudio, если его уже кто-то скачал';

  @override
  String get translationModels => 'Языки перевода';

  @override
  String get translationModelsNone => 'Языки не установлены';

  @override
  String get translationModelsImport => 'Установить из файла…';

  @override
  String get translationModelsImporting => 'Устанавливается…';

  @override
  String get translationModelsFailed => 'Этот файл установить не удалось';

  @override
  String get translationModelsRemove => 'Удалить этот язык';

  @override
  String get translationModelsShare => 'Поделиться файлом модели';

  @override
  String get translationModelsExport => 'Экспортировать .veiltranslate';

  @override
  String get translationModelsExported =>
      'Файл модели сохранён. Его можно отправить как обычный файл в чате.';

  @override
  String get translationModelsExportFailed =>
      'Не удалось экспортировать файл модели';

  @override
  String get translationModelsHint =>
      'Файл .veiltranslate можно получить из релиза GitHub или от контакта. Для каждого направления нужен отдельный файл.';

  @override
  String get translationGithubTitle => 'Скачать языки с GitHub';

  @override
  String get translationGithubTileHint =>
      'Опубликованные файлы .veiltranslate из релизов xVeil';

  @override
  String get translationGithubHint =>
      'Выберите направление. Скачанный файл проверяется по SHA-256 из релиза перед установкой.';

  @override
  String get translationGithubEmpty =>
      'В опубликованных релизах xVeil пока нет файлов .veiltranslate. Можно получить файл от контакта и установить его здесь.';

  @override
  String get translationGithubFailed =>
      'Не удалось получить список моделей с GitHub';

  @override
  String get translationGithubNoStorage =>
      'Нет места для установки моделей на этом устройстве';

  @override
  String get translationGithubSourceLicense =>
      'Источник и лицензия в описании релиза';

  @override
  String get translationGithubOpenFailed =>
      'Не удалось открыть страницу релиза';

  @override
  String get voiceModelResume => 'Продолжить скачивание';

  @override
  String voiceModelResumeAt(int percent) {
    return '$percent% уже скачано';
  }

  @override
  String get voiceModelCancel => 'Остановить';

  @override
  String get identityDamagedTitle =>
      'Пространство открылось, но личность в нём повреждена';

  @override
  String get identityDamagedBody =>
      'Пароль верный — контейнер разблокировался. Но то, что лежит на месте вашей личности, прочитать не удаётся. Приложение не станет продолжать так, будто вы новый человек.';

  @override
  String get identityDamagedUntouched =>
      'Ничего не изменено и не перезаписано. Ваши данные лежат в контейнере ровно так, как их нашли.';

  @override
  String get identityDamagedBack => 'Вернуться к экрану блокировки';

  @override
  String get backupNotExcludedTitle =>
      'Это устройство может копировать ваши данные в резервную копию';

  @override
  String backupNotExcludedBody(String reason) {
    return 'xVeil просит систему не класть свой контейнер в iCloud и в резервные копии на компьютере. На этом устройстве это не сработало ($reason). Данные остаются зашифрованными, но по резервной копии видно, что в приложении есть личность, а саму копию можно спокойно вскрывать вдали от телефона. Отключите резервное копирование для xVeil в настройках системы.';
  }

  @override
  String devicesLastSeen(String when) {
    return 'Последний раз на связи $when';
  }

  @override
  String get devicesNeverSeen => 'На этом устройстве ещё нет отметки о связи';

  @override
  String get devicesPairRestartFailed =>
      'Связать устройства не удалось: телефон не запустился под присоединённой личностью. Откройте приложение на телефоне и повторите связывание.';

  @override
  String get devicesAwayLong =>
      'Давно не появлялось — возможно, стоит отвязать';

  @override
  String devicesUnlinkOfferTitle(String device) {
    return '$device не выходит на связь больше месяца';
  }

  @override
  String get devicesUnlinkOfferBody =>
      'Если этого устройства больше нет, отвяжите его: его ключ перестанет приниматься, и ему больше ничего не будут отправлять. Сообщения, которые ждут его, будут удалены.';

  @override
  String get devicesUnlinkAction => 'Отвязать';

  @override
  String settingsDevicesUnlinkOffer(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count устройства не на связи больше месяца — их можно отвязать',
      many: '$count устройств не на связи больше месяца — их можно отвязать',
      few: '$count устройства не на связи больше месяца — их можно отвязать',
      one: '$count устройство не на связи больше месяца — его можно отвязать',
    );
    return '$_temp0';
  }

  @override
  String get callNotificationIncoming => 'Входящий вызов xVeil';

  @override
  String get callNotificationDialing => 'Вызов через xVeil';

  @override
  String get callNotificationActive => 'Идёт вызов xVeil';

  @override
  String get callNotificationGroupIncoming => 'Входящий групповой вызов xVeil';

  @override
  String get callNotificationGroup => 'Групповой вызов xVeil';

  @override
  String get chatListWantsToConnect => 'хочет связаться';

  @override
  String get chatListRequestSent => 'запрос отправлен';

  @override
  String get chatListBlocked => 'заблокирован';

  @override
  String get agoJustNow => 'только что';

  @override
  String agoMinutes(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count минут назад',
      few: '$count минуты назад',
      one: '$count минуту назад',
    );
    return '$_temp0';
  }

  @override
  String agoHours(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count часов назад',
      few: '$count часа назад',
      one: '$count час назад',
    );
    return '$_temp0';
  }

  @override
  String agoDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count дней назад',
      few: '$count дня назад',
      one: '$count день назад',
    );
    return '$_temp0';
  }

  @override
  String agoMonths(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count месяцев назад',
      few: '$count месяца назад',
      one: '$count месяц назад',
    );
    return '$_temp0';
  }

  @override
  String agoYears(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count лет назад',
      few: '$count года назад',
      one: '$count год назад',
    );
    return '$_temp0';
  }

  @override
  String folderSyncLastPass(String when) {
    return 'Синхронизировано $when';
  }

  @override
  String get inviteAcceptsHint => 'Ссылка-приглашение или @имя';

  @override
  String get chatTranslate => 'Перевести';

  @override
  String get chatTranslating => 'Перевод…';

  @override
  String get chatTranslateFailed => 'Не удалось перевести — нажмите ещё раз';

  @override
  String get chatTranslationShowOriginal => 'Показать оригинал';

  @override
  String get chatTranslateInto => 'Перевести на…';

  @override
  String get modelProvenanceTitleMismatch =>
      'Эта модель не совпадает с опубликованной';

  @override
  String get modelProvenanceTitleUnknown => 'Эту модель нечем сверить';

  @override
  String modelProvenanceBodyMismatch(String files) {
    return 'Хеш $files отличается от заложенного в приложение. Либо у контакта не опубликованная модель, либо её изменили. Модель — это входные данные движка, который читает ваш микрофон и ваши сообщения.';
  }

  @override
  String get modelProvenanceBodyUnknown =>
      'В этой сборке нет эталонного хеша для такой модели, сверить не с чем. Это не обвинение — это значит, что проверка здесь невозможна.';

  @override
  String get modelProvenanceInstallAnyway => 'Всё равно установить';

  @override
  String get modelProvenanceLoadManually => 'Найти и загрузить самому';

  @override
  String get modelProvenanceRisk => 'На ваш страх и риск.';

  @override
  String get modelSharingTitle => 'Отвечать контактам, спрашивающим модели';

  @override
  String get modelSharingOn =>
      'Контакты видят, какие языковые и речевые модели у вас есть, и могут попросить копию.';

  @override
  String get modelSharingOff =>
      'Контакты не получают ответа. Отличить это от «моделей нет» они не смогут.';

  @override
  String get askContactsTitle => 'У кого из контактов есть модели?';

  @override
  String get askContactsWaiting =>
      'Показываем только список моделей у ответивших контактов. Чтобы получить файл, откройте чат и попросите отправить его. Отсутствие ответа не означает, что моделей нет.';

  @override
  String get askContactsAction => 'Узнать, у кого есть модели';

  @override
  String get askContactsExplanation =>
      'Спросить принятые контакты о языковых и речевых моделях. Файлы автоматически не передаются.';

  @override
  String get modelProvenanceAskAnother => 'Спросить другой контакт';

  @override
  String settingsApiTokenCopiedClears(int seconds) {
    return 'Токен скопирован. Буфер обмена очистится через $seconds с.';
  }

  @override
  String get seedsChoiceTitle => 'Как это устройство находит сеть';

  @override
  String get seedsChoiceBody =>
      'У xVeil нет центрального сервера и нет списка входных узлов, поэтому новому устройству нужен хотя бы один достижимый узел. Выберите, можно ли этой личности искать его самой.';

  @override
  String get seedsUseBody =>
      'Приложение найдёт вход само, настраивать нечего. Оно спрашивает открытый указатель, которым никто не управляет, и тот, кого оно спросит, узнает адрес этого устройства. Не кто вы.';

  @override
  String get seedsDeclineBody =>
      'Для этой личности приложение ничего не ищет и никого не спрашивает, поэтому посторонние не узнают о её существовании. Другие ваши личности это не затрагивает. Ничего не работает, пока вы не добавите узел сами: сообщения не отправятся и не придут.';

  @override
  String get seedsChoiceChangeLater =>
      'Это можно изменить позже в настройках сети.';

  @override
  String get seedsReofferTitle => 'Эта личность не может достучаться до сети';

  @override
  String get seedsReofferBody =>
      'Вы выбрали пользоваться только узлами, которые добавите сами, и ни одного не добавлено. Пока его нет, сообщения не отправляются и не приходят. Можно добавить свой узел сейчас или разрешить приложению искать: оно спрашивает открытый указатель, которым никто не управляет, и тот, кого оно спросит, узнает адрес, с которого подключается это устройство. Выбор относится только к этой личности.';

  @override
  String get seedsReofferUse => 'Искать узлы';

  @override
  String get seedsReofferKeep => 'Оставить как есть';

  @override
  String get seedsReofferDontAsk => 'Больше не показывать';

  @override
  String get seedsNoNodeTitle => 'Пока нет способа достучаться до сети';

  @override
  String get seedsNoNodeBody =>
      'Эта личность не ищет узлы, поэтому ей нужен ваш собственный. Добавьте его — и приложение подключится.';

  @override
  String get seedsNoNodeAction => 'Добавить свой узел';

  @override
  String get seedsRestartToApply =>
      'Выбор сохранён для этой личности, но перезапустить работающий узел не удалось. Закройте приложение и откройте снова, чтобы подключиться.';

  @override
  String get seedsSaveFailed =>
      'Выбор не удалось сохранить. Он действует только до перезапуска.';

  @override
  String get dhtServeTitle => 'Помогать другим узлам';

  @override
  String get dhtServeOnSub =>
      'Устройство хранит часть служебных записей сети и помогает другим узлам их находить. Это увеличивает фоновый трафик.';

  @override
  String get dhtServeOffSub =>
      'Другие узлы получают просьбу не использовать это устройство для хранения и поиска записей. Нагрузка ложится на меньшее число узлов. Ваши чаты продолжают работать.';

  @override
  String get dhtServeSaveFailed => 'Не удалось сохранить настройку';

  @override
  String get seedsSwitchTitle => 'Искать доступные узлы';

  @override
  String get seedsSwitchOnSub =>
      'Включено для этой личности: приложение находит сеть само, спрашивая открытый указатель, которым никто не управляет. Тот, кого оно спросит, узнает адрес, с которого подключается это устройство.';

  @override
  String get seedsSwitchOffSub =>
      'Выключено для этой личности: только узлы, которые вы добавите сами. Ничего не подключится, пока вы не добавите хотя бы один. Другие ваши личности не затронуты.';

  @override
  String get seedsSwitchSaveFailed =>
      'Изменение не удалось сохранить, поэтому оно не применено.';

  @override
  String get devicesPullHistory => 'Получить данные с этого устройства';

  @override
  String get devicesPullHistoryHint =>
      'Привязка синхронизирует только с этого момента. Это восполнит то, что было раньше.';

  @override
  String get devicesPullTitle => 'Что перенести';

  @override
  String get devicesPullDepth => 'Сколько из каждой переписки';

  @override
  String get devicesPullDepthAll => 'Всё';

  @override
  String devicesPullDepthLast(int count) {
    return 'Последние $count сообщений';
  }

  @override
  String get devicesPullAlso => 'Ещё перенести';

  @override
  String get devicesPullCalls => 'Журнал звонков';

  @override
  String get devicesPullReads => 'Что уже прочитано';

  @override
  String get devicesPullFiles => 'Файлы и фотографии';

  @override
  String get devicesPullFilesHint =>
      'Тяжёлое. Без этого сообщения всё равно придут, только без вложений.';

  @override
  String get devicesPullContactsAlways =>
      'Контакты и их статусы переносятся всегда — без них это устройство отвергнет следующее сообщение от каждого из них.';

  @override
  String get devicesPullConfirm => 'Запросить';

  @override
  String devicesPullAsked(String device) {
    return 'Запрос отправлен устройству $device. То, что оно пришлёт, будет появляться по мере поступления — оба устройства должны быть в сети.';
  }

  @override
  String get devicesPullNotSent =>
      'Запрос не удалось положить в группу устройств.';

  @override
  String get devicesResendSetup => 'Отправить зашифрованную настройку ещё раз';

  @override
  String get devicesResendHint =>
      'Для устройства, которое уже привязано, но настройку не получило';

  @override
  String get devicesSendUnreachable =>
      'Другое устройство не ответило. Откройте на нём xVeil, дождитесь подключения к сети и повторите.';

  @override
  String get devicesSendNoTargets =>
      'Пока некому отправлять — привязанных устройств нет';

  @override
  String get networkBackgroundSetupFailed =>
      'Не удалось завершить настройку фоновой работы. Проверьте её в настройках сети.';

  @override
  String get networkBackgroundOfferBody =>
      'Чтобы получать сообщения при закрытом окне xVeil, разрешите работу в фоне. Сеанс останется в памяти, а при повторном открытии приложение проверит вход. Android покажет постоянное уведомление, расход батареи может вырасти. На некоторых телефонах нужно также снять ограничения батареи или разрешить автозапуск.\n\nИзменить выбор можно в разделе «Настройки → Оверлей-сеть → Работать в фоне».';

  @override
  String get networkBackgroundNeverAsk => 'Больше не спрашивать';

  @override
  String get settingsStorageHardening => 'Шаг маскировки не завершился';

  @override
  String settingsStorageHardeningBody(String detail) {
    return 'Одна запись легла без обычной маскировки: $detail. Данные целы; под вопросом лишь то, что снимок этого файла способен сказать про ту единственную запись. Последующие записи не затронуты.';
  }

  @override
  String get settingsStorageHardeningDismiss => 'Понятно';

  @override
  String get hardeningSyncNoticeTitle =>
      'Маскирующие записи, возможно, ещё не на диске';

  @override
  String get hardeningSyncNoticeBody =>
      'Данные сохранены. Дополнительные записи, скрывающие ЧТО изменилось, на момент сообщения до диска не дошли. Если устройство потеряет питание раньше них, снимок, снятый после, покажет больше, чем должен.';

  @override
  String get meetingPointsTitle => 'Где ищет эта личность';

  @override
  String get meetingPointDhtBitTorrent => 'Открытый указатель BitTorrent';

  @override
  String get mainlineSeedsTitle => 'Адреса Mainline DHT';

  @override
  String get mainlineSeedsSummary =>
      'Необязательно. Помогут при первом запуске без доступных серверов начальной загрузки.';

  @override
  String get mainlineSeedsHelp =>
      'Попросите у оператора сети или знакомого с работающим клиентом Mainline публичный IP и UDP-порт узла DHT. До трёх адресов, по одному на строку. Узлы увидят ваш IP. Оставьте поле пустым для автоматического поиска.';

  @override
  String get mainlineSeedsInvalid =>
      'Укажите до трёх разных публичных IP с портами от 1 до 65535. IPv6 заключите в квадратные скобки.';

  @override
  String get meetingPointDhtBitTorrentSub =>
      'Миллионы узлов, которыми никто не управляет. Те, кого вы спросите, узнают адрес, с которого подключается это устройство.';

  @override
  String get meetingPointLocalNetwork => 'Эта локальная сеть';

  @override
  String get meetingPointLocalNetworkSub =>
      'Только провод в этом здании, за сегмент не выходит. Машины в нём увидят, что эта ищет.';

  @override
  String get meetingPointNostr => 'Публичные реле Nostr';

  @override
  String get meetingPointNostrSub =>
      'Обычные веб-серверы на порту 443 — работает там, где два других способа перекрыты. Реле, к которым вы обращаетесь, узнают адрес, с которого подключается это устройство.';

  @override
  String get meetingPointsAlwaysTitle => 'Искать и после подключения';

  @override
  String get meetingPointsAlwaysSub =>
      'Выключено: личность спрашивает, только пока у неё нет пиров. Включено: спрашивает всегда — это помогает другим найти сеть и стоит вам самого вопроса.';

  @override
  String get meetingPointsSaveFailed =>
      'Изменение не удалось сохранить, поэтому оно не применено.';

  @override
  String get meetingPointsNoneChosen =>
      'Место не выбрано — эта личность ничего не найдёт сама.';

  @override
  String get transferTitle => 'Перенос данных';

  @override
  String get transferIntro =>
      'Сохраните всё, что есть у этой личности, в файл и прочитайте его на другом устройстве. Импорт объединяет: недостающее добавляется, имеющееся остаётся, из двух версий побеждает свежая.';

  @override
  String get transferExportTitle => 'Экспорт';

  @override
  String transferContents(int contacts, int messages, int calls) {
    return 'Диалогов: $contacts, сообщений: $messages, звонков: $calls';
  }

  @override
  String transferContentsGroups(int groups, int cloud) {
    return 'Групп и пространств: $groups, облачных записей: $cloud';
  }

  @override
  String get transferContentsGroupsNote =>
      'Группы едут целиком: состав, история и ключи, чтобы её прочитать. Список устройств — нет: восстановленное устройство входит так же, как входит любое.';

  @override
  String get transferIncludeFiles => 'Включить файлы';

  @override
  String transferSizes(String without, String with_, int files) {
    return 'Без файлов примерно $without МБ; с файлами примерно $with_ МБ (файлов: $files)';
  }

  @override
  String transferOversizeFiles(int count) {
    return 'Файлов больше 64 МБ: $count. Они попадут в архив только именем.';
  }

  @override
  String get transferIncludeIdentity => 'Включить личность';

  @override
  String get transferIncludeIdentityHint =>
      'Чистая установка станет этим устройством из одного архива. Ключ личности едет запертым: чтобы его открыть, понадобится ваш секрет.';

  @override
  String get transferIdentityNeedsCode =>
      'Чтобы восстановить личность из этого архива, понадобится ВАШ КОД ВОССТАНОВЛЕНИЯ — тот, что вы хранили рядом с сертификатом. В файле его нет, и это не пароль архива. Без него архив восстановит переписку и другую личность.';

  @override
  String get transferIdentityNeedsPhrase =>
      'Чтобы восстановить личность из этого архива, понадобятся ВАШИ 24 СЛОВА. В файле их нет, и это не пароль архива. Без них архив восстановит переписку и другую личность.';

  @override
  String get transferIdentityWarning =>
      'Этот файл БУДЕТ вашей личностью. Кто его получил — стал вами. Храните его как 24 слова, и лучше выбирайте экспорт под паролем.';

  @override
  String get transferExportOpen => 'Сохранить открытым';

  @override
  String get transferExportSealed => 'Сохранить под паролем';

  @override
  String get transferExportPasswordTitle => 'Пароль для архива';

  @override
  String get transferPasswordLabel => 'Пароль';

  @override
  String get transferWorking => 'Выполняется…';

  @override
  String get transferExportFailed =>
      'Не удалось сохранить архив. Выберите другое место сохранения и попробуйте ещё раз.';

  @override
  String get transferExportIdentityUnavailable =>
      'Ключи для восстановления этой личности недоступны. Чтобы сохранить переписку и файлы, выключите «Включить личность».';

  @override
  String get transferIdentitySwitched =>
      'Вы сменили личность, поэтому действие не выполнено — оно относится к той личности, из которой было начато.';

  @override
  String transferProgress(int done, int total) {
    return '$done из $total';
  }

  @override
  String transferExportDone(int records, int files, String mb) {
    return 'Записано: записей $records, файлов $files, $mb МБ.';
  }

  @override
  String transferExportFilesSkipped(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'В архив не попало содержимое $count файла.',
      many: 'В архив не попало содержимое $count файлов.',
      few: 'В архив не попало содержимое $count файлов.',
      one: 'В архив не попало содержимое $count файла.',
    );
    return '$_temp0';
  }

  @override
  String get transferImportTitle => 'Импорт';

  @override
  String get transferImportBody =>
      'Выберите архив, записанный этой же личностью на другом устройстве. Ничего не применится, пока вы не подтвердите содержимое.';

  @override
  String get transferImportPick => 'Выбрать файл';

  @override
  String get transferImportPasswordTitle => 'Архив защищён паролем';

  @override
  String get transferImportConfirmTitle => 'Объединить с этим архивом?';

  @override
  String transferImportConfirmBody(
    String id,
    String when,
    int messages,
    int files,
  ) {
    return 'Личность $id…, записан $when. Внутри сообщений: $messages, файлов: $files. Имеющееся сохранится, добавится только недостающее.';
  }

  @override
  String get transferImportAction => 'Объединить';

  @override
  String transferImportDone(int events, int files, int settings) {
    return 'Объединено: записей $events, восстановлено файлов $files, восполнено настроек $settings.';
  }

  @override
  String transferImportPartial(
    int events,
    int files,
    int settings,
    int failed,
  ) {
    return 'Объединено: $events записей, файлов добавлено $files, настроек заполнено $settings — но $failed записать не удалось. Повторите; то, что уже легло, сохранено.';
  }

  @override
  String transferImportInterrupted(
    String reason,
    int events,
    int files,
    int settings,
  ) {
    return 'Импорт прерван. $reason Передано на объединение записей: $events. Сохранено файлов: $files, настроек: $settings.';
  }

  @override
  String get transferRefusedOtherIdentity =>
      'Архив принадлежит другой личности. Слияние приписало бы вам чужие сообщения.';

  @override
  String get transferImportProfileSaved => 'Данные профиля сохранены.';

  @override
  String get transferRefusedHasIdentity =>
      'В архиве есть личность, а у этого устройства она уже есть. Импортируйте его на чистую установку.';

  @override
  String get transferRefusedNotReady =>
      'Приложение ещё не готово к слиянию — откройте любой чат и попробуйте снова.';

  @override
  String get transferBadPassword => 'Неверный пароль или архив изменён.';

  @override
  String get transferTruncated => 'Архив неполон — копирование не завершилось.';

  @override
  String get transferNotAnArchive => 'Это не архив xVeil.';

  @override
  String get transferUnsupportedVersion =>
      'Этот архив xVeil использует неподдерживаемую версию формата.';

  @override
  String get transferCorrupt => 'Архив повреждён.';

  @override
  String get settingsTransferHint =>
      'Перенести всё на другое устройство через файл';

  @override
  String get transferTooLarge =>
      'Архив описывает запись гораздо большую, чем xVeil когда-либо пишет, поэтому он не прочитан.';

  @override
  String get cloudFolderShareRevokeFailed =>
      'Не удалось отозвать ссылку — возможно, она ещё работает. Попробуйте снова.';

  @override
  String get callVideoPausedForAudioTitle => 'Видео приостановлено ради звука';

  @override
  String get callVideoPausedForAudioBody =>
      'Передача видео возобновится автоматически, когда звук будет стабильным. Камера или демонстрация экрана остаётся включённой.';

  @override
  String get callWeakLinkTitle => 'Слабая связь';

  @override
  String get callWeakLinkBodyLocal =>
      'Ваше видео не доходит. Если его отключить, звук станет ровнее.';

  @override
  String get callWeakLinkBodyPeer =>
      'Связь собеседника не тянет видео. Если отключить своё, звук станет ровнее.';

  @override
  String get callWeakLinkTurnOffVideo => 'Отключить видео';

  @override
  String get callWeakLinkAskPeer => 'Попросить и собеседника';

  @override
  String get callWeakLinkDismiss => 'Оставить видео';

  @override
  String get callWeakLinkAsked =>
      'Собеседника попросили передавать только звук';

  @override
  String get clearRequestsTitle => 'Запросы на очистку';

  @override
  String get clearRequestsHint =>
      'Чаты, настроенные спрашивать перед очисткой, собирают запросы здесь. Ничего пока не стёрто, и собеседнику ничего не сообщается — ни так, ни иначе.';

  @override
  String get clearRequestsEmpty => 'Никто не просил очистить чат';

  @override
  String clearRequestsFrom(String who) {
    return '$who просит очистить ваш чат';
  }

  @override
  String get clearRequestsBody =>
      'Стирание уберёт все сообщения этого чата с этого устройства и с ваших других устройств. Отменить нельзя.';

  @override
  String get clearRequestsKeep => 'Оставить';

  @override
  String get clearRequestsErase => 'Стереть';

  @override
  String get clearRequestsConfirmTitle => 'Стереть сообщения этого чата?';

  @override
  String get clearRequestsConfirmBody =>
      'Все сообщения этого чата будут стёрты здесь и на ваших других устройствах. Отменить нельзя.';

  @override
  String get chatMenuClearPolicy => 'Кто может очистить этот чат у меня';

  @override
  String get clearPolicyAnyone => 'Любой участник';

  @override
  String get clearPolicyAdmins => 'Только администратор';

  @override
  String get clearPolicyAsk => 'Спрашивать каждый раз';

  @override
  String get clearPolicyNever => 'Никто';

  @override
  String get clearPolicyHint =>
      'Очистка истории — это запрос, а здесь ваш ответ на него. Ваша собственная очистка применяется здесь и на ваших устройствах всегда, что бы вы ни выбрали. В разговоре один на один администраторов нет, поэтому «только администратор» означает отказ.';

  @override
  String get clearRequestsNotificationTitle => 'Просят очистить чат';

  @override
  String clearRequestsNotificationBody(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count чата ждут вашего ответа. Ничего не стёрто.',
      many: '$count чатов ждут вашего ответа. Ничего не стёрто.',
      few: '$count чата ждут вашего ответа. Ничего не стёрто.',
      one: 'Один чат ждёт вашего ответа. Ничего не стёрто.',
    );
    return '$_temp0';
  }

  @override
  String get groupRemoveMine => 'Убрать мои сообщения';

  @override
  String get groupRemoveMineConfirmTitle =>
      'Убрать ваши сообщения с этого устройства?';

  @override
  String get groupRemoveMineConfirmBody =>
      'Все сообщения, которые вы написали в этой группе, будут стёрты на этом устройстве. У остальных участников копии останутся, если они сами не решат иначе. Отменить нельзя.';

  @override
  String get groupRemoveMineConfirm => 'Убрать';

  @override
  String get groupRemoveMineAskTitle => 'Попросить остальных тоже их стереть?';

  @override
  String get groupRemoveMineAskBody =>
      'Приложение каждого участника отвечает по настройке своего владельца: сотрёт сразу, спросит владельца или откажет. Какой был ответ, вам не сообщат.';

  @override
  String get groupRemoveMineAskNo => 'Не просить';

  @override
  String get groupRemoveMineAskYes => 'Попросить';

  @override
  String get groupEraseShared => 'Стереть переписку у всех';

  @override
  String get groupEraseSharedConfirmTitle => 'Стереть сообщения этой группы?';

  @override
  String get groupEraseSharedConfirmBody =>
      'Все сообщения этой группы будут стёрты на этом устройстве, а каждого участника попросят стереть то же самое. Приложение каждого отвечает по настройке своего владельца, и какой был ответ, вам не сообщат. Отменить нельзя.';

  @override
  String get groupEraseSharedConfirm => 'Стереть';

  @override
  String get groupClearPolicy =>
      'Кто может стереть сообщения этой группы у меня';

  @override
  String get groupClearPolicyHint =>
      'Удаление — это запрос, а здесь ваш ответ на него. То, что вы стираете сами, стирается здесь при любом выборе. «Только администратор» — это владелец группы и её администраторы.';

  @override
  String clearRequestsGroupOwn(String who) {
    return '$who просит стереть свои сообщения в группе';
  }

  @override
  String clearRequestsGroupAll(String who) {
    return '$who просит стереть сообщения группы';
  }

  @override
  String get clearRequestsGroupBody =>
      'Стирание уберёт эти сообщения с этого устройства. Отменить нельзя.';

  @override
  String get clearRequestsGroupOwnConfirmTitle =>
      'Стереть сообщения этого участника в группе?';

  @override
  String get clearRequestsGroupAllConfirmTitle =>
      'Стереть сообщения этой группы?';

  @override
  String get quickUnlockTitle => 'Быстрая разблокировка';

  @override
  String get hideOnFocusLoss => 'Скрывать содержимое при потере фокуса';

  @override
  String get hideOnFocusLossHint =>
      'Если выключить, содержимое окна может быть видно при переключении приложений. Блокировка по паролю настраивается отдельно.';

  @override
  String get hideOnFocusLossError =>
      'Не удалось сохранить настройку скрытия окна.';

  @override
  String get macCaptureLimit =>
      'На macOS защита окна не гарантирует, что его содержимое не попадёт в запись всего экрана.';

  @override
  String get protectedScreenCaptureTitle =>
      'Запретить снимки и запись защищённых экранов';

  @override
  String get protectedScreenCaptureWarning =>
      'Это действует на весь профиль приложения. Коды восстановления, вводимые пароли и другие секреты могут попасть на снимок, в запись или в демонстрацию экрана.';

  @override
  String get protectedScreenCaptureAllow => 'Разрешить захват экрана';

  @override
  String get protectedScreenCaptureSaveFailed =>
      'Не удалось сохранить настройку захвата экрана. Попробуйте ещё раз.';

  @override
  String get quickUnlockMenuHint => 'Графический ключ и биометрия устройства';

  @override
  String get quickUnlockHint =>
      'Выберите способы разблокировки экрана. Для открытия контейнера после перезапуска включите настройку ниже. Обычный пароль остаётся доступным. Выбор действует только на этом устройстве.';

  @override
  String get quickUnlockPattern => 'Графический ключ';

  @override
  String get quickUnlockDraw =>
      'Выберите по порядку минимум 4 разные точки: проведите пальцем или нажимайте. Чтобы оставить прежний ключ, не заполняйте обе сетки.';

  @override
  String get quickUnlockRepeat => 'Повторите последовательность';

  @override
  String get quickUnlockReset => 'Очистить обе сетки';

  @override
  String get quickUnlockMismatch => 'Последовательности не совпадают.';

  @override
  String get quickUnlockSystem => 'Биометрия / Windows Hello';

  @override
  String get quickUnlockSystemHint =>
      'Отпечаток или распознавание лица средствами ОС. Windows Hello может также предложить PIN устройства. xVeil не хранит биометрические данные.';

  @override
  String get quickUnlockUnavailable =>
      'Системная аутентификация недоступна или биометрия не настроена.';

  @override
  String get quickUnlockReason => 'Разблокировать экран xVeil';

  @override
  String get quickUnlockSaveFailed =>
      'Не удалось сохранить. Проверьте пароль, совпадение ключей (минимум 4 точки) и системное подтверждение. Если было несколько ошибок, подождите перед повтором.';

  @override
  String get quickUnlockWithPattern => 'Открыть графическим ключом';

  @override
  String get nicknameUsageHint =>
      'Передайте @имя собеседнику: его можно ввести в «Добавить контакт». Имя относится к личности, ID узла при этом не меняется.';

  @override
  String get avatarChoose => 'Выбрать фото';

  @override
  String get avatarRemove => 'Удалить фото';

  @override
  String get avatarSharingHint =>
      'Ваше фото доступно принятым контактам и связанным устройствам. Исходное имя файла и метаданные фотографии удаляются.';

  @override
  String get avatarFailed =>
      'Не удалось сохранить фото. Выберите изображение размером до 8 МиБ и повторите.';

  @override
  String get startupUnlockTitle => 'Также открывать после перезапуска';

  @override
  String get startupUnlockBiometricOnlyHint =>
      'Без повторного ввода графического ключа вход после перезапуска будет только через биометрию / Windows Hello. Ключ блокировки экрана сохранится.';

  @override
  String get startupUnlockHint =>
      'Сохраняет этот вход в защищённом хранилище ОС на этом устройстве. Запись выдаёт наличие быстрого входа, даже когда скрытый контейнер закрыт. Предыдущий сохранённый вход для этого профиля приложения заменяется. Не теряйте пароль: сброс ОС или изменение биометрии может отключить быстрый вход.';

  @override
  String get startupUnlockFailed =>
      'Не удалось открыть. Проверьте ключ или системное подтверждение; после повторных ошибок подождите перед новой попыткой. Можно ввести пароль контейнера.';

  @override
  String get startupUnlockBiometricFailed =>
      'Для входа по биометрии нужен сохранённый способ входа. Введите пароль и проверьте «Также открывать после перезапуска» и биометрию в настройках быстрой разблокировки.';

  @override
  String get wipeLeftQuickUnlock =>
      'быстрый вход в хранилище ОС — удаление не подтверждено';

  @override
  String get startupUnlockConsentSaveFailed =>
      'Настройки блокировки экрана сохранены. xVeil не смог сохранить разрешение на вход после перезапуска.';

  @override
  String get startupUnlockConsentRemoveFailed =>
      'Настройки блокировки экрана сохранены, запись из хранилища ОС удалена. xVeil не смог сохранить изменение в настройках входа.';

  @override
  String get startupUnlockSaveFailed =>
      'Настройки блокировки экрана сохранены. Не удалось настроить вход после перезапуска через системное хранилище. Разблокируйте устройство и повторите сохранение. Пароль контейнера по-прежнему работает.';

  @override
  String get startupUnlockDisableFailed =>
      'Настройки блокировки экрана сохранены. Не удалось подтвердить удаление из хранилища ОС записи для быстрого входа после перезапуска.';

  @override
  String get startupUnlockReview =>
      'Не удалось подтвердить быстрый вход после перезапуска. Чтобы настроить его заново, выберите способ входа, введите пароль и нажмите «Сохранить». Чтобы отключить быстрый вход, выключите переключатель и сохраните настройки.';

  @override
  String get chatFileSavePermissionDenied =>
      'Нет доступа для записи в это место. Выберите другую папку или разрешите доступ в системном окне выбора файла.';

  @override
  String get chatFileSavedToChosenFolder =>
      'Файл сохранён в выбранное вами место';

  @override
  String get chatFileDownloadedInApp =>
      'Загружено в папку приложения. Нажмите «Сохранить как», чтобы выбрать папку в файловом менеджере.';

  @override
  String get chatFileSaveAs => 'Сохранить как';

  @override
  String get callLockScreenTitle => 'Звонки на экране блокировки';

  @override
  String get callLockScreenAllowed =>
      'Полноэкранные звонки разрешены. Для приёма звонков при закрытом окне включите фоновую работу узла.';

  @override
  String get callLockScreenPermissionHint =>
      'Полноэкранные звонки отключены в настройках Android.';

  @override
  String get callLockScreenPermissionUnknown =>
      'Не удалось проверить разрешение на полноэкранные звонки.';

  @override
  String get callLockScreenSettingsFailed =>
      'Не удалось открыть настройки уведомлений о звонках в Android.';

  @override
  String get callAlertSettingsTitle => 'Уведомления о входящих звонках';

  @override
  String get callAlertSettingsEnabled =>
      'Android разрешает уведомления о входящих звонках.';

  @override
  String get callAlertSettingsAppBlocked =>
      'Уведомления xVeil отключены в настройках Android.';

  @override
  String get callAlertSettingsChannelBlocked =>
      'Канал уведомлений о входящих звонках отключён в Android.';

  @override
  String get callAlertSettingsChannelReduced =>
      'В Android снижена важность уведомлений о звонках. Для полноэкранного вызова нужна высокая важность.';

  @override
  String get callAlertSettingsUnknown =>
      'Не удалось проверить уведомления о входящих звонках в настройках Android.';

  @override
  String get inviteShareTab => 'Поделиться';

  @override
  String get inviteAddTab => 'Добавить';

  @override
  String get inviteShowLink => 'Показать ссылку контакта';

  @override
  String get inviteNotReady =>
      'Ваш QR появится, когда узел будет готов. Чужой контакт можно добавить во вкладке «Добавить».';

  @override
  String get callNoiseSuppression => 'Шумоподавление микрофона';

  @override
  String get callNoiseSuppressionHint =>
      'Уменьшает фоновый шум микрофона. Эхоподавление остаётся включённым.';

  @override
  String get callNoiseSuppressionFailed =>
      'Не удалось изменить шумоподавление.';

  @override
  String get onboardRecoveryCertificateDetails =>
      'Посмотреть сертификат восстановления';

  @override
  String get onboardRecoveryCodeOnlyNow => 'Код показан только сейчас.';

  @override
  String get quickUnlockMethods => 'Способы разблокировки';

  @override
  String get startupUnlockBrief =>
      'Средство входа хранится в ОС. Наличие быстрого входа будет видно.';

  @override
  String get storageHiddenBrief => 'Зашифрованное скрытое пространство';

  @override
  String get storagePlainBrief => 'Наличие данных видно на устройстве';

  @override
  String get storageCompactBrief =>
      'Нужны пароли всех личностей. Остальные будут удалены.';

  @override
  String get storageAutoCompactBrief =>
      'Сохраняет только текущую личность. Включайте, если она здесь одна.';

  @override
  String get storagePaddingBrief =>
      'Меньше расход места; слабее маскировка размера. После переоткрытия.';

  @override
  String get seedsSwitchOnBrief =>
      'Поиск включён. Указатель узнаёт ваш сетевой адрес.';

  @override
  String get seedsSwitchOffBrief => 'Поиск выключен. Добавьте узел вручную.';

  @override
  String get onboardRecoveryWhy => 'Зачем сохранять сертификат';

  @override
  String get nodeConnectTitle => 'Подключить по QR';

  @override
  String get nodeConnectHint =>
      'Запустите veil-connect на сервере и отсканируйте временный QR. Терминал оставьте открытым.';

  @override
  String get nodeConnectLink => 'Временный код подключения';

  @override
  String get nodeConnectTrust =>
      'Подключайте только свой сервер. Этот QR даёт управление с правами учётной записи, запустившей veil-connect. При закрытии скрипта доступ прекращается.';

  @override
  String get nodeConnectAction => 'Подключить';

  @override
  String get nodeConnectTemporary => 'Временный доступ по HTTPS';

  @override
  String get nodeConnectExpired =>
      'Доступ истёк. Запустите veil-connect снова и отсканируйте новый QR.';

  @override
  String get nodeConnectError =>
      'Не удалось подключиться. Проверьте код, адрес сервера, порт и сертификат.';

  @override
  String get nodeConnectRefresh => 'Обновить доступ по QR';

  @override
  String get folderSyncSavedTitle => 'Сохранённые копии';

  @override
  String get folderSyncSavedHint =>
      '«Сохранить как» создаёт отдельный файл. Входящая копия могла остаться неполной, если передача прервалась.';

  @override
  String get folderSyncSavedPrevious => 'Предыдущая версия';

  @override
  String get folderSyncSavedIncoming => 'Входящая копия';

  @override
  String get folderSyncSavedUnknown => 'Копия без сохранённого имени';

  @override
  String get folderSyncSavedUnreadable => 'Недоступна для чтения';

  @override
  String get folderSyncSavedEmpty => 'Сохранённых копий пока нет.';

  @override
  String get folderSyncSavedLoadFailed =>
      'Не удалось прочитать копии. Папка может быть занята; попробуйте обновить список.';

  @override
  String get folderSyncSavedChanged =>
      'Копия изменилась во время чтения. Обновите список и попробуйте сохранить ещё раз.';

  @override
  String get folderSyncSavedSessionChanged =>
      'Личность сменилась или заблокирована. Откройте список заново.';

  @override
  String get folderSyncSavedRefresh => 'Обновить список';

  @override
  String get folderSyncSavedNext => 'Следующая страница';

  @override
  String get folderSyncSavedRemove => 'Удалить сохранённую копию';

  @override
  String get folderSyncSavedRemoveConfirm =>
      'Выбранная копия будет удалена безвозвратно. Если она нужна, сначала сохраните её в другом месте. Текущий синхронизируемый файл останется. Копии, нужные для восстановления, удалить нельзя.';

  @override
  String get folderSyncSavedRemoved => 'Сохранённая копия удалена';

  @override
  String get folderSyncSavedRemoveFailed =>
      'Не удалось удалить копию. Возможно, она ещё нужна для восстановления. Обновите список или сохраните её в другом месте.';

  @override
  String get storageEncryptedTitle => 'Зашифрованное хранение';

  @override
  String get storageEncryptedBrief =>
      'Отдельное зашифрованное хранилище для каждой личности.';

  @override
  String get storageEncryptedBody =>
      'Количество личностей видно. Освобождённое место очищается отдельно, не затрагивая скрытые пространства.';

  @override
  String get storageChooseIdentity => 'Выберите личность';

  @override
  String get storageSelectionFailed =>
      'Не удалось сменить хранилище. Повторите попытку.';

  @override
  String get storageOpenPlain => 'Открыть без пароля';

  @override
  String get storageOwnedCleanup =>
      'Место очищается автоматически для этой личности.';

  @override
  String get storageUnencryptedTitle => 'Незашифрованное хранение';

  @override
  String get storageUnencryptedBrief =>
      'Данные на устройстве не защищены паролем.';

  @override
  String get storageUnencryptedWarning =>
      'Любой, кто получит доступ к файлам приложения, сможет прочитать переписку, файлы и ключи личности. Используйте только на доверенном устройстве.';

  @override
  String get storagePlainMasterWarning =>
      'Этот незашифрованный мастер будет хранить ключи всех привязанных личностей без шифрования.';

  @override
  String get storageNewIdentityMode => 'Хранение новой личности';

  @override
  String get storageNewMasterMode => 'Хранение пространства';

  @override
  String get identityEraseRecoveryTitle => 'Удаление личности не завершено';

  @override
  String get identityEraseRecoveryBody =>
      'Повторите попытку, чтобы завершить операцию. До этого личности не запускаются.';

  @override
  String get identityEraseRecoveryHint =>
      'Если ошибка повторяется, сохраните отчёт.';

  @override
  String get identityEraseRecoveryLock => 'Заблокировать';

  @override
  String get identityEraseRecoveryFailed =>
      'Не удалось завершить удаление. Можно повторить попытку.';

  @override
  String get identityEraseReview => 'Проверить другие файлы';

  @override
  String get identityEraseReviewTitle => 'Другие файлы в папке личности';

  @override
  String identityEraseReviewSummary(int files, int directories, int bytes) {
    return 'Файлов: $files. Папок: $directories. Размер: $bytes байт.';
  }

  @override
  String get identityEraseReviewWarning =>
      'xVeil не распознаёт эти файлы. Удалить их вместе с этой личностью? Это действие необратимо. Другие личности удалены не будут.';

  @override
  String get identityEraseReviewConfirm => 'Удалить всё в этой личности';

  @override
  String get decoyStorageTitle => 'Вход и хранение';

  @override
  String get decoyStorageHint =>
      'Для входа с этим паролем выберите «Скрытое пространство» на экране входа. Зашифрованные и открытые личности остаются в публичном каталоге. Незашифрованный мастер раскрывает ключи всех связанных с ним личностей.';

  @override
  String get identitySetupRecoveryTitle => 'Создание не завершено';

  @override
  String get identitySetupRecoveryBlank =>
      'В этом пространстве ещё нет личности. Можно создать её здесь, пройдя обычные шаги сохранения сертификата восстановления.';

  @override
  String get identitySetupRecoveryPending =>
      'Создание остановилось после записи данных. xVeil не запускает личность и не заменяет эти записи. Сохраните отчёт и вернитесь ко входу.';

  @override
  String get identitySetupRecoveryCreate =>
      'Создать личность в этом пространстве';

  @override
  String get identitySetupRecoveryMasterTitle => 'Создавали мастер?';

  @override
  String get identitySetupRecoveryMasterBody =>
      'Если создавали маскировочный мастер, вернитесь в основной мастер и повторите операцию с тем же паролем. Не создавайте здесь обычную личность вместо него.';

  @override
  String get identitySetupReplayBody =>
      'Сохранённые данные позволяют закончить создание этой личности.';

  @override
  String get identitySetupReplayAction => 'Завершить создание';

  @override
  String get identitySetupReplayError =>
      'Не удалось завершить создание. Проверьте пароль; сохраните отчёт, если ошибка повторится.';

  @override
  String get storageOwnedReclaim => 'Освободить место';

  @override
  String get storageOwnedReclaimHelp =>
      'Сжимает хранилище этой личности, сохраняя сообщения, файлы и ключи. Обычно место освобождается автоматически.';

  @override
  String get profileErasurePendingTitle => 'Сброс хранилищ не завершён';

  @override
  String get profileErasurePendingBody =>
      'Часть данных уже могла быть удалена. Обычный вход временно заблокирован, чтобы не перезаписать данные до завершения сброса.';

  @override
  String get compactOfferVisibleHint =>
      'Данные этих отдельных хранилищ сохранятся. Разрешите обновить ссылки на скрытые личности в каждом из них.';

  @override
  String get compactOfferApprovePlaintext => 'Разрешить обновление ссылок';

  @override
  String get compactOfferOutcomeUncertain =>
      'Контейнер мог уже измениться. Не повторяйте сжатие. Перезапустите приложение и проверьте личности.';

  @override
  String get masterSetupReplayBody =>
      'Завершите создание мастера и новой личности по сохранённому плану. Существующие личности сохранятся.';

  @override
  String get masterSetupReplayPassword => 'Пароль мастера';

  @override
  String get masterSetupReplayChildPassword => 'Пароль новой личности';

  @override
  String get masterAppendReplayBody =>
      'Продолжите добавление личности. Существующие данные сохранятся.';

  @override
  String get storageAclPotentialGrants =>
      'В списке прав указаны следующие разрешения. Запрещающие правила и членство в группах могут ограничивать фактический доступ.';

  @override
  String get storageAclSettingsReadOnly =>
      'xVeil может прочитать эти настройки. Сохранение изменений станет доступно, когда файл будет принадлежать вашей учётной записи, а у других учётных записей не будет права записи.';

  @override
  String get storageAclUnlockReadRisk =>
      'Другие учётные записи могут читать данные этого хранилища. Проверьте список учётных записей и прав перед продолжением.';

  @override
  String get folderSyncConfirmRoot => 'Подтвердить папку';

  @override
  String folderSyncConfirmExistingRoot(String path) {
    return 'Подтвердите, что $path — папка этой пары синхронизации. К ней будут применены история синхронизации и текущая настройка удаления.';
  }

  @override
  String folderSyncWindowsRootRedirectable(String path) {
    return 'Права Windows могут позволить другой учётной записи перенаправить $path. Выберите папку, путь к которой защищён от перенаправления другими учётными записями, или попросите администратора проверить права.';
  }

  @override
  String get mediaCameraPermissionDenied =>
      'Доступ к камере запрещён. Разрешите xVeil использовать камеру в настройках конфиденциальности системы и повторите попытку.';

  @override
  String get mediaMicrophonePermissionDenied =>
      'Доступ к микрофону запрещён. Разрешите xVeil использовать микрофон в настройках конфиденциальности системы и повторите попытку.';

  @override
  String get mediaPermissionCheckUnavailable =>
      'Не удалось проверить доступ к устройству. Откройте настройки конфиденциальности системы или повторите попытку.';

  @override
  String get mediaScreenPermissionDeclined =>
      'Разрешение на показ экрана отклонено или запрос был закрыт. Начните показ снова и подтвердите системный запрос.';

  @override
  String get mediaScreenStartFailed =>
      'Не удалось начать показ экрана. Завершите другие сеансы захвата экрана и повторите попытку.';

  @override
  String get mediaScreenStopUnconfirmed =>
      'Не удалось подтвердить остановку показа экрана. Повторите попытку.';

  @override
  String get notificationPermissionDenied =>
      'Системные уведомления для xVeil отключены. Их можно включить в настройках системы.';

  @override
  String get devicesPairLanDenied =>
      'Система запретила доступ к локальной сети. Проверьте разрешение на локальную сеть или правила файрвола для xVeil. Ниже доступен другой способ связывания.';

  @override
  String get quickUnlockAuthCancelled =>
      'Системная проверка отменена. Повторите попытку или используйте пароль.';

  @override
  String get quickUnlockAuthNotEnrolled =>
      'Настройте биометрию или вход на устройстве в системных настройках и повторите попытку.';

  @override
  String get quickUnlockAuthLockedOut =>
      'Системная проверка заблокирована. Используйте пароль и восстановите доступ к биометрии в настройках системы.';

  @override
  String get quickUnlockAuthFailed =>
      'Системе не удалось подтвердить вход. Проверьте настройки входа на устройстве или используйте пароль.';

  @override
  String get storageAclMaintenanceBlocked =>
      'Эта операция заменяет файл, права которого xVeil не может сохранить. Проверьте права доступа перед повторной попыткой.';

  @override
  String get storageAclRetryOperation =>
      'Выбор принят. Повторите операцию, когда будете готовы.';

  @override
  String get storageAclReview => 'Посмотреть права доступа';

  @override
  String get startupRuntimeAccessDenied =>
      'Система запретила доступ к служебной папке управления подключением. Проверьте права своей учётной записи или выберите другую папку.';

  @override
  String get plainDownloadExistingDestination =>
      'Файл с таким именем уже существует. Выберите другое имя, чтобы сохранить существующий файл.';

  @override
  String get exportAccessPolicyCannotBePreserved =>
      'Не удалось сохранить права доступа к существующему файлу. Файл сохранён без изменений. Выберите другое имя.';

  @override
  String get exportDestinationChanged =>
      'Место сохранения изменилось во время записи. Проверьте папку и снова выберите имя файла.';

  @override
  String get exportDestinationNotFile =>
      'Выбранный путь указывает на папку или другой объект. Выберите имя обычного файла.';

  @override
  String get exportPartialMayRemain =>
      'В выбранном месте мог остаться неполный файл.';

  @override
  String get folderSyncPropagateDeletions => 'Синхронизировать удаления';

  @override
  String get folderSyncPropagateDeletionsHelp =>
      'Удаления приостанавливаются, пока другие учётные записи могут менять папку.';

  @override
  String get folderSyncAclTraversalRisk =>
      'Другие учётные записи могут проходить через эту папку. Они могут открывать элементы по имени, если права самих элементов это позволяют.';

  @override
  String get storageAclInheritedGrants =>
      'Права, которые могут наследовать файлы и подпапки';

  @override
  String get startupUnlockVaultCancelled =>
      'Системная аутентификация отменена. Нажмите «Сохранить» ещё раз, чтобы настроить вход после перезапуска.';

  @override
  String get startupUnlockVaultNotEnrolled =>
      'Для системного хранилища нужна зарегистрированная биометрия. Настройте отпечаток или распознавание лица в параметрах системы и повторите сохранение.';

  @override
  String get startupUnlockVaultLockedOut =>
      'Система временно заблокировала биометрию. Разблокируйте устройство его кодом и повторите сохранение.';

  @override
  String get startupUnlockVaultProtectionChanged =>
      'Система отозвала ключ быстрого входа. Проверьте настройки биометрии и повторите сохранение с паролем контейнера.';

  @override
  String get startupUnlockVaultUnavailable =>
      'Системное хранилище или биометрия сейчас недоступны. Проверьте устройство и настройки безопасности, затем повторите сохранение.';

  @override
  String get networkBackgroundRequestUnavailable =>
      'Android не смог открыть запрос на отключение оптимизации батареи. Разрешение можно проверить в настройках системы.';

  @override
  String get mediaPermissionRestricted =>
      'Системное ограничение блокирует доступ к микрофону или камере.';

  @override
  String get transferArchivePickFailed =>
      'Не удалось выбрать архив. Попробуйте выбрать файл снова.';

  @override
  String transferArchiveReadFailed(String path, String reason) {
    return 'Не удалось прочитать архив по пути $path. $reason';
  }

  @override
  String get plainDownloadChooseDestinationAgain =>
      'Не удалось проверить исходный файл загрузки. Выберите место сохранения заново.';

  @override
  String get profileAclAllowSession => 'Разрешить до перезапуска';

  @override
  String get profileEraseExtraFiles =>
      'Если подтвердить выбор и повторить попытку, эти дополнительные файлы будут удалены вместе с профилем. Удаление необратимо.';

  @override
  String get notificationPermissionPolicy =>
      'Политика системы блокирует уведомления xVeil. Обратитесь к администратору устройства.';

  @override
  String get notificationPermissionManifest =>
      'Эта установка xVeil не может отправлять системные уведомления.';

  @override
  String get notificationPermissionUnknown =>
      'Не удалось проверить состояние системных уведомлений. Проверьте настройки уведомлений устройства.';

  @override
  String get networkBackgroundPermissionUnknown =>
      'Не удалось проверить системное исключение из оптимизации батареи.';

  @override
  String get networkBackgroundPermissionGranted =>
      'Оптимизация батареи Android для xVeil отключена.';

  @override
  String get networkBackgroundServiceInactive =>
      'Фоновая работа включена, но служба или удержание процессора не активны. Передача файлов может замедляться при выключенном экране.';

  @override
  String get networkBackgroundSystemRestricted =>
      'Android может ограничивать скорость передачи в фоне (оптимизация батареи или энергосбережение).';

  @override
  String get networkBackgroundServiceUnknown =>
      'Не удалось проверить фактическое состояние фоновой службы.';

  @override
  String get networkBackgroundServiceChangeFailed =>
      'Не удалось изменить состояние фоновой службы. Переключатель показывает выбранную настройку.';

  @override
  String get networkBackgroundPreferenceNotSaved =>
      'Не удалось сохранить выбор фоновой работы. При следующем запуске приложения настройка может отличаться от выбранной сейчас.';

  @override
  String get networkBackgroundSettingsUnavailable =>
      'Android не смог открыть системные настройки xVeil.';

  @override
  String get exportDirectoryAccessRisk =>
      'Другие аккаунты могут менять записи в этой папке и могут переместить или удалить экспортированный файл.';

  @override
  String downloadDestinationAccessDenied(String path) {
    return 'Система запретила доступ к месту загрузки «$path». Загрузка приостановлена. Проверьте права или выберите другое место.';
  }

  @override
  String sendSourceAccessDenied(String path) {
    return 'Система запретила чтение «$path».';
  }

  @override
  String get mediaPermissionStatusUnavailable =>
      'Не удалось определить, разрешает ли система доступ к микрофону или камере.';

  @override
  String get storageAclInheritedFilesAndFolders => 'файлы и папки';

  @override
  String get storageAclInheritedFiles => 'файлы';

  @override
  String get storageAclInheritedFolders => 'папки';

  @override
  String get storageAclDirectChildrenOnly => 'только непосредственные потомки';

  @override
  String get trustedDeviceTitle => 'Доверенное устройство';

  @override
  String get trustedDeviceDescription =>
      'Автоматически продлевать свидетельство устройства этой личности без повторного ввода секрета восстановления.';

  @override
  String get trustedDeviceRisk =>
      'Секрет восстановления будет зашифрован, а ключ шифрования сохранён в защищённом хранилище ОС этого компьютера или телефона. Получивший контроль над устройством и открытой личностью может получить возможность восстановить её. Включайте только на доверенном устройстве.';

  @override
  String get trustedDeviceEnable => 'Доверять этому устройству';

  @override
  String get trustedDeviceDisable => 'Отменить доверие';

  @override
  String get trustedDeviceEnabled =>
      'Свидетельство этого устройства будет продлеваться автоматически.';

  @override
  String get trustedDeviceOff =>
      'При необходимости продления потребуется секрет восстановления.';

  @override
  String get trustedDeviceUnavailable =>
      'Не удалось проверить или удалить сохранённое доверие. Можно отменить доверие или настроить его заново.';

  @override
  String get trustedDeviceSetupFailed =>
      'Не удалось сохранить доверие к устройству. Личность доступна; настройте доверие позже в разделе «Мои устройства».';

  @override
  String get trustedDeviceForgetFailed =>
      'Не удалось подтвердить удаление ключа доверия. Автопродление отключено для этого сеанса. Повторите в разделе «Мои устройства».';

  @override
  String get trustedDeviceForgotten => 'Доверие к устройству отменено.';

  @override
  String get trustedDeviceRenewed =>
      'Свидетельство устройства автоматически продлено.';

  @override
  String get transferExportSectionsSkipped =>
      'Архив может быть неполным: часть данных сообществ или облака недоступна либо превышает ограничения формата.';

  @override
  String get transferEstimateIncomplete =>
      'Часть данных сообществ или облака не удалось подсчитать. Оценка неполная; при экспорте приложение попробует прочитать их снова.';

  @override
  String get transferEstimateUnknown =>
      'Размер не подсчитан. Можно попробовать выполнить экспорт.';

  @override
  String get transferRetryEstimate => 'Повторить подсчёт размера';

  @override
  String get recoveryProtectionLabel => 'Защита сертификата восстановления';

  @override
  String get recoveryProtectionCode =>
      'Отдельный случайный код (рекомендуется)';

  @override
  String get recoveryProtectionPassword => 'Собственный пароль';

  @override
  String get recoveryProtectionFile => 'Только файл — без пароля';

  @override
  String get recoveryPasswordHint =>
      'Используйте длинный уникальный пароль (не менее 12 символов). Argon2id делает каждую попытку подбора дорогой, но слабый пароль всё равно можно подобрать офлайн.';

  @override
  String get recoveryPasswordConfirm => 'Повторите пароль сертификата';

  @override
  String get recoveryFileOnlyRisk =>
      'Любой, кто получит этот файл, сможет управлять вашей личностью. Храните его в доверенном месте или зашифрованном хранилище.';

  @override
  String get recoveryFileOnlyAccept =>
      'Я понимаю, что одного файла достаточно для доступа к моей личности.';

  @override
  String get recoveryReissueWarning =>
      'Повторный выпуск сертификата не отзывает старые копии. Старый сертификат и его секрет всё ещё восстанавливают ту же личность.';

  @override
  String get recoveryApplyProtection => 'Применить защиту';

  @override
  String get recoveryPasswordLabel => 'Пароль сертификата';

  @override
  String get recoveryPasswordSaved =>
      'Храните этот пароль отдельно от сертификата. Сбросить его невозможно.';

  @override
  String get recoveryFileOnlySaved =>
      'Одного этого файла достаточно для восстановления личности.';

  @override
  String get recoveryArchiveFileOnly =>
      'Архив содержит сертификат без пароля. Защитите сам архив.';

  @override
  String get mediaMusicArtist => 'Исполнитель';

  @override
  String get mediaMusicAlbum => 'Альбом';

  @override
  String get mediaMusicGenre => 'Жанр';

  @override
  String get mediaMusicIndexTags => 'Прочитать теги доступной музыки';

  @override
  String get mediaMusicAllTracks => 'Все композиции';

  @override
  String mediaMusicTagged(int tagged, int total) {
    return 'Теги музыки: $tagged из $total композиций. Прочитаны только уже имеющиеся на устройстве файлы.';
  }

  @override
  String get mediaMusicTagLimit =>
      'Индекс музыкальных тегов заполнен. Воспроизведение и плейлисты доступны.';

  @override
  String get mediaMinimizeMusic => 'Свернуть проигрыватель';

  @override
  String get mediaExpandMusic => 'Открыть проигрыватель';

  @override
  String get mediaCloseMusic => 'Остановить и закрыть проигрыватель';

  @override
  String get mediaPause => 'Пауза';

  @override
  String get mediaEmbeddedSubtitles => 'Встроенные субтитры';

  @override
  String get mediaBackgroundMusic => 'Музыка в фоне';

  @override
  String get mediaBackgroundMusicBody =>
      'Если ОС разрешает, музыка продолжит играть при сворачивании приложения или выключении экрана. Блокировка или смена личности xVeil всегда останавливает проигрыватель.';

  @override
  String get rendezvousTitle => 'Имя сети и ключ точки встречи';

  @override
  String get rendezvousName => 'Имя сети';

  @override
  String get rendezvousNameHint => 'Пустое — сеть этой сборки.';

  @override
  String get rendezvousKey => 'Ключ точки встречи';

  @override
  String get rendezvousKeyHint => 'Пустой — общая точка для этого имени.';

  @override
  String get rendezvousKeyEmpty => 'Ключ: пустой';

  @override
  String get rendezvousKeySet => 'Ключ: задан';

  @override
  String get rendezvousExplain =>
      'Имя и необязательный ключ выбирают публичные точки встречи BitTorrent DHT и Nostr. Это не авторизация доступа и не изоляция уже подключённой сети. Известные узлы и другие включённые способы обнаружения остаются доступны.';

  @override
  String get rendezvousInvalidName =>
      '1–64 строчных латинских символа, цифры или дефисы. Начните с буквы, без дефиса в конце. Зарезервированные имена должны соответствовать сборке.';

  @override
  String get rendezvousInvalidKey =>
      'Ключ должен занимать не более 256 байт UTF-8.';

  @override
  String get rendezvousSaveFailed =>
      'Не удалось сохранить настройки точки встречи.';

  @override
  String get rendezvousReadFailed =>
      'Не удалось прочитать сохранённую точку встречи. Публичный поиск не включается наугад.';

  @override
  String get identityRestoreAction => 'Восстановить';

  @override
  String get identityRestoreTitle => 'Восстановить эту личность';

  @override
  String get identityRestoreBody =>
      'В этой личности есть сертификат восстановления, но нет ключевого материала, поэтому узел не запускается по известному адресу. Выберите сертификат и введите его код восстановления — личность вернётся по тому же адресу.';

  @override
  String get identityRestoreFailed =>
      'Сертификат или его код не открыли эту личность.';
}
