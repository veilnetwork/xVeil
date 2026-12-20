# Installing xVeil / Установка xVeil

[English](#english) · [Русский](#русский)

## English

Choose a stable version on the [Releases page](https://github.com/veilnetwork/xVeil/releases/latest).
For everyday use, choose a file from the table. Release candidates can skip
automated tests. Keep a backup of your identity before testing one.

To try xVeil without installing, follow the [Web preview guide](browser/README-EN.md).
Use a test identity. The browser discovers public nodes automatically.

### What is published

| Platform | File | How to start |
|---|---|---|
| Android, most phones | [`app-arm64-v8a-release.apk`](https://github.com/veilnetwork/xVeil/releases/latest/download/app-arm64-v8a-release.apk) | Open the APK on the phone |
| Android, 32-bit ARM | [`app-armeabi-v7a-release.apk`](https://github.com/veilnetwork/xVeil/releases/latest/download/app-armeabi-v7a-release.apk) | Open the APK on the phone |
| Android, x86-64 | [`app-x86_64-release.apk`](https://github.com/veilnetwork/xVeil/releases/latest/download/app-x86_64-release.apk) | For x86-64 devices and emulators |
| Windows x64 | [`xveil-windows-x64.zip`](https://github.com/veilnetwork/xVeil/releases/latest/download/xveil-windows-x64.zip) | Extract the whole ZIP and run `xveil.exe` |
| Windows ARM64 | [`xveil-windows-arm64.zip`](https://github.com/veilnetwork/xVeil/releases/latest/download/xveil-windows-arm64.zip) | Extract the whole ZIP and run `xveil.exe` |
| Linux x64 | [`xveil-linux-x64.tar.gz`](https://github.com/veilnetwork/xVeil/releases/latest/download/xveil-linux-x64.tar.gz) | Extract and run `bundle/xveil` |
| Linux ARM64 | [`xveil-linux-arm64.tar.gz`](https://github.com/veilnetwork/xVeil/releases/latest/download/xveil-linux-arm64.tar.gz) | Extract and run `bundle/xveil` |
| Alpine Linux x64 | [`xveil-linux-x64-musl.tar.gz`](https://github.com/veilnetwork/xVeil/releases/latest/download/xveil-linux-x64-musl.tar.gz) | Install the libraries below and run `bundle/xveil-musl` |

The separate `veil-connect` script and `veil-connect.sha256` checksum are for
[setting up a server](doc/NODE-CONNECT-QR.md). You can skip them when installing the app.

### Android

For a first installation, download the APK that matches your device,
open it in the file manager and confirm installation. If prompted, allow
installation from that file manager for this operation.

When updating, open the matching APK over the installed version. If Android
reports a signature mismatch, check the source of both builds before proceeding.
Uninstalling the old app can erase its local data. If a vendor blocks installation
over USB, copy the APK to the phone and open it in the file manager.

### Windows

Check the archive against the SHA-256 digest on the release page before
running it. The application lacks an Authenticode signature, so SmartScreen
may warn about an unknown publisher.

Keep the executable, DLLs and data folder together in a local directory.
If OneDrive manages the directory, select **Always keep on this device**
and wait for all files to finish downloading. Online-only DLLs can prevent startup.

### Linux

The x64 and ARM64 bundles target Ubuntu 22.04. CI checks the required symbol
versions against glibc 2.35 and GLIBCXX 3.4.30. Install the GTK 3 runtime
and `libsecret-1-0` on Debian or Ubuntu. Quick unlock also needs a running
Secret Service keyring. Password unlock still works without a keyring.

On Alpine x64, install the runtime libraries before starting `bundle/xveil-musl`.

```sh
apk add gcompat gtk+3.0 mesa-gl libsecret
```

For the optional tray icon, add `libayatana-appindicator` and `libdbusmenu-gtk3`.

### macOS and iOS — build it yourself

Apple platforms require a local build. Follow [BUILDING.md](BUILDING.md)
for Xcode, native libraries, media support and network configuration.

On a Mac without provisioning profiles, `python3 builder.py macos --release`
produces an ad-hoc signed `build/macos/Build/Products/Release/xveil.app`
for local use. This variant omits the system VPN extension. Installing on
an iPhone requires provisioning profiles for the app and its packet tunnel,
including the Network Extension capability.

### First connection

Create an identity or open an existing one. In **Add contact**, share your
invitation. Ask the other person to open it and send a request. Accept the
request and exchange a message.

Open **Overlay network** to check connectivity and read any startup warning.
If you chose manual discovery, add a peer using a `veil:bootstrap?…` link.
An active peer count confirms overlay connections. Check the recipient's
acceptance of the contact request separately.

### Diagnostics

Choose a diagnostic build only when investigating a problem. Look for
`-release-debug.apk` on Android, `-debug.zip` on Windows or `-debug.tar.gz`
on glibc Linux. Despite the filename, these are release builds with a
bounded, in-memory event journal. To build one locally, set
`XVEIL_DIAGNOSTICS=1` when running `builder.py` with `--release`.

1. Reproduce the issue. Keep xVeil open.
2. Go to **Settings → Copy diagnostic report** or use the save icon to export
   `xveil-diagnostics.json`. The welcome screen also offers these controls.
3. Review the report before sharing. For a delivery or call issue, collect
   a report on each device during the same attempt.

The report includes versions, startup stages, error codes, delivery counters
and call statistics. It excludes message content, contact names, keys and file
paths. Closing the process clears the journal. Share reports manually.

---

## Русский

Откройте [последний стабильный релиз](https://github.com/veilnetwork/xVeil/releases/latest)
и выберите файл из таблицы. Предварительные версии могут выходить без
автоматических тестов. Перед их проверкой сделайте резервную копию личности.

Чтобы попробовать xVeil без установки, откройте [инструкцию для браузера](browser/README.md).
Используйте тестовую личность. Браузер найдёт публичные узлы автоматически.

### Что публикуется

| Платформа | Файл | Как запустить |
|---|---|---|
| Android, большинство телефонов | [`app-arm64-v8a-release.apk`](https://github.com/veilnetwork/xVeil/releases/latest/download/app-arm64-v8a-release.apk) | Откройте APK на телефоне |
| Android, 32-битный ARM | [`app-armeabi-v7a-release.apk`](https://github.com/veilnetwork/xVeil/releases/latest/download/app-armeabi-v7a-release.apk) | Откройте APK на телефоне |
| Android, x86-64 | [`app-x86_64-release.apk`](https://github.com/veilnetwork/xVeil/releases/latest/download/app-x86_64-release.apk) | Для устройств и эмуляторов x86-64 |
| Windows x64 | [`xveil-windows-x64.zip`](https://github.com/veilnetwork/xVeil/releases/latest/download/xveil-windows-x64.zip) | Распакуйте весь архив и запустите `xveil.exe` |
| Windows ARM64 | [`xveil-windows-arm64.zip`](https://github.com/veilnetwork/xVeil/releases/latest/download/xveil-windows-arm64.zip) | Распакуйте весь архив и запустите `xveil.exe` |
| Linux x64 | [`xveil-linux-x64.tar.gz`](https://github.com/veilnetwork/xVeil/releases/latest/download/xveil-linux-x64.tar.gz) | Распакуйте и запустите `bundle/xveil` |
| Linux ARM64 | [`xveil-linux-arm64.tar.gz`](https://github.com/veilnetwork/xVeil/releases/latest/download/xveil-linux-arm64.tar.gz) | Распакуйте и запустите `bundle/xveil` |
| Alpine Linux x64 | [`xveil-linux-x64-musl.tar.gz`](https://github.com/veilnetwork/xVeil/releases/latest/download/xveil-linux-x64-musl.tar.gz) | Установите библиотеки и запустите `bundle/xveil-musl` |

Скрипт `veil-connect` и контрольная сумма `veil-connect.sha256` нужны для
[настройки сервера](doc/NODE-CONNECT-QR-RU.md). При установке приложения их можно пропустить.

### Android

Для первой установки скачайте APK для своего устройства, откройте его
в файловом менеджере и подтвердите установку. Если Android запросит
разрешение на установку из этого файлового менеджера, дайте его на время
установки.

Для обновления откройте подходящий APK поверх установленной версии.
Если Android сообщает о несовпадении подписей, проверьте происхождение обеих
сборок. Удаление старого приложения может стереть локальные данные. Если
телефон блокирует установку по USB, скопируйте APK на устройство и откройте
его в файловом менеджере.

### Windows

До запуска сверьте SHA-256 архива с контрольной суммой на странице релиза.
У приложения нет подписи Authenticode, поэтому SmartScreen может предупредить
о неизвестном издателе.

Оставьте программу, DLL и папку данных вместе в локальном каталоге.
Если им управляет OneDrive, выберите «Всегда сохранять на этом устройстве»
и дождитесь загрузки всех файлов. Когда DLL доступны только в облаке,
программа может не запуститься.

### Linux

Сборки x64 и ARM64 рассчитаны на Ubuntu 22.04. В CI проверяются версии
символов вплоть до glibc 2.35 и GLIBCXX 3.4.30. На Debian и Ubuntu установите
библиотеки GTK 3 и `libsecret-1-0`. Для быстрой разблокировки нужна работающая
связка ключей Secret Service. Вход по паролю доступен и без неё.

На Alpine x64 перед запуском `bundle/xveil-musl` установите библиотеки.

```sh
apk add gcompat gtk+3.0 mesa-gl libsecret
```

Для значка в трее дополнительно нужны `libayatana-appindicator` и `libdbusmenu-gtk3`.

### macOS и iOS — собирать самому

Для платформ Apple нужна локальная сборка. Подготовка Xcode, нативных
библиотек, движка звонков и параметров сети описана в [инструкции по сборке](BUILDING.md#русский).

На Mac без профилей подготовки команда `python3 builder.py macos --release`
создаёт приложение `build/macos/Build/Products/Release/xveil.app` с локальной
подписью ad-hoc. Системное расширение VPN в эту сборку не входит.
Для установки на iPhone нужны профили подготовки приложения и туннеля
с разрешением Network Extension.

### Первое подключение

Создайте личность или войдите в существующую. В разделе «Добавить контакт»
скопируйте приглашение и передайте его собеседнику. Попросите его открыть
приглашение и отправить запрос. Примите запрос и обменяйтесь сообщениями.

Откройте «Оверлей-сеть» и проверьте состояние подключения и предупреждения
о запуске. Если выбран ручной поиск, добавьте пир по ссылке `veil:bootstrap?…`.
Счётчик активных узлов показывает соединения с сетью. Отдельно проверьте,
принял ли собеседник запрос на добавление в контакты.

### Диагностика

Для разбора проблем есть сборки с ограниченным журналом событий в памяти.
Выбирайте файл с окончанием `-release-debug.apk` для Android, `-debug.zip` для
Windows или `-debug.tar.gz` для Linux с glibc. Несмотря на имя файла,
это релизные сборки. Для локальной сборки задайте `XVEIL_DIAGNOSTICS=1`
при запуске `builder.py` с флагом `--release`.

1. Воспроизведите проблему и оставьте приложение открытым.
2. Выберите «Настройки → Скопировать диагностический отчёт» или сохраните
   `xveil-diagnostics.json` значком рядом. Эти кнопки есть и на экране приветствия.
3. Просмотрите файл перед отправкой. Если проблема касается доставки или звонков,
   соберите отчёты на обоих устройствах за одну и ту же попытку.

В отчёте есть версии, этапы запуска, коды ошибок, счётчики доставки и статистика
звонков. Содержимое сообщений, имена контактов, ключи и пути к файлам
исключены. При закрытии процесса журнал очищается. Отчёт отправляется вручную.
