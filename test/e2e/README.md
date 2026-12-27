# `test/e2e` — the multi-device harness

An end-to-end harness for the multi-device checklist, so that multi-device
behaviour stops depending on one person driving a manual stand.

Everything here runs against the **real stack**: the real `veilclient-ffi`
dylib, real embedded veil nodes, real deniable containers, a real local relay
island of `veil-cli` processes, and the app's own Riverpod providers. Nothing
substitutes a signer, a transport or a fold. This project has repeatedly had
unit suites go green while the live node was dead; the whole point of this
subtree is to be the suite that cannot.

---

## Running it

```bash
export XVEIL_E2E_VEIL_CLI="$PWD/third_party/veil/target/debug/veil-cli"
export VEIL_FFI_DYLIB="$PWD/third_party/veil/target/debug/libveilclient_ffi.dylib"
export HIDDEN_VOLUME_FFI_DYLIB="$PWD/third_party/hidden-volume/target/debug/libhidden_volume_ffi.dylib"
export XVEIL_HV_DYLIB="$HIDDEN_VOLUME_FFI_DYLIB"
# Required for connected calls; use a real engine built for this SDK.
export VEIL_MEDIA_DYLIB="/absolute/path/to/libveil_media.dylib"
export TMPDIR=/private/tmp/

flutter test test/e2e/                          # everything
flutter test test/e2e/relay_cluster_test.dart   # just the island
flutter test test/e2e/device_fixture_test.dart  # just the app stacks
flutter test test/e2e/multi_device_e2e_test.dart --plain-name "case 3/8"
```

Build the binaries first — the suite never builds anything itself:

```bash
scripts/build-native.sh --no-compiled-in-seeds  # debug: both FFI libraries + veil-cli
```

**`veil-cli` and `libveilclient_ffi` must come from the SAME build.** They talk
to each other over the wire, and a mismatched pair fails as
`VeilAbiContractMismatch` at best and as "the island never converged" at worst.
`scripts/build-native.sh` builds both from the same tree in one go, which is why
it is the recommended path rather than two `cargo build`s.

The anonymous-call startup fixture also supports a long first call:

```bash
XVEIL_E2E_ANONYMOUS=1 XVEIL_E2E_CALL_HOLD_SECONDS=660 \
  flutter test --no-pub test/e2e/onion_call_startup_process_e2e_test.dart
```

`XVEIL_E2E_CALL_HOLD_SECONDS` accepts 5–720 seconds (default 5). Both endpoints
must continue receiving audio RTP in every five-second observation window.
The second call, after the primary device stops, retains its short hold. This
checks packet continuity and call lifecycle, not speech quality or loudness.

Set `XVEIL_E2E_CALL_FILE_BYTES=3145979` to additionally send a fresh 3 MiB plus
251-byte file from C to the answerer after that hold. Valid sizes are 3–16 MiB;
0 disables the transfer. The call stays active until the reliable anonymous
stream finishes and the received bytes pass SHA-256 verification. Both contacts'
P2P overrides are temporarily denied and restored before hangup. Audio reception
is also observed while the download runs. The fixture owns this transfer and
cancels it on failure before disposing the devices.
Completion has a size-dependent bound (90 seconds plus one second per 4 KiB),
because endpoint DATA pacing during a call can be as low as 5 KiB/s before wire
overhead. Separately, two minutes without another verified piece write fails
the test. This distinguishes slow progress from a stalled stream; it does not
qualify file throughput. For private diagnostics, opt into
`XVEIL_E2E_BULK_STREAM_TRACE=1`; raw endpoint logs are not anonymous reports.

### Route return

The macOS test checks the same active video call on P2P, on relay after
one endpoint requests recovery, and after both return to P2P. Each stage
requires incoming audio RTP and new decoded frames at both ends. The test
uses a synthetic tone and the native moving I420 source.

Set the three base gates above before running the test.

```bash
export TMPDIR=/private/tmp/
media_dir=$(mktemp -d /private/tmp/xveil-route-media.XXXXXXXX)
VEIL_MEDIA_TEST_HOOKS=1 \
  bash third_party/veil/flutter/veil_media/macos/build_veil_media_dylib.sh "$media_dir"
XVEIL_E2E_SYNTHETIC_MEDIA=1 VEIL_MEDIA_TEST_VIDEO=1 \
  VEIL_MEDIA_DYLIB="$media_dir/libveil_media.dylib" \
  flutter test --no-pub test/e2e/call_route_return_process_e2e_test.dart
```

### Native recovery preflight

Before running the recovery tests, select an embedded library built from the
same Veil revision as the Dart bindings. On the Mac stand run the following
from the xVeil checkout. Replace the Veil path with the selected checkout.

```sh
python3 scripts/check_veil_abi.py --recovery --veil-dir ../veil-p0-mainline "$VEIL_FFI_DYLIB"
```

The check compares the generated header, Dart contract and loaded native
contract. It also checks all eight Mainline, Nostr and volunteer exports
in the header and library. A feature-disabled build can have the correct
contract and still lack exports. The Android chat runner performs the
host check before building its disposable APK. This check covers the
interface only. Verify the library's build inputs and run the transport tests
separately.

### Проверка библиотеки перед испытанием восстановления связи

Для проверки нужен встроенный узел из той же ревизии Veil, что и привязки
Dart. Выполните команду выше из корня xVeil, подставив путь к выбранной
копии Veil. Проверка сверяет заголовок C, контракт Dart и загруженную
библиотеку, затем ищет в заголовке и библиотеке восемь функций Mainline,
Nostr и добровольного реле. При отключённых функциях контрольные значения
могут совпасть даже без нужных точек входа. Стенд Android проверяет
библиотеку Mac до сборки тестового APK. Происхождение сборки и работу
сетевых маршрутов проверяйте отдельно.

### Mainline restart without public bootstrap

In an open, non-anonymous native profile, enable **Look for available nodes**
and **BitTorrent's public index** in Network. Open **Mainline DHT addresses**
and enter up to three distinct public IPs with UDP ports, one per line.
Use `IPv4:port` or `[IPv6]:port`. Ask someone running a reachable Mainline
node for its address. Veil invites and WSS URLs cannot be used here.
Save and restart the node. Leave the field empty to clear manual hints.
The setting belongs to this identity and rendezvous configuration. A
manual hint enters the contact cache only after a response. These nodes
see your source IP. Public router DNS remains a fallback.

Run `flutter test --no-pub test/bundled_seeds_choice_test.dart` for the
editor. The native test below reopens the encrypted profile and applies
both IPv4 and IPv6 hints alongside separate cached contacts. It does
not attempt to reach the example addresses. The separate opt-in time
witness lookup uses explicit `global.mainline_seeds` before router DNS.
It has no live profile cache and is not invoked on normal xVeil startup.
Veil `15953a6a` tests this with a simulated responder and a DNS future
that fails if polled.

Run `flutter test --no-pub test/mainline_checkpoint_test.dart` with
`XVEIL_MAINLINE_TEST_LIB` pointing to the embedded Veil library and
`HIDDEN_VOLUME_FFI_DYLIB` and `XVEIL_HV_DYLIB` pointing to the same storage
library. Use the Dart bindings generated with that Veil library. The native
case opens a temporary encrypted profile, closes it and restores contacts into
a fresh node. It starts the discovery worker with a zero peer target to avoid
sending packets to fixture addresses. A skipped native case proves no restart.

In the Veil checkout run
`cargo test --locked -p veil-node-runtime --lib -- mainline_cache publication_time_discovery`.
The loopback UDP test stops all four bootstrap routers after the first
lookup. The same client repeats discovery using a cached contact, then
receives no UDP replies for one round. After connectivity returns, a fresh
client restores the snapshot, finds the peer and announces with a fresh
token. DNS lookups fail the test during the warm and restarted lookups.

Veil `e77bf63a` also tests an expired row followed by six silent contacts
and one reachable contact. When DNS returns nothing, the runtime saves
the changed order without refreshing timestamps. A new UDP client reaches
the seventh contact and announces without DNS. Separate cases use a numeric
hint with an empty or malformed snapshot. The xVeil encrypted profile test
supplies a reordered snapshot during the write delay and checks its order
after closing and reopening the volume. These are separate loopback and
storage tests. They do not measure public DHT availability.

Veil `d4d8893d` covers four cached contacts that accept announcements.
Only the fourth returns a peer. With three queries per pass, the first
pass announces to three nodes and saves the changed contact order. A new
client finds the peer and announces to three nodes with fresh tokens.
Any router DNS lookup fails the test.

Veil `124a1cb5` tests three UDP passes with a fresh client each time.
One node returns a peer and accepts an announcement. The two silent
neighbors move behind the next contacts even though the lookup succeeded.
The test checks all six silent contacts keep their original timestamps.
A separate simulated lookup keeps an IPv6 contact during an IPv4-only pass.

The xVeil setting holds 2,048 bytes across up to four network scopes.
When trimming, keep the most recent respondent for each address family
and fill the remaining space from the front in lookup order. The native
test imports 63 public addresses and one loopback address, verifies
loopback filtering and restores the shortened list from the encrypted
volume into a second node. Both freshest contacts survive at the tail.
No IPv6 Internet connection is required or tested here.

### Перезапуск Mainline без публичных серверов

В открытом неанонимном профиле нативного приложения включите в разделе
сети **Искать доступные узлы** и **Открытый указатель BitTorrent**.
Откройте **Адреса Mainline DHT** и введите до трёх разных публичных IP
с UDP-портами, по одному на строку. Подходят форматы `IPv4:порт` и
`[IPv6]:порт`. Адрес можно попросить у владельца доступного узла Mainline.
Приглашения Veil и адреса WSS здесь не подходят. Сохраните изменения и
перезапустите узел. Чтобы убрать адреса, сохраните пустое поле. Настройка
привязана к личности и параметрам точки встречи. В кеш адрес попадёт
только после ответа. Эти узлы видят ваш IP. При неудаче остаётся поиск
публичных маршрутизаторов через DNS.

Команда `flutter test --no-pub test/bundled_seeds_choice_test.dart`
проверяет форму. Нативный тест ниже открывает профиль повторно и применяет
IPv4 и IPv6 вместе с контактами из кеша. Он не отправляет пакеты
по адресам из примера. Отдельный поиск свидетелей времени при явном
включении использует `global.mainline_seeds` до DNS. У него нет доступа
к кешу запущенного профиля. При обычном старте xVeil он не вызывается.
В Veil `15953a6a` этот путь проверяется с имитацией отвечающего узла.
Любое обращение к DNS при его успешном ответе прерывает тест.

Запустите `flutter test --no-pub test/mainline_checkpoint_test.dart`.
В `XVEIL_MAINLINE_TEST_LIB` укажите библиотеку встроенного узла. Переменные
`HIDDEN_VOLUME_FFI_DYLIB` и `XVEIL_HV_DYLIB` должны указывать на одну библиотеку
хранилища. Привязки Dart и библиотека Veil должны быть одной ревизии.
Нативный тест закрывает временный зашифрованный профиль и восстанавливает
контакты в новом узле. Для запуска службы поиска без обращений к тестовым
адресам достаточно нуля пиров. При пропуске этого теста перезапуск не проверен.

В репозитории Veil выполните
`cargo test --locked -p veil-node-runtime --lib -- mainline_cache publication_time_discovery`.
На локальном UDP-стенде после первого поиска отключаются все четыре
стартовых сервера. Клиент повторяет поиск через сохранённый узел, затем
целый цикл не получает ответов по UDP. После восстановления связи новый
клиент загружает сохранённые контакты, находит пир и объявляет порт со
свежим токеном. При повторном поиске и после перезапуска обращение к DNS
прерывает тест.

В Veil `e77bf63a` проверен кеш с одной просроченной записью, шестью
молчащими узлами и седьмым доступным. Когда DNS не возвращает адресов,
клиент сохраняет новый порядок без изменения времени последнего ответа.
После перезапуска он находит седьмой узел и объявляет порт без DNS.
С пустым и повреждённым кешем помогает вручную указанный адрес. Тест
xVeil передаёт изменённый порядок во время задержки записи и проверяет его
после закрытия и повторного открытия зашифрованного тома. Сеть и хранилище
проверены отдельно. Доступность публичной DHT на этом стенде не измеряется.

В Veil `d4d8893d` все четыре контакта из кеша принимают объявления.
Только четвёртый возвращает адрес пира. При лимите в три запроса клиент
сначала объявляет порт на трёх узлах и сохраняет новый порядок контактов.
После перезапуска он находит пир и публикует порт на трёх узлах со свежими
токенами. Обращение к DNS прерывает тест.

В Veil `124a1cb5` три прохода по UDP начинают с новым клиентом. Один
узел возвращает адрес пира и принимает объявление. Два молчащих соседа
переходят в конец очереди даже при успешном поиске. У всех шести
молчащих контактов время последнего ответа сохраняется. Отдельная
имитация проверяет сохранение контакта IPv6 при работе только с IPv4.

На четыре сетевые конфигурации в xVeil отведено 2 048 байт. При сокращении
списка сохраняем последний ответивший узел каждого семейства адресов,
остальные места заполняем с начала списка в порядке поиска. Нативный
тест передаёт 63 публичных адреса и один адрес обратной петли, проверяет
фильтрацию и загружает сокращённый список из зашифрованного тома во второй
узел. Оба свежих контакта остаются в конце. Выход в интернет по IPv6
здесь не проверяется.

### Mainline UDP and chat across three processes

On the macOS stand, set both storage variables as above and run
`python3 tool/mainline_udp_stand.py ../veil-p0-mainline` from the xVeil
checkout after Flutter dependency resolution. Use a committed Veil tree
(tested with `124a1cb5`). The script archives HEAD, builds a disposable
embedded library on the separate /Volumes/cfb drive, and selects its Dart
bindings. Never ship this fixture. It substitutes local router resolution
and maps UDP and the single advertised peer to loopback in the temporary
source copy. The Dart test requires the fixture marker.

1. Four KRPC routers return one contact. Two embedded peers using a test
   obfs4 key exchange a text and receipt. The first client saves the contact
   and its own identity in an encrypted test volume.
2. The routers close. A new process reopens the volume, gets no UDP replies
   or DNS results, and queues another message. The recipient has no copy.
3. Only the contact resumes. A third process must use it without DNS,
   obtain fresh tokens, publish the test port and connect to the expected
   peer. It delivers the queued ID and receives a reply. All three messages
   require receipts and both histories must have the same three unique IDs.

Publication is explicitly enabled on the fixture. The harness verifies
the advertised port in KRPC, not inbound Internet reachability. No public
DHT, CGNAT traversal or unplanned process kill is exercised.

### Mainline и чат после двух перезапусков

На Mac укажите обе переменные хранилища, как описано выше. После подготовки
зависимостей Flutter выполните из корня xVeil
`python3 tool/mainline_udp_stand.py ../veil-p0-mainline`. Скрипт берёт HEAD
Veil (проверен `124a1cb5`), собирает тестовую библиотеку на внешнем диске
/Volumes/cfb и подключает соответствующие привязки Dart. Временная копия
исходников направляет запросы к стартовым серверам, UDP и подключение
к найденному узлу на локальный стенд. Эту библиотеку нельзя выпускать.

1. Четыре стартовых сервера возвращают один контакт. Два встроенных узла
   с тестовым ключом obfs4 обмениваются сообщением и подтверждением. Первый
   клиент сохраняет контакт и свою личность в зашифрованном томе.
2. После остановки серверов новый процесс открывает том, не получает ответов
   UDP и адресов от DNS. Второе сообщение остаётся в очереди отправителя.
3. Снова доступен только сохранённый контакт. Третий процесс без DNS получает
   новые токены, объявляет порт, подключается к ожидаемому узлу и доставляет
   сообщение с прежним ID. Собеседник отвечает. Проверяются подтверждения
   и совпадение трёх уникальных ID в обеих историях.

Публикация включена явно. Стенд проверяет номер порта в KRPC. Доступность
из интернета, публичная DHT, CGNAT и аварийное завершение процесса требуют
отдельных проверок.

### Direct IPv6 transport for Yggdrasil

**P0.2 cross-transport checks, 2026-12-26.** Six separate runs on macOS
used Veil 0.12.14, two system Yggdrasil interfaces and a disposable local
Nostr relay. Run `bash tool/nostr_stand.sh FLAG -r expanded` once per row
after the setup below. The times are observations from this series.
Nostr supplied control messages and metadata. Media and attachment bytes
used the permitted direct connection.

| Flag | Verified outcome |
| --- | --- |
| `--cloud` | Only metadata was present before reconnection. The body then arrived, queues drained and the revoked device was excluded. |
| `--room-request` | A room invitation rang in 3.365 s with an initially empty mailbox. Both authenticated audio and video resumed after the outage. |
| `--call-handover` | Address subscriptions paused for a temporary Veil relay and resumed when it stopped. Both direct video and the return voice call completed. |
| `--group-handover` | Replay after a lost direct receipt produced no duplicate. Both group and community removals persisted offline. |
| `--file-resume` | After 4,194,304 bytes, the receiver read only the remaining 12,582,929 bytes without Nostr and confirmed the attachment. |
| `--yggdrasil` | Both clients reconnected automatically 68 s after Veil paths opened. The queued ID settled, Nostr paused and each reopened history held seven unique IDs. |

On 2026-12-27 all six rows passed again on macOS with xVeil `6f5d53977`
and local Veil 0.12.15 `d95a37e5`. The table timings refer to 0.12.14.
The separate embedded `--ng --auto --linked` test exposed a stalled
receipt queue. With the fix in `a6677d495`, both repeats drained the queue
under the original per-stage deadline (72 s and 71 s for the full runs).

Set `VEIL_FFI_DYLIB` to an embedded Veil library matching the Dart bindings.
Set `HIDDEN_VOLUME_FFI_DYLIB` and `XVEIL_HV_DYLIB` to the same storage
library. On macOS use `TMPDIR=/private/tmp/`. The standalone Flutter test
skips when the required libraries are absent. Run from the repository root.

```sh
export TMPDIR=/private/tmp/
flutter test --no-pub test/yggdrasil_listener_native_test.dart
docker build -t xveil-ygg-stand:local tool/yggdrasil
python3 tool/yggdrasil_stand.py -r expanded
```

The first run uses IPv6 loopback. The Python runner repeats the test through
two Yggdrasil nodes on an internal Docker network. Each container needs
`NET_ADMIN` and `/dev/net/tun`. No ports are published. Local TCP adapters
connect the macOS runners to the container sockets. The runner checks traffic
in both directions on both ygg0 interfaces after the initial ping and removes
the containers and network on exit.

Use `python3 tool/yggdrasil_stand.py -r expanded --plain-name 'cloud'`
to run all four cloud cases, or select individual cases below.

For the same two-node tests on macOS, run
`python3 -B tool/yggdrasil_ng_stand.py -r expanded --plain-name cloud`.
The runner builds [Yggdrasil-ng 0.3.3](https://github.com/Revertron/Yggdrasil-ng/tree/0325a5f49593973ed155e5a59052a74c46622a8c)
with default features disabled and smoltcp 0.12 using the locked Rust
stand dependencies. Mount the external build disk at `/Volumes/cfb`.
Two nodes with separate ephemeral keys peer over loopback. Each uses its
own IPv6/TCP stack. Only local adapters connect to the Flutter test.
No system VPN, TUN, public peers or Docker are needed for these four cases.
This helper handles one TCP session at a time. Both mesh nodes live in
the helper across Flutter profile restarts. It does not install a transport
in the app or test mobile background execution.

Run `python3 -B tool/yggdrasil_ng_stand.py --test-policy` for the packet
filter and shutdown tests. The runner uses the Rust library in `native/yggdrasil`. Its default
configuration has no host network interface, automatic listeners, admin
socket, DNS settings or multicast discovery. The locked build excludes CKR.
After the stand connects the mesh peers locally, only plain IPv6/TCP for
the configured pair and service port passes the application filter in
either direction. The fixture supplies the Flutter stream. Neither the
address nor the port of a host service comes from an incoming packet.
The system node in the mixed test has its own networking policy.

New profiles start with Yggdrasil off and the embedded mode selected.
If the helper or build-time uplink is missing, using a system node takes
a separate choice. Legacy profiles with system Yggdrasil already enabled
can keep that mode on builds without an uplink. Changing modes or disabling
P2P stops new mesh advertisements and endpoint discovery. Reopen the profile
to release a system listener and end existing native sessions.

For the Android transport test on Apple Silicon, connect one ARM64 phone
over USB with adb enabled. Run `TMPDIR=/private/tmp/ python3 -B tool/android_mesh_stand.py`.
For a short installation prompt, set `XV_ANDROID_WAIT_INSTALL=1` and type
`install` in the terminal when the phone is unlocked.
Use a separate Cargo target directory for this checkout, Flutter with cached
dependencies, Android build tools 36.0.0, `ANDROID_HOME`, `ANDROID_NDK_HOME`,
cargo-ndk, the Android ARM64 Rust target and Docker image `xveil-ygg-stand:local`.
The test installs a temporary debug package containing the release worker,
uses an ephemeral adb reverse mapping to an isolated neighbour and removes
both afterwards. It checks refusal before consent, force-stop, fresh profile
startup, link loss and recovery, 1,048,593 bytes each way, revocation and exit.
A loopback connection can open before mesh TCP is ready. On each stream
the Mac sends the first 24 bytes of that segment and checks the phone's
offset-specific response before sending the rest. These bytes count toward
the transfer total. This keeps the initial write within the worker's
65,560-byte limit even when the Mac dials.
The peer is supplied by the fixture. This covers the Dart transport and Android
launcher with in-memory settings. It does not exercise Veil, Nostr or mobile data.

On 2026-12-26 the ARM64 BV6600Pro passed over USB, including rejection
of an existing file in the app's writable directory before creating a
mesh seed. Android checks the supplied path against the read-only worker
in the signed package. The stand interrupted the transfer at 256 KiB,
verified the resumed bytes and checked process exit after revocation.
With the prefix exchange, the old stream retired and the route returned
in 3.3 s with macOS dialing and 2.8 s with Android dialing. These times
exclude the remaining payload transfer.
The iOS launch refusal is covered by a source check only.

To test a one-sided USB to Wi-Fi handover, append `--wifi MAC_LAN_IPV4`.
Use the Mac's private IPv4 address on a network directly reachable via
the phone's WLAN. The stand binds a temporary listener on that interface
and forwards only connections from the selected phone's Wi-Fi address to
the isolated neighbour. After 256 KiB in each direction the stand cuts the
phone's uplink and removes its adb reverse mapping. The Mac stays connected.
A test-only loopback adapter on the phone carries the same pinned peering
protocol over Wi-Fi. The stand waits for the old stream to close, opens a
new stream and verifies the remaining bytes at their original offsets.
Without the option both uplinks are interrupted and both reconnect via
their original paths. The node must keep its address and process during
recovery. Reopening the same in-memory profile after revocation must restore
its key and address in a new process without restoring the session.
The stand controls the offset and the path change. This does not test the
messenger's transfer queue or automatic selection by the Android OS.

Add `--attachment` to `--wifi MAC_LAN_IPV4` to exercise the messenger queue.
By default Android libraries use per-checkout targets on the mounted
`/Volumes/cfb`. To use a separate off-tree directory for this checkout,
set `XV_ANDROID_NATIVE_ROOT`. Point `VEIL_FFI_DYLIB` and `XVEIL_HV_DYLIB` at verified Mac
libraries from the pinned revisions. The stand builds locked Android
libraries and checks the APK copies byte for byte. Two embedded Veil nodes
use no seeds or Veil relays. The Android fixture requests 8 MiB + 17 bytes
once. After 2 MiB of progress it must retain a partial file and resume intent
through a phone-only outage. The test checks source offsets after reconnection,
the receipt, empty queues and the file after reopening encrypted storage.
The fixture exchanges invitations via adb and switches the physical link.
It does not exercise Nostr signatures, the full UI or OS network selection.

Run `python3 -B tool/android_mesh_stand.py --discover --wifi MAC_LAN_IPV4`
to repeat the attachment test with signed endpoint discovery. A temporary
LAN connection establishes the contact checkpoint. The stand closes it and
waits for empty peer tables. adb supplies test identities, Nostr pairing
data and coordination signals. Neither mesh address travels over adb.
Before consent, a forced announcement must leave the local relay empty.
After consent, both devices publish over WSS and verify the sole active
session against the signed peer address. Only the assigned dialer may
initiate the connection. The stand disables Nostr before sending the file,
then forces the USB to Wi-Fi switch. This uses the app services in a test
APK and a Mac test process. UI and automatic OS network selection are outside
this test.

Use `python3 -B tool/android_mesh_stand.py --physical --wifi MAC_LAN_IPV4`
only with permission to switch Wi-Fi off and back on for the entire phone.
Start with a working SIM, cellular data and a direct Wi-Fi route to the Mac.
The same phone LAN address must be available after reconnection. This mode
uses the signed discovery flow above. Both mesh legs use Wi-Fi directly
with no adb port forwarding. During the download the runner disables Wi-Fi
and checks the mobile route and the saved resume intent. The isolated
neighbour is reachable only over Wi-Fi. Android's default-network plugin
and the app's reconnect provider must deliver both transitions to Veil.
The runner enables Wi-Fi again even on a failed transfer. The disposable
APK opens XVeilApp and the peer's ChatScreen with a pre-unlocked test
profile and the services used for discovery. The stand submits text through
the messaging service on LTE. It checks the open chat's message provider
before and after delivery, the same ID on the Mac and the phone's reopened
history. It skips onboarding, manual input and pixel checks. No file data
is expected over cellular.

After a network revision, a direct stream that saved verified pieces
before timing out can reopen once against the same source. The opener
checks direct consent again. A repeated short stall or a timeout on an
unchanged path still selects the alternate route. Both sequential and
range downloads re-arm this retry only after sustained verified progress.
The widget test checks rendered text with a loopback transport.

```bash
TMPDIR=/private/tmp/ flutter test --no-pub test/mesh_physical_app_test.dart
TMPDIR=/private/tmp/ flutter test --no-pub test/content_stream_transfer_test.dart --plain-name 'productive direct'
```

With the change installed on the same Poco on 22 December, the run
took 54 s. After 20 s of payload inactivity the direct stream reopened
in 79 ms at byte 3,145,728 without an anonymous attempt. There was one
completion, one copy of the queued text and no pending frames after
reopening the profile. These are individual runs with different offsets.

Before the change the chat run took 80 s on Poco and Mac with Veil 0.12.14.
The message remained local on LTE and reached the Mac once over Wi-Fi.
The file resumed at byte 2,359,296. After the direct stream stalled, the
phone tried an anonymous stream despite having no Veil relay. A subsequent
direct retry completed the file. The earlier service-only run follows.

On 2026-12-22 a Poco and Mac completed this test in 1 min 25 s with
Veil 0.12.14. The initial Nostr negotiation took 2.693 s. Android dialed
the signed address. With Nostr disabled and no Veil relay, the 8 MiB + 17
byte download paused on LTE and resumed at byte 3,145,728 after Wi-Fi
returned. Both queues drained. The phone verified one completion, the
original message and content IDs and every byte after reopening storage.

Run `python3 -B tool/android_mesh_stand.py --calls --wifi MAC_LAN_IPV4`
for calls between the Mac and Android. The same discovery flow disables
Nostr before the Mac places a video call. After hangup, the fixture cuts
USB forwarding and waits for admission over Wi-Fi at the same signed address.
Android then calls back with audio only. Both ends run CallService and
open native sealed P2P media channels. Each direction sends 250 synthetic
audio RTP packets and, for video, 125 synthetic video packets over five
seconds. Distinct packet lengths identify each direction, kind and tick.
This checks two separate calls. It does not test continuity inside a call,
codec output, audio devices or camera capture. On 2026-12-21 the BV6600Pro
and Mac completed the test in 47 seconds. Both received all 375 packets
in the video call and all 250 packets in the voice call without duplicates.

For a native Veil change before release, append
`--veil-probe DIR FULL_COMMIT` to an Android messenger scenario. Use a
clean checkout at the exact 40-character revision. Both Flutter plugin
trees must match the xVeil pin. Leave `XV_ANDROID_NATIVE_ROOT` unset.
Each probe builds Veil in a fresh external Cargo target, removes it after
staging the JNI library and verifies packaged library bytes. The messenger stand
prints the SHA-256 of the arm64 Veil library in the signed APK. Set
`XV_ANDROID_VEIL_SHA256` to the full lowercase digest from a verified
build with the same build settings to reject a mismatch before install.
This flag only selects the
Android library. Verify the Mac `VEIL_FFI_DYLIB` against the same source
and run the recovery ABI check before comparing both ends. Without this
flag the Android stand still requires the xVeil dependency pins.

Run `python3 -B tool/android_mesh_stand.py --room --wifi MAC_LAN_IPV4`
for a video room with a physical Android phone and two Flutter processes
on one Mac. Each profile has its own embedded node. The phone reaches the
pinned neighbour over Wi-Fi without adb port forwarding. The fixture
preaccepts the three contacts and uses adb and a private directory for
public invites, group ID and coordination. No Nostr or Veil relays run.
Each participant checks two admitted sessions at the invited Yggdrasil
addresses. Group membership and call signals travel over these sessions.
The test uses GroupCallService and native encrypted media channels with
a test engine. Over five seconds each of six directions must deliver 250
audio and 125 video RTP probes exactly once. A native callback copies
the stream ID, sequence and length before the decrypted packet expires.
Each participant sends 96-byte audio packets. The stand explicitly
requests the top video rung under audio pressure at 25 fps for two
receivers. The adapter limits the encoder to 96 kbit/s, which gives
492 bytes per test video packet including the 12-byte RTP header. Append
`--room-stress` to increase packet lengths with each tick, using different
ranges per sender. The phone leaves first. This tests two physical
devices, without camera, microphone, codecs or UI.

To check encoded media during group messaging, install CMake and the Mac
development libraries for Opus and libvpx accessible through pkg-config.
Use a scratch directory outside the repository. The helper verifies both
source archive hashes before building static Android libraries.

```bash
export TMPDIR=/private/tmp/
codecs=$(mktemp -d "$TMPDIR/xv-codecs.XXXXXXXX")
curl -fLsS https://ftp.osuosl.org/pub/xiph/releases/opus/opus-1.6.1.tar.gz -o "$codecs/opus.tar.gz"
curl -fLsS https://github.com/webmproject/libvpx/archive/refs/tags/v1.17.0.tar.gz -o "$codecs/libvpx.tar.gz"
bash tool/android_room_codecs.sh "$codecs" arm64
python3 -B tool/android_mesh_stand.py --room --room-chat --strict-queues \
  --room-codecs "$codecs/arm64" --wifi MAC_LAN_IPV4
```

Each participant encodes its own tone and 64×48 luma pattern. The native
callback decodes each decrypted frame before its buffer expires. Each link
must match the sender by decoded content and receive every expected audio
and video sequence exactly once. All three profiles must agree on codec
mode. Raw stress packet sizes and `--room-pressure` are incompatible with
this check. This exercises the encrypted media channels with independent
Opus frames and VP8 keyframes. It does not exercise camera capture, microphone
input, rendering or a continuous WebRTC encoder.

On 2026-12-26 the BV6600Pro and two macOS profiles decoded 2,394 Opus
and 1,198 VP8 frames across all six paths. Replacing the second desktop
profile with Windows 11 gave 2,882 Opus and 1,442 VP8 frames. Both runs
used local Veil 0.12.15 candidate `d95a37e5` and embedded Yggdrasil over
Wi-Fi without Veil relays. All six posts arrived in each run, every
expected frame decoded exactly once and all three queue logs passed
`--strict-queues`. The longest logged IPC send in the Windows run was
2.002 s. Different totals reflect how long it took the posts and receipts
to arrive. The three-device run used the same Android Veil library hash
as the raw pressure test below.

For a separate Windows x64 native engine check, build
`test/native/windows_camera_loopback_transport.cpp` as a shared library
with `-DXVEIL_GROUP_PROBE` and static runtime linkage. Name the fixture
`veilclient_ffi.dll` in an isolated test directory. Never ship this stub.
Place the verified `engine-2026.12.13.1` Windows x64 `veil_media.dll` there
and set `VEIL_MEDIA_DYLIB` to its absolute path. Set
`XVEIL_WINDOWS_GROUP_PROBE=1` and run
`flutter test --no-pub -r expanded test/native/windows_group_media_probe.dart`.

On 2026-12-26 three xVeil native group engines in one Windows 11 x64
process decoded ten source-checked video frames per direction across six
loopback channels. Each receiver counted 440 injected Opus silence packets
and 419,520 samples emitted by its jitter buffer per source. Microphones
were muted before audio start and video came from generated I420 frames.
This checks native media separately from the network and measures neither
physical capture nor audible speech. All peers were removed before teardown.

For the Windows x64 network check, keep the same media DLL. Set
`XVEIL_WINDOWS_GROUP_PROBE=mesh`, `VEIL_FFI_DYLIB` to the absolute path
of the real embedded `veilclient_ffi.dll`, `XVEIL_HV_DYLIB` to the storage
DLL and `XV_MESH_WORKER` to the embedded Yggdrasil executable. Use a fresh
private absolute directory in `XV_WINDOWS_ROOM_DIR`. On the Windows 11 stand
keep the checkout, runtime, test directory, TEMP and TMP on Y: or Z:.
Use three separate test processes. The native receive registry keys
callbacks by remote peer, so three local profiles in one process would
overwrite each other's registrations.

```powershell
flutter test --no-pub -r expanded -j 3 `
  test/native/windows_group_media_probe.dart `
  test/native/windows_group_peer_1.dart `
  test/native/windows_group_peer_2.dart
```

Profile 0 pairs three isolated embedded workers on loopback. The fixture
exchanges local endpoints, test IDs and synchronization markers through
the directory. xVeil delivers membership, call signaling and messages over
the mesh and derives media keys from the room. Verify two admitted peers
per profile, no relay, all six direct channels, new source-specific frames,
injected Opus silence and audio playout counters. Verify six unique posts
and empty group delivery queues during the call and after leaving. The
remaining pair must decode new frames of changed brightness on the same
channels after profile 2 leaves.

On 2026-12-26 both Windows 11 x64 runs passed these checks. Veil 0.12.14
logged ten `LIMIT tx_queue` warnings. The local 0.12.15 candidate
`d95a37e5` logged no TX queue warnings. It delivered 11–12 observed video
frames per direction before departure and six and five fresh frames to
the remaining pair. One incoming datagram had no channel after the leave
sequence started. Check the log separately for `LIMIT tx_queue`,
`veil::queue_full` and `media.ingress.drop`. Passing Flutter assertions
does not establish lossless transport. This is a single-host test using
synthetic inputs with the microphone muted and no camera access.

For a physical input check, obtain permission for the camera and microphone
first. Set `XV_WINDOWS_ROOM_CAPTURE=camera-and-mic` for one Windows mesh run
only. Profile 2 starts both devices after all three processes confirm their
direct channels. It sends no generated frames or injected Opus. The other
profiles keep their synthetic sources. The test stops capture on quorum or
requests shutdown at 24 seconds, then announces both inputs off. Do not
leave this variable set. Only frame and packet counts are reported. This
check does not assess intelligibility or picture quality.

On 2026-12-26 an earlier 12-second capture on Windows 11 with `d95a37e5`
delivered six camera frames to each receiver and 165 and 166 audio packets
by sample 99. The worker stopped capture before both receivers reached
ten frames. A direct channel then changed and the test failed. The
synthetic control passed with 10–11 frames per direction.

The next run with the longer deadline and explicit mic and camera shutdown
signals passed on Windows 11 x64 with the same Veil candidate. Capture
stopped after 16.779 s. Each receiver decoded ten camera frames. They
reported 341 and 359 incoming audio packets from profile 2 at their final
samples. These were independent snapshots, not a packet loss measurement.
All profiles received six posts with empty queues. The remaining pair
decoded five and six fresh frames. No TX queue warnings occurred. One
datagram arrived without a registered channel after departure began.

A separate run on one Mac with three isolated system ygg0 interfaces used
the same local Veil candidate and no Veil relay. Run
`XV_YGG_QUEUE_DIAGNOSTICS=strict XVEIL_LOG_STDOUT=1 python3 -B tool/yggdrasil_stand.py --triangle-video --codecs --sustain --room-outage -r expanded`.
Three 30 s windows delivered 13,500, 9,000 and 13,500 frames with zero
duplicates or invalid frames as the A–B permission was withdrawn and
restored. No TX rejections were logged. During the subsequent isolation of
C, A and B continued decoding on their original channels. All three profiles
decoded both peers again 2.070–2.079 s after isolation began. The outage
itself is outside the 36,000-frame count.

Veil 0.12.14 shares 8,192 bytes per 200 ms across secondary datagrams
under pressure while primary traffic is active. The group controller
keeps the video limit for two seconds from the pressure sample submitted
to IPC, even if the next report is healthy or missing. A camera restart
or roster change recalculates the cost for the current direct peers.
At the top 15 fps rung, two copies get a 98 kbit/s encoder target
instead of 150 kbit/s. This conservative limit may also apply if IPC
rejects the sample. It cannot grant transport credit or prevent bursts
from a variable-rate encoder. See `group_call_source_priority_test.dart`
for the 1,999 ms and 2,000 ms boundaries.

On 2026-12-26 the three-profile system Yggdrasil WebRTC run with
`--room-outage --room-backlog` and no Veil relay passed. After rejoining,
all three observed audio and video from both peers in 1.22–1.43 s
from the start of that check. Media continued after backlog delivery
and the remaining pair continued after one participant left. Nine
`LIMIT tx_queue` warnings remain. They do not identify the dropped
traffic as video. This run used synthetic sources.

Append `--room-chat` for concurrent group delivery. All three profiles
start a post at ticks 25 and 125 of the initial five-second media schedule.
The sender does not wait for storage or delivery on the audio timer.
Before the phone leaves, each participant must see exactly six messages
with the expected authors and bodies and no pending group entries or
fragments for that group. The stand checks the history and queues again
after exit. The control channel carries the mode and completion markers.
It never copies posts or receipts between devices. While delivery is
pending the profiles continue sending audio and video on the original
channels at a nominal 50 and 25 packets/s. Each sender reports its final
tick count. Receivers verify every sequence number and size, including
the extra interval. The synthetic video watchdog gets a frame signal only
after receipt of a video RTP marker. This does not test a decoder.

Each `Room queue` summary covers one process. Role 0 reads only the
test app PID from Android’s rolling log before teardown. Roles 1 and 2
read the local Flutter output and the second desktop output respectively.
Add `--strict-queues` to `--room` to require all three reports. Each
must contain the start and end markers of its own participant in order
(`complete`), no malformed drop records and no observed TX rejection.
A missing PID or an overwritten Android start marker fails the check.
The markers cover the room exercise, not the entire process lifetime.
They cannot detect individual log lines lost between them.
`drops_at_least` takes the larger of the highest cumulative Veil TX drop
count and the number of individual registry rejections logged by the
process. The warnings are throttled and do not identify the discarded frames.
Timing maxima cover logged slow IPC sends and waits for a send turn.
They may come from different attempts. Missing observations cannot rule
out congestion or establish end-to-end delay.

On 2026-12-26 BV6600Pro, Mac and Windows 11 used `--room --room-chat
--room-stress --room-pressure --strict-queues` with a pinned embedded
Yggdrasil neighbour and no Veil relay. All six posts and all synthetic RTP
packets arrived exactly once in both completed calls. Local Veil 3ac07cf7
passed with 4,318 packets and no observed TX rejection. With pinned Veil
0.12.14 the strict check failed after delivery of 6,074 packets. The three
logs recorded at least 1, 8 and 8 drops respectively. The longest logged
IPC sends were 2.004 s and 7.833 s across the two runs. Duration depends
on queue drain, so packet totals are not a throughput comparison.
With two Mac profiles and the phone, 3ac07cf7 also passed with all six
posts, 4,126 packets and no observed TX rejection. Two further Windows
attempts did not reach the call. One timed out during invitations with a
cached Android library differing from clean builds in 64 KiB of ELF .got.
The other used a matching clean build but SSH timed out. Neither counts
as a media run. The cause of the byte difference is unknown.
This test does not capture camera or microphone input. The local revision
is unpublished and does not change the app's dependency pin.

On 2026-12-26 the same strict three-device run passed on xVeil
`f2bc5ab7a` with local Veil 0.12.15 candidate `d95a37e5` on all three
devices. The BV6600Pro used a fresh Android build, the Mac a Release
library and Windows 11 a separate Debug build. The Android library in the
APK had SHA-256 `374bf70d807d96d7cd12b8c1cf73766dcae970675c84df6e11f1b574095b83da`.
All six posts and 4,622 synthetic RTP packets arrived exactly once.
Each path from Android carried 633 packets and each of the other four
carried 839. All three logs contained both markers and no TX rejection.
The longest logged IPC sends were 3.718 s, 3.654 s and 2.003 s respectively.
This single Wi-Fi run used embedded Yggdrasil without Veil relays. It
does not measure codec performance, long calls or carrier handovers.

On 2026-12-26 two runs combining `--room --room-chat --room-stress
--room-pressure` on BV6600Pro, Mac and Windows 11 with Veil 0.12.14 and
an isolated embedded Yggdrasil neighbour delivered six posts each and
15,916 then 15,802 synthetic RTP packets exactly once without Veil relays.
In the second run, the respective TX drop counters reached at least
16, 32 and 16. The longest logged IPC sends took 13.917, 7.688 and
18.892 s. The longest logged waits for a send turn took 11.268, 3.930
and 15.402 s. Complete delivery did not eliminate queue saturation.

On 2026-12-26 the BV6600Pro, Mac and Windows 11 ran `--room-chat`
with Veil 0.12.14 over the shared isolated neighbour. All six posts
and all 13,788 audio and 6,896 video packets arrived exactly once.
The two desktop logs contained 12 `LIMIT tx_queue` warnings. The
longest logged IPC send took 25.50 s. An earlier trial that stopped
RTP after five seconds delivered its 2,250 packets but failed the
history and queue deadline on Mac and replaced a channel on Windows.
The continuous trial checks active media only. It does not resolve
the delay or establish reliable delivery during prolonged silence.

With unpublished Veil 3ac07cf7 on all three devices, all six posts,
11,380 audio packets and 5,692 video packets arrived exactly once.
The two desktop logs showed no `LIMIT tx_queue` warnings. The longest
logged IPC send took 18.119 s. Direct admission timed out 20 times with
a 250 ms budget and five times with a two-second budget. These count
attempts, not missing messages. Packet totals differ because the burst
continues until all three histories and queues pass. These individual
trials do not establish a latency improvement.

Cold Flutter startup on Windows can exceed 75 s. The remote helper allows
120 s for its first invitation. The coordinator waits up to 125 s for
that invitation, within the phone's 135 s stage budget when started
together. Later marker deadlines remain 75 s. These are harness timeouts,
not call setup or media latency targets. On 26 December two APKs
matched the verified 3ac07cf7 digest. The first run exceeded the previous
invitation deadline. The SSH link closed before the first remote invitation
on the second run, so the longer startup window remains unverified on Windows.

For a third physical machine add `--room-peer /absolute/path/to/launcher`.
The Mac remains the caller and runs ADB. The executable receives the
temporary Android package, the pinned loopback neighbour (host, port and
public key) and the stress flag. Use an authenticated duplex channel with
no terminal, forward the neighbour to loopback on the remote host and run
`python -B -I tool/room_peer.py` from its staged checkout. Map the three
arguments to `XV_MESH_QA`, `XVEIL_YGG_UPLINK` (preserve the pin) and
`XV_ROOM_STRESS`. Reserve stdout for ordered JSON markers, with diagnostics
on stderr. Set the remote Flutter toolchain, writable temporary directory,
`XV_MESH_WORKER`, `VEIL_FFI_DYLIB`, `XVEIL_HV_DYLIB` and `XV_ROOM_RTP` to
the remote builds. The last library must export `room_receive` from
`test/native/phone_room_probe.c`. For `--room-codecs`, build the alternative
DLL on the Mac with MinGW-w64 and `bash tool/android_room_codecs.sh "$codecs" win64`.
Stage `win64/room-codecs.dll` on the selected test drive, clear `XV_ROOM_RTP`
and point `XV_RTP_PROBE` at that DLL in the remote process.
The helper starts role 2 only. The test
still checks all six native paths and the remaining pair after Android leaves.

On the Windows 11 stand verify free space on Y: or Z: first. Keep the
checkout, artifacts, build caches and all temporary paths on that volume.
Set `TEMP`, `TMP` and `TMPDIR` to the same private runtime directory.
If the root needs an ACL review, supply the reviewed fingerprint through
`XV_YGG_WINDOWS_RUNTIME_APPROVAL` only for that run. Do not persist it.

On 2026-12-26 the BV6600Pro, Mac and Windows 11 used embedded Yggdrasil
with a shared isolated neighbour and no Veil relay. On Veil 0.12.14 the
fixed-rate trial delivered all 1,500 audio and 750 video packets. The
two desktop peers stayed in the call after Android left. With a fresh
Windows certificate about four seconds ahead of Mac time, the first
seal failed. One retry after 11 seconds cleared the negative lookup cache
window without relaxing certificate validation. In this stress trial
all audio arrived but 183 of 750 video packets were missing. Stress
uses 814–1,188 bytes per video packet and bypasses bitrate adaptation.
These synthetic RTP counts do not measure camera, microphone or UI quality.

On the same three devices with Veil 0.12.14, `--room --room-stress
--room-pressure` delivered all 1,500 audio and 750 video packets exactly
once across six directions. The stand keeps the growing audio sizes
and packet cadence. It simulates sustained pressure, queues a report
once per second and applies the group controller's 96 kbit/s target
to synthetic video (492 bytes per packet at 25 fps). This verifies
delivery at the capped size. It does not test automatic pressure
detection, daemon acceptance of each sample or encoder behavior.

With the unpublished Veil revision `3ac07cf7` on all three devices,
the fixed-rate repeat delivered all 2,250 packets and the desktop pair
remained connected. The stress test lost 185 video packets and no audio
packets. Neither desktop logged `LIMIT tx_queue` during that run. Absence of that warning
does not establish complete RTP delivery. The dependency pin is unchanged.

In a separate BV6600Pro–Mac `--discover` run, signed endpoint exchange
over local Nostr took 2.727 s. The 8 MiB + 17 byte file resumed at byte
2,883,584 after switching from USB to the Wi-Fi bridge. The test reopened
the stores and checked for duplicates. OS Wi-Fi settings stayed unchanged.

On 2026-12-21 the BV6600Pro and Mac lost 33 of 750 video packets with
fixed 744-byte video packets. A repeat with `VEIL_DIAG_SOURCE_CELLS=1`
and `VEIL_RT_TRACE=1` lost 11. The Mac senders logged 489 video cells
admitted and 11 expired in the queue. Both runs delivered all 1,500 audio
packets. With the new ceiling the traced run admitted all 500 Mac video
cells and delivered all 2,250 packets. The untraced repeat also delivered
all 2,250 without duplicates. Veil still logged `LIMIT tx_queue`.
The room controller in the app uses actual pressure observations and a
15 fps base. This test exercises the bitrate calculation and encrypted
transport with synthetic packets. It cannot verify encoder adaptation.

Run `python3 -B tool/android_mesh_stand.py --live-call --wifi MAC_LAN_IPV4`
to cut USB during the video call. The stand holds the new path closed for
six more seconds. Both devices keep sending synthetic audio and video
probes through the outage. Each uses new packet lengths only after rejoining
at the signed address. Both must receive the new probes on the original
channel in the same call. The longest observed gap measures the interval
between probe callbacks on each device. It includes the fixture switching
the uplink. The test allows loss during the interruption and requires a
complete five-second block in both directions before and after the switch.
The return voice call runs on Wi-Fi. The stand runs CallService and the
native sealed datagram API with a test media controller. It does not
exercise WebRTC or the production engine rebuild. The fixture injects
offline and Wi-Fi events through the transport's networkChanged method.
Android OS event detection is outside this test. Both call services observe
the transport's network and session admission streams.

On 2026-12-21, before active path refresh, the BV6600Pro and Mac recovered
video after about 17 seconds but lost the return voice call to a second
outage. In the first run with refresh enabled, the video call survived a
21.225 s gap on Mac and 21.223 s on Android. The repeat measured 19.731 s
and 19.709 s respectively. The Mac dialed in both runs and one handshake
timed out during each switch. In each run both devices verified 750
packets in the video call and 250 in the return voice call. A local
admission query timeout is inconclusive. The stand waits for a successful
observation within its deadline and never counts a timeout as a disconnect.
These observations do not establish an upper bound on recovery time.

After a network change, the embedded worker wakes the reconnect loop of
the configured, pinned neighbour. The wake record contains no destination.
A subsequent offline event cancels a queued wake. Older workers reject the
record and retain their normal reconnect schedule. Run
`python3 -B tool/yggdrasil_ng_stand.py --retry-uplink` to refuse three
attempts, reject nonempty address and port fields, then verify the worker
reconnects within three seconds of the wake.

When the neighbour alone goes offline, the OS may report no change.
The embedded worker caps exponential backoff at 20 seconds for its
single pinned uplink while running. This limits the sleep between
attempts. Dial, handshake and session recovery take additional time.
On 2026-12-22 the explicit wake after three refusals took 0.75 s.
Run `python3 -B tool/yggdrasil_ng_stand.py --retry-backoff` to restore
the neighbour after five refused connections without a wake. The next
connection must succeed within 25 s, including the handshake. It took
20.06 s on the same host.

On each neighbour return, xVeil checks admission again for authorized
outbound devices even when the mesh address is unchanged. An outstanding
status read from the previous connection cannot delay the new retry.
An actual native join still runs to completion. The next attempt rechecks
messaging permission and uses only the latest return. On macOS, run
`TMPDIR=/private/tmp/ flutter test --no-pub --dart-define=XVEIL_YGG_UPLINK=stand test/p2p_endpoint_service_test.dart --plain-name 'returning uplink'`.
This test simulates neighbour events and delayed replies. It does not
measure recovery time inside Yggdrasil.

On 2026-12-21 two runs with network notifications preserved the original
call and channel. Times are in milliseconds. Uplink and session admission
are measured from the Wi-Fi event on Android. Packet gaps include the
six-second outage imposed by the stand.

| TCP dialer | Uplink | Admission | Max gap on Mac | Max gap on Android |
|---|---:|---:|---:|---:|
| Mac | 649 | 4233 | 11617 | 11440 |
| Android | 1053 | 4346 | 11396 | 11469 |

Each device verified 750 video and 250 return voice packets per run.
An intervening attempt failed before the call during Nostr discovery.
The Android fixture repeated startup and the WSS connection reset.
The cause remains unknown.

Run the same stand with `--cloud --wifi MAC_LAN_IPV4` for personal cloud
sync between physical devices. The fixture supplies the invitations and
device group ID over adb. The signed device snapshot goes over Veil.
Both endpoints deny ordinary contact P2P streams. Android reads a Mac note,
queues a 512 KiB + 15 byte edit while offline and sends it after reconnection.
The Mac checks the full text and a single head. Android checks that an
unselected file is absent, enables selected replication, then verifies
1 MiB + 17 bytes after reopening encrypted storage. Both endpoints check
for empty outboxes and no direct chat messages. The Mac then removes
Android from the device group and saves a new revision. The fixture
supplies only its content ID over adb. The Mac must receive and deny the
phone's signed request over the existing session. The phone retains the
previous revision. QR scanning, Nostr discovery and identity document
revocation are outside this test.

Use `--cloud-restart --wifi MAC_LAN_IPV4` to force-stop the temporary
Android package while the edit is queued. Both the app and worker must
exit. The new processes open the existing encrypted profile without a
network link. Before restoring Wi-Fi the stand compares the pending frame
IDs, device and device group IDs, mesh address, note ID and offline text.
No new device snapshot or edit is supplied. The test reuses the Mac
invitation from the fixture and checks membership before reconnecting.
The Mac must receive the saved revision, then finish the file and removal
checks above. The Mac stays running throughout.

The device group adapter waits for the local journal and outbox enqueue
attempt before returning from an item save. It does not wait for a live
peer. The index remains readable when replication is unavailable. The
`--cloud-restart` check covers an admitted queue with free space.

Use `--cloud-pressure --wifi MAC_LAN_IPV4` to fill the Android outbox
before editing. One valid sync vector padded with JSON whitespace holds
256 fragments until its terminal receipt. The stand compares all pending
IDs across the offline restart. The Mac requests a sync once. Android must
refuse to acknowledge the request while full and accept the same request
on automatic retry after the queue drains. Neither restart scenario covers
power loss during a write or an OS-initiated network change.

On 2026-12-21 the BV6600Pro and Mac completed this check in 4:06 without
Veil relays. All 257 pending IDs survived, including the 256 fragments.
The Mac received one new note revision. Both queues drained.

Use `python3 -B tool/android_mesh_stand.py --devices --wifi MAC_LAN_IPV4`
to check the device journal across an offline restart. The Mac delegates
the phone's public key in a temporary identity document and sends a locale
choice. Android disables reactions while disconnected. The stand compares
the outbox before starting messaging, checks both preferences in the
reopened journal and waits for the Mac to receive the Android change.

After file replication, the Mac retires the phone key locally and verifies
the signed revocation. While the group still lists the phone, a fresh
signed request for the same file must be refused. After group removal,
the phone also requests the new note version. The test covers new grants
and the Mac's local document. It does not check remote registry publication,
withdrawal of previously downloaded data or the settings UI.

Run `python3 -B tool/android_mesh_stand.py --history --wifi MAC_LAN_IPV4`
to exercise the app's group and device sync providers. Before linking, the
Mac seeds an accepted, pinned contact with a Unicode name, two incoming
messages, a timestamp and logical read position, and one video call record.
Android checks the conversation, call journal and locale controller before
disconnecting. The phone hides reactions while offline, then the harness
force-stops the test package. The new process verifies the same data before
Wi-Fi returns. The Mac appends a third message directly to its local history
during the outage. Only a scoped history request should deliver it. The
Mac must apply the reactions preference. Only the third message should be
unread. Android then marks the conversation read, changes the contact name
and records a busy outgoing audio call. The Mac must apply all three changes.
After reopening encrypted storage Android must retain three distinct messages,
two calls and no unread messages. Both call records are synthetic. The test uses a mock
preferences store on the Mac and the Android app's own preferences. It
does not exercise screen gestures or media capture.

The extended run on BV6600Pro and macOS took 2:35 on 2026-12-21.
Android initiated the new connection. Four Veil handshakes timed out
before automatic recovery about one minute after the first attempt.
No manual resend or Veil relay was used. The stand now reports the time
from announcing a configured endpoint on the restored link to Android
observing Veil admission. This excludes app startup and Wi-Fi setup.

Run `python3 -B tool/yggdrasil_ng_stand.py --restart-dialer` on macOS with
Docker to isolate the transport. Two embedded workers share an isolated
neighbour. The stand kills the dialing process twice, keeps the listener
running and restores the same identity after 22 seconds each time. Each
attempt sends a distinct token. The stand allows nine 10-second attempts
per connection and fails on stale data or a missing reply. This checks
TCP recovery separately from Veil admission and application retries.

Run `python3 -B tool/yggdrasil_ng_stand.py --restart-dialer --repeat`
and repeat with `--restart-listener` to test the ordinary worker without
status queries. Each series requires five restarts after 22-second outages.
The ten-second limit covers startup, neighbour connection, adapter setup
and the round trip. A later fast reply cannot erase a slow sample.
On 2026-12-26 all ten restarts succeeded on the first attempt. The slowest
dialer restart took 4.83 s including launch (3.83 s for the exchange).
The slowest listener restart took 4.17 s including launch (3.16 s for
the exchange). These isolated TCP checks exclude Veil admission.

On 2026-12-26 the ordinary worker at xVeil `66f7e325f` also took 70.12 s
and 80.14 s in two additional dialer restarts with Yggdrasil-ng 0.3.2.
We compared 0.3.2 and [0.3.3](https://github.com/Revertron/Yggdrasil-ng/releases/tag/v0.3.3)
with the same xVeil code, matching disposable endpoint identities in
separate networks and two routing topologies. Each version missed the
ten-second limit once in 20 restarts. The slow exchanges took 71.54 s
and 78.44 s respectively. Both delivered only the current token after
retry. The routing update does not guarantee fast session recovery.
The times above measure TCP round trips, excluding worker launch.

In a separate 0.3.3 run with diagnostics, 19 of 20 restarts met the
limit. One took 80.15 s. Both peers reported a path, but the dialer
reported no session and the listener's receive counter did not advance
during the retries. The stand fails this run even after successful delivery.

Use `python3 -B tool/yggdrasil_ng_stand.py --restart-dialer --probe --repeat`
for five 22-second outages with one surviving listener. Each seven-byte
request identifies the restart and attempt. A stale token fails immediately.
A slow recovery stays in the sample even if a later attempt succeeds.
The command fails after the series if any restart round trip exceeded
ten seconds. It reports the longest dial and the longest interval from
worker launch to reply separately. Both exclude the intentional outage
and the initial connection. Route depth counts the destination's tree
coordinates. Depth zero can mean the root when a path exists. Check
the path field for absence.

On 2026-12-26 four isolated pairs completed 20 such restarts in
1.45–2.16 s per dial without a retry. Two listeners saw depth one and two
saw depth two. All four kept their sessions past one minute. A separate
five-restart CLI run peaked at 2.16 s from dial and 3.18 s from launch.
This does not rule out the longer delays observed in earlier trials.

Use `--probe --fixed` instead of `--probe --repeat` for either restart
direction to check both views of the route against the isolated root.
Both workers must remain one hop away in their original slots. After
each reply or ten-second timeout, the stand reads the root's active
links and asks each worker to compare its position and cached path with
the two assigned slots. Only comparison results are printed. A mismatch
after a successful exchange fails the test. A timeout records both
views before the next attempt. The five restart deadlines include launch.
These observations do not cover the intervals between samples.

On 2026-12-26 all 30 dialer and 15 listener restarts on nine isolated
pairs passed on the first attempt. The slowest launch to reply took
3.17 s and 5.18 s respectively. Both views agreed with the root at
all 54 exchanges including initial connections. The long delay did
not recur in this sample. The ordinary worker rejected both diagnostic
queries in `--retry-uplink`.

Run `python3 -B tool/yggdrasil_ng_stand.py --restart-dialer --probe --cached`
and repeat with `--restart-listener`. Both workers are leaves of the same
isolated routing neighbour. Close the application stream and require EOF
at its other end before stopping the worker for 22 seconds. Repeat five
times. Before launching the worker, before attaching its adapter and
after receiving the current reply, require the survivor to report the
same last known path and an advancing session clock. The elapsed outage
must be reflected in that clock. Missing state fails the test. The ten-second
limit runs from process launch through the seven-byte request and reply.
The snapshots do not establish continuous availability between samples.

On 26 December 2026 the final five dialer and five listener restarts
passed on the first attempt. Launch to reply took 1.15–2.57 s and
1.78–5.18 s respectively. In a separate abrupt shutdown trial the
listener still had a 22.12 s old session but no path before restart.
That trial does not qualify as a cached path. The earlier minute-long
stall during abrupt restarts remains unexplained. This test exercises
embedded TCP only, before Veil admission or message queue recovery.

Use `--probe --abrupt` instead of `--probe --cached` in either direction
to kill the worker with its application stream open. The survivor keeps
the socket for 15 seconds and the stand waits another seven seconds.
The route may disappear before restart or adapter setup. The session
clock must still advance across each outage. Each reply must carry the current attempt number and arrive within
ten seconds of worker launch. Check the original coordinates after each reply. There is no wait for route discovery before dialing.

On 26 December 2026 the path was absent before all ten launches and
still absent before seven adapter attachments. All ten replies arrived
on the first attempt. Launch to reply took 3.16–3.18 s for five dialer
restarts and 1.77–5.16 s for five listener restarts. The survivor reported
the original coordinates after each reply. This does not explain the
earlier 73.19 s delay or measure recovery of the Veil send queue.

Run `python3 -B tool/yggdrasil_ng_stand.py --restart-dialer --probe --pending`
and repeat with `--restart-listener`. After each worker exits, the surviving
application writes 14,336 bytes to its old stream. Check that the adapter
submits at least two packets in the first second and that the stream is
still open without a reply at the end of the 22-second outage. The new
service must receive only the current token. The series fails if any of
five replies takes over ten seconds from relaunch, including time spent
retiring the old stream. This isolates TCP from the durable Veil queue.

On 2026-12-26 all ten restarts with a pending write returned the current
token on the first attempt. Each survivor submitted eight packets in the
first second. The maximum from launch was 9.38 s for a dialer restart
and 8.77 s for a listener restart. In the latter series, retiring the
old dial stream took 3.99–6.99 s and the new exchange took at most 0.77 s.
These delays do not account for the earlier 73.19 s observation.

Run `python3 -B tool/yggdrasil_ng_stand.py --restart-listener` to kill
the receiving worker instead. The surviving dialer retains its original
loopback port, mesh address and peer authorization. Only the listener
is reattached. As in the dialer test, each request and reply carries
the restart and attempt numbers. A mismatched reply fails the test.
Append `--probe --repeat` for the five-restart timing gate described above.

With `--restart-listener --probe --live`, two one-second restarts retain
the old local client socket. After each restart, writing to this socket
must produce EOF within ten seconds without opening the new service.
The stand times retirement separately. A fresh client on the same dial
port must then deliver the full 65,560-byte hello on the first attempt.
On 26 December 2026 the old socket retired in 3.44 and 4.39 s, followed
by round trips of 0.22 and 0.21 s. The corresponding quick dialer
restart test passed in 0.16 and 2.15 s. These tests exercise TCP through
a single isolated routing neighbour. They do not measure Veil session
admission, mobile network changes or application queue delivery.

For either restart direction append `--probe --live --move` or
`--probe --live --late` to the restart command. Keep the surviving
application socket open. Require EOF on that socket, a fresh service
connection and a byte-exact 65,560-byte hello with the current attempt
number. The ten-second limit includes worker startup, adapter setup,
old socket retirement and the reply. No preliminary empty connection
warms the restored path. This tests embedded TCP, before Veil admission
and application outbox recovery.

* `--live --move` moves the returned worker to a different tree slot
  at depth one after a one-second pause. The surviving worker must
  report a changed path after the exchange. On 2026-12-26 four restarts
  on the isolated Mac stand took 1.86–5.63 s from launch to reply.
* `--live --late` waits 55 seconds without moving the worker. Before
  launch require a surviving session at least 55 seconds old. Record
  the route before launch and before reattaching the adapter. A missing
  route during the outage is distinct from losing the session. The
  restored path must match the original coordinates.
  Four restarts on 2026-12-26 took 4.27–6.61 s from launch to reply.
  In all four the route was absent at both checkpoints. The surviving
  session was 55–116 s old before launch. Both listener restarts found
  EOF immediately on the old dial socket. This does not reproduce the
  earlier minute-long stall with a continuously cached path.

Run `python3 -B tool/yggdrasil_ng_stand.py --restart-dialer --probe --live`
to restart after one second while keeping the original service socket open.
The first restart also completes and cancels an empty TCP connection.
Neither the handshake nor its cancellation may touch the service. Each
new 65,560-byte hello must reach a fresh service socket in the first
ten-second attempt, with EOF on the old socket. The timer starts at the
data-bearing attempt, excluding worker startup and the empty connection.

Before the change both quick restarts took 28.49 s despite bidirectional
mesh traffic. The dialer now picks a dynamic TCP source port. A listener
can hold one extra handshake for up to ten seconds on the same approved
peer and service. Only an established stream with data replaces the old
bridge. The normal Veil admission check still applies. This handles a
stale TCP connection, independently of mesh stalls with no traffic.

On 2026-12-26 all six quick restarts across three runs succeeded on the
first attempt. After the empty connection the round trip took 0.16–0.17 s,
and without that warm-up it took 1.58–2.65 s. The separate
`bash tool/nostr_stand.sh --ng --auto --file` run on Veil 0.12.14 found
the cold route in 1.83 s, verified the group attachment and its receipt
without Veil relays. It used a local Nostr relay.

With a 22-second pause, the default seven-byte test still took 1.46 s
and 62.20 s (six timeouts). Only the current token arrived. A separate
maximum-size probe took 1.56 s and 2.29 s. These trials do not establish
a causal relation between payload length and recovery time.

Append `--probe` to `--restart-dialer` for a separately built worker.
Only this build accepts a local status query for its sole approved peer.
After a timeout or successful round trip it compares the route with
the last observed one and reports session age and TX/RX counters.
The path and session snapshots are separate. A missing path does not
erase the last observation. No coordinates, keys, addresses or application
data are logged. The default worker rejects this query in `--retry-uplink`.

Use `--restart-dialer --probe --short` to retain the seven-byte token.
The worker counts IPv6 packets submitted to Yggdrasil and packets accepted
by the peer/port filter before TCP processing. These cumulative worker
counts differ from the session byte counters. On 2026-12-26 two of ten
restarts took 59.99 and 60.01 s. After 50 s each dialer had submitted 50
packets with zero session TX bytes. The listener's RX count had not moved.

If a routed handshake stalls, the dialer now checks the existing path
table at the bounded retry points (2, 5 and 8 s). Only a key that maps
to the approved peer's exact IPv6 address may refresh the adapter mapping.
The regular path lookup still runs. No new peer or service is authorized.

Run `python3 -B tool/yggdrasil_ng_stand.py --restart-dialer --probe --cold-map`
to give the dialer a separate outbound adapter that misses path notifications.
The normal receive adapter and source validation stay active. Each connection
must deliver the correct token within one ten-second attempt. Before the
repair the first attempt expired with a known route and ten submissions.
Afterwards the initial connection and two restarts took 2.12, 2.15 and
2.16 s. This isolates a missed mapping as one cause of delay. It cannot
establish the cause of every historical timeout.

Run `python3 -B tool/yggdrasil_ng_stand.py --restart-dialer --probe --reroute`
with Python `cryptography` 40 or later. The stand starts and then removes
an extra routing node during two dialer outages. The routing tree root
changes without changing either endpoint's identity or pinned neighbour.
The extra worker has no authorized application peer. Before each new dial,
the listener must observe a changed path at the expected tree depth within
nine seconds of uplink readiness. The test checks depths 1 → 2 → 1 and
requires the current token on the first ten-second handshake attempt.
These windows are separate. The normal worker exposes no status query.
On 2026-12-26 the listener observed the changes after 0.52 and 1.03 s.
Each subsequent round trip took 2.16 s. This run does not explain the
intermittent delay when a known route has no session.

Run `python3 -B tool/yggdrasil_ng_stand.py --restart-dialer --probe --move`
and repeat with `--restart-listener` instead. Both endpoints stay one hop
from the same tree root. An extra isolated leaf joins during the first
outage. A second leaf joins during the next outage. Release the first
only after the worker rejoins. Before adding a leaf the stand checks
the isolated root's active peers to confirm that the old link is gone
and the surviving peer still holds its slot. After the exchange it
checks that the restarted worker actually received a different slot.
The survivor must observe a different route at the same depth before
each dial. Each request and reply must match the current attempt and
complete within ten seconds. On 2026-12-26 with 0.3.3, the passive
changes took 0–2.04 s and the four round trips took 1.46–2.16 s.

With an open stream (`--live --move`), both dialer restarts passed.
Listener restarts were intermittent. In one failure the old local
stream remained open after ten seconds. Neither worker reported a path
at that point. The stand distinguishes this timeout from a reply on
the old stream or a connection to the service before a fresh dial.
On 2026-12-26 with independent slot checks, eight dialer restarts
took 1.86–7.89 s from launch to reply and sixteen listener restarts
took 2.78–5.72 s. All met the ten-second limit in this sample.
This does not cover recovery on an unchanged route.

Append `--late` after `--move` to leave the worker down for at least 55 s
instead of 22 s. Dial immediately after reattaching the returning worker.
There is no separate wait for a path change. Check the survivor's new
route after the round trip, with the same ten-second limit.
With 0.3.3 all four exchanges after the 55 s outage took 1.46–2.16 s.

On 2026-12-26 two late dialer runs with the original 36 s passive window
took 9.75 and 9.62 s on the first restart. Both second attempts to restart
exceeded ten seconds. Each dialer submitted ten packets without a session.
The surviving listener reported a changed path in one case and no path
in the other. With the 54 s passive schedule, three pairs completed all
six restarts in 0.76–2.16 s. Another pair exchanged the right data but
reported the same path, so the topology check failed and that run does
not count. Four late listener restarts took 3.17–4.16 s before the change.
These results cover the isolated topology only. The intermittent minute-long
wait on a cached path has not been ruled out.

After the repair all six default-worker restarts took 1.46–2.16 s.
Seven of eight `--short` restarts took 1.45–2.19 s. One took 70.12 s.
For six ten-second samples the dialer reported a path but no session,
while the listener retained its old session. At the seventh timeout
both sessions were 0.09 s old. Only the current token arrived. An
absent session on a known route remains an open recovery issue.

On 2026-12-26 the initial seven-byte probe recovered in 1.46 and 73.20 s.
On the slower restart the surviving listener kept its original session
through six timeouts. At the seventh sample both path and session were
absent. On success it reported the same path and a 1.67 s old session.
The dialer's session was 72.15 s old. This does not isolate the cause.

The probe now pads each distinct token to 65,560 bytes, the largest
Veil 0.12.14 handshake body plus its 24-byte header. Before mesh TCP
connects, the adapter accepts one such frame and checks for EOF even
when full. One extra byte retires that caller. This limit does not apply
to the established stream. In `--test-policy`, a cancelled 16 KiB
preface previously kept the next attempt waiting beyond 500 ms.
Two maximum-size trials on 2026-12-26 took 1.56/2.24 s and 1.56/2.26 s
after restart without any timeouts. To make cancellation reproducible,
the probe now first closes a full local hello while the remote listener
is disabled. It requires EOF within three seconds before enabling the
listener and comparing the next token byte for byte. The cancellation
trial passed with restarts in 1.56 and 2.26 s. This check is
independent of the intermittent minute-long mesh recovery delay.

The listener can also lose the last ACK of a handshake. In
`--test-policy`, two expired attempts from different ports used to
cause the next dial to close without delivering data. The test uses
two isolated nodes and checks the new caller's bytes within five seconds.
A new SYN may replace a half-open handshake only after smoltcp accepts
it for the authorized peer and service. On an established bridge the
replacement still has to deliver data. This test isolates TCP recovery
and does not measure how long Yggdrasil takes to restore a path.

On 2026-12-22 the default worker recovered in 1.46 and 62.18 s. Two
instrumented runs took 1.46 s for the first restart and 74.19 or 73.25 s
for the second. During repeated ten-second timeouts the dialer reported
both flags but zero bytes in both directions. The listener's RX count
stayed unchanged. Asking for a return path using the full known routing
key still left waits of 59.98 and 74.19 s. That experiment was removed.
The cause of the long wait is unresolved.

Run `python3 -B tool/yggdrasil_ng_stand.py --restart-listener --probe --reroute`
to change the tree while the listener restarts. The dialer retains the
same loopback adapter. Before the fix the second change failed twice.
In the instrumented run the path was absent throughout the nine-second
window. On 26 December 2026 two runs after the fix detected the first
change in 0.52 and 0.26 s and the second in 1.02 and 1.03 s. All four
new connections returned the current token on the first attempt.
The default worker without probes also passed two 22-second outages per
side. Round trips took 1.46 and 2.16 s after dialer restarts and 3.16 s
each after listener restarts. The three-profile embedded WebRTC outage
run without a Veil relay passed the media, mute, leave and chat checks.

After an established routed connection ends, either side can check for
a missing path to that authorized peer at most 12 times. The dialer
checks every three seconds. The listener checks every three seconds for
the first six attempts and every six seconds for the last six. This extends
the passive window from 36 to 54 seconds without additional requests.
Recovery stops when the path is known or the peer is revoked.
The next local client takes priority over the dialer's recovery loop.
No additional service socket is opened. This does not resolve stalls
when a route exists but the Yggdrasil session is unavailable.

During a TCP handshake or while data awaits acknowledgement via the
routing neighbour, the worker can request a fresh path even if one is
cached. The first request follows two seconds without progress. Two more
can follow at three-second intervals. A shrinking TCP send queue or a
return to idle resets this budget. Only the previously approved mesh
address is used. This does not open a new listener or change the allowed
service. Run `python3 -B tool/yggdrasil_ng_stand.py --test-policy` to check
the retry schedule and node isolation.

On 2026-12-22 the same test recovered in 1.46 s and 73.19 s. An experiment
continued requesting the return path for up to 36 s even with a cached route.
In four isolated runs, four restarts took 1.46–2.16 s and four took
60.00–60.15 s. Each delivered only the current token. The extra requests
did not prevent long stalls and were removed. Allow for a delay of over a
minute after a peer restart when interpreting the connection status.

In another isolated run on 2026-12-22, a one-time router refresh on
the first stalled outbound TCP handshake gave 63.19 s and 2.16 s after
restart. The slower case needed six retries. Only the current token
arrived in both cases. We removed the experimental refresh. The embedded
status in Privacy reports the routing neighbour and warns about the delay
when reconnecting to a contact.

On 2026-12-21 five of six restarts across three isolated runs recovered
in 1.45–3.16 seconds. One took 73.19 seconds and seven timeouts. Only the
current attempt's token arrived. The BV6600Pro history run with macOS
dialing passed in 1 min 41 s. Two attempts timed out before Android
reported its endpoint configured. Admission then took 5.86 seconds.
Cloud sync passed both between embedded nodes and with system Yggdrasil
0.5.15 in the isolated container.

On macOS, run `python3 -B tool/yggdrasil_ng_stand.py --auto --bundle /path/to/xveil.app --lock`
with Docker and a signed app containing the helper. The Flutter widget test
opens a temporary hidden volume and a real node with an isolated neighbour.
It taps Lock in the app menu and delays the notification service response.
Before releasing that response it checks that the listener can no longer
advertise and the helper PID has exited while the volume is still open.
It then checks the locked state, teardown verdict and storage closure.
The test supplies a ready controller and substitutes the VPN, background
and notification services. It passed on macOS on 2026-12-21 with the signed
Debug helper and current Dart. The screen privacy overlay keeps the session
alive for notifications. Mobile background transitions need separate tests.

For profile lifecycle coverage use
`python3 -B tool/yggdrasil_ng_stand.py --profiles` on macOS with
`VEIL_FFI_DYLIB` and `XVEIL_HV_DYLIB` set to the matching libraries.
Three RealVeilStack instances each open a hidden volume and start a worker.
The seed goes through stdin and inherits the profile's storage protection.
Each worker has one mesh identity. Each of its two neighbours has a separate
packet queue and TCP session. The worker allows up to 32 peers. The stand
checks the bound and failed reservations separately from live traffic.

The stand pairs all three workers over loopback. Six simultaneous chat
messages must arrive with authenticated senders, one stored copy per
recipient and delivery receipts. A single transport send at cold start
occasionally missed delivery in earlier runs. This test exercises the
app's durable queue. It does not guarantee delivery on the first attempt.

The owner creates a group and posts, disables Yggdrasil and closes the
profile. The two remaining members must lose only the owner's session and
exchange two more posts. After reopening, the owner reconnects to the same
listeners, syncs twice and posts again. All three histories must contain
exactly the same four messages. A final cold restart verifies the original
endpoint and process cleanup. The stand also covers denied P2P, malformed
startup and address isolation. Physical-device pairing and mobile lifecycle
remain open.

For Windows set `XVEIL_YGG_UPLINK` to an approved neighbour
(`IPv4:port#64-lowercase-hex-public-key`) in the build environment. Run
`python builder.py windows --debug`. The builder passes that setting to
Flutter and stages `xveil-yggdrasil.exe` and `xveil-yggdrasil-LICENSE.txt`
beside `xveil.exe`. The worker and runner PE architectures must match.
Building without the setting removes both staged files. A bare Flutter
build does not perform this packaging step. The app only looks beside
its own executable. Profile opt-in and peer permission still apply.

On 22 December the Windows 11 x64 MSVC build passed all ten native
tests. The staging check used an existing runner as the architecture
fixture. The staged worker matched the new locked build byte for byte.
Both Windows 10 and 11 x64 ran that same worker and a separate MinGW
build. Each paired with a Mac via a pinned isolated LAN neighbour.
The test parent supplied random seeds and a loopback service port over
stdin, checked rejection of an unknown route, then admitted the two
mesh addresses on TCP 9000. The Mac sent 262,161 random bytes and
verified the reversed reply byte for byte. Both sides closed their
routes and exited on pipe closure. The initial PowerShell helper blocked
on stdin. The successful runs used a local file for the test role.

On Windows 11 x64 the three-profile Flutter test initially failed to
launch the worker or open a mesh listener with an empty environment.
Passing only `SystemRoot` to the worker gave three consecutive passes.
All six directed chat paths worked. The two remaining members kept
posting while the owner was offline. All three profiles had exactly
four posts after two sync requests. A cold unlock restored the saved
endpoint and delivered an authenticated reply. Two Unix helper tests
were skipped. The packaged UI, ARM64 and media capture need separate runs.

The Windows 11 two-profile run used a disposable Nostr relay and pinned
Yggdrasil neighbour on a Mac via SSH loopback forwards. After signed
discovery the test disabled Nostr, cut both mesh links and simulated a
network change. Both queues drained without duplicate texts. The file
matched byte for byte. Voice, video and room calls passed with synthetic
packets, including room permission revocation and restoration. Group,
channel and community checks passed, including queued removals after
another outage. Veil 0.12.14 logged eight `LIMIT tx_queue` warnings.
They indicate dropped frames and do not measure call quality.

On the same stand a linked device journaled a delegation but failed
to adopt it when the merge used the rejected system temporary directory.
Using the startup runtime base for private staging fixed the failure.
The 48 s rerun applied and echoed both delegation and revocation, synced
an offline note edit, replicated 1,048,593 bytes exactly, disconnected
the revoked device and reopened the saved document offline. The test
used two profiles on one PC with a locally supplied initial document.

Use a private temporary directory. If Windows flags an ancestor, review
the directory permissions before supplying the exact fingerprint printed
by the test as `XV_YGG_WINDOWS_RUNTIME_APPROVAL` for that run only.
The test restores process approvals immediately after claiming a fresh
child. Reviewed trees are left for separate cleanup.

Run `bash tool/nostr_stand.sh --ng --auto` with the local
`xveil-ygg-stand:local` image and matching Veil and hidden-volume libraries.
The stand supplies a disposable Yggdrasil neighbour via
`XVEIL_YGG_UPLINK` (IPv4 socket address and public key separated by #).
There is no public default. The router runs without TUN or a Docker network.
Only the initial contact checkpoint uses loopback QUIC. After restart the
two workers discover each other through signed Nostr offers. The test checks
denied consent, both mesh addresses, delivery with Nostr offline and contact
revocation. The neighbour has no application route. Only the local parent
sets the xVeil loopback destination at startup. An offer can name only
an individual mesh address on TCP port 9000. Internet reachability
depends on the provisioned neighbour.

Both workers restart with the neighbour unavailable. A boot announcement
must omit the mesh address. On first connection the worker signals the
parent and the endpoint service announces the signed address automatically.
The signal reflects the pinned neighbour only. It cannot confirm reachability
of a particular contact. The worker samples the routing table once a second,
so detection also depends on when the mesh removes a failed link.

The stand then takes Nostr offline and breaks both live TCP links to the
neighbour. After both sessions disappear, each profile queues a message
and one queues a file of 2 MiB plus 17 bytes. Restoring only the neighbour
must bring back the same two mesh addresses and both delivery receipts.
The test compares message IDs, checks for duplicate rows, requests the file
if needed and compares every byte. Neither profile restarts during this
second outage. The final contact veto must still terminate the session.

The file sender receives simulated Wi-Fi, offline and metered cellular
observations through the app’s `networkReconnectProvider`. The stand waits
for the cellular IPC acknowledgement before restoring the neighbour.
Both workers and the TCP outage are real. The queued attachment must retain
its message and content IDs, receive a delivery receipt and leave both
outboxes empty after download. This exercises the response to network
events on macOS. Physical radio changes and mobile NAT remain untested here.

Run `bash tool/nostr_stand.sh --ng --auto --handover` for a group and a
community text channel shared by two profiles. After the same signed address
exchange, both profiles post to both conversations at each stage.

1. With Nostr offline each profile must have exactly one active contact
   session over embedded Yggdrasil. Check membership, invitation acceptance,
   a public join by link, the posts and both outboxes. Temporarily deny
   direct attachment downloads on the first profile only. Both connection
   panels there must report the restriction before and after the first
   posts, with the session still active. Restore permission and check that
   the restriction disappears. This step checks policy and message delivery.
   It does not transfer an attachment.
2. Enable local Nostr and cut only the inbound loopback paths between
   each worker and its client. Both neighbours must remain available when
   the sessions disappear. Check the route panel, Nostr deposits, posts
   and receipts. Reopen the paths with Nostr still online. After automatic
   readmission, new posts must arrive without further Nostr deposits.
   Disable Nostr before the full outage.
3. Disconnect the routing neighbour, wait for both peer tables to empty
   and restore only the disposable Nostr relay. Record elapsed time from
   posting to both histories matching with empty queues, recent inbox reads
   and live events. When the second exchange starts less than 20 s after the
   first fallback posts, require at least two fresh recent inbox reads and
   convergence in under 30 s. Later exchanges may need ordinary polling.
   Disable Nostr again. Queue a new exchange and wait for at least two
   negative EVENT responses for each of two mailbox labels. With no peers,
   restore only Nostr. Require both histories and empty queues without
   sending anything else or polling manually. When the relay comes back
   within 15 s of the first fallback posts, require at least two recent
   inbox reads and convergence within 30 s of restoration.
4. Disable Nostr. Confirm queued group and channel frames on both profiles
   before adding a temporary volunteer relay. Wait for delivery, verify the
   relay identity on both sides and stop it.
5. Refuse both initial connections to a different regular Veil relay.
   Check the new queued frames and restore only the two relay paths.
   Native retries must recover both sessions without a manual flush.
6. Cut both regular relay connections and stop the relay. Queue another
   exchange in both directions. Restore only the pinned Yggdrasil neighbour.
   Wait for direct admission on both sides without dialing or polling Nostr
   manually. Verify the only active peer on each side, the settings panel,
   unchanged Nostr deposit count and delivery of the queued messages.
7. Stop both workers. Reopen each encrypted store without networking and
   compare the exact message references, authors and bodies, including
   the two initial channel posts. Expect 16 group and 18 channel rows
   per profile, with both outboxes empty.

Append `--long-outage` to keep the inbound paths closed during step 2.
After at least 35 and 85 seconds without a direct session, each profile
posts again to the group and the channel. Both neighbours stay connected.
Each batch must produce new Nostr deposits, matching histories and empty
outboxes before the next stage. The final offline counts become 20 group
and 22 channel rows per profile. This models an extended loss of direct
service while Yggdrasil is reachable. It does not time a worker restart.

On 2026-12-27 with Veil 0.12.14 and embedded Yggdrasil-ng 0.3.3 on
macOS, the batches at 35 s and 85 s settled in 39.465 s and 2.351 s.
The first fell between live group reply windows. Ordinary inbox polling
can take several 30 s cycles for reciprocal updates and receipts.
Direct admission returned about 28 s after reopening the paths. The
subsequent full outage, Nostr recovery, temporary and regular Veil relays,
return to Yggdrasil and offline checks all passed by 242 s on the scenario
clock. These times describe one run.

Append `--probe` to this handover command to use the isolated diagnostic
build. This option is incompatible with `--bundle`. The two profiles report
their single contact's route state, session age in seconds, session byte
counters, TCP packets submitted and accepted, the number of neighbours
eligible to forward a lookup, path depth, open loopback
connections and cumulative bytes forwarded to the local service. Compare
deltas after the neighbour returns and before both Veil admissions. A
cached path alone does not establish that the contact is reachable.
Reading `lookup_targets` does not send a lookup. During one listener
restart both nodes reported one eligible neighbour and no path after
ten seconds. The old TCP stream remained open.

On macOS run
`TMPDIR=/private/tmp/ flutter test --dart-define=XVEIL_YGG_UPLINK=stand test/p2p_endpoint_service_test.dart`
to exercise the return notification with a local worker stub. With a
mixed LAN and mesh offer, neither general P2P permission alone nor the
messaging preference alone may trigger a join. With both, the service
must retry only the provisioned outgoing mesh address without another
address announcement. The daemon still owns the normal retry loop.

Revoke messaging permission while the returning worker waits for the
session check. The pending join must stop. Restore permission and
trigger the next return to verify a single retry. On the system route,
withdraw P2P permission during the same check. Also change policy during
LAN address discovery and complete a direct connection attempt after
device revocation. Check that the client neither sends the outdated
offer nor selects the removed device. These tests use injected policy
and transport callbacks. They do not cancel a dial already sent to Veil.

Hold an outgoing mesh join open while the worker reports another
disconnect and return. Previously xVeil discarded the return because
a join was in progress. Now two returns during that join must produce
only one retry after the previous attempt fails, with no overlapping
joins or fresh announcement. Revoke messaging consent before releasing
the first join to suppress that retry. The retry still waits for the
original join to settle. This test does not measure Yggdrasil session
recovery inside the worker.

On 2026-12-27 the native `--ng --auto --linked` run on macOS with
Yggdrasil-ng 0.3.3 and Veil 0.12.14 passed in 48 s. The linked device
synchronized an offline note edit and a cloud file. Both profiles
applied the signed revocation and the removed device disconnected.
Separate system Yggdrasil tests restored history after both profiles
restarted, preserved concurrent edits and resumed a file download after
restarting the recipient.

On 2026-12-26 the partial failure took 2 s to deliver over Nostr and
3 s to resume direct sessions after reopening the adapters. After the
regular relay stopped, the neighbour links returned in 14 s. Direct
admission needed another 30 s. The TCP fix for incomplete handshakes
did not eliminate this delay. Offline history and queue checks passed.

In the instrumented baseline both neighbours were back at 84 s. Neither
worker submitted another TCP packet through 113 s. Admission completed
at 115 s. After waking the existing outbound connector, two runs reached
admission at 126 and 127 s, each about 2 s after neighbour recovery.
The second run also checked the messaging preference. Both histories
matched offline. These timings exclude the neighbour reconnect and do
not cover restarting one worker while a path is still cached.

With a lost subscription the second Nostr exchange previously waited
for scheduled polling, sometimes for over a minute. On 2026-12-26 two
local runs with bounded renewal completed that exchange in 1.809 and
2.077 s. The proxy saw two recent inbox reads and eight live events in
each run. These counters include all recent mailbox activity. The checks
for actual delivery use the saved message identities and outboxes.

On the additional return from explicit Nostr refusals, queued group and
channel delivery took 64.083 s on the original build. Socket renewal alone
took 6.176 s and 63.469 s in two runs. With the earlier first retry, both
profiles converged in 7.057 s and 5.290 s on 2026-12-26. Each run recorded
four recent inbox reads across both profiles. These are local WSS timings
starting at relay restoration. Public relay availability and later returns
outside the subscription window can still require ordinary polling.

After adding the group binding check, the 2026-12-26 run with embedded
0.3.3 and Veil 0.12.14 recovered the refused writes in 5.231 s. From
the start of handover, both profiles matched through the temporary relay
at 36 s and through the regular relay at 42 s. Direct sessions returned
without relays at 50 s. Offline histories and empty queues passed at 63 s.

During each complete outage verify that each profile sees all earlier
posts and only its own new posts, with pending frames for both streams.

At each connected stage check the group and channel settings reader on
both sides. It must distinguish direct mesh, recent Nostr replies and
Nostr paused under the saved relay policy. The harness changes link
availability and supplies local relay invitations. It does not test relay
discovery, screen gestures, mobile network changes or neighbour selection
in a larger group.

With the bounded group reply subscription on 2026-12-22, two runs reached
matching histories and empty queues via Nostr at 14 s in both cases.
The temporary and regular relays delivered at 21/22 s and 34/35 s.
After both relays stopped, Yggdrasil delivered at 50/49 s. Both offline
checks passed at 52/51 s. The first mesh exchange took 10 s in each run.
The neighbour outage is now shorter. Test longer retry intervals with
`--retry-backoff` separately.

On 2026-12-22, before capping uplink backoff, one run failed to regain
direct admission in 100 s. A second missed the 35 s deadline for both
workers to reconnect to the neighbour. With the 20 s cap, histories
matched at 10 s via Yggdrasil, 55 s via Nostr, 61 s via the volunteer
and 73 s via the regular relay. The relay went offline at 74 s. Both
workers reached the neighbour by 80 s without an OS network event.
Direct admission followed at 88 s, delivery at 89 s and offline
verification at 91 s. A repeat with the same cutoff at 74 s reached
the neighbour at 80 s, regained admission at 90 s, delivered at 91 s
and passed offline verification at 93 s. Times are cumulative, rounded
down to seconds.

In the earlier run ending at the regular relay on 2026-12-22, both
profiles converged at 10 s over the mesh, 56 s over
Nostr, 61 s through the temporary relay and 74 s through the regular relay.
Offline verification passed at 76 s. A separate mixed-roster test in
`test/chat_routes_test.dart` checks the counts for disabled updates,
unconfirmed certificates, paused routes and missing or recent responses.

On 2026-12-21 three local runs took 94–95 s each. In the final run with
the settings reader, both histories matched and the queues drained at
10 s on the mesh, 56 s over Nostr, 70 s via the volunteer and 83 s via
the regular relay. These are cumulative times from the start of the group
scenario. The Nostr stage includes scheduled polling.

To exercise an existing development bundle, run
`bash tool/nostr_stand.sh --ng --auto --bundle /path/to/xveil.app`.
The runner checks the signature, loads the bundled libraries and uses
the worker in `Contents/Helpers` with the disposable neighbour. It does
not launch the user interface or contact the neighbour in the app build.
On 2026-12-21 the arm64 Debug bundle passed this check. Separately, a
minimal signed host using the release sandbox entitlements launched the
release worker, opened a loopback peering connection and exited on EOF.
See BUILDING.md for the two build paths and the sandbox command.

Append `--codecs` to the bundle command to decode media. After file
recovery the two profiles make a video call and a return voice call,
exchange group and channel messages and join a video room. During another
outage the owner removes the member from the group and private community.
After reconnection the test checks acknowledgements, denied replies and
the absence of each later post in the former member's stored journal.

Append `--codecs --three` for a separate three-process room. The scratch
directory carries initial QUIC invitations, disposable chat codes, a group
ID and progress markers. After restarting, each profile must learn both
signed mesh addresses over Nostr. With Nostr offline and no Veil relay,
the test checks six media directions, four when one pair withdraws media
permission, then six again in the same room. The codec probe requires ten
Opus frames and five VP8 frames per video direction at each stage.
These are synthetic tones and pictures over native encrypted channels on
one Mac. Camera, microphone, UI and physical network changes are outside
this test. Veil logged drops on full send queues during some runs. The
short decoding checks do not measure sustained call quality.

For an intentional pause use
`python3 -B tool/yggdrasil_stand.py --triangle-video --room-idle -r expanded`.
Three profiles on one Mac use system Yggdrasil without Veil relays. After
restoring the restricted pair, all three disable mic and camera. After draining
in-flight packet fixtures, the stand checks 22 seconds of silence (the peer
timeout is 20 seconds), unchanged channels and active membership. It then
requires fresh audio and video packets on the same six paths before anyone
leaves. All three profiles passed with Veil v0.12.14 and reused all six
channels. This checks signaling and transport, not capture or codecs.

To interrupt only B’s audio to listener A while B’s video still arrives, run
`python3 -B tool/yggdrasil_stand.py --triangle-video --room-repair -r expanded`
or `bash tool/nostr_stand.sh --ng --auto --three --room-repair`. The latter
uses embedded nodes and a disposable local Nostr relay. The fixture withholds
audio only on the original B → A channel. It derives packet counts and
millisecond arrival ages from received fixture lengths and local timers.
It checks for continued video after five seconds, one targeted request,
replacement of just B → A, then fresh audio and video on all six paths.
These are synthetic packets on one Mac. The fault is injected at the sender,
so this does not measure real network loss or WebRTC decoding.
With Veil v0.12.14, A received audio again 13.875 s after the start barrier
on system Yggdrasil and 13.988 s on embedded nodes. Each run logged 15
`LIMIT tx_queue` warnings. These are warning counts, not lost packet counts.
The service test also checks that a 2 ms change in the estimated timestamp
of an old packet cannot cancel a needed request.

A listener with both tracks off requests a live-only `repairAudio` from the
affected sender. Older clients ignore this new event. Peers advertising at
least one track can still use a targeted JOIN. The sender checks queued
repair requests again before dispatch and cancels obsolete attempts.

On macOS arm64 with a local WebRTC build, exercise the native group
engine in three Flutter processes. The launcher checks the media library
against its build record and this checkout, then enables a synthetic tone
and moving video without using the microphone, speakers or camera.

```bash
export TMPDIR=/private/tmp/
media_dir=$(mktemp -d /private/tmp/xveil-room.XXXXXXXX)
VEIL_MEDIA_TEST_HOOKS=1 \
  bash third_party/veil/flutter/veil_media/macos/build_veil_media_dylib.sh "$media_dir"
export VEIL_MEDIA_DYLIB="$media_dir/libveil_media.dylib"
bash tool/nostr_stand.sh --ng --auto --three --webrtc --room-outage
python3 -B tool/yggdrasil_stand.py --triangle-video --webrtc --room-outage -r expanded
```

Omit `--room-outage` for a normal call. Each receiver checks both peers
twice at least five seconds apart. Audio packet and playout counters,
decoded and delivered frame counts and the application's frame time
must advance. During C's outage A and B repeat the checks with each other.
After reconnection all six directions must recover in the original call
and media epoch. A and B check again after C leaves. These short runs
can still log `LIMIT tx_queue` and do not establish sustained quality.

Add `--sustain` to either WebRTC command for three one-minute windows
before the optional outage. All six directions remain active throughout.
The profiles take turns posting one group message per window. Each profile
checks delivery during the call and the exact message list after leaving.
A ten-second gap in video notifications or in observed audio packet and
playout progress fails the test. This threshold catches stalled streams.
`maxGapMs` measures application video notifications within each window.
`maxProgressGapMs` includes the native stats polling interval. For audio
interruptions use WebRTC's `interruptions` and `interruptedMs`. Opus can
suppress transmission during silence. These counters do not measure
perceived quality or time spent offline during the later outage.

To disconnect participant C during the same video call, run either command.

```sh
bash tool/nostr_stand.sh --ng --auto --three --codecs --room-outage
python3 -B tool/yggdrasil_stand.py --triangle-video --codecs --room-outage -r expanded
```

The embedded stand disconnects C from its pinned neighbour. The system
stand cuts the B–C and C–A TCP adapters while the three ygg0 interfaces
stay up. Both inject offline and Wi-Fi events on C. All three profiles
must observe the loss of C's sessions and continued A–B admission.
A and B keep sending Opus and VP8 on their original channels. Both must
decode fresh frames during isolation. After restoring the path, check
admission and decoding in all six directions in the original call.
The timer includes detection, synchronization and decoding. It does
not measure the longest gap between frames.

A local admission timeout can coincide with incoming media. During a
route check, an existing direct channel can survive this timeout only
with packets observed in the last heartbeat interval and a successful
permission check. Explicit session loss, denied permission and errors
reading permission still retire it. Opening a direct channel always
requires positive admission and permission checks.

On 2026-12-21 the slowest participant completed the outage check in
1.864 s on the system stand. Two embedded runs took 15.062 s and
11.025 s. With
`--sustain` the embedded stand delivered all 36,000 counted frames
and verified three group posts on each profile before the cut. The
subsequent outage check took 14.759 s. Both stands logged `LIMIT tx_queue`.
The sequence counts cover the three stable phases only. During recovery
the test checks channel continuity for A–B and successful decoding,
without requiring lossless delivery. The two stands cut different links.

To hold each room configuration for 30 seconds, run either command.

```sh
bash tool/nostr_stand.sh --ng --auto --three --codecs --sustain
python3 -B tool/yggdrasil_stand.py --triangle-video --codecs --sustain -r expanded
```

Each active direction must deliver 1,500 Opus frames and 750 VP8 frames
per stage. The receivers check 36,000 frames in total, using distinct
sequence ranges per stage and a separate tone and image per participant.
After all senders finish, each receiver allows up to five seconds for
delivery. The test fails on channel replacement during streaming, missing
or repeated frames, or frames decoded from the wrong participant. The
processes do not compare clocks.

After room verification, the realtime receiver returns an authenticated
receipt alongside the ordinary fallback. An ACK can retire only the
matching recipient's pending group-call frame. See
`test/realtime_call_ack_test.dart` for the blocked ordinary path, untrusted
senders, blocked contacts, unrelated wire kinds and restored rows.

On 2026-12-21 two system runs with `XVEIL_LOG_STDOUT=1` each delivered
36,000 frames. Across all three processes, log entries matching
`fast call re-drive fid=gcall:` fell from 42 to 17 with realtime receipts.
The longest `ipc.send_turn_wait` fell from 39,547 to 24,844 ms. Both runs
still logged `LIMIT tx_queue`. These are observations from one comparison,
and queue waits do not measure media latency.

Room lifecycle retries now share one outstanding submission per recipient,
frame ID and path. An expired path can retry while another is still busy.
On transports supporting bounded reliable sends, non-anonymous call
fallbacks and authenticated room receipts up to 4,096 encoded bytes use
Veil's local queue and first-hop deadline. Larger frames use ordinary
delivery. The deadline does not guarantee receipt. Only the recipient's
ACK confirms delivery of a pending room transition. Heartbeats remain
best effort. Run `TMPDIR=/private/tmp/ flutter test --no-pub --plain-name room test/realtime_call_signal_test.dart`
to check stalled paths, restart, size limits and duplicate receipts.

For a durable room transition with endpoint routing enabled and no
different device selected, xVeil starts realtime signaling immediately.
It gives the recipient up to 120 ms to acknowledge before sending the
ordinary contact copy. Rejection by all realtime paths ends the wait
early. Cancellation, contact blocking or a verified receipt can stop
the copy until transport handoff. A local send success alone leaves the
durable row pending. With a sibling route or no endpoint resolver both
paths still start immediately. Run both test files to cover receipt races
and the fallback timer.

For room departures and changes to the mic, camera or screen, there is
one exception. On a non-anonymous bidirectional realtime transport with
no sibling selected, even without a resolver, the first realtime copy
can request only a fast
receipt (`ra`, up to 4,096 encoded bytes). Older receivers ignore the hint.
The sender waits up to 200 ms for the authenticated receipt. The ordinary
copy, persisted row and every retry omit the hint. Losing the receipt
therefore restores ordinary delivery. The first retry requests both
receipts. Track changes retry at 250 ms. On these direct identity routes,
a leave schedules the first retry at 750 ms so the ordinary copy has time
to get an ACK. A full outbox flush observes the same initial delay. If
both initial paths fail, the next attempt can take 500 ms longer.
Run `TMPDIR=/private/tmp/ flutter test --no-pub test/realtime_call_ack_test.dart` for both loss directions.

On Veil 0.12.14, one `--room-repair` trial per configuration on one Mac
with `XV_YGG_QUEUE_DIAGNOSTICS=1 XVEIL_LOG_STDOUT=1` gave these totals
across three profiles. Columns show AppSendSealed attempts and the lower
bound on queue drops for all traffic. Every trial restored synthetic audio.
The runs differ in duration and cannot establish a change in loss rate.

| Initial track receipt policy | System attempts | System drop floor | Embedded attempts | Embedded drop floor |
| --- | ---: | ---: | ---: | ---: |
| Both receipts | 106 | 48 | 115 | 48 |
| Fast receipt, 120 ms | 92 | 32 | 106 | 48 |
| Fast receipt, 200 ms | 81 | 20 | 104 | 32 |

The separate system WebRTC outage and backlog run passed with a drop
floor of 14. This remains an open transport issue.

The same 120 ms window applies to the first direct contact answer,
transport update or media renegotiation when endpoint routing selects
the identity itself. Forwarded signals, initial offers, endings and
retries skip this receipt window. Concurrent authenticated copies of
a call signal share a pending ordinary receipt to the same destination
in the same consent epoch. A later retry can still repair a lost receipt.
An admitted call reuses an identical mutual endpoint request for up to
two seconds after submission. A changed address or device, a failed
submission or a call without admission triggers a fresh attempt.

Periodic room heartbeats and live refreshes use a separate 400 ms window.
The realtime copy may request a receipt with an optional UUID (`rr`). Only
after accepting the room event can the recipient echo `room-live:<uuid>`
over realtime. The sender checks the authenticated peer and pending token.
At most 64 such requests are tracked in memory. They cannot retire durable
frames. Old clients ignore the field. Missing receipts trigger the ordinary
untagged copy, immediately if every realtime leg rejects. Anonymous mode,
a selected sibling, repair requests and freshness checks retain their
existing routing. See `test/realtime_call_ack_test.dart`.

For a tagged room update (`ra`) or presence (`rr`), the direct realtime
path starts first. A relay attempt can use another participant as its
first hop even with no dedicated Veil relay. xVeil waits up to 100 ms
before submitting that copy. Direct rejection ends the wait immediately.
A stalled or locally accepted direct send still gets the relay attempt
unless the recipient acknowledged it, the update expired or its permission
was withdrawn. The ordinary 200/400 ms fallback clocks run concurrently.
Untagged retries and initial invitations keep both realtime paths immediate.
When only the relay can deliver and direct rejection is slow, this can
add up to 100 ms to the relay attempt. Run
`TMPDIR=/private/tmp/ flutter test --no-pub test/realtime_call_ack_test.dart`
to check rejection, a stalled send, authenticated receipts and cancellation.

On 26 December 2026 the four synthetic WebRTC mute scenarios below
passed on Veil 0.12.14 before and after the change. With
`XV_YGG_QUEUE_DIAGNOSTICS=1 XVEIL_LOG_STDOUT=1`, count
`room relay cancelled` across three profiles. This includes obsolete
updates as well as acknowledgments. Other columns show before → after
totals for the whole run. These are single trials of different durations.
Queue drops persist and the embedded run without a relay had a higher
drop floor.

| Route | Relay copies cancelled | Fast receipt attempts (decision 10) | AppSendSealed attempts | Queue drop floor |
| --- | ---: | ---: | ---: | ---: |
| System, no relay | 27 | 34 → 27 | 81 → 56 | 11 → 2 |
| Embedded, no relay | 13 | 34 → 28 | 54 → 67 | 5 → 7 |
| System, relay removed | 45 | 34 → 24 | 100 → 69 | 12 → 6 |
| Embedded and QUIC, relay removed | 19 | 36 → 27 | 132 → 89 | 24 → 18 |

On Veil 0.12.14 with `XVEIL_LOG_STDOUT=1`, the system `--room-repair` run
logged 10 timely receipts and 20 fallback decisions at 120 ms, then 18
and 9 at 400 ms in a separate run. Both passed and both recorded a drop
floor of 48. With 400 ms, the embedded repair run logged 19 receipts and
9 fallbacks. System WebRTC with outage and backlog logged 19 and 5.
These single runs used synthetic sources. A fallback decision precedes
transport handoff and does not prove a packet was sent.

On 22 December 2026 four system `--call` runs on one Mac with Veil
0.12.14 passed video and reverse voice with synthetic packets. With
`XVEIL_LOG_STDOUT=1`, the first logged ten outbound endpoint offers.
The three runs with request reuse logged six, five and six respectively.
The last two also enabled the answer grace period. All four logged six
`LIMIT tx_queue` warnings. The counts do not establish a lower loss rate.
The separate embedded `--ng --auto` run passed in 53 s with one warning.
It also checked offline queues, file integrity, the two-participant
room, channel and community delivery, and membership removal.

The subsequent change spaces ordinary call and endpoint submissions
and their authenticated receipts by 140 ms per destination. The first
submission and realtime paths do not wait for a slot. The scheduler
tracks up to 64 destinations and defers by at most 560 ms. Excess work
goes directly to transport admission. Consent is checked again at handoff.
Veil 0.12.14 has four reliable credits per session. A large sealed frame
can consume several even when the channel has fewer than 4096 entries.

With `VEIL_DIAG_FRAME_METADATA=4/6,4/7` the system `--call` control and
40 ms trial each logged six warnings. Two 140 ms trials logged none.
The writer admitted 24/24 and 22/22 type 7 frames respectively.
The three-party synthetic WebRTC test with outage and backlog recovery
passed on system Yggdrasil with nine warnings. The embedded run with
`--quic-pair --return-relay` also passed, with 14 warnings. The log
samples rejections and does not give a total dropped frame count.

On 2026-12-26 an experiment also delayed group retries and receipts
during bursts of call control. The system room with outage and backlog
logged nine warnings against seven in the control. We removed the extra
delay. The final run logged ten warnings, restored synthetic WebRTC on
all three profiles and delivered both posts without a Veil relay.

An authenticated group snapshot's first commit receipt uses bounded
reliable transport where supported. Veil 0.12.14 limits local queue
and first-hop admission to five seconds. This is not a delivery deadline.
One-time reply circuits and anonymous sends retain their existing paths.
If the receipt expires, the sender still owns its durable snapshot.
A recognized replay gets an ordinary reliable receipt. A chunked retry
must reassemble all parts first. Tests cover expiry and a single apply.

With this change, the three-device `--room-chat --room-stress --room-pressure`
repeat on 2026-12-26 delivered six posts and all 16,048 synthetic RTP
packets without a Veil relay. BV6600Pro, Mac and Windows 11 logged at
least 16, 8 and 32 TX drops respectively. Across the two desktops,
slow 219-byte sends fell from 24 to 11. Size alone cannot identify
receipts. Windows still logged a 27.701 s send of 1,049 bytes and a
21.144 s wait for a send turn. The run does not establish an overall
latency improvement.

Initial single-frame group snapshots now use the same local admission
deadline on supported non-anonymous transports. The durable row survives
expiry. Both inline sends and queued sync responses retry via ordinary
reliable transport with the same bytes and retire only on confirmation.
Chunked snapshots stay on the background path. IPC submission alone does
not report whether an earlier attempt is still waiting in Veil.

The 2026-12-26 repeat with this sender change delivered all six posts
and 15,312 synthetic RTP packets on the same three devices. TX counters
reached at least 32 on Android, 8 on Mac and 16 on Windows. The longest
logged waits for a send turn were 7.727, 2.703 and 8.718 s respectively.
Windows improved in this trial while Android waited longer. Retries
can still exceed five seconds. The longest logged send took 14.241 s.

Two three-profile system Yggdrasil runs with this change passed
`--triangle-video --webrtc --room-outage --room-backlog` without Veil
relays. Recovery including isolation took 3.910–3.954 s and 4.979–5.050 s.
All profiles drained the group backlog. The remaining pair exchanged a
post after departure. The summed lower bounds on TX drops were two and
four. These runs used synthetic audio and video on one Mac.

A committed single-frame group snapshot can additionally return a direct
realtime ACK. The first implementation always sent an ordinary receipt
as well. The realtime payload contains a domain-separated digest of the
snapshot frame ID. The digest selects a live pending entry, never proves
identity. A sender tracks at most 512 entries across initial sends and
retries. Retirement requires an exact ACK, authenticated source, current
accepted contact, matching recipient, consent and group handler binding.
Anonymous profiles, one-time replies and delegated routes do not use
this path. Run `test/realtime_call_ack_test.dart` for rejection cases.

On 2026-12-26 the same system Yggdrasil outage and backlog scenario
accepted 11 direct snapshot receipts across three profiles. Both the
backlog and follow-up checks passed. Synthetic media recovered in
8.989–9.076 s including isolation, slower than the previous two runs.
There were at least two TX drops. The count of accepted receipts
includes group setup and does not measure unique chat messages.

On the three physical devices the first trial with direct snapshot
receipts delivered all six posts and all 11,000 synthetic RTP packets
without duplicates. The longest logged waits for a send turn were
3.251 s on BV6600Pro, 2.428 s on Mac and 3.008 s on Windows 11. The
cumulative TX drop counters reached at least 16, 8 and 16. A shorter
media run means fewer packets because the senders stop after all
histories and queues pass. A subsequent guard limits outstanding direct
receipt sends to 16. A test holding the direct path verifies that all
18 ordinary receipts still proceed.

The repeat with that guard delivered all six posts and all 9,254
synthetic RTP packets exactly once. Android, Mac and Windows each
reported at least 16, 4 and 8 TX drops respectively. The longest
logged waits for a send turn were 4.907 s on Android and 1.564 s on
Windows. Mac logged no such wait. Saturation is still reproducible.

The current implementation skips the first ordinary receipt only when
the snapshot sender confirms acceptance of the direct receipt within
100 ms. A `gs1:` receipt can retire a pending snapshot and elicit one
`gs2:` response. That response only completes the matching authenticated
wait. It cannot retire a frame or generate a further reply. A missing,
malformed or late response leaves the ordinary path in place. Replays
use ordinary receipts. A contact or group binding change invalidates
the delayed send. At most 16 confirmations can be pending at once.

On 2026-12-26 the three-profile system Yggdrasil WebRTC outage and
backlog repeat without Veil relays logged 11 accepted direct receipts,
10 confirmations in time and one ordinary group ACK. The three profiles
recovered synthetic media in 4.971–5.027 s including isolation, drained
the backlog and passed the follow-up check. There were at least two
TX drops. The stand recorded 44 sealed sends compared with 54 in the
preceding trial. These totals cover all phases and application traffic.

The physical three-device repeat with direct confirmation delivered all
six posts and 7,392 synthetic RTP packets exactly once. Android, Mac and
Windows logged at least 2, 8 and 16 TX drops respectively. Windows
recorded a 2.385 s wait for a send turn and a 10.806 s send. Neither
Android nor Mac logged a wait for a turn. These runs differ in duration
and do not establish that queue saturation is resolved.

Run `TMPDIR=/private/tmp/ flutter test --no-pub test/group_receipt_queue_test.dart test/group_source_queue_test.dart`.
Replace the group handlers during receipt routing or while preparing an
initial or retried snapshot. The old attempt must stop at handoff. The
durable row remains available to a subsequent authorized retry. These
tests simulate a provider change separately from the room outage.

Hold the first group receipt for one identity. A second identity must
receive its own receipt before the first send completes. Up to four
identities can progress concurrently within the shared 128-job, 128 KiB
limit. Within an identity, keep the first one-time reply separate from
the direct retry. Six overlapping retries with different unused reply
circuits must produce one direct receipt. A replay after completion must
produce another, so a lost receipt can still be recovered.

On 2026-12-26 three system Yggdrasil peers on one Mac passed the
synthetic WebRTC outage and backlog test with queue diagnostics. Both
posts converged and all three profiles recovered media. With Veil 0.12.14
the observed lower bounds were 12 drops before and 17 after separating
receipt queues. These single runs include all traffic and do not establish
a change in loss rate. With the new queues and local Veil 1a1097af (Debug)
there were no full-queue warnings. Direct admission recorded 78 accepted,
two missing and seven timed out after polling. Five timeouts completed
during reconnection and two during departure. This build remains unpinned.

```bash
TMPDIR=/private/tmp/ flutter test --no-pub test/realtime_call_signal_test.dart test/realtime_call_ack_test.dart
```

On 22 December the three-profile WebRTC outage and backlog runs on
Veil 0.12.14 passed on one Mac with synthetic media. The embedded run
cancelled 11 pending contact copies and reached the timer on five more.
Cancellation counts include invalidated sends. The system fixture
without endpoint selection kept immediate delivery. Recovery including
isolation took up to 18,056 ms embedded and 5,991 ms system. The isolation
periods differed. Sparse queue warnings still indicated at least 48 and
9 dropped submissions respectively across all traffic. Both runs drained
the backlog and verified histories after hangup.

On 2026-12-21 the maximum logged `ipc.send_turn_wait` with bounded
room sends was 4,534 and 4,497 ms on two system runs (previously 24,844 ms)
and 4,732 ms on the embedded run (previously 36,332 ms). Each run delivered
36,000 frames. The embedded run used the signed Debug worker from before
Nagle was disabled and the current Dart test code. All three runs logged
`LIMIT tx_queue`. The queue metric covers only waiting for a send turn.
In the second system run a 52-byte sync operation took 9,540 ms overall.

Routine conversation summaries now use the same local deadline up to
4,096 encoded bytes. Gap requests, explicit recovery, own-message history
requests, floor declarations and anonymous sends keep their existing paths.
Blocking and unblocking a contact cancels a summary still being prepared.
A local rejection leaves the next scheduled check eligible. On 2026-12-21,
before adding concurrent chat, the longest logged 52-byte `ipc.send_slow`
took 3,703 ms on the system stand and 1,096 ms with the embedded worker.
These are individual runs, not delivery guarantees.

The three-person `--sustain` commands also exercise group chat during
streaming. A posts during the full room, B while A and B have withdrawn
direct media permission, and C after restoration. Each profile must observe
the correct author and text during the corresponding 30-second stage.
After departure, all three logs must contain exactly those three posts
without duplicates. Group messaging permission stays enabled throughout.

On 2026-12-21 the simultaneous chat and room test passed on both stands.
Each run verified 36,000 decoded frames and nine post observations across
three profiles. Maximum logged `ipc.send_turn_wait` was 4,602 ms on system
nodes and 4,695 ms with the earlier signed Debug worker. Both runs still
reported `LIMIT tx_queue`.

Prefix either three-profile command with `XV_YGG_QUEUE_DIAGNOSTICS=1`
to print one queue summary per process. For short runs the stand counts
`AppRtData` (4/6) and `AppSendSealed` (4/7). Sustained runs select only
4/7 to stay below Veil's 20,000-record limit. Missing or truncated
diagnostics fail the run. Raw metadata lines are consumed locally.
Each `matched` attempt uses one writer admission with the same destination
prefix, type and frame fingerprint. Retries, alternate paths and shutdown
can leave unmatched attempts. Verify delivery separately using the room
and chat assertions. `drops_at_least` takes the larger of the highest
cumulative `LIMIT tx_queue` counter in that process and the number of
individual registry rejections. These observations can overlap. Malformed
records fail the check.

Use `XV_YGG_QUEUE_DIAGNOSTICS=strict` instead of `1` to fail a three-profile
run on any observed TX queue rejection, including during reconnect and
shutdown. Mode `1` still reports drops without failing a successful delivery.
Neither mode can detect drops invisible to the build's logging.

Each queue summary includes the Flutter process exit code in `runner_exit`.
Zero means the application checks passed. The strict queue check runs
separately. After all three runners have opened their nodes, the stand
reports queue and test failures together by role.

On 27 December 2026 we ran the following comparison once per Veil build
on one Mac using three isolated system Yggdrasil nodes without Veil relays.

```sh
XV_YGG_QUEUE_DIAGNOSTICS=strict XVEIL_LOG_STDOUT=1 python3 -B tool/yggdrasil_stand.py --triangle-video --webrtc --room-outage --room-backlog --sustain -r expanded
```

Both runs passed three minutes of synthetic WebRTC media, isolation and
reconnection of C, exact chat history and a post after leaving the room.
On pinned 0.12.14, C reported at least one TX rejection during reconnection,
failing the strict check. The local 0.12.15 candidate `d95a37e5` passed
with zero observed rejections across the three profiles.

On 2026-12-26 another system Yggdrasil run with `--triangle-video --webrtc
--room-outage --room-backlog` delivered the queued messages and restored
synthetic audio and video on Veil 0.12.14. Two participants each reported
at least two drops during reconnect. Rejoined media checks took 1.33–7.23 s.
With the separate local Veil ae21db12 build the same checks took 0.51–1.83 s
with no observed drops. Each measurement covers one run and starts at the
media check, excluding the preceding outage. A second ae21db12 run in
strict mode also had no observed drops but took 6.11–7.44 s to restore
both media streams. These samples do not establish a latency improvement.
A third strict-mode trial on ae21db12 added `--return-relay`. All three
profiles passed relay arrival, removal, leave, drain and follow-up checks.
The media check before relay arrival took 6.42–6.72 s. No TX rejection
was observed. The release dependency remains unchanged.

Three-profile calls now continue past local leave. After `leaving`, the
`draining` phase requires both peer leave events per profile and an empty
room outbox. In `follow-up`, C posts once. All profiles check exact chat
history, no duplicate departures and empty group post queues. Earlier
traffic counts exclude this extra post. The first fast retry now retires
cancelled room setups (covered at 250 ms in `realtime_call_signal_test.dart`).

On 26 December 2026 with Veil 0.12.14, maximum cumulative times in ms for
departures / drained / follow-up were 1653 / 2472 / 2826 for system
`--room-repair`, 1025 / 2070 / 2420 for embedded `--ng --auto --three
--room-repair` and 313 / 519 / 1932 for system `--triangle-video --webrtc
--room-outage --room-backlog` with synthetic media. Each clock starts after
the local `finished` barrier and includes subsequent waits. The respective
sums of local drop lower bounds over all phases were 48, 48 and 24.
These counts do not measure lost chat messages.

After enabling fast leave receipts and spacing the first retry, one
repeat of each run in the same order recorded 12, 11 and 0 fast leave
retries (previously 13, 16 and 4). The new cumulative maxima in ms were
1739 / 2045 / 2317, 2241 / 2459 / 2851 and 408 / 525 / 3003. All six
departures and the follow-up reached their intended recipients exactly
once in each trial. The local drop floors were 32, 48 and 10. Embedded
AppSendSealed attempts rose from 125 to 149 and departure checks took
longer. Single trials with different traffic volumes do not demonstrate
a general latency or congestion improvement.

Authenticated realtime copies of an accepted room frame up to 4,096 bytes
share one round of receipts within 100 ms of the first copy. The key
includes sender, device, provenance, frame ID and the fast-only hint.
A duplicate cannot extend this interval. A consent change clears the
peer's entries. At 128 entries new keys get normal replies. Anonymous
and one-time replies, ordinary inbound delivery and later retries keep
their existing paths. A failed reply can therefore need a later retry.

With `XVEIL_LOG_STDOUT=1` and queue diagnostics, `shared_room_receipts`
counts these duplicates per local phase (decision 18). It does not count
packets saved. On 26 December 2026 with Veil 0.12.14 the embedded
`--room-repair` trial shared two receipts, one each during drain and
follow-up. The system WebRTC outage/backlog trial shared none. Both
passed the departure and chat checks. Queue drop floors were 40 and 10
respectively. This overlap accounts for few replies in these trials.

Use `XV_YGG_QUEUE_DIAGNOSTICS=1 python3 -B tool/yggdrasil_stand.py --triangle-video --room-repair -r expanded`
to compare local submissions during the one-way audio gap. The stand counts
`attempts_by_phase` when a frame is submitted. It computes
`unmatched_by_phase` after the process exits, so late writer events still
match. If identical attempts span phases, the unmatched remainder goes
under `multiple`. Neither metric proves end-to-end delivery. The phase
boundaries come from each process's own log.

Room track updates retain their durable retry only while that announcement
is current. Later mic, camera or screen updates supersede it even when the
same combination returns. Heartbeats and audio repair requests also check
the current tracks at handoff. The outbox drops guarded updates on restart.
Already submitted traffic cannot be recalled.

On 26 December 2026 one system trial before and one after this change
both recovered audio. On Veil 0.12.14 the gap had 52 then 45 AppSendSealed
attempts, with 44 then 34 unmatched. All 2,359 then 2,350 AppRtData attempts
in that phase matched locally. The cumulative drop floor across all phases
remained 48 in both runs. With unpublished Veil ae21db12, gap AppSendSealed
attempts were 48 then 40, with 16 then 11 unmatched. Both runs reported
zero registry rejections, but direct admission timeouts across all phases
rose from 20 to 27. The runs have different durations and traffic volumes.
They do not establish an improvement in congestion or loss rate.

With a supporting local Veil build the stand enables
`VEIL_DIAG_QUEUE_FULL=1`. The `registry_full_by_phase` summary groups
rejected single and broadcast submissions at the session registry by
local log phase, priority and outer frame family/type. For example,
`single_p2_4/7` is one destination at priority 2 with an AppSendSealed
frame. These events overlap the cumulative counter. Never add them to
`drops_at_least`. They exclude other queues and expiry paths. A rejection
can be retried, and the outer type does not identify the encrypted content.
The diagnostic emits no payload, peer ID or frame fingerprint. An empty
summary can also mean the build lacks support, including Veil 0.12.14.

On 2026-12-26 two system Yggdrasil trials used `--triangle-video --webrtc
--room-outage --room-backlog` with queue diagnostics. Both passed the
synthetic media and chat checks without Veil relays. A local build of
27166364 with just the diagnostic patch from ae21db12 reported 18
rejections, all single-destination 4/7 on local recoverable DATA lane 4.
Two occurred during reconnect, nine after recovery and seven during exit.
The sparse counters only showed a lower bound of 16. The separate
ae21db12 build including pending DATA admission changes recorded zero
registry rejections and six accepted direct submissions taking over
250 ms. Neither run showed a 4/6 rejection at these sites. This does
not measure end-to-end RTP loss or prove the issue resolved in a release.
The xVeil dependency pin is unchanged.

Veil builds with `source_wait` metadata count a submission before waiting
for local source credit. The summary includes these in `attempts` and
reports the subset as `source_wait_attempts`. A submission can acquire
credit immediately. The count does not measure time spent waiting.
With `source_admitted` support, `source_wait_matched` counts submissions
that entered the local queue, independently of writer admission and
delivery. Older libraries do not report this step, so zero matches alone
cannot establish queue loss.

The queue stand also sets `VEIL_DIAG_DIRECT_ADMISSION=1`. On supporting
Veil builds, `direct_outcomes` separates direct DATA results before and
after the first poll of the local sender. `direct_windows` groups them
by the available wait budget. A shorter remaining lifetime can reduce it.
`top_polled_timeout_bytes` shows the five most frequent budget and sealed
frame size pairs for timeouts after polling. `accepted_after_250ms` counts
accepted submissions with both a budget and elapsed time over 250 ms.
`accepted_after_1s` applies the same test at one second. The `2s`
bucket is separate from shorter waits capped by the original lifetime.
Counts cover completed admission calls only. A missing session and a
deadline are separate results.
Older builds leave these maps empty. No peer IDs or payloads are needed.

`credit_fallbacks` records what happened after an ordinary direct wait
expired. `relay_Accepted_retry_none` means the alternate first hop accepted
the submission locally. It does not prove delivery or identify a dedicated
Veil relay. A missing first hop can lead to one direct retry of the same
sealed copy within the original time limit. Its outcome appears here and
in `direct_outcomes`. Do not add these totals together.

For the system WebRTC room with outage and backlog, each profile checks
active sessions at call setup, isolation, readmission and backlog drain.
Only the other two participants may be active, with the anonymity relay
flag off. During isolation C has no active sessions and A and B have only
each other. These are snapshots. A room participant may still be an
intermediate hop for ordinary traffic.

On 2026-12-26 both Veil 0.12.14 and local Debug 3ac07cf7 passed all
12 session checks on system Yggdrasil, restored synthetic WebRTC and
drained both posts. The release logged at least 14 queue drops. The
local build logged none. It recorded 74 accepted direct submissions,
six missing and two 250 ms timeouts. Both timeouts resulted in local
admission through an alternate hop, without another direct submission.
Earlier logs lack this evidence. Veil's paused-clock test
`ordinary_credit_recovers_when_the_alternate_hop_closes` separately
checks exactly one direct copy when that hop disappears and no retry
after expiry. The local change has not been released.

For WebRTC rooms, `direct_by_phase` and `top_timeout_bytes_by_phase`
use the last phase marker seen in each participant's local output.
`startup` includes establishing all six directions. `connected` starts
at the live-room barrier, `isolating` just before cutting C's route,
`reconnecting` before restoring it and `recovered` after all streams
return. The optional `relay` phase starts before relay admission,
`relay-gone` after removal and `leaving` before C leaves.
`cumulative_drop_reports` gives the highest cumulative counter observed
within each phase. Do not add these values or infer zero losses from
an absent phase. An operation crossing a boundary counts where its result is logged.
These observations cannot establish which event caused a timeout.

A diagnostic build of Veil 27166364 recorded the local lane, family,
type and length at the full-queue return. In two short WebRTC calls
all 8 system and 13 embedded refusals were sealed application frames
on local lane 4. The queue length sampled after refusal was zero.
The source has four credits. Each 1,536 bytes or fraction costs one,
up to four per frame. Credits can remain held after dequeue. A 3,650-byte
update and a 2,719-byte receipt therefore cannot both hold credit at once.
The warning prints the session capacity (4,096), not this credit limit.
These observations do not classify losses in other runs.

On 2026-12-21, with `--webrtc --sustain --room-outage` and queue
diagnostics, the pinned Veil 27166364 reported at least 192 drops on
embedded nodes and 160 on system nodes. A local macOS Debug build of
Veil de3b4f40 allows bounded sends on a proven session to wait for credit
for up to 250 ms within the original deadline. The corresponding lower
bounds were 16 and 5, with 313/509 and 294/469 sealed attempts matched.
These single runs used different builds. The counters include all
traffic and cannot establish a loss rate. In both local runs WebRTC
reported zero audio interruptions during the three windows, with some
concealed samples. Maximum video gaps were 957 and 1,057 ms. The subsequent
outage checks took 17.078 and 2.964 s including isolation. All three group
posts were present exactly once per profile. A separate system codec run
delivered 36,000 counted frames without duplicates and logged at least
two queue drops. The local Veil change is pending a dependency release.

In another embedded run with diagnostics based on de3b4f40, twelve
refusals were ordinary 2,536-byte sealed frames on proven sessions during
endpoint acknowledgements. Local Veil aabe2a21 extends the credit wait to
ordinary direct device copies. A live relay can still take the sealed
copy after the 250 ms wait. A cached hop alone is insufficient.

On 2026-12-21, with aabe2a21 on Mac and the same three-minute WebRTC
scenario, neither route logged a full queue. Embedded sources matched
321/528 wait attempts to local queue admissions and 316/529 total attempts
to writer admissions. System sources matched 307/469 and 303/470.
These numbers include retries and superseded updates. The missing
admissions remain unresolved. All three messages arrived exactly once
on each profile. The media checks passed in all six directions, with
zero reported audio interruptions and maximum video gaps of 1,062 and
1,057 ms. Outage checks took 18.089 and 5.004 s including isolation.
A separate `--room --wifi` run with aabe2a21 on the BV6600Pro and Mac
delivered all 2,250 synthetic RTP probes without duplicates. These runs
used local builds. The xVeil dependency pin is unchanged.
With `--discover --wifi`, Android and Mac exchanged signed addresses via
Nostr in 2.990 s. With Nostr offline, the 8 MiB + 17 byte attachment
resumed at byte offset 3,407,872 after switching from USB to Wi-Fi.

Local Veil 1a1097af gives explicitly age-bounded public DATA up to one
second to enter a proven direct session, still within the original lifetime.
Ordinary and private sends retain the 250 ms cap. Before coalescing room
receipts, the same three-minute WebRTC stand recorded the following
completed direct calls. The counts include retries and superseded updates.

| Route | Accepted | Timed out | Missing | Writer matches / attempts |
|---|---:|---:|---:|---:|
| Embedded | 342 | 169 | 5 | 337 / 517 |
| System | 316 | 157 | 8 | 309 / 482 |

All timeouts occurred after polling. The system run measured 24 admissions
after 250 ms. Both runs passed all nine chat checks and all 18 one-minute
direction checks without reported audio interruptions. Recovery including
isolation took 18.038 and 4.183 s. The counters measure local work only.

xVeil now shares an outstanding authenticated room receipt across realtime
and ordinary arrivals for the same peer, destination, frame and consent
epoch. A retry after completion can still repair a lost receipt. The
embedded rerun with both changes passed the nine chat and 18 media checks,
with zero reported audio interruptions, maximum video gap 1,025 ms and
recovery in 16.018 s including isolation. Of 508 direct calls, 334 entered
the queue (23 after 250 ms), 169 timed out and five returned Missing.
Writer matches were 329/509. Timeout count was unchanged. Of the 157
one-second timeouts, 90 involved 2,728-byte frames. These local runs
do not establish lossless delivery or change the pinned Veil release.

Run `TMPDIR=/private/tmp/ flutter test --no-pub test/realtime_call_ack_test.dart`.
Hold the ordinary receipt for a verified room invitation on the live
connection. Subsequent presence and a chat receipt must still arrive.
A duplicate joins the pending receipt. After settlement a replay can
request another. Blocking the sender while verifying or waiting for a
send slot must cancel the unsent receipt. Ordinary and realtime ingress
share a separate room receipt queue with four concurrent senders and
one active job per source device or identity. Mailbox ingress continues
to ignore call frames.

On 2026-12-26 the three-profile synthetic WebRTC outage and backlog test
passed on system Yggdrasil with both Veil builds. Veil 0.12.14 reported at
least 20 dropped submissions. Local 1a1097af reported no full queue but
recorded 81 accepted, eight timed out and one missing direct admission.
Seven timeouts completed during reconnection and one during departure.
These results do not demonstrate reduced queue pressure.

Local Veil 94b7e17c keeps a proven public direct DATA submission in
its original queue position for up to two seconds within the original
deadline. Ordinary sends still check for a live alternative at 250 ms.
Private networks retain the 250 ms cap. The queue size is unchanged.
On 2026-12-26 two local Debug builds passed the same three-profile
system Yggdrasil WebRTC outage and backlog test on one Mac. With
1a1097af, direct admission recorded 64 accepted, five timed out and
six missing. With 94b7e17c the counts were 82, four and four. Four
accepted frames waited longer than one second. All four timeouts were
at the 250 ms fallback check. Neither run logged a full queue. Different
attempt counts and recovery times preclude a loss-rate comparison.
Direct admission does not measure subsequent relay delivery. xVeil
still pins the published Veil 0.12.14.

With local 94b7e17c, the two-peer system `--p2p` test passed in 40 s.
All 36 observed direct admissions succeeded. After Nostr shutdown the
pair verified group and personal attachments, a reverse download and
authenticated packets in synthetic video and voice calls.

Every 60 seconds, an active room announces its capabilities again. After
checking membership and channel access for each recipient, xVeil uses a
live refresh for a joined participant seen less than 20 seconds ago.
This keeps the signed, encrypted announcement on the live paths without
creating a durable frame ID, receipt or outbox retry. Initial invitations,
channel key recovery and announcements to absent or stale members still
use durable delivery. A stalled refresh cannot hold up another member's
invitation. The delivery hint is local and never enters the signed event.

On 2026-12-21, three Mac profiles with local Veil 1a1097af repeated
`--webrtc --sustain --room-outage` without Veil relays. Each run passed
all nine chat checks and all 18 one-minute media direction checks. WebRTC
reported zero audio interruptions during those windows. Audio and video
were synthetic. The recovery interval includes isolation.

| Route | Accepted | Timed out | Missing | Writer matches / attempts | Max video gap | Recovery |
|---|---:|---:|---:|---:|---:|---:|
| Embedded | 337 | 36 | 10 | 332 / 384 | 1,024 ms | 17.943 s |
| System | 313 | 15 | 7 | 306 / 336 | 1,011 ms | 4.088 s |

Slow IPC logs for 233-byte sends fell from 90 and 86 to zero. The earlier
system run predates receipt coalescing as well. These are individual runs,
not estimates of packet loss. Direct admission timeouts remain on both
paths, including 19 and 4 at the 250 ms budget.

Authenticated P2P endpoint receipts use a separate queue with up to four
active senders, serialized per sending device or identity. Overlapping
copies share a receipt only for the same source, device, reply path,
frame ID, body digest and consent revision. Address processing can
continue during the send. An explicit delivery caller still joins its
receipt. A later retry can request another receipt. Contact revocation
cancels pending transport admission. Shutdown discards waiting work and
joins active sends before the final ratchet snapshot.

With five-second heartbeats the first periodic room announcement runs
after 57.5 seconds, then every minute. Setup and rekey announcements
remain immediate. On 21 December with local Veil 1a1097af, three-minute
runs recorded 16 timed-out submissions out of 374 on the embedded path
and 3 out of 331 on the system path. All nine chat observations and 18
one-minute media checks passed in each run.

Run `bash tool/nostr_stand.sh --ng --auto --three --webrtc --room-outage --quic-pair --return-relay`
with the test media library above. A and B have an established loopback
QUIC session. C uses the embedded mesh. Nostr goes offline after discovery.
The optional `relay` phase admits a pinned local Veil relay after C returns,
then cuts it. Each participant checks the direct routes, call continuity
and a new chat post on both transitions. Add `--soak` for 30 one-minute
windows with rotating writers before the outage. The final history check
includes every author and rejects duplicates.

On 26 December 2026 the short mixed run above with `--room-backlog`
and `XV_YGG_QUEUE_DIAGNOSTICS=strict` passed on one Mac with local Veil
3ac07cf7 and synthetic WebRTC media. All three profiles drained the
isolated posts before Veil returned. Recovery took up to 16.371 s
including isolation. B stayed muted when Veil disappeared and resumed
afterwards. All histories passed the duplicate check including the
post-call message. No TX drops were logged. C recorded two submissions
accepted after more than one second. This is an unpublished dependency.

On 22 December 2026 the full mixed run with Veil 0.12.14 passed on a
single Mac with synthetic media. All 180 one-minute direction checks
passed with zero reported audio interruptions and a maximum video gap
of 957 ms. Recovery took at most 15.669 s including isolation. Each of
three histories contained the same 32 posts exactly once. There were
17 `LIMIT tx_queue` warnings. These report dropped frames at increasing
thresholds, so the warning count is not a frame count.

For system Yggdrasil, use the same test media library and run
`python3 -B tool/yggdrasil_stand.py --triangle-video --webrtc --room-outage --room-backlog --return-relay`.
The original three paths use ygg0. After the isolated participant
returns and both posts drain, A starts a disposable fourth Veil node.
Each client admits only that pinned relay over a separate loopback gate.
The stand checks the exact active set and relay flags before and after
a new group post, cuts all relay paths and repeats with another author.
It checks both direct media peers in the same call and waits for pending
group updates to drain in each phase. This tests explicit registration.
It does not exercise discovery of a public relay.

On 26 December 2026 both short runs passed on one Mac with the local
Veil 0.12.15 candidate `d95a37e5`. For the mixed QUIC and embedded run,
add `--room-backlog` to the command above. Both runs used synthetic
WebRTC media and `XV_YGG_QUEUE_DIAGNOSTICS=strict`. The library was
built in a separate target with `MACOSX_DEPLOYMENT_TARGET=12.0` and
`CARGO_PROFILE_RELEASE_STRIP=none` using `cargo build --locked --release
-p veilclient-ffi --features node-embedded,allow-empty-seeds,packet-tunnel`.
The unmodified library passed the xVeil recovery ABI check. Cargo's
default release stripping produced an unloadable LINKEDIT on this host.

All six logs reported zero observed TX drops. All profiles drained the
isolated posts before relay admission and verified chat with the relay
present and gone. The longest recovery including isolation was 3.143 s
on system Yggdrasil and 20.880 s on mixed routes. The latter includes
12.654 s of isolation on that profile. Two submissions on C took more
than one second in the mixed run. These are individual runs with a local
dependency override. The xVeil pin remains unchanged.

In three-profile WebRTC runs B mutes its synthetic microphone. With
`--return-relay`, B mutes while the relay is active and stays muted across
its removal. Without this flag the entire check runs without a Veil relay.
All profiles must agree on B's audio-off/video-on state. The stand waits
for the native statistics timestamp to advance at least two seconds for
each of two samples. The first allows in-flight packets to drain. Between
samples B's transmitted audio packet and payload byte counts must stay
constant, as must the audio packet counts from B at A and C. As a control,
C → A, A → B and A → C must keep receiving audio packets.

After B unmutes, its transmit counters must advance. All profiles must
receive fresh audio samples and video frames from both peers in the same
call and media epoch. These counters cover the sampled interval only.
They cannot establish silence during the initial drain or verify physical
microphone capture, speaker output or sound levels.

Four runs on one Mac with Veil 0.12.14 passed on 26 December 2026.
For the two relay-free runs omit `--return-relay` and, on embedded,
`--quic-pair` from the commands above. B's audio counters and both
receivers' counts from B had zero delta in all four sampled windows.
The control column shows the smallest increase across the three other
streams checked. The last column is a lower bound for all phases combined.

| Route | B packets at both samples | B payload bytes at both samples | Minimum control packets added | Queue drop floor |
| --- | ---: | ---: | ---: | ---: |
| System, no relay | 449 | 65,064 | 24 | 11 |
| Embedded, no relay | 214 | 14,332 | 40 | 5 |
| System, relay removed | 216 | 18,595 | 10 | 12 |
| Embedded and QUIC, relay removed | 968 | 137,444 | 10 | 24 |

Earlier on 26 December 2026 both relay transition runs passed on one Mac with Veil 0.12.14.
The final media checks after the second post took at most 1,833 ms
(system) and 1,728 ms (embedded with QUIC). This excludes relay removal
and roster convergence. The respective queue drop floors were 13 and 24.
Neither run reported a shared realtime room receipt.

A separate regression in `test/group_call_test.dart` holds a live presence
send across exit and reentry into the same group or restricted voice room.
The new attempt must send immediately. Completing the old send must leave
duplicate suppression in effect until the new send completes.
The 2026-12-26 system rerun on Veil 0.12.14 passed the outage, backlog,
relay return and removal checks. The three process counters showed at
least 8, 2 and 8 transport drops despite matching chat histories.

On 2026-12-26 both system trials passed all 24 active-set checks,
six post-queue checks and the exact history check in each profile.
On Veil 0.12.14 the slowest participant reported 8.061 s including
isolation and the process totals showed at least ten queue drops.
With local Veil `3ac07cf7` the corresponding time was 12.190 s.
No queue warning appeared. Of 114 direct attempts, 107 were admitted,
one had no session and six timed out after 250 ms. All six alternate
first hops accepted the submission. The embedded run with a QUIC pair
and Veil 0.12.14 also passed, with at least 56 queue drops. The synthetic
WebRTC checks establish continuing audio and video, not lossless RTP.

Add `--room-backlog` to a WebRTC run with `--room-outage` on either
launcher. A and C post while separated. Both must persist new outgoing
group frames across the split. B must receive A's post and neither side
may see the other side's post yet. Before any relay returns, every member
must have the exact expected history, an empty group update queue and
working audio and video in the original call. The test checks the history
again after everyone leaves. The recovery log separates the interval
before the stand restores C's path (`isolatedMs`), time to mutual admission
(`readmitMs`) and time until all media checks finish (`mediaMs`). These
times include synchronization between the three processes.

On 2026-12-26, three system Yggdrasil nodes with synthetic WebRTC
sources recovered all six directions in 11.920 s including isolation
on Veil 0.12.14. Group queues drained without duplicate posts. With
`XV_YGG_QUEUE_DIAGNOSTICS=1` the transport reported at least 16 frame
drops across the three processes. A repeat after the muted-listener
change took 5.032 s with at least 14 drops. Mutual admission alone
varied from 0.419 to 5.406 s. A separate trial with unpublished
Veil `3ac07cf7` took 12.032 s. It logged no full-queue warnings, but
four direct admission attempts timed out. These counts do not measure
decoded media loss.

Run `flutter test --no-pub test/call_bitrate_adapter_test.dart
test/veil_group_call_media_test.dart` with `TMPDIR=/private/tmp/` on Mac.
The tests cover the outgoing encoder limit at each recovery step and
after a restart with five direct listeners. A new listener who receives
our audio but has a muted microphone must also start with a sparse
video trial before joining the live stream. The bitrate limit estimates
average frame size. Bursts and keyframes can still exceed it.

A late native admission can arrive while a different peer has kept the
session count positive. For pending group snapshots and chunks xVeil
reads the local peer list and advances the retry deadline for active
Yggdrasil destinations, including a contact's selected device. It keeps
a ten-second receipt grace since the previous send. A failed read leaves
ordinary retry deadlines intact. No connection is opened by the check.
Run `flutter test --no-pub test/outbox_peer_lanes_test.dart` for the
delayed admission, coalesced reads and chunk receipt cases.

On 2026-12-22 both three-process Mac runs with Veil 0.12.14 and
synthetic WebRTC media passed. With system Yggdrasil all six directions
recovered within 13.204 s including isolation. With embedded Yggdrasil
and the QUIC pair the corresponding interval was 26.494 s, including
14.056 s of isolation on that participant. Both posts arrived before the
relay phase. The mixed run also checked new posts when Veil returned
and after it left. The logs contained 12 and 15 `LIMIT tx_queue` warnings
respectively. The isolation intervals differed, so these timings do not
measure relative transport performance.

On 22 December one run with local Veil 1a1097af delivered A's post to B
on the third attempt after 33 seconds. For a single-frame group update,
activity from the destination can now bring the first two retry deadlines
forward to 3 and 6 seconds after the last attempt. The regular flush still
checks eligibility and acknowledgement. Subsequent attempts retain their
original backoff. Fragmented snapshots keep their previous deadlines.

The 22 December system run used `--triangle-video --webrtc --soak --room-outage`
on Veil 0.12.14 before this retry change. All 30 posts reached each profile
and all 180 media windows passed. In minute 23 WebRTC reported interruptions
of 168 and 164 ms on the two incoming audio streams at C. The longest
video gap was 1,023 ms. Recovery took up to 1,962 ms including isolation.
Sparse session warnings showed at least 64 dropped submissions. The Mac
also ran other tests during this run.

After the retry change the short backlog checks passed with system and
mixed routes on Veil 0.12.14. In three mixed runs with local Veil 1a1097af,
B observed A's post 215–313 ms after the split barrier. No session queue
warnings appeared, but 49 direct submissions timed out across these runs.
The timing test in `message_retry_route_up_test.dart` withholds receipts
to verify both early retries and the subsequent return to normal pacing.

On 2026-12-21 the receiver began waiting for a local channel and one
heartbeat (5 s) before requesting audio or video repair. Both sustained
runs on one Mac delivered all 36,000 frames and all nine chat observations
without audio repair requests. The system run matched 159 of 243 sealed
attempts and reported at least 64 queue drops across three processes.
The earlier signed Debug worker with updated Dart matched 170 of 283
and reported at least 96 drops. These single runs cannot establish
a difference in loss rates between transports.

For longer two-way calls, set `VEIL_FFI_DYLIB` and `HIDDEN_VOLUME_FFI_DYLIB`
as above and run either command.

```sh
bash tool/nostr_stand.sh --ng --auto --codecs --sustain
bash tool/nostr_stand.sh --call --codecs --sustain -r expanded
```

The embedded and system scenarios each send 60 seconds of video with
audio followed by a 30-second voice call in the opposite direction.
Each side sends 50 Opus frames and, during video, 25 small VP8 frames
per second. The test checks the direct route every ten seconds and
allows five seconds for outstanding frames. Read the last summary for
each call. Each of the 12,000 frames must decode at the correct peer
with a unique sequence number in its stream. Timing includes encoding,
transport, decoding and callback scheduling on the same host.

On 2026-12-21 the embedded debug worker delivered all 12,000 frames
both before and after disabling Nagle. Across streams, p95 went from
48–87 ms to 44–45 ms in this pair of runs. Veil still reported
`LIMIT tx_queue` during call transitions. The media counts do not
measure loss of control messages.

In a two-profile `--codecs` run on 2026-12-21, both session drop counters
reached at least 16 (capacity 4096). The first warning occurred between
ringing and admission of the return voice call. These are cumulative session
counters. The log does not identify which frames were lost.

On 2026-12-21 the arm64 Debug bundle passed the two-profile run and
two consecutive three-process runs. The shared room test also passed
on three isolated system nodes. One earlier run timed out at the test
Nostr proxy. The room now sends paced RTP until all participants confirm
receipt, since a channel can change during reconnection.

Run `bash tool/nostr_stand.sh --ng --auto --bundle /path/to/xveil.app --file`
to fetch a group attachment after both embedded profiles restart. Each
worker needs the other device's signed address. After publishing a request
for a return address, a contact route can keep its Nostr subscription open
for up to 30 seconds. Only an endpoint can enter the normal verifier through
this subscription. If the relay closes it, regular polling still applies.

The requester initially denies address exchange. After membership and the
file reference arrive, the proxy blocks regular mailbox reads. Grant consent
and start a single download. Require a live event after the stored batch,
both empty address caches to fill with the correct transports, and a direct
session within 12 seconds. Turn off Nostr, compare 1 MiB + 17 bytes, check
the request receipt and verify the active peers use the embedded listeners.
On 2026-12-21 two runs on one arm64 Mac connected in 1.83 and 1.62 seconds.
The signed Debug worker predates the TCP_NODELAY change. This test uses
the current Dart code and a local routing neighbour.

Run `bash tool/nostr_stand.sh --ng --auto --bundle /path/to/xveil.app --devices`
for linked devices. Two accepted profiles exchange a Nostr code with
endpoint sharing enabled during local QUIC setup. The stand creates a
signed device group, delegates the second key, installs the same identity
document on both profiles and restarts them. It supplies the document to
the verifier locally and selects the other device from the group roster.
The saved code names physical keys. After linking it carries only endpoint
offers. The receiver checks the shared identity, live membership, device
signature, destination and age, and keeps only the Yggdrasil address.
This requires prior consent and a saved mailbox checkpoint on both sides.

Use `--linked` in place of `--devices` to configure the route **after**
linking. The stand uses local QUIC for the initial device group, removes
the fixture contacts and checks that no direct session or cached mailbox
certificate is needed to configure the pair. Both profiles save the same
private `xvd1` code and restart again before exchanging addresses over WSS.
The second profile uses the app's Nostr provider and P2P controller with
the stand's group, messaging service and local preferences. The first
uses an explicit test consent switch. The proxy counts WebSocket upgrades.
A device-only poll must not open a connection while the neighbour is
unreachable or consent is absent. After the cloud checks, denying P2P
on the second profile must stop its worker and prevent another lookup.

To test document propagation on macOS, run
`bash tool/nostr_stand.sh --ng --auto --linked` with the native libraries
above. The initial identity document is provisioned locally. After Nostr
discovery the proxy goes offline. While the embedded link is down, one
profile delegates a third fixture key and queues the updated document.
The other queues a cloud edit. On recovery the second profile's device
sync bridge adopts the update and announces its stored version back.
The stand compares the exact announcement on each leg and checks native
authorization of all three keys under the same identity after the merge.
A delegation alone must leave group membership and recipients unchanged.
This fixture links both physical devices before provisioning the shared
identity, so the shared address can also appear as a fallback.

After file replication the first profile revokes the third key. The second
must record the revocation, reject that key, keep both linked keys valid
and announce its updated document back. The separate removal of the
second device still uses the stand's local verifier update. Once both
workers exit, the stand reopens the second volume offline and checks the
document containing the third key's revocation byte for byte. This passed
on 2026-12-22 in 54 s on one Mac with Veil 0.12.14 and embedded workers.

From **Personal cloud**, open **Cloud settings** and choose **Sync connection**.
This opens Devices without changing replication mode or sharing addresses.
Open a linked device’s menu and choose **Sync connection** for that device.
The shortcut also works before the device has reported a copy of any file.
The widget test in `test/devices_screen_test.dart` covers the path to this
menu at 360 × 740 in English, Spanish and Russian.
The on-demand check reads local session and policy state. It matches the
physical device key, so another online device under the same identity
cannot stand in for the selected one. Refresh after changing a permission.
The dialog shows direct connectivity, Veil relay availability and the
state of Nostr address exchange. A relay response alone cannot confirm
delivery of a note or file. The check neither publishes addresses nor
opens a connection to a relay.

When address exchange is allowed, the dialog reports a local preparation
failure, an explicit relay rejection or a missing confirmation for up to
one minute. A successful read alone cannot clear these warnings. Check
with `test/nostr_call_lookup_test.dart` (simulated relay) and
`test/chat_routes_test.dart` (English, Russian and Spanish). An accepted
publication clears the warning. Current policy restrictions take priority.

After an offline start, `--linked` checks for an automatic address query
within five seconds of the first publication once both mesh links are up.
The other device still denies P2P. After its local policy allows discovery,
it must learn the signed address within five seconds without a manual poll.
The first check previously saw zero queries. The timings exclude worker
startup and do not bound connection or sync time. Subsequent admission
checks still poll both sides. A notification from the embedded neighbour
only wakes device routes. It cannot grant membership or consent. Test
coalescing, disconnection and default policy loading with
`test/nostr_poll_test.dart` and `test/p2p_policy_follows_the_identity_test.dart`.

When a creator links devices before adopting the shared identity, it
records the new group, owner and creator IDs in the local profile setting
`devices.creatorRoute.v1`. On that same physical device, the identity
fallback would duplicate sends to the devices already in the roster.
The hint only suppresses that fallback. It grants no permissions and
does not determine who may sign for the owner. Older groups, missing
settings and other physical devices keep the previous fallback.
Both embedded device tests require exactly one remote address on the
creator after reopening the two-device profile.

At receipt checkpoints, `--ng --auto --linked`, `--ng --auto --devices`
and the system Yggdrasil `--cloud` test inspect the entire outbox on each
disposable profile. An empty queue for the sibling's physical ID alone
could hide a copy addressed to the shared identity. During the Nostr-only
stage of `--cloud`, both queues must stay empty and the relay event count
must stay unchanged for two seconds before the direct path returns.

On 2026-12-27 the local Veil 0.12.15 candidate `d95a37e5` failed the
`--linked` initial receipt check three times on macOS. The note arrived,
but two device-addressed endpoint offers and one identity-addressed offer
remained queued in the instrumented runs. `Device cloud pending` reports
only counts by side, recipient category and frame kind. Acknowledgements
for endpoint offers from our shared identity now use ordinary reliable
delivery from the first attempt. They retain the same device selection,
pacing and consent checks. Other contacts still use bounded receipts.
Two repeats with the original 35 s per-stage limit passed in 72 s and
71 s overall. All queues emptied and neither run logged `LIMIT tx_queue`.

The outbox reads the device group's signing key once per pass when it
needs to check a group snapshot addressed to self or a content request.
If that read fails or exceeds two seconds, affected frames wait for
another pass. Other recipients can still receive unrelated frames.
The two `unavailable authority check` cases in `durable_redrive_test.dart`
inject an error and a stalled read. Only a fresh read after recovery may
retire obsolete copies. A pending read is never duplicated.

On 2026-12-26 both embedded cases passed. In one system run without
Veil relays, revision 3 arrived through local Nostr at 41.07 s. At
43.93 s the body was still absent. The direct session returned at
44.14 s, the body arrived at 44.95 s and both queues were empty.
The revoked device was excluded at 45.71 s. Times are from test start.

In one pair of `--linked` runs on 2026-12-26, the shared identity accounted
for 49 live send attempts before the fix and 26 afterwards. Slow IPC sends
to it fell from 16 to 9. These counts include both profiles and retries.
Each run still reported a queue drop. The warning cannot identify which
frame was dropped. The linked device can still use the identity while
it lacks an authenticated physical owner address.

After the wake-up fix on 2026-12-26, the repeat runs took 54 s
(`--linked`), 44 s (`--devices`) and 46 s (system `--cloud`). Only
`--linked` logged a queue warning. All three excluded the revoked device.

On 2026-12-26 the embedded `--linked` run on one Mac passed in 54 s,
including queued edits, automatic file replication and revocation. Veil
logged one `LIMIT tx_queue` warning. The separate system `--cloud` test
passed in 45 s without this warning. Only metadata arrived through Nostr
after restart. The body arrived and queues emptied after ygg0 reconnected.

On 2026-12-21 both `--devices` (44 s) and `--linked` (46 s) checked
the snapshot with two profiles on one Mac using the earlier signed Debug
worker. They covered an unavailable neighbour, denied permission, direct
Yggdrasil, a mesh outage, recovery and key revocation. Flutter tests
separately cover refresh, profile retirement and an unrelated active peer.

In Devices, open the other device’s menu and choose Device addresses via
Nostr. Create a code on one device, transfer it privately by QR or paste,
enter at least one common WSS relay and approve the exchange on both.
The code protects address offers, including any IPs and ports in them.
A relay can observe connection IPs, event timing and sizes. The code alone
cannot authorize a device. The recipient checks the current signed device
document and group membership before using the Yggdrasil address. To rotate
the code, replace it on both devices. Removing the setting stops this route.
Revoke a lost device separately.

With Nostr disabled and no Veil relay, the stand transfers a note, queues
a 512 KiB plus 17 byte edit in the opposite direction during a mesh outage,
and checks the recovered text and receipts. Selecting a 1 MiB plus 17 byte
file for replication must download it automatically and preserve every byte.
Revoking the second key and removing it from the group must disconnect it,
keep the local worker running and prevent reuse of its saved address.
On 2026-12-21 this passed on one arm64 Mac with two profile workers, current
Dart sources and native components from a signed Debug bundle. Pairing UI,
live identity publication and separate physical devices are outside this run.

The same runner supports `bash tool/nostr_stand.sh --ng --p2p -r expanded`.
Use `--call`, `--room` or `--file` instead of `--p2p` to test lookup before the first
scheduled poll, or `--yggdrasil` for offline chat and relay recovery. In
the 2026-12-21 run the incoming video call rang in 814 ms and the two-person
room in 826 ms. Both used synthetic RTP. The P2P case checked the group
attachment after Nostr shutdown, reverse download, video and voice.

For interoperability on macOS, use the existing Docker image
`xveil-ygg-stand:local` and the following commands.

```sh
python3 -B tool/yggdrasil_ng_stand.py --mixed
bash tool/nostr_stand.sh --ng --p2p --mixed --codecs -r expanded
bash tool/nostr_stand.sh --ng --room --mixed --codecs -r expanded
python3 -B tool/yggdrasil_stand.py --triangle-video --codecs -r expanded
```

With `--mixed`, system Yggdrasil 0.5.15 in an isolated container dials
Yggdrasil-ng 0.3.3 over the mesh. The peering link uses a separate local
socket. The runner checks the Go node's public key and ygg0 byte counters.
Test cloud sync after restart, then Nostr negotiation, attachments in both
directions, a video call, a return voice call and a two-person room. The
last command uses three system nodes and three separate Flutter processes.

On 2026-12-26 the three mixed tests passed with 0.3.3 and Veil 0.12.14.
The room resumed Opus and VP8 after permission was restored. With two
embedded nodes, linked devices restored cloud sync automatically. During
handover Nostr drained offline queues by 28 s. At 55 s both histories
were verified offline with empty queues.

On macOS `--codecs` requires clang and pkg-config packages `opus` and `vpx`.
For each active direction the test sends ten 20 ms Opus frames and, for
video, five independent 64×48 VP8 keyframes. The receiving callback decodes
the authenticated RTP payload and checks the sender's tone and luma pattern
before returning. Repeat after restoring permission. In the triangle verify
six directions, four while A–B is disabled, then six again. This tests short
encoded bursts on one Mac. Device capture, playback, sustained quality and
the app's WebRTC pipeline require separate testing.

Run `bash tool/nostr_stand.sh --cloud -r expanded` for the additional
metadata case, or use `--ng --cloud` for the embedded pair. Both variants
use a disposable Docker Nostr relay. While connected, enable group
exchange on both contacts and leave endpoint sharing off. After an offline
edit restart both profiles. With no direct connection, wait for the
encrypted revision and both queues to drain without a manual poll.
Verify a single head and no local copy of its body. Disable Nostr before
restoring the known direct route and checking the full text and revocation.
On 2026-12-21 with Docker ygg0, the revision appeared at 39.8 s, queues
drained at 129.1 s and text was verified at 130.3 s from test start.
With Yggdrasil-ng these checkpoints took 39.1, 128.4 and 129.6 s.
On 2026-12-22 a repeat with Docker ygg0 reached the same checkpoints at
41.6, 130.9 and 131.9 s. The revision was visible for about 89 s before
both queues drained. The test explicitly rejoins the known address after
disabling Nostr. It does not measure automatic route recovery.

The trace showed three consecutive 30 s polling intervals for the
reciprocal snapshots and receipts. After a relay accepts a new snapshot
or chunk, xVeil can now subscribe to replies for up to 30 s, once per
minute per route. Up to 16 groups with accepted publications can share
that window on a route. Each configured relay gets at most one extra
active WebSocket for these replies. If it disconnects, a new accepted
snapshot or chunk may reopen the lost subscription once within the same
window. A third and final connection requires the same relay to have
explicitly rejected and then accepted the same previously unpublished
frame ID during that window. The route retains up to 16 refused relay
and frame ID pairs in memory. Closing the window or pausing the route
clears them. Other live subscriptions stay open. Each connection exposes its
timing and the existing incoming mailbox label to that relay. The group ID stays inside the sealed message.
If no relay accepts a new single-frame snapshot and at least one explicitly
refuses it during an open group window, the next periodic outbox pass can
retry that row once three seconds have elapsed since the first attempt.
The contact route must still be current when the refusal arrives. The
normal outbox checks run again. Chunks and subsequent retries keep their
schedule. A rejected write does not start a subscription. Retries do not extend
the deadline. The route checks consent before subscribing and delivering.
Other groups and ordinary chat still use the scheduled poll. Test with
`flutter test --no-pub test/nostr_call_lookup_test.dart`.

On 2026-12-22 after this change, the revision, empty queues and body
checks took 40.56, 41.39 and 42.40 s with system Yggdrasil, and 40.01,
40.83 and 42.02 s with embedded Yggdrasil. Both checks passed revocation.
These are local timings. The first update still waited for a regular poll.

An empty queue can precede a reciprocal update. The stand now requires
two seconds of empty outboxes and an unchanged accepted event count
before enabling Yggdrasil. In the repeat with this check, metadata,
settled receipts and content arrived at 40.455, 43.291 and 44.328 s on
system Yggdrasil and 39.709, 42.802 and 43.994 s on embedded Yggdrasil.

One earlier helper stalled during a concurrent rebuild on the external
volume. The runner now stages a separate executable per run. The cause
of that stall has not been confirmed.

Run `python3 -B tool/yggdrasil_stand.py --plain-name 'device history survives both' -r expanded`
to check history over two isolated system Yggdrasil nodes on one Mac.
Two accepted contacts link using a signed device snapshot. Each profile
uses its own encrypted store and a separate empty preferences instance on
every opening. The stand dials a known endpoint and signals admission.
No Veil or Nostr relay participates. An initial trial without accepted
contacts did not receive the snapshot within 60 s. This test assumes prior
consent and does not cover the pairing UI.

After the first two messages, contact, call and language arrive, cut the
only link. Seed an unread message on one device and hide reactions on
the other. Restart both offline and compare the queued device frames
byte for byte. Reconnect and request history. Mark the new message read,
rename the contact and append a call on the replica. Repeat the request,
verify the source processed a fresh timestamp and wait for two seconds
of empty outboxes. Reopen both profiles offline. Expect three unique
messages, the same read position and timestamp, no unread messages, two
calls, the renamed pinned contact and both settings on each profile.
On 2026-12-26 the last offline check passed at 17.637 s on pinned Veil
0.12.14 and 17.671 s on the local 0.12.15 candidate `d95a37e5`.

Run `python3 tool/yggdrasil_stand.py -r expanded --plain-name 'personal cloud'`
to check linked devices without Veil relays. Two native nodes in one Flutter
process use separate hidden volumes. They start as accepted contacts with
contact P2P streams denied. The stand dials a known endpoint, links a device
using a fresh hybrid group signer and explicitly adopts the signed snapshot.
It exercises the device journal and content transport. It skips the pairing
UI, automatic endpoint discovery and provisioning of a full identity document.

Open a note on the second device, edit it and read the edit on the first.
Stop the second node, save a 512 KiB + 17 byte revision on the first, check
the durable queue, then stop the first node too. Reopen both stores. Confirm
the old revision on the recipient before dialing again. Invoke the same
direct-session and sibling sync hooks as the endpoint service. Check the
complete text, one note head, empty queues and no chat entries. Remove the
sibling and edit again. Give it the new content ID out of band and verify
that the holder denies its signed request.

On 2026-12-21 with Veil v0.12.14 and hidden-volume v2.8.0 the first two
small notes took 0.38 s and 0.42 s from index observation to verified
read. The older fixed wait took about 4.3 s each. After reconnection the
third revision was readable in 1.34 s. Queues drained at 20.41 s from
startup and the revoked request was denied at 20.99 s. These measurements
include polling on one Mac. Synchronization between physical devices
requires a separate check.

Run `python3 tool/yggdrasil_stand.py -r expanded --plain-name 'concurrent cloud'`
to edit the same note on both sides of a network partition. Start with a
shared second revision. Cut the TCP adapter, confirm loss of both sessions,
and save different third revisions without exchanging them. Restart both
nodes with queued changes. Reconnect through ygg0 and read both complete
texts on each device. Merge explicitly on the second device with both
content IDs as parents. Request another sync and check that both stores
have one revision and no private chat entries. A device can still publish
a replica claim after downloading the body. Wait until both devices see
two copies and both outboxes stay empty for two seconds. Reopen each node
alone. Check its entire outbox before starting cloud sync and again after
reading the merged body. Both replica claims must survive the restart.

On 2026-12-21 both versions were readable on both devices 2.14 s after
reconnection. The merged fourth revision survived both offline reopens.
This tests the cloud service and device journal. The editor flow is
covered separately by `test/cloud_storage_screen_test.dart`.

Run `python3 tool/yggdrasil_stand.py -r expanded --plain-name 'interrupted cloud'`
to interrupt two transfers of a 6 MiB + 17 byte file. The TCP adapter cuts
the route after at least 2 MiB of progress. Both nodes must lose the direct
session. Check that the first piece is readable and the whole file is
still incomplete. The first case keeps the on-demand download open.
The second enables **Selected** replication, stops the receiving node,
reopens its original storage and checks the partial bytes before reconnecting.
The stand redials the known endpoint and signals session recovery. No second
download request is issued by the test. Verify all pieces, a single cloud
entry, no private chat entries and fewer bytes on the restored link than
the full file size, even including protocol overhead.

On 2026-12-21 the restarted receiver retained eight of 25 pieces. The
sender served bytes starting at offset 2,097,152. Before the fix a late
holder manifest left the client waiting on a stalled header probe past the
25 s test deadline. The fixed client completed the automatic download
about 7 s after the direct session returned, including the retry of the
pending signed request when that session came up.

The three first-contact cases start two empty profiles with no relay or preaccepted
contact. One peer imports a single Yggdrasil invitation from the other.
Check the pending request, explicit acceptance, greeting, reply and both
receipts. Both histories must contain the same two IDs exactly once.
The online case also creates a group, adds the other contact and exchanges
two posts using native group signatures and epoch keys. Check both group
histories for exactly one copy of each post. Start a group voice call and
join on the second client. The stand uses real room signaling and native
pairwise channels with a test audio engine. Verify authenticated RTP in
both directions. Withdraw permission via both test callbacks, wait for
both channels to close, then restore permission and check fresh packets
in the same room. The fixture accepts direct channels only. Check remote
departure before leaving on the first client. Next, invite the contact to
a private community. Verify no membership before explicit acceptance, two
posts in a new text channel and entry to a separate public community via an
out-of-band link. On 2026-12-21 the two isolated ygg0 peers completed the
public join in 20.25 s from startup with Veil v0.12.14. This covers two
online members. The partition and directory tests below cover recovery
and public search separately.
To isolate these cases, append `--plain-name 'first contact'` to the Python
command. The adapters substitute only the TCP destination. The stand uses
the invitation builder and native join, without a camera or clipboard.

Run `python3 tool/yggdrasil_stand.py --plain-name 'partitioned group' -r expanded`
with the two isolated ygg0 peers and no Veil relay. The stand cuts the
only connection after each peer has posted in a group and a private
community channel. Both write in both conversations while disconnected.
It sets the stored silence timestamps to model a five-hour outage, then
restarts both nodes and reopens the encrypted profiles. Before redial,
each history must contain the two initial posts and only its own new post.
The stand dials the saved invitation and signals direct session admission
to both messaging services. Expect the same four author/sequence references
and bodies per conversation, no duplicates and empty queues.

Next, publish a fifth channel post and cut the only direct path after
the receiver commits it but before either receipt can leave. Restart
both nodes offline. Compare every queued channel snapshot for that peer
by frame ID and exact wire bytes. Require the committed snapshot to match
a queued frame and its embedded ID. Check the stored post reference,
reconnect through ygg0 and observe the same serialized update again.
After another offline restart both clients must still have four group
messages, five channel posts and empty queues.

While still offline, the owner removes the other member from both groups
and writes again. Restart both nodes before reconnecting. Check both
removal decisions, empty queues and one more offline restart. Only the
owner should see the new posts. The former member cannot post. This tests
stored membership and visible history on two desktop clients. It does
not simulate automatic endpoint discovery or a physical five-hour wait.

Run `bash tool/nostr_stand.sh --group-handover -r expanded` with the same
two system Yggdrasil nodes and a disposable loopback Nostr relay. Enable
group mail on both contacts before the partition. After the simulated
five-hour silence and both restarts, require rejected writes for both
mailbox labels and pending group and channel frames on both profiles.
Enable only Nostr. Drop its first incoming write without a response and
wait for the client to disconnect. Allow up to 100 s per recovery stage
to include the retry backoff. Without flushing manually, require events for
both labels, identical histories and empty queues while the direct path
remains closed. Redial the saved Yggdrasil invitation with Nostr still
online. Two new posts must arrive without another accepted Nostr write.
Disable Nostr and replay a committed channel post over Yggdrasil after
losing its receipt. Repeat with a different post, but keep the direct
path closed after both profiles restart. Require the exact committed
update to arrive through Nostr and the receipt to drain the queue.
Verify a single copy by reference after another offline restart. Remove
the recipient from both conversations offline, restart again, then
restore only Nostr. Require new events on both mailbox labels for each
recovery and no live peers. After restarting offline, check that the
removed member cannot post or see the owner's later posts.

Run `bash tool/nostr_stand.sh --group-handover --long-outage -r expanded`
to insert a second path failure after the first direct recovery. Both
profiles and both system Yggdrasil interfaces stay running. The TCP gate
refuses retries. Immediately after disconnect and again at least 85 s
later each profile writes to both conversations. Require fresh deposits
on both Nostr labels, exact histories and empty queues each time.
Reopen only the gate. Require new traffic through it and admission on
both clients without a manual join or session notification. The next
group and channel posts must settle without another Nostr deposit.
The normal replay, offline restart and removal checks still run.

On 2026-12-27 with Veil 0.12.14 on macOS, the two Nostr batches settled
in 1.7 s and 1.9 s. Direct admission returned 33.1 s after reopening the
gate. Later, after a lost direct receipt, Nostr replayed the committed
post once and the remaining queues drained 84.9 s after that replay.
Both removals survived the final restart. This 333 s run used two
isolated system interfaces and a local Nostr relay. The timings include
polling and retry delays and are observations from this run only.

A retained community update replayed before the removal notice can
generate another holder receipt. Before the fix three such receipts
remained queued on the former member after the owner had drained both
removal notices. A known contact with a previous admission in the accepted
control log can now receive a transport ACK for this stale receipt. No
history is served and the sender gets no holder credit. Ordinary sync
requests, malformed tokens and stranger requests remain denied.

The stand logs pending frame types, accepted writes per label and unanswered
upstream reads and writes. After eight seconds without a response it
closes the exchange without synthesizing success or an empty mailbox.
The deliberate dropped write has a separate counter.

For accepted contacts with group mail enabled, the periodic outbox can
offer a queued group entry or chunk to Nostr while a live probe is deferred.
It uses a separate retry timer per frame and leaves the persisted probe
time unchanged. A direct session returning before a receipt opens a 10 s
window for one live attempt per pending mail-only frame within normal
queue limits. Relay acceptance alone never retires the frame.

On 26 December 2026 the expanded test passed with system Yggdrasil and
a local Nostr relay on pinned Veil 0.12.14 and local candidate d95a37e5.
Both queues drained 33.2 s and 33.0 s after queuing the removals,
respectively. Offline verification finished at 100.2 s and 99.4 s.
One upstream read timed out on 0.12.14 and the client recovered.

In the earlier, shorter Veil 0.12.14 test the injected loss run drained both queues 27.8 s after
enabling Nostr. Direct delivery, replay without duplication and persisted
removals passed in the same run (55.6 s total). An earlier run had an
unplanned upstream timeout and missed the 60 s convergence deadline.
The injected loss check covers client recovery from a missing response.
It does not establish a latency bound for a public relay.

Run `python3 tool/yggdrasil_stand.py --plain-name 'group recovery through a returning' -r expanded`
to repeat the partition with the direct route still closed after restart.
Each client registers one pinned test relay on loopback. Reject the first
dials and then open both paths. Native retries must connect both clients
to that relay alone and drain both conversations without a manual flush.
Cut the recipient's link after it commits another channel post but before
it acknowledges the frame. Stop the relay and reopen both profiles. Check
the pending channel frame IDs, bytes and the recipient's stored post. Reconnect
over ygg0 using the saved invitation. The receiver must process the same
serialized update again, retain one copy and drain the sender's queue.
Reopen offline to verify both histories and repeat the removal checks.

On 2026-12-26 both system Yggdrasil scenarios passed with Veil 0.12.14.
The recorded interval from direct admission to matching histories and
empty queues after replay was 2.232 s after direct loss and 2.435 s after
relay loss. Both runs preserved the queued bytes across profile reopen,
kept a single channel post and enforced removal after restart. The stand
restarts native nodes in one test process. It does not simulate power loss.

Run `python3 -B tool/yggdrasil_stand.py --plain-name 'group recovery through a volunteer' -r expanded`
to lose two successive channel receipts. After both profiles reopen,
reject both dials to the regular relay. Only the temporary relay may
carry the queued group and channel updates. Stop it after the recipient
commits another channel post, before its ACK. Keep both clients running
with every path closed for 75 seconds. Sample the pending channel IDs
and bytes and the absence of live peers once per second. Require both
clients to retry the regular relay during the outage. Open only those
two gates and check automatic reconnection, matching histories and
empty queues without another invitation or a manual flush. Lose the
next receipt on the regular relay and repeat the offline restart,
ygg0 replay and removal checks above. Both relays use different pinned
test identities on loopback. The outage is real elapsed time, while
the earlier five-hour silence is simulated in the retry records.

On 2026-12-26 both runs passed. With Veil 0.12.14 the two regular
sessions opened 26.7 s apart. The stand saw both connected 62.5 s after
opening the gates and empty queues another 53.6 s later. With the local
candidate d95a37e5 the corresponding intervals were 5.3 s, 49.1 s
and 3.7 s. Both runs preserved a single copy after the second lost ACK
and enforced removal after restart. These single runs include independent
retry timers and do not establish a performance difference between builds.
The sender can regain a relay session while the recipient is still offline.

After a zero-to-positive session transition, a pending single-frame
group update retried within 20 s gets one shorter interval if already
past its second attempt. The next retry becomes due 30–40 s after that
send, with the usual per-frame jitter. The attempt counter keeps growing.
The normal flush still checks the queue, policy, expiry and lane limits.
This is a scheduling interval, not a delivery deadline. Run
`TMPDIR=/private/tmp/ flutter test --no-pub test/outbox_peer_lanes_test.dart --plain-name 'a late relay recipient'`
to check a 27 s gap with a controlled clock, including ACK retirement,
unchanged chunk pacing and a frame with a misleading group ID prefix.

In the updated 75 s outage test, both versions retried the same unconfirmed
frame after the first endpoint reconnected. On 0.12.14 the two sessions
opened 18.9 s apart, the follow-up ran after 35.1 s and both queues were
empty 16.2 s after both clients were online. On d95a37e5 the corresponding
intervals were 14.9 s, 34.2 s and 19.4 s. Both runs passed the subsequent
direct replay and offline removal checks. The follow-up cannot guarantee
delivery if the other endpoint remains disconnected beyond that attempt.

Run `python3 -B tool/yggdrasil_stand.py --plain-name 'group attachment switches to relays' -r expanded`
to withdraw direct file consent on the sender and receiver in separate runs.
Start an 8 MiB + 17 byte group attachment over ygg0 with both relays offline.
At 2 MiB disable one side's direct permission while keeping both sessions admitted.
The sender checks the current route policy before writing each block,
including after a receiver credit wait. The receiver checks before sending
the file ID or any credit ACK and after at most 64 KiB of reads even on
legacy streams without ACKs. On local denial, error or policy timeout it
stops using that stream and can try the anonymous route. Data already
handed to the transport can still arrive. The group grant remains valid.

After verified progress, if the immediate direct reopen closes before
its manifest prefix, the receiver can try an anonymous stream at the
verified offset. The source independently checks file access there.
An initial refusal without progress does not trigger this retry. Run
`flutter test --no-pub test/content_stream_transfer_test.dart` for direct
policy errors, credit waits, compact offers, cancellation during a policy
check and withdrawal of the file grant itself.

On 2026-12-26 both cases with system Yggdrasil and Veil 0.12.14 resumed at byte 2,097,152
through two returning relays. Each source read exactly 6,291,473 more
bytes without overlap. Both clients retained the direct session, emptied
their outboxes and kept one group attachment and no private copy.
The test toggles one policy callback per run, without changing OS networks.

Run `python3 tool/yggdrasil_stand.py --plain-name 'group attachment resumes through' -r expanded`
for four recovery cases. The first two use a single regular or volunteer relay. Two accepted
contacts start one 4 MiB + 17 byte group download over ygg0 with the relay
unreachable. Cut the direct path at 2 MiB, verify the prefix and restore
only the local relay. Check the verified source, empty queues, one group
attachment, no private copy and identical bytes. Inspect source offsets
after recovery separately from TCP traffic, which includes relay overhead.
The relay identity is provided by the stand. This does not test discovery
or switching physical networks.

A single group holder may join the relay after the receiver. For an
eligible tail after a verified prefix, the receiver requests the final
piece after two seconds of stream setup and can retry after three and
six more seconds. The limit of three requests applies across stream
retries at that offset. Each request checks the group source and accepted
contact again. A verified reply permits datagram recovery.

On 2026-12-21 the regular and volunteer runs took 84 and 85 seconds.
In both cases the sender read 2,097,186 bytes starting at offset 2,097,152
(including the 17-byte probe). The TCP path to each relay carried about
4.68 MB. Only the test clients and relay ran on the Mac. The two Yggdrasil
interfaces ran in isolated containers.

The other two cases use two connected regular relays and an attachment of
8 MiB plus 17 bytes. Both clients must first fail to reach both relays.
After 2 MiB the direct path closes. The remaining 6 MiB + 17 bytes exceed
the datagram recovery limit and need a stream. In the round trip, cut both
relay paths after 4 MiB of total progress, verify the prefix and restore
only ygg0. The clients must redial without a new invitation or download
request. The final source reads must cover the remaining bytes in order
without overlap. Bytes already in flight can move the resume offset past
the cut threshold. To run just these cases use
`--plain-name 'group attachment resumes through two'`.

Run `python3 tool/yggdrasil_stand.py --directory -r expanded` for public
search on three isolated desktop nodes using the Veil DHT over ygg0
without Veil relays. A publishes only the listed community. B gets its
exact ID through a test file, resolves it and subscribes. C searches by
name and sees no result with one holder. After B republishes, C searches
in lowercase, verifies both holder IDs and joins from the result.
Check membership on A and C and an empty pending queue on C.
Two runs passed on 2026-12-21. This scenario does not use a Nostr index.

Run `python3 tool/yggdrasil_stand.py --attachment -r expanded` on three
isolated ygg0 peers without Veil relays. A shares a 6 MiB + 17 byte file
from a streaming reader. B downloads and verifies it. B delays processing
C's signed request until C starts downloading from A. At 2 MiB of progress
the stand severs C–A, checks a saved piece and severs A–B. C must finish
with a single download action, report verified pieces from both sources
and match the original bytes. B must send less than the whole file to C
including transport overhead. The test allows direct streams between
preaccepted contacts. It does not exercise a physical network change.

Use `--attachment-restart` instead of `--attachment` to also disconnect B
and restart C's node and services with the same encrypted profile. C must
retain a partial file and exactly one message. After B reconnects, C
requests the file again with A still offline. Check the final bytes and
the B–C traffic counter as above. This tests an explicit retry after a
restart, without an automatic download on startup.

Run `python3 tool/yggdrasil_stand.py --attachment-revoke -r expanded`
to grant C access at B while disconnected, then remove C at A. B must
drop the existing grant and reject both the old and fresh requests.
C restarts with stale membership and remains an accepted contact. During
the 12-second retry window it must receive no verified source and no
complete file. The test cancels outstanding retries and requires less
than 256 KiB of traffic from B to C, including protocol overhead.

On 26 December 2026 both checks passed with pinned Veil 0.12.14 on three
isolated system Yggdrasil nodes. After the cut at 2,097,152 bytes and C's
restart, the explicit retry recovered all 6,291,473 original bytes with
one message. B forwarded 4,705,474 bytes including overhead. In the
separate revocation run, B rejected the new request. C obtained no verified
source or complete file. B forwarded 43,362 bytes including control traffic.

Run `python3 -B tool/yggdrasil_stand.py --attachment-legacy-restart -r expanded`
and repeat with `--attachment-legacy-revoke`. B's test writer omits the
group scope setting. B closes its encrypted profile and reopens it with
the production reader before C starts downloading. The stand checks the
file bytes, the original message, the accepted contact and absence of both
group and contact replica settings. With membership intact C must finish
from B after restarting. After removal B must refuse C under the same
conditions. These tests reproduce the missing setting on current storage.
They do not load a historical app binary.

An older copy without an access record needs a fresh grant or a separate
private offer. An old bare offer without a message may need resending.
A verified private download from one source can still seed other accepted
contacts from encrypted storage until the same content is marked as group
content. A saved plaintext file can be returned to its original sender.
A partial transfer alone cannot establish either permission.

Run `python3 tool/yggdrasil_stand.py --triangle -r expanded` for the
three-way group call. Each Flutter process owns a separate node and
profile because the native receive callback registry indexes senders
per process. Three TCP adapters connect A–B, B–C and C–A through three
isolated ygg0 interfaces. The runners exchange public invitations, group
ID, control log length and synchronization markers in a temporary directory.
The contacts are preaccepted. Signaling and media travel over the network.

Run `python3 tool/yggdrasil_stand.py --triangle-video -r expanded` to
negotiate a video room and check both audio and video packets on the same
links. Each sender and phase uses distinct lengths for both packet types.

Check all six directions using a different RTP packet length per sender
and phase. Withdraw direct media permission at both ends of A–B using the
test policy callbacks. Confirm that A–B closes while the four channels
involving C retain their handles and deliver fresh packets. Restore A–B
in the same call, verify all six directions again, then leave in order
C, B, A. On 2026-12-21 with Veil v0.12.14 and hidden-volume v2.8.0,
A received both initial packets at 7.93 s, the packet from C during
revocation at 12.84 s and both restored packets at 17.83 s. This test
uses synthetic RTP on one Mac. Microphones, codecs, playback and physical
device connectivity require separate checks.

In the `offline restart=true` case, the recipient stops before the
sender queues the greeting. Both nodes restart and reopen their original
encrypted profiles. Change the recipient's default port by 64 at restart,
as on a profile switch. Check that the Yggdrasil listener recovers the
original TCP port from the encrypted profile while using the current
interface. The harness keeps the Yggdrasil IP unchanged. If the saved port
is busy, the listener tries the new default. A changed address or port can
require a new invitation. The ordinary authenticated route cache must be
empty. Only the invitation bound to this pending request may supply the
destination. No manual
reconciliation or second import should be necessary. The test substitutes
the P2P policy callbacks and does not simulate a crash mid-write.

Run the third case with `--plain-name 'long silence=true'`. The test writes
five hours of silence and a probe one minute ago into the sender's profile.
It simulates elapsed time. The ordinary probe would wait another 29 minutes.
Before the fix, the session timed out at 30 seconds. On the two-node stand
the session opened in 5.2 seconds and both receipts arrived by 8.2 seconds.

Within one process, each pending request gets one additional check between
ordinary probes. At most two checks start per pass. Each has five seconds
to confirm a native session with the invited peer. This uses only the
unexpired invitation, respects both P2P permissions and does not trigger
general discovery or change the normal probe schedule.

In Privacy settings, enable system Yggdrasil. With no listener, check
that xVeil asks you to check the system node and reopen the profile.
Once the listener is available, the status describes address sharing.
It does not probe the network. Deny P2P while the screen is open and
check that the status changes immediately. Reopen the profile to close
the existing port. Run `flutter test test/yggdrasil_settings_test.dart`
to check these transitions with a simulated system listener.

While the settings page is open, remove the bound system address and
leave another Yggdrasil address on the host. Within the next five-second
refresh, the original address should show as unavailable. Restore it and
check that the status recovers. The check enumerates local interfaces
without probing a peer. To use a different address, reopen the profile.
Simulated interface tests also check that the unavailable address is
omitted from a signed offer, LAN remains usable and linked devices stop
Nostr discovery until the original address returns.

On 22 December 2026 the separate `--p2p` run with two system nodes
passed in 39 s. After Nostr shutdown the group attachment, both direct
file transfers and synthetic video and voice calls succeeded. The two
`ygg0` interfaces transmitted 1,368,616 and 2,322,501 bytes respectively.
Their addresses stayed fixed throughout this run.

For a manual check use two trusted test profiles with system Yggdrasil
enabled, restart xVeil and check that P2P allows the other peer. For
strangers this requires the global **Allow everyone** setting, which also
permits direct connections with other peers. Only use this in a controlled
test. In **Add a contact → Share**, enable **Include my Yggdrasil address**
and share privately. The switch is off by default and requires the live
node ID to match the contact identity. On the other device scan or paste,
confirm the direct connection and send a greeting. Accept and reply.
Anyone holding the link can see the address. Verify the source separately.

Send the greeting within 15 minutes of the most recent import. Once queued,
the encrypted profile can supply the address to that request for up to
seven days from import while Yggdrasil and direct messaging are permitted.
Acceptance, cancellation, blocking or a different request ID makes that
record ineligible. This does not guarantee erasure of the stored bytes.
A new request and its staged address share one encrypted transaction.
The address stays local. Refreshing an already pending route is a separate
operation. The local greeting is written before outbox admission.

Run `TMPDIR=/private/tmp/ python3 tool/yggdrasil_request_crash.py -r expanded`
with the native storage library above. For each boundary the runner creates
a temporary volume, intentionally exits the writer without closing the volume
and reopens it in another process. Before commit, expect only the local text.
Reimport the invitation and retry to restore the original greeting ID. After
commit, expect one queued request and its matching address. This checks both
sides of a native commit, without interrupting disk I/O inside the library.
For lost commit replies and failed readback run
`TMPDIR=/private/tmp/ flutter test --no-pub test/contact_initial_request_race_test.dart`.

Compare the `direct session` and `incoming request` timestamps in the
offline run. On one Mac the interval dropped from 11.8 s to 2.9 s. The
first retry has one second of grace and runs on the normal queue cadence.
Later reconnects retain exponential pacing. The measurement includes
polling time and is not a delivery deadline.

The fourth case starts with two accepted contacts and one regular Veil
relay. Both clients announce their Yggdrasil listeners over Veil. Check
that each encrypted profile learns the other peer's ID and TCP address.
The harness supplies the contact list and P2P permissions and disables
direct dialing during preparation. It never writes the routes itself.

1. Deliver a text through the relay and wait for its receipt. Stop the
   relay and recipient. Queue a second text. Simulate five hours without
   contact and a failed probe one minute ago using the stored timestamps.
2. Restart both nodes with no meeting points and only the original relay
   registered at startup. Both TCP paths to it reject connections.
   Reopen both original profiles. Verify the sender sees five hours of silence, automatically
   dials the learned route and delivers the queued ID. Check the reply,
   both receipts and one notification per message over Yggdrasil.
   Each client must see only the other client as an active peer.
3. Stop the recipient again. The live sender queues a fourth text. Restart
   the recipient with a new port. Verify failed dials from both clients.
   Restart the relay with its original identity and port, then reopen both
   loopback paths. Require automatic retries over both paths. Wait for delivery before
   requesting reconciliation. Check that the relay is the only active peer
   and that the recipient gets one notification. Reopen both histories
   and verify four unique IDs with matching bodies, outgoing receipts and accepted
   contacts. Dials to the old listener can fail during the switch.

Use `--plain-name 'offline chat'` to isolate this case. Host interface
detection, VPN coexistence and physical device scans need separate checks.

#### Signed Yggdrasil addresses

Run `flutter test --no-pub test/native/yggdrasil_binding_live_test.dart`
with the same native library. The test provisions two temporary hybrid
identities, signs an offer with a delegated device and verifies it against
the sender's identity document. It checks targeting an identity or device,
expiry, altered ports, wrong recipients and missing or damaged documents.
Run `python3 tool/yggdrasil_stand.py -r expanded --plain-name 'hybrid profiles'`
to check two native nodes with separate hybrid documents through two
Docker ygg0 interfaces. Each identity differs from its transport device.
The stand supplies accepted contacts, a document lookup, P2P permissions
and the first dial. It withholds the sender's document for the first
announcement. Check that the receiver reads the lookup and stores no
address. Restore the document and exchange signed offers both ways.
Cut the link, wait for both sessions to close and require the endpoint
service to dial the advertised device when asked for the contact.

Check two messages and receipts in the identity chats, a 2 MiB + 17 byte
attachment, video and voice calls, group posts, a two-member voice room,
community admission, a channel exchange and joining by public link.
Device chats must stay empty. In the room, send synthetic audio every
20 ms and require at least three packets per current receiver both before
and after revoking and restoring direct access. Change packet sizes after
the interruption to distinguish late traffic. A repair JOIN can replace
a channel during the first packet. This checks resumption, not lossless
audio. The test does not cover document discovery, device capture or
playback, system VPN setup or public community search.

#### Direct files after Nostr negotiation

Run `bash tool/nostr_stand.sh --p2p -r expanded` with the Yggdrasil image
and native libraries above. Two contacts restart with saved certificates
and no Veil relay. The test controls the permission callbacks, rejects
stale and future offers and revokes permission just before publication.
Enable groups on both contacts. While one side denies endpoint exchange,
deliver membership, a group post, a signed attachment request and a holder
reply through Nostr. Verify the side denying consent has no address for
the peer and the requester has no file. Allow the same download to finish over
Yggdrasil. Compare all 1 MiB + 17 bytes and check for a single group post
and no direct-chat file. The stand starts the download once.

After a regular Nostr poll establishes a direct session, the test disables
Nostr and checks a 64 KiB file and a 2 MiB + 17 byte reply byte for byte.
With Nostr still offline, the first contact places a video call and the
second calls back with voice only. Both clients use CallService and
P2PEndpointService.ensureReady. Each call must ring, reach active P2P,
receive authenticated synthetic RTP packets in both directions through
native direct media channels and release both channels on hangup.
The receiver checks packet sizes after authentication. This does not
exercise codecs, microphone, camera, speaker or video rendering.

Local TCP adapters connect the clients to two Docker ygg0 interfaces.
This covers neither WAN NAT traversal nor the device permission UI.

#### Group attachment before the next mailbox poll

Run `bash tool/nostr_stand.sh --file -r expanded`. After both profiles
restart, deliver membership and a file reference while the requester denies
endpoint exchange. Check that the requester has no cached holder address,
direct session or file. Enable consent and request the attachment once.
With a fresh sealed offer available, require a direct session within 12
seconds without a manual poll. Disconnect Nostr and verify all 1 MiB + 17
bytes, the group reference, absence of a private file message and removal
of the request from the outbox. The 2026-12-21 system test on one Mac with
two Docker peers established the session in 1.01 seconds in both runs.

#### Revoking Nostr access during transfer

Run `TMPDIR=/private/tmp/ flutter test --no-pub test/nostr_call_lookup_test.dart test/nostr_group_queue_test.dart`.
The simulated relay pauses just before a socket write, during a poll or
before acknowledging an event. Revoking contact access invalidates the
pending poll, all four active chunk checks and both queued chunks even
if access returns immediately. Changing only address sharing must leave
ordinary chat available. A cancelled write must not count as a relay
failure. An event already submitted can still be accepted, but its late
acknowledgement must not reopen a cancelled subscription. A new poll can
deliver previously deferred mail once.

Include `test/group_source_queue_test.dart` to check a stalled live send.
An authorized Nostr attempt starts while the direct send is still pending.
Replace the group handler during consent, while a chunk waits for capacity,
or just before the relay write. The old attempt must not publish. The
durable row remains available for a fresh attempt. Replacing the Nostr
route must also stop the old write. These tests use simulated transports.

On 2026-12-26 the system Yggdrasil stand with two Docker peers and local
WSS passed `--p2p` in 40 s. After Nostr shutdown the group attachment,
bidirectional file transfers and synthetic video and voice calls completed.
Veil logged three `LIMIT tx_queue` warnings in this combined run. The
separate `--call`, `--room` and `--file` runs passed in 9, 20 and 23 s
without that warning. The room restored both media streams after P2P
permission returned. The separate `nostr_mail_native_test.dart` run
passed in 3 min 43 s, including community admission, channel receipts,
profile restart, direct route recovery and delivery from the queue via
a replacement volunteer after Nostr was disabled.

#### Route return during Nostr discovery

Run `TMPDIR=/private/tmp/ flutter test --no-pub test/nostr_call_lookup_test.dart`.
Hold a mailbox response, then restore a route that suspends Nostr under
the current settings. A late offer must not reach the call or attachment
handler, regular address exchange or linked-device verifier. A subsequent
permitted poll may deliver the offer once if it is still fresh. Text
already fetched for an accepted contact must still arrive exactly once.
These tests control the timing with a simulated relay. The native tests
below check discovery separately.

On 2026-12-26 the system Yggdrasil runs passed on one Mac with local
WSS and two Docker peers. The direct video and return voice test took
8 s, the attachment test 23 s and the two-member room 19 s. The room
recovered synthetic audio and video after permission was restored.
The separate embedded `--ng --auto --linked` run passed in 48 s,
including queued edits, file replication, revocation and offline reopen.
These are test durations, not connection latencies.

#### Call before the first scheduled mailbox poll

Run `bash tool/nostr_stand.sh --call -r expanded`. After both profiles
restart, the callee posts a sealed endpoint while the caller still denies
endpoint exchange. Check that the caller has no cached address and both
peer lists are inactive. Grant consent and place a video call without a
manual poll. Require ringing within 12 seconds and verify the callee's
address and direct session. Disable Nostr before answering. Check synthetic
RTP and hangup in both directions, including a return voice call.
This scenario requires a fresh, reachable address in the mailbox.

Run `bash tool/nostr_stand.sh --call-request -r expanded` for an empty
mailbox after restart. The callee permits address exchange at startup.
Neither profile has published an offer. Check that the call triggers both
sealed publications, both sides learn addresses and ringing starts within
the same 12 seconds. The media checks still run with Nostr offline.
For contacts with P2P and Nostr address exchange enabled, each 30-second
poll can open a live offer subscription for up to 29 seconds per relay
while the fallback is allowed. A disconnected subscription leaves ordinary
polling in place. A call may time out if the recipient is offline or the
subscription is interrupted.

Run `bash tool/nostr_stand.sh --call-handover -r expanded` to connect only
the callee to a local temporary Veil relay before the call. Its Nostr
address subscription must close, then reopen after that relay stops. Both
profiles still have empty address caches and the mailbox has no deposits.
After ringing, require all live address subscriptions to close while the
Nostr relay is still online. The stand uses session events and the regular
four-second peer inventory refresh. Each subscription transition has six
seconds, shorter than both the mailbox poll interval and the proxy timeout.
This checks fallback with parallel use disabled. An allowed parallel route
can stay open alongside a relay, but not a direct session to this contact.

Use `--room-request` or `--file-request` instead of `--call-request` to skip
address publication before a two-person video room or a group attachment
download. Ordinary Nostr polling prepares membership and the attachment
reference while the initiator still refuses address exchange. In these
request-only fixtures, outbound group receipts cannot start automatic
endpoint sharing on the responder before the first inbound offer. Otherwise
the initiator can dial a prepublished address without exercising the reply.
The live responder, both consent checks and normal application behaviour
outside the fixture are unchanged. Both endpoint caches must be empty
before the action. Require both sides to learn the
other's address without further manual polls. The file test allows only
latest-offer reads during setup. Disconnect Nostr once the direct route
is established and verify the bytes and receipt as in `--file`.

On 2026-12-26 the isolated system Yggdrasil stand established the file
route in 5.31 s with `--file-request` and 1.01 s with `--file`. Both runs
verified the group attachment and receipt after Nostr disconnected.
The room rang in 1.85 s with `--room-request`. Synthetic audio and video
resumed after direct permission was withdrawn and granted again.

Run `bash tool/nostr_stand.sh --file-resume -r expanded` for a 16 MiB + 17
byte group attachment. Add `--ng` before `--file-resume` for embedded nodes.
The receiver requests the file once after opting in. The stand disables
Nostr once the direct route opens, cuts the connection at the first
progress report of at least 4 MiB and checks the saved prefix. Both peers
must lose the session and reconnect automatically with Nostr still offline.
The source must read a contiguous suffix starting at or beyond 4 MiB.
The receiver checks every byte, a single group entry and the receipt.

On 2026-12-26 with Veil 0.12.14 the route opened in 5.32 s on system
Yggdrasil and 5.06 s on embedded nodes. In both tests the source resumed
at byte 4,194,304 and read the remaining 12,582,929 bytes exactly once.
The local Veil 0.12.15 candidate `d95a37e5` opened the routes in 5.31 s
and 5.06 s respectively. Both runs matched the same offset, byte count,
file contents and receipt. These counts measure source reads within a
running process and exclude packet retransmissions.

Run `bash tool/nostr_stand.sh --room -r expanded` for two group members.
Deliver membership through Nostr while the caller still denies endpoint
exchange. With no active peers or cached endpoints, enable consent and
start a video room. Require ringing within 12 seconds. Turn off Nostr
before joining, then verify synthetic audio and video RTP in both directions
over Yggdrasil. Withdraw direct media permission, verify both channels close,
restore permission and check fresh packets in the same room. This test
uses simulated capture and does not check encoding or playback.

#### Veil → Yggdrasil → Nostr → Veil

After building the Yggdrasil image above, run the combined case from
the repository root with the same library variables and Dart bindings.

```sh
bash tool/nostr_stand.sh --yggdrasil -r expanded
```

This variant starts a disposable nostr-rs-relay behind a loopback WSS
endpoint. It uses the same two encrypted profiles as the fourth case.
While Yggdrasil is active, the harness configures the shared Nostr code
and checks both saved certificates. Stop the recipient and wait for both
direct admission and the active session to disappear. The WSS fixture
rejects the first deposit. Reopen the recipient and enable deposits.
The original queued text, a reply and both receipts must arrive with
no active Veil peers, using normal 30-second polling.

Withhold the sender's Nostr reads before the next send. Verify that only
the recipient has the incoming text while the sender still awaits a receipt.
Then reject deposits and queue one more text. Keep both TCP paths blocked
until both clients have tried their startup addresses again. Restart the
original relay and unblock the paths. Neither client gets a new dial command.
Both must reconnect within one shared 85-second window. Both outstanding
IDs must settle before explicit reconciliation. Check one notification per
switched message at the recipient and seven unique IDs with matching bodies
and outgoing receipts in each reopened history. The harness supplies
permissions and the initial relay address. Physical network changes and
public relay retention are outside this test.

On 2026-12-21 with Veil `436726de`, opening the paths immediately after
the last deposit failed gave recovery times of 18 and 156 seconds with
the default retry policy. The embedded xVeil client now caps the base retry
delay at 60 seconds. Veil still adds up to 20% jitter and scales the delay
on low battery. The test allows time for the loopback handshakes and runs
without low-battery scaling. The window bounds reconnection in this test
only. A longer outage can now cause more frequent retries.

With both paths held closed through another failed attempt, the test
restored them at 170 s. Both clients reconnected by 228 s. By 242 s both
receipts were present and Nostr fallback had stopped. Both histories
reopened with seven unique IDs. The full run took 245 seconds.

Run `flutter test --no-pub test/yggdrasil_test.dart test/p2p_endpoint_service_test.dart`
for interface selection, consent, endpoint exchange and restart with a simulated
profile. The optional profile switch takes effect after restarting xVeil.
It requires a non-anonymous profile with P2P listening allowed. A verified
contact address is eligible for restore for seven days after local recording.

### Прямой транспорт IPv6 для Yggdrasil

**Проверки P0.2 на разных маршрутах, 26.12.2026.** Шесть отдельных прогонов
на macOS с Veil 0.12.14, двумя системными интерфейсами Yggdrasil и
одноразовым локальным реле Nostr. После настройки окружения выполните
`bash tool/nostr_stand.sh ФЛАГ -r expanded` для каждой строки. Время
приведено для этой серии. Через Nostr согласовывались соединения и
передавались метаданные. Звук, видео и содержимое вложений передавались
по разрешённому прямому соединению.

| Флаг | Что проверили |
| --- | --- |
| `--cloud` | До восстановления связи пришли только метаданные. Затем устройство получило содержимое, очереди опустели, отозванное устройство осталось исключённым. |
| `--room-request` | При пустом почтовом ящике приглашение в комнату пришло за 3,365 с. После обрыва снова прошли проверку пакеты звука и видео. |
| `--call-handover` | Подписки на адреса приостановились при появлении временного реле Veil и возобновились после его отключения. Прошли прямой видеозвонок и обратный голосовой вызов. |
| `--group-handover` | После потери прямого подтверждения повторная доставка не создала дубля. Исключение из группы и сообщества сохранилось после перезапуска без сети. |
| `--file-resume` | После первых 4 194 304 байт получатель без Nostr дочитал только оставшиеся 12 582 929 байт и подтвердил вложение. |
| `--yggdrasil` | Оба клиента автоматически вернулись к Veil через 68 с после открытия маршрутов. Последнее сообщение подтверждено, Nostr приостановлен. В каждой истории после перезапуска семь уникальных ID. |

27.12.2026 все шесть сценариев повторно прошли на macOS с xVeil
`6f5d53977` и локальной сборкой Veil 0.12.15 `d95a37e5`. Время в таблице
относится к версии 0.12.14. В отдельной проверке встроенного узла
`--ng --auto --linked` зависли подтверждения. После исправления
`a6677d495` очередь опустела в обоих прогонах за отведённое на этап
время. Прогоны целиком заняли 72 и 71 секунду.

Укажите в `VEIL_FFI_DYLIB` библиотеку встроенного узла Veil, соответствующую
Dart-привязкам. В `HIDDEN_VOLUME_FFI_DYLIB` и `XVEIL_HV_DYLIB` задайте путь
к одной и той же библиотеке хранилища. Выполните команды выше из корня
репозитория. Без библиотек отдельный тест Flutter пропускается.

Первый запуск использует локальный IPv6. Затем Python запускает тот же
тест через два узла Yggdrasil во внутренней сети Docker. Контейнерам нужны
`NET_ADMIN` и `/dev/net/tun`. Порты наружу не публикуются. Локальные
переходники TCP соединяют процессы macOS с сокетами контейнеров. После
начального ping стенд проверяет встречный трафик на обоих интерфейсах ygg0.
При выходе он удаляет контейнеры и сеть.

#### Личное облако без реле Veil

Команда `python3 tool/yggdrasil_stand.py -r expanded --plain-name 'cloud'`
запускает четыре проверки. Для отдельного сценария замените `cloud`
в аргументе `--plain-name` на одну из строк ниже. Два нативных узла
работают в одном процессе Flutter на Mac с раздельными хранилищами.
Стенд задаёт адрес подключения и связывает устройства подписанным
снимком группы. Автопоиск адресов, интерфейс привязки и реальные
физические устройства требуют отдельной проверки.

Эти же проверки на macOS можно запустить командой
`python3 -B tool/yggdrasil_ng_stand.py -r expanded --plain-name cloud`.
Для сборки Rust нужен внешний диск в `/Volumes/cfb`. Стенд использует
[Yggdrasil-ng 0.3.3](https://github.com/Revertron/Yggdrasil-ng/tree/0325a5f49593973ed155e5a59052a74c46622a8c)
с отключёнными стандартными функциями Cargo и smoltcp 0.12. Два узла
с отдельными временными ключами и стеками IPv6/TCP соединяются локально.
Системный VPN, TUN, публичные узлы и Docker для четырёх проверок не нужны.
Вспомогательный процесс обслуживает одно TCP-соединение за раз и сохраняет
узлы при перезапуске профилей Flutter. Встраивание в приложение и фоновая
работа на телефоне требуют отдельной проверки.

Команда `python3 -B tool/yggdrasil_ng_stand.py --test-policy` проверяет
фильтр пакетов и остановку узла. Стенд использует библиотеку Rust из `native/yggdrasil`. При запуске она
не создаёт сетевой интерфейс ОС, управляющий сокет или слушающие порты,
не настраивает DNS и не ищет соседей через multicast. CKR отключён при
сборке. После локального соединения узлов фильтр в обоих направлениях
пропускает только IPv6/TCP между заданными адресами для порта приложения.
Локальный поток Flutter предоставляет стенд. Входящий пакет не задаёт
адрес или порт службы на компьютере. Сетевые правила системного узла
в смешанном тесте настраиваются отдельно.

В новом профиле Yggdrasil выключен, выбран встроенный режим. Если в сборке
нет вспомогательного процесса или адреса соседа, системный узел выбирают
отдельно. Старые профили с уже включённым системным узлом сохраняют этот
режим в сборках без адреса соседа. После смены режима или запрета P2P
прекращаются новые объявления и поиск адресов Yggdrasil. Чтобы закрыть
системный порт и завершить действующие сессии, заново откройте профиль.

Для проверки Android на Mac с Apple Silicon подключите по USB один телефон
ARM64 с доступом через adb. Выполните `TMPDIR=/private/tmp/ python3 -B tool/android_mesh_stand.py`.
Если запрос установки быстро исчезает, задайте `XV_ANDROID_WAIT_INSTALL=1`
и введите `install` в терминале после разблокировки телефона.
Нужны отдельный каталог сборки Cargo для этой копии проекта, Flutter с
кэшированными зависимостями, Android Build Tools 36.0.0, `ANDROID_HOME`,
`ANDROID_NDK_HOME`, cargo-ndk, цель Rust для Android ARM64 и образ Docker
`xveil-ygg-stand:local`. Стенд устанавливает временный отладочный APK с
релизным процессом узла и подключается к изолированному соседу через adb
reverse. После проверки удаляются пакет и перенаправление. Проверки охватывают
запрет до согласия, принудительную остановку, новый профиль, обрыв и возврат
связи, передачу 1 048 593 байтов в каждую сторону, отзыв доступа и завершение.
Локальное соединение может открыться раньше, чем установится связь через
Yggdrasil. На каждом новом соединении Mac отправляет первые 24 байта
отрезка и проверяет ответ телефона с учётом смещения. Только после этого
Mac передаёт остаток. Первые 24 байта входят в общий объём. Это соблюдает
лимит 65 560 байт до установления связи, даже когда соединение начинает Mac.
Настройки хранятся в памяти, адрес собеседника задаёт стенд. Veil, Nostr
и мобильная сеть в этой проверке не участвуют.

26.12.2026 на BV6600Pro ARM64 по USB проверили отказ при подстановке
существующего файла из каталога приложения до создания ключа узла.
Android сверяет путь с защищённым от записи исполняемым файлом из
подписанного APK. После обрыва на 256 КиБ стенд проверил продолжение
передачи и завершение процесса после отзыва разрешения. После добавления
проверки первых 24 байт закрытие старого потока и возврат маршрута заняли
3,3 с при подключении с Mac и 2,8 с при подключении с Android. Передача
остатка в замер не входит. Отказ от запуска на iOS проверен только по
исходному коду.

Для перехода с USB на Wi-Fi добавьте `--wifi MAC_LAN_IPV4` с частным
IPv4-адресом Mac, доступным напрямую по Wi-Fi с телефона. Стенд открывает
временный порт на этом интерфейсе и пропускает к изолированному соседу
только подключения с Wi-Fi-адреса выбранного телефона. После 256 КиБ в
каждую сторону стенд обрывает связь телефона и удаляет перенаправление adb.
Mac сохраняет связь с соседом. Тестовый адаптер на loopback телефона
подключает узел по Wi-Fi к тому же соседу с проверкой его ключа. После
закрытия старого потока стенд открывает новый и побайтно сверяет остаток
с учётом смещения. Без параметра обрываются оба подключения и затем
восстанавливаются по исходным путям. При смене пути сохраняются адрес
и процесс узла. После отзыва доступа повторный запуск с тем же профилем
в памяти должен сохранить ключ и адрес в новом процессе, без восстановления
прежней сессии. Путь и смещение задаёт стенд. Очередь мессенджера и
автоматический выбор сети ОС Android эта проверка не охватывает.

Для проверки очереди мессенджера добавьте `--attachment` к `--wifi MAC_LAN_IPV4`.
По умолчанию библиотеки Android собираются на смонтированном томе
`/Volumes/cfb` в отдельном каталоге для каждой рабочей копии. Через
`XV_ANDROID_NATIVE_ROOT` можно задать свой каталог вне дерева проекта.
В `VEIL_FFI_DYLIB` и `XVEIL_HV_DYLIB`
укажите проверенные библиотеки Mac закреплённых ревизий. Стенд собирает
библиотеки Android и побайтно сверяет их с копиями в APK. Два встроенных
узла Veil работают без стартовых узлов и реле Veil. Android один раз
запрашивает 8 МиБ + 17 байт. При обрыве связи на телефоне после 2 МиБ
проверяются сохранённая часть файла и запрос на докачку. После восстановления
проверяются смещения чтения на Mac, квитанция, пустые очереди и содержимое
файла после повторного открытия зашифрованного хранилища. Стенд передаёт
приглашения по adb и переключает путь. Подписи Nostr, полный интерфейс
приложения и выбор сети средствами ОС в эту проверку не входят.

Команда `python3 -B tool/android_mesh_stand.py --discover --wifi MAC_LAN_IPV4`
повторяет проверку вложения с обменом подписанными адресами через Nostr.
Для установления доверия стенд временно соединяет устройства по локальной
сети, закрывает соединение и ждёт, пока исчезнут все активные сессии.
По adb передаются идентификаторы, параметры Nostr и команды стенда.
Адреса Yggdrasil устройства получают только через Nostr. До согласия
участников попытка публикации должна оставить реле пустым. После согласия
обе стороны публикуют адреса через WSS и сверяют единственную активную
сессию с подписанным адресом собеседника. Подключение инициирует только
назначенная сторона. Стенд отключает Nostr до отправки файла и переключает
путь с USB на Wi-Fi во время загрузки. Сервисы приложения работают в
тестовом APK и тестовом процессе Mac. Интерфейс и автоматический выбор
сети средствами ОС проверяются отдельно.

Команда `python3 -B tool/android_mesh_stand.py --physical --wifi MAC_LAN_IPV4`
требует разрешения выключить и снова включить Wi-Fi на всём телефоне.
Нужны SIM с мобильным интернетом, прямой маршрут к Mac через Wi-Fi
и тот же локальный адрес телефона при повторном подключении. После
согласования подписанных адресов стенд передаёт файл через Wi-Fi без
проброса портов ADB. Во время загрузки стенд выключает Wi-Fi, проверяет
переход на мобильную сеть и сохранение задания на продолжение загрузки.
Изолированный сосед доступен только по Wi-Fi. Штатный наблюдатель сети
Android и обработчик xVeil передают оба события узлу Veil. Стенд снова
включает Wi-Fi и при ошибке передачи. Одноразовый APK открывает XVeilApp
и ChatScreen с разблокированным тестовым профилем и службами обнаружения.
На LTE стенд отправляет текст через службу сообщений. Он проверяет данные
открытого чата до и после доставки, тот же идентификатор на Mac и историю
на телефоне после повторного открытия. Первичная настройка, ручной ввод,
отрисовка текста и передача файла по мобильной сети не проверяются.

После смены сети при истечении времени ожидания прямого потока xVeil
может повторно открыть его у того же источника, если уже сохранил
проверенные части файла. Разрешение на прямую связь проверяется заново.
При повторном обрыве после небольшого продвижения или тайм-ауте без
смены сети выбирается запасной путь. При последовательной загрузке
и загрузке диапазонами следующая такая попытка разрешена только после
сохранения существенного объёма новых данных. Отдельный тест виджета
проверяет отображение текста на локальном тестовом транспорте.

```bash
TMPDIR=/private/tmp/ flutter test --no-pub test/mesh_physical_app_test.dart
TMPDIR=/private/tmp/ flutter test --no-pub test/content_stream_transfer_test.dart --plain-name 'productive direct'
```

22 декабря после исправления прогон на том же Poco занял 54 с. После
20 с без поступления данных прямой поток открылся заново за 79 мс
со смещения 3 145 728 байт без попытки анонимного соединения. Проверены
одно завершение, одна копия текста и пустая очередь после открытия
профиля. Это отдельные прогоны с разными смещениями.

До исправления прогон с экраном чата на Poco и Mac с Veil 0.12.14 занял 80 с.
На LTE сообщение осталось на телефоне, а после возврата Wi-Fi дошло до Mac
один раз. Файл продолжил загружаться с байта 2 359 296. После зависания
прямого потока телефон попытался открыть анонимный поток при отсутствии
реле Veil. Повторный прямой запрос завершил загрузку. Ниже приведён
предыдущий прогон без экрана чата.

22.12.2026 на Poco и Mac с Veil 0.12.14 тест занял 1 минуту 25 секунд.
Согласование через Nostr заняло 2,693 секунды. Android подключился по
подписанному адресу. После отключения Nostr, без реле Veil, загрузка
файла размером 8 МиБ + 17 байт приостановилась на LTE и возобновилась
со смещения 3 МиБ при возврате Wi-Fi. Обе очереди опустели. После
повторного открытия хранилища проверены все байты, исходные
идентификаторы сообщения и файла и единственное завершение загрузки.

Команда `python3 -B tool/android_mesh_stand.py --calls --wifi MAC_LAN_IPV4`
проверяет вызовы между Mac и Android. После согласования адресов стенд
отключает Nostr. Mac начинает видеозвонок. После отбоя стенд отключает
проброс через USB и ждёт соединения по Wi-Fi с тем же подписанным адресом.
Android перезванивает голосом. На обоих устройствах CallService открывает
нативные зашифрованные медиаканалы P2P. За пять секунд в каждом направлении
отправляются 250 тестовых аудиопакетов RTP и при видеовызове ещё 125
видеопакетов. По длине пакета проверяются направление, тип и порядковый
номер. Это два отдельных вызова. Непрерывность одного звонка при смене
сети, кодеки, микрофоны, динамики и камеры в проверку не входят.
21.12.2026 BV6600Pro и Mac прошли проверку за 47 секунд. Оба получили
все 375 пакетов видеовызова и 250 пакетов голосового вызова без дублей.

Для проверки изменений нативной библиотеки Veil до выпуска добавьте
`--veil-probe КАТАЛОГ ПОЛНЫЙ_ХЕШ` к сценарию мессенджера на Android.
Укажите чистую копию репозитория и полный хеш коммита из 40 символов.
Оба плагина Flutter должны совпадать с версиями, закреплёнными в xVeil.
Оставьте `XV_ANDROID_NATIVE_ROOT` незаданным. Для каждого запуска стенд
собирает Veil в новом внешнем каталоге Cargo, удаляет его после копирования
библиотеки JNI и сверяет библиотеки в APK побайтно. Стенд мессенджера выводит SHA-256
библиотеки Veil для arm64 из подписанного APK. Чтобы отклонить несовпадение
до установки, задайте в `XV_ANDROID_VEIL_SHA256` полный хеш проверенной
сборки с теми же параметрами в нижнем регистре.
Параметр выбирает только библиотеку Android. Перед
сравнением убедитесь, что `VEIL_FFI_DYLIB` для Mac собрана из того же
коммита и проходит проверку ABI восстановления. Без этого параметра
Android использует закреплённые зависимости xVeil.

Команда `python3 -B tool/android_mesh_stand.py --room --wifi MAC_LAN_IPV4`
запускает видеозвонок между физическим телефоном Android и двумя процессами
Flutter на одном Mac. У каждого профиля свой встроенный узел. Телефон
соединяется с закреплённым соседом по Wi-Fi без проброса портов через adb.
Контакты приняты заранее. Через adb и временный каталог передаются
публичные приглашения, идентификатор группы и отметки о ходе теста.
Реле Nostr и Veil не запускаются. Каждый участник проверяет две сессии
по адресам Yggdrasil из приглашений. По ним передаются состав группы и
сигналы звонка. Стенд использует GroupCallService и нативные зашифрованные
медиаканалы с тестовым движком. За пять секунд по каждому из шести
направлений должны пройти 250 аудиопакетов и 125 видеопакетов RTP без
дублей. Нативный обработчик сохраняет номер потока, порядковый номер
и длину пакета до освобождения памяти. Размер аудиопакета составляет
96 байт. Стенд задаёт максимальную ступень видео при нагрузке на аудио
для двух получателей и 25 кадров в секунду. Адаптер ограничивает битрейт
до 96 кбит/с, что даёт 492 байта на видеопакет с учётом 12 байт заголовка.
С параметром `--room-stress` длина пакетов
растёт с каждым тактом, диапазон зависит от отправителя. Первым выходит
телефон. Проверка охватывает два физических устройства без камер,
микрофонов, кодеков и интерфейса.

Для проверки кодирования во время переписки нужны CMake и библиотеки
Opus и libvpx для Mac, доступные через pkg-config. Используйте временный
каталог вне репозитория. Скрипт проверяет хеши обоих архивов перед
сборкой статических библиотек для Android.

```bash
export TMPDIR=/private/tmp/
codecs=$(mktemp -d "$TMPDIR/xv-codecs.XXXXXXXX")
curl -fLsS https://ftp.osuosl.org/pub/xiph/releases/opus/opus-1.6.1.tar.gz -o "$codecs/opus.tar.gz"
curl -fLsS https://github.com/webmproject/libvpx/archive/refs/tags/v1.17.0.tar.gz -o "$codecs/libvpx.tar.gz"
bash tool/android_room_codecs.sh "$codecs" arm64
python3 -B tool/android_mesh_stand.py --room --room-chat --strict-queues \
  --room-codecs "$codecs/arm64" --wifi MAC_LAN_IPV4
```

Каждый участник кодирует свой тон и тестовое изображение 64×48. Получатель
декодирует каждый расшифрованный кадр до освобождения буфера. Для каждого
направления проверяются источник по содержимому кадра и однократное
получение каждого номера аудио и видео. Все три профиля должны подтвердить
режим кодеков. Он несовместим с `--room-stress` и `--room-pressure`.
Через зашифрованные медиаканалы идут независимые кадры Opus и ключевые
кадры VP8. Камера, микрофон, вывод на экран и непрерывное кодирование
WebRTC в этой проверке не участвуют.

26.12.2026 на BV6600Pro и двух профилях macOS по шести направлениям
декодировано 2 394 кадра Opus и 1 198 кадров VP8. После замены второго
профиля macOS на Windows 11 получены 2 882 кадра Opus и 1 442 кадра VP8.
Оба прогона использовали локальный кандидат Veil 0.12.15 `d95a37e5` и
встроенный Yggdrasil по Wi-Fi без реле Veil. В каждом прогоне доставлены
все шесть сообщений, каждый ожидаемый кадр декодирован один раз, журналы
трёх очередей прошли проверку `--strict-queues`. В прогоне с Windows
максимальная зарегистрированная длительность отправки IPC составила
2,002 с. Число кадров зависит от времени доставки записей и подтверждений.
В прогоне с тремя устройствами хеш библиотеки Veil на Android совпал
с хешем в описанной ниже проверке перегрузки без кодеков.

Для отдельной проверки нативного движка Windows x64 соберите
`test/native/windows_camera_loopback_transport.cpp` как DLL с флагом
`-DXVEIL_GROUP_PROBE` и статической компоновкой библиотек среды выполнения.
Поместите тестовую `veilclient_ffi.dll` в отдельную папку стенда. Её нельзя
включать в приложение. Положите рядом проверенную `veil_media.dll`
для Windows x64 из `engine-2026.12.13.1`. Укажите её абсолютный путь
в `VEIL_MEDIA_DYLIB`, задайте `XVEIL_WINDOWS_GROUP_PROBE=1` и выполните
`flutter test --no-pub -r expanded test/native/windows_group_media_probe.dart`.

26.12.2026 три нативных групповых движка xVeil в одном процессе Windows 11
x64 декодировали по десять видеокадров с проверкой источника в каждом
из шести направлений. Для каждого источника получатель учёл 440 тестовых
пакетов тишины Opus. Буфер воспроизведения выдал 419 520 отсчётов.
Микрофоны отключены до запуска аудио, кадры I420 созданы программно.
Сетевой транспорт, физический захват и слышимость речи здесь не проверялись.
Перед завершением движков все участники отключены.

Для сетевой проверки на Windows x64 оставьте прежнюю библиотеку
медиадвижка. Задайте `XVEIL_WINDOWS_GROUP_PROBE=mesh`. В `VEIL_FFI_DYLIB`
укажите абсолютный путь к настоящей `veilclient_ffi.dll` со встроенным
узлом, в `XVEIL_HV_DYLIB` — путь к библиотеке хранилища, в `XV_MESH_WORKER`
— путь к исполняемому файлу встроенного Yggdrasil. Для каждого запуска
задайте в `XV_WINDOWS_ROOM_DIR` абсолютный путь к новому закрытому каталогу.
На стенде Windows 11 разместите проект, рабочие и временные файлы, TEMP
и TMP на Y: или Z:. Нужны три отдельных процесса. В одном процессе
регистрация обработчика по идентификатору удалённого участника заменяет
предыдущую регистрацию другого профиля для того же собеседника.

```powershell
flutter test --no-pub -r expanded -j 3 `
  test/native/windows_group_media_probe.dart `
  test/native/windows_group_peer_1.dart `
  test/native/windows_group_peer_2.dart
```

Профиль 0 соединяет три изолированных узла через локальные сокеты.
Стенд передаёт через каталог локальные адреса, тестовые идентификаторы
и отметки этапов. xVeil доставляет состав группы, сигнализацию звонка
и сообщения через Yggdrasil и получает ключи из данных комнаты.
Проверяются два допущенных соседа у каждого профиля, отсутствие реле,
шесть прямых каналов, источник новых кадров, приём тестовых пакетов
тишины Opus и счётчики воспроизведения. Во время звонка и после выхода
проверяются шесть сообщений без дублей и пустые очереди группы. После
выхода профиля 2 оставшаяся пара должна декодировать на прежних каналах
новые кадры с изменённой яркостью.

26.12.2026 оба прогона на Windows 11 x64 прошли эти проверки. На Veil
0.12.14 зарегистрировано десять предупреждений `LIMIT tx_queue`. На
локальном кандидате 0.12.15 `d95a37e5` предупреждений об очереди отправки
не было. До выхода участника получено по 11–12 видеокадров в каждом
направлении, после выхода — шесть и пять новых кадров у оставшейся пары.
После начала выхода один пакет поступил на уже закрытый канал. Отдельно
проверьте журнал на `LIMIT tx_queue`, `veil::queue_full` и `media.ingress.drop`.
Успешные проверки Flutter не доказывают отсутствие потерь. Прогон выполнен
на одном компьютере с тестовыми данными, без микрофона и камеры.

Для проверки физических источников сначала получите разрешение на камеру
и микрофон. Задайте `XV_WINDOWS_ROOM_CAPTURE=camera-and-mic` только на один
прогон Windows в режиме mesh. Профиль 2 включает устройства после проверки
прямых каналов всеми тремя процессами. Он не отправляет искусственных
кадров и пакетов тишины. Два других профиля используют тестовые источники.
После подтверждений от всех участников или через 24 секунды стенд
запрашивает остановку захвата и сообщает об отключении обоих устройств.
В отчёт попадают счётчики кадров и пакетов. Разборчивость речи и качество
изображения здесь не оцениваются.

26.12.2026 в первом варианте с лимитом 12 секунд на Windows 11 с `d95a37e5`
к замеру 99 оба получателя приняли по шесть кадров с камеры и 165 и 166
аудиопакетов. Захват остановился до получения десяти кадров, затем
изменился прямой канал и проверка завершилась ошибкой. Контрольный прогон
с тестовыми источниками прошёл с 10–11 кадрами в каждом направлении.

Повторная проверка на Windows 11 x64 с тем же кандидатом Veil, увеличенным
лимитом и сигналами отключения микрофона и камеры прошла. Захват завершился
через 16,779 с. Оба получателя декодировали по десять кадров с камеры.
При последнем замере они приняли 341 и 359 аудиопакетов от профиля 2.
Замеры сделаны в разные моменты, по ним нельзя судить о потерях. Каждый
профиль получил шесть сообщений, очереди опустели. Оставшаяся пара
декодировала ещё пять и шесть новых кадров. Предупреждений об очереди
отправки не было. После начала выхода один пакет пришёл на закрытый канал.

Отдельный прогон на том же кандидате Veil прошёл без реле Veil на одном
Mac с тремя изолированными системными интерфейсами ygg0. Команда запуска
`XV_YGG_QUEUE_DIAGNOSTICS=strict XVEIL_LOG_STDOUT=1 python3 -B tool/yggdrasil_stand.py --triangle-video --codecs --sustain --room-outage -r expanded`.
За три этапа по 30 с до отзыва разрешения между A и B, после отзыва и
после его возврата доставлено 13 500, 9 000 и 13 500 кадров соответственно.
Дублей, неверных кадров и зарегистрированных отказов TX нет. Затем при
изоляции C участники A и B продолжали декодирование на прежних каналах.
Через 2,070–2,079 с с начала изоляции каждый снова декодировал обоих
собеседников. В подсчёт 36 000 кадров период разрыва не входит.

При перегрузке и активном основном потоке Veil 0.12.14 выделяет
8 192 байта на 200 мс для всех вторичных датаграмм вместе. Контроллер
группового звонка сохраняет ограничение видео две секунды от момента
замера перегрузки, переданного в IPC, даже если следующий отчёт показывает
норму или отсутствует. При перезапуске камеры и смене участников расчёт
учитывает текущее число прямых получателей. При 15 кадрах в секунду
и двух копиях верхняя ступень ограничена 98 кбит/с вместо 150 кбит/с.
Ограничение может действовать и при отказе IPC. Оно не резервирует
полосу и не исключает всплесков битрейта кодера. Границы 1 999 и 2 000 мс
проверены в `group_call_source_priority_test.dart`.

26.12.2026 три профиля прошли проверку WebRTC через системный Yggdrasil
с `--room-outage --room-backlog` без реле Veil. После восстановления
связи каждый получил звук и видео обоих собеседников за 1,22–1,43 с
от начала этой проверки. После доставки очереди обмен продолжился.
После выхода участника оставшиеся двое сохранили звонок. В журнале
девять предупреждений `LIMIT tx_queue`. По ним нельзя установить тип
потерянных кадров. Источники звука и видео синтетические.

Параметр `--room-chat` добавляет обмен сообщениями в группе. Все три
профиля начинают отправку на тактах 25 и 125 пятисекундного потока медиа.
Таймер аудио не ждёт записи на диск или доставки. До выхода телефона
каждый участник должен получить ровно шесть сообщений с ожидаемыми
авторами и текстами. В очереди этой группы не должно остаться записей
или фрагментов. После выхода проверка истории и очередей повторяется.
Канал управления передаёт режим, отметки выполнения и итоговое число
тактов. Сообщения и квитанции идут через приложение. Пока доставка не
завершена, участники продолжают слать по исходным каналам около 50
аудио- и 25 видеопакетов в секунду. Получатели проверяют номера и размеры
всех пакетов, включая дополнительный интервал. Стенд сообщает о новом
кадре только при получении видеопакета RTP. Декодер здесь не проверяется.

Каждая сводка `Room queue` относится к одному процессу. Для роли 0
перед остановкой читается кольцевой журнал Android только по PID тестового
приложения. Роли 1 и 2 соответствуют первому и второму компьютерам.
Для `--room` параметр `--strict-queues` требует три сводки. В каждой
должны быть отметки начала и конца сценария для своего участника в верном
порядке (`complete`). Повреждённая запись о сбросе, любой замеченный отказ
очереди отправки, недоступный PID или затёртая начальная отметка Android
приводят к ошибке проверки. Отметки охватывают проверку комнаты. Потерю
отдельных строк между отметками по ним обнаружить нельзя.
`drops_at_least` берёт большее из двух чисел — наибольшего замеченного
значения общего счётчика и числа отдельных отказов очереди в журнале. Предупреждения выходят с пропусками и не указывают
тип отброшенного кадра. Максимумы времени медленной отправки IPC и ожидания
своей очереди могут относиться к разным попыткам. По ним нельзя определить
сквозную задержку, а отсутствие записей не исключает перегрузку.

26.12.2026 BV6600Pro, Mac и Windows 11 прошли сценарий `--room --room-chat
--room-stress --room-pressure --strict-queues` через закреплённого соседа
встроенных узлов Yggdrasil без реле Veil. В обоих состоявшихся звонках
все шесть сообщений и все синтетические пакеты RTP дошли без дублей.
С локальной сборкой Veil 3ac07cf7 доставлено 4 318 пакетов без замеченных
сбросов. Со штатной Veil 0.12.14 после доставки 6 074 пакетов строгая
проверка завершилась ошибкой. В журналах телефона, Mac и Windows отмечено
минимум 1, 8 и 8 сбросов соответственно. Самая долгая зарегистрированная
отправка IPC заняла 2,004 с в первом прогоне и 7,833 с во втором.
Длительность зависит от опустошения очередей, поэтому число пакетов
не измеряет пропускную способность. С двумя профилями Mac и телефоном
3ac07cf7 также прошла проверку. Доставлены все шесть сообщений и 4 126
пакетов, сбросов не замечено. Ещё две попытки с Windows до звонка не дошли.
В первой истекло время ожидания приглашений. Библиотека Android из кэша
отличалась от чистых сборок на 64 КиБ в секции .got ELF, причина неизвестна.
Во второй хеш чистой сборки совпал, но Windows не ответила по SSH.
Обе попытки исключены из результатов проверки медиа.
Камеры и микрофоны не использовались.
Локальная ревизия не опубликована, версия зависимости в приложении прежняя.

26.12.2026 та же строгая проверка на трёх устройствах прошла с xVeil
`f2bc5ab7a` и локальным кандидатом Veil 0.12.15 `d95a37e5` у всех участников.
На BV6600Pro использовали свежую сборку Android, на Mac библиотеку Release,
на Windows 11 отдельную сборку Debug. SHA-256 библиотеки Android в APK
равен `374bf70d807d96d7cd12b8c1cf73766dcae970675c84df6e11f1b574095b83da`.
Все шесть сообщений и 4 622 синтетических RTP-пакета дошли ровно один раз.
С телефона по каждому пути дошло 633 пакета, по каждому из остальных
четырёх путей — 839. Во всех трёх журналах есть обе контрольные отметки,
отказов TX не замечено. Максимальное время зарегистрированных отправок
IPC составило 3,718 с, 3,654 с и 2,003 с соответственно. Этот единичный
прогон по Wi-Fi через встроенный Yggdrasil без реле Veil не проверяет
работу кодеков, длительные звонки и переход на мобильную сеть.

26.12.2026 два прогона `--room --room-chat --room-stress --room-pressure`
на BV6600Pro, Mac и Windows 11 с Veil 0.12.14 через общего изолированного
соседа встроенных узлов Yggdrasil прошли без реле Veil. Без дублей дошли
по шесть сообщений и 15 916, затем 15 802 синтетических пакета RTP.
Во втором прогоне счётчики отбросов TX достигли как минимум 16, 32 и 16
соответственно. Самые долгие зарегистрированные отправки IPC заняли
13,917, 7,688 и 18,892 с. Максимальное ожидание очереди отправки составило
11,268, 3,930 и 15,402 с. При полной доставке переполнение очередей осталось.

26.12.2026 в режиме `--room-chat` на BV6600Pro, Mac и Windows 11 с
Veil 0.12.14 и общим изолированным соседом без повторов дошли все шесть
сообщений, 13 788 аудио- и 6 896 видеопакетов. В журналах двух компьютеров
было 12 предупреждений `LIMIT tx_queue`. Самая долгая зарегистрированная
отправка IPC заняла 25,50 с. В раннем прогоне с остановкой RTP через пять
секунд дошли все 2 250 пакетов, но на Mac истёк срок проверки истории
и очереди, а на Windows заменился канал. Прогон с непрерывной передачей
не устраняет задержку и не проверяет доставку при длительной тишине.

На неопубликованной версии Veil 3ac07cf7 на всех трёх устройствах
дошли без повторов шесть сообщений, 11 380 аудио- и 5 692 видеопакета.
В журналах двух компьютеров не было предупреждений `LIMIT tx_queue`.
Самая долгая зарегистрированная отправка IPC заняла 18,119 с.
При прямой отправке срок ожидания допуска истёк 20 раз с лимитом 250 мс
и пять раз с лимитом две секунды. Это число попыток. Количество пакетов
в прогонах различается, поскольку передача продолжается до проверки
истории и очередей на всех трёх устройствах. По одной серии на версию
нельзя установить, насколько изменилась задержка.

Первый запуск Flutter на Windows может занять больше 75 с. Удалённый
скрипт ждёт первое приглашение до 120 с, координатор до 125 с. При
одновременном запуске это укладывается в 135 с ожидания на телефоне.
Для следующих меток лимит остаётся 75 с. Эти сроки относятся только
к работе стенда и не задают допустимую задержку звонка. 26 декабря в обоих
APK хеш библиотеки совпал с проверенной сборкой 3ac07cf7. В первом прогоне
истёк прежний срок ожидания приглашения. Во втором SSH отключился до первого
приглашения Windows. Увеличенный срок на Windows пока не подтверждён.

Для третьего физического устройства добавьте `--room-peer /путь/к/скрипту`.
Mac остаётся инициатором и работает с ADB. Скрипт получает имя временного
пакета Android, локальный адрес соседа с портом и открытым ключом и флаг
нагрузки. По аутентифицированному каналу без терминала пробросьте порт
соседа на локальный интерфейс удалённого компьютера и запустите там
`python -B -I tool/room_peer.py` из дерева проекта. Передайте три аргумента
через `XV_MESH_QA`, `XVEIL_YGG_UPLINK` (с сохранением ключа) и
`XV_ROOM_STRESS`. Для обмена метками JSON нужны stdin и stdout, для
диагностики используйте stderr. Укажите Flutter, временный каталог
и пути к сборкам на этом компьютере в `XV_MESH_WORKER`, `VEIL_FFI_DYLIB`,
`XVEIL_HV_DYLIB` и `XV_ROOM_RTP`. Последняя библиотека должна экспортировать
`room_receive` из `test/native/phone_room_probe.c`. Для `--room-codecs`
соберите DLL на Mac с MinGW-w64 командой
`bash tool/android_room_codecs.sh "$codecs" win64`. Скопируйте
`win64/room-codecs.dll` на выбранный тестовый диск, уберите переменную
`XV_ROOM_RTP` и задайте путь к DLL в `XV_RTP_PROBE` удалённого процесса.
Удалённая машина
выполняет роль 2. Проверяются все шесть направлений и оставшаяся пара
после выхода Android.

На стенде Windows 11 сначала проверьте свободное место на Y: или Z:.
Разместите там исходники, сборки, кеши и все временные файлы.
Для `TEMP`, `TMP` и `TMPDIR` задайте один закрытый каталог запуска.
Если нужна проверка прав корня, передайте проверенный отпечаток через
`XV_YGG_WINDOWS_RUNTIME_APPROVAL` только на время прогона без сохранения.

26.12.2026 BV6600Pro, Mac и Windows 11 работали через встроенный Yggdrasil
с общим изолированным соседом без реле Veil. На Veil 0.12.14 при постоянной
скорости дошли все 1 500 аудио- и 750 видеопакетов. После выхода Android
два компьютера остались в звонке. Когда начало действия нового сертификата
Windows опережало часы Mac примерно на четыре секунды, первая попытка
зашифровать ключ группы не удалась. Через 11 секунд истёк срок кеширования
неудачного поиска и повтор прошёл без ослабления проверки сертификата.
В этом нагрузочном прогоне дошло всё аудио, потерялись 183 из 750
видеопакетов. Размер видеопакетов рос от 814 до 1 188 байт без адаптации
битрейта. Синтетический RTP не проверяет камеры, микрофоны и интерфейс.

На тех же трёх устройствах с Veil 0.12.14 в режиме
`--room --room-stress --room-pressure` по шести направлениям дошли
все 1 500 аудио- и 750 видеопакетов без дублей. Размер аудиопакетов
растёт как прежде, частота отправки прежняя. Стенд имитирует постоянную
перегрузку и раз в секунду ставит отчёт в очередь. Контроллер группового
звонка ограничивает битрейт до 96 кбит/с. При 25 кадрах в секунду стенд
отправляет по 492 байта на видеопакет. Проверка не охватывает автоматику
обнаружения перегрузки, приём каждого отчёта демоном и работу кодека.

На неопубликованной версии Veil `3ac07cf7` на всех трёх устройствах
при постоянной скорости повторно дошли все 2 250 пакетов, звонок
между компьютерами сохранился. При нагрузке потерялись 185 видеопакетов.
Аудио дошло полностью.
Ни один компьютер в этом прогоне не записал `LIMIT tx_queue`. Отсутствие
предупреждения не гарантирует доставку всего RTP. Версию зависимости
в xVeil не меняли.

В отдельном прогоне `--discover` между BV6600Pro и Mac обмен подписанными
адресами через локальное реле Nostr занял 2,727 с. Передача файла размером
8 МиБ + 17 байт продолжилась с позиции 2 883 584 после перехода с USB
на мост Wi-Fi. Проверены повторное открытие хранилищ и отсутствие дублей.
Настройки Wi-Fi в ОС не менялись.

21.12.2026 при размере видеопакета 744 байта BV6600Pro и Mac потеряли
33 из 750 видеопакетов. В повторе с `VEIL_DIAG_SOURCE_CELLS=1` и
`VEIL_RT_TRACE=1` потерялись 11. На Mac из 500 отправляемых видеопакетов
489 получили допуск, у 11 истёк срок в очереди. В обоих случаях дошли
все 1 500 аудиопакетов. После ограничения битрейта в прогоне с диагностикой
все 500 видеопакетов Mac получили допуск, доставлены все 2 250 пакетов.
В повторе без трассировки также доставлены все 2 250 пакетов без дублей.
В журнале Veil остались предупреждения `LIMIT tx_queue`. В приложении
контроллер использует реальные измерения нагрузки и базовую частоту
15 кадров в секунду. Стенд проверяет расчёт битрейта и зашифрованную
передачу тестовых пакетов. Адаптацию кодера нужно проверять отдельно.

Команда `python3 -B tool/android_mesh_stand.py --live-call --wifi MAC_LAN_IPV4`
обрывает USB во время видеозвонка. Стенд ещё шесть секунд удерживает
новый путь закрытым. Оба устройства продолжают отправлять
пробные аудио- и видеопакеты. После восстановления сессии по подписанному
адресу каждое меняет длины пробных пакетов. Оба должны получить новые
пакеты в том же звонке на исходном медиаканале. Измеряется максимальный
интервал между уведомлениями о приёме пробных пакетов на каждом устройстве,
включая время переключения пути стендом. Во время обрыва допустимы потери.
До и после переключения проверяется полная доставка пятисекундной серии
в обе стороны. Обратный голосовой вызов идёт по Wi-Fi. Стенд запускает
CallService и нативный зашифрованный канал с тестовым контроллером медиа.
Стенд передаёт события потери сети и появления Wi-Fi через networkChanged.
Службы звонков на обеих сторонах получают события сети и допуска сессий
от транспорта. Проверка не охватывает WebRTC, перезапуск штатного
медиадвижка и получение уведомлений от ОС Android.

21.12.2026 до изменения поиска пути BV6600Pro и Mac восстановили видео
примерно через 17 секунд. Во время обратного звонка связь снова пропала,
звонок завершился по тайм-ауту. В первом прогоне с повторным поиском пути
пауза составила 21,225 с на Mac и 21,223 с на Android. При повторе
получились 19,731 и 19,709 с соответственно. В обоих случаях соединение
открывал Mac. При каждом переходе одна попытка завершилась по тайм-ауту.
В каждом прогоне обе стороны проверили 750 пакетов видеозвонка и 250 пакетов обратного голосового
вызова. При тайм-ауте локального запроса состояния стенд ждёт успешного
ответа в пределах общего срока проверки. Сам тайм-аут не подтверждает
разрыв связи. Верхняя граница времени восстановления пока неизвестна.

При смене сети встроенный узел возобновляет попытки подключения к
настроенному соседу с закреплённым ключом. Команда не содержит адреса.
Повторная потеря сети отменяет команду в очереди. Старые версии процесса
отклоняют команду и сохраняют обычный график подключения. Команда
`python3 -B tool/yggdrasil_ng_stand.py --retry-uplink` проверяет три отказа
подряд, отклонение команд с заполненными полями адреса и порта и
подключение в течение трёх секунд после корректной команды.

Если отключается только сосед, ОС может не сообщить о смене сети.
У работающего встроенного узла пауза между попытками подключения к
единственному настроенному соседу растёт до 20 секунд. Установление
соединения и восстановление сессии занимают дополнительное время.
22.12.2026 после трёх отказов подключение по команде заняло 0,75 с.
Команда `python3 -B tool/yggdrasil_ng_stand.py --retry-backoff` возвращает
соседа после пяти отказов без сигнала ОС. На подключение вместе с
рукопожатием отводится 25 с. На том же стенде оно заняло 20,06 с.

После возврата соседа xVeil заново проверяет допуск для разрешённых
исходящих подключений, даже если адрес устройства остался прежним.
Повторная попытка не ждёт ответа на запрос статуса из предыдущей сети.
Если подключение уже передано нативному узлу, xVeil ждёт его завершения,
учитывает только последний возврат сети и снова проверяет разрешение на
прямую переписку. На macOS это проверяется командой
`TMPDIR=/private/tmp/ flutter test --no-pub --dart-define=XVEIL_YGG_UPLINK=stand test/p2p_endpoint_service_test.dart --plain-name 'returning uplink'`.
Тест имитирует смену доступности соседа и задержку ответа. Время
восстановления внутри Yggdrasil измеряется отдельно.

21.12.2026 в двух прогонах с уведомлениями о смене сети сохранились
исходный звонок и медиаканал. Время указано в миллисекундах. Подключение
к соседу и допуск сессии отсчитываются от события Wi-Fi на Android.
Паузы между пакетами включают шесть секунд принудительного отключения.

| Кто открыл TCP | Подключение к соседу | Допуск сессии | Макс. пауза на Mac | Макс. пауза на Android |
|---|---:|---:|---:|---:|
| Mac | 649 | 4233 | 11617 | 11440 |
| Android | 1053 | 4346 | 11396 | 11469 |

В каждом прогоне оба устройства проверили по 750 пакетов видеозвонка
и 250 пакетов обратного голосового вызова. Между этими прогонами одна
попытка прервалась до звонка при обнаружении через Nostr. Тестовое
приложение Android повторило запуск, соединение WSS сбросилось.
Причина не установлена.

Для личного облака на двух физических устройствах запустите тот же стенд
с `--cloud --wifi MAC_LAN_IPV4`. По adb передаются приглашения и идентификатор
группы устройств. Подписанный снимок группы передаётся по Veil. На обоих
узлах запрещены прямые потоки обычных контактов. Android читает заметку с
Mac, без связи ставит правку на 512 КиБ + 15 байт в очередь и отправляет
после восстановления связи. Mac сверяет весь текст и единственную актуальную
версию. Android проверяет отсутствие невыбранного файла, включает выборочную
репликацию и после повторного открытия зашифрованного хранилища сверяет
1 МиБ + 17 байт. На обеих сторонах проверяются пустые очереди и отсутствие
сообщений в личном чате. Mac исключает телефон из группы устройств и создаёт
новую версию заметки. Стенд передаёт по adb только идентификатор содержимого.
Mac должен получить и отклонить подписанный запрос телефона в действующей
сессии. На телефоне остаётся прежняя версия. Сканирование QR-кода, поиск
через Nostr и отзыв ключа в документе личности проверка не охватывает.

С параметрами `--cloud-restart --wifi MAC_LAN_IPV4` стенд принудительно
останавливает временный пакет Android, пока правка находится в очереди.
После завершения процессов приложения и узла новые процессы открывают
прежний зашифрованный профиль без связи. До восстановления Wi-Fi стенд
сверяет идентификаторы записей очереди, устройства, группы и заметки,
адрес Yggdrasil и текст правки. Повторной привязки и повторного сохранения
правки нет. Тест использует прежнее приглашение Mac и проверяет членство
перед подключением. Mac остаётся запущенным, получает сохранённую версию
и завершает описанные выше проверки файла и исключения устройства.

При сохранении объекта облака адаптер группы устройств дожидается локальной
попытки записи в журнал и очередь. Ожидания связи с другим устройством нет.
При недоступности репликации локальный индекс остаётся доступен. Тест
`--cloud-restart` охватывает остановку при наличии места в очереди.

С параметрами `--cloud-pressure --wifi MAC_LAN_IPV4` стенд заполняет
очередь Android до правки. Один запрос синхронизации с пробелами после
JSON занимает 256 фрагментов до итогового подтверждения. Стенд сверяет
все идентификаторы после перезапуска без связи. Mac запрашивает
синхронизацию один раз. Android должен оставить запрос без подтверждения
при полной очереди и принять тот же запрос при автоматическом повторе
после освобождения места. Оба сценария не охватывают потерю питания
во время записи и выбор сети самой ОС.

21.12.2026 стенд на BV6600Pro и Mac прошёл эту проверку за 4:06 без реле
Veil. Сохранились все 257 идентификаторов, включая 256 фрагментов.
Mac получил одну новую версию заметки. Обе очереди опустели.

Команда `python3 -B tool/android_mesh_stand.py --devices --wifi MAC_LAN_IPV4`
проверяет журнал группы устройств после перезапуска без связи. Mac добавляет
открытый ключ телефона во временный документ личности и передаёт выбор языка.
Android отключает реакции без связи. Стенд сверяет очередь до запуска обмена,
проверяет обе настройки в заново открытом журнале и ждёт доставки изменения
с телефона на Mac.

После репликации файла Mac отзывает ключ телефона и проверяет подписанную
запись об отзыве. Пока телефон ещё числится в группе, Mac должен отклонить
новый подписанный запрос того же файла. После исключения из группы телефон
запрашивает новую версию заметки. Проверка охватывает новые выдачи доступа
и локальный документ Mac. Публикация в реестре, удаление уже полученных
данных и экран настроек в неё не входят.

Команда `python3 -B tool/android_mesh_stand.py --history --wifi MAC_LAN_IPV4`
проверяет штатные обработчики групп и синхронизации устройств. Перед
привязкой Mac записывает принятый закреплённый контакт с именем на кириллице,
два входящих сообщения, время и позицию чтения, одну запись о видеозвонке.
Android сверяет диалог, журнал звонков и язык. Без связи телефон отключает
реакции. Стенд принудительно останавливает пакет и повторяет сверку до
возврата Wi-Fi. Во время обрыва Mac добавляет третье сообщение прямо в
хранилище. Телефон запрашивает историю этого диалога. Позиция чтения должна
остаться на втором сообщении, а Mac должен применить настройку реакций.
Android проверяет, что непрочитанным осталось только третье сообщение,
отмечает диалог прочитанным, переименовывает контакт и добавляет запись об
исходящем аудиозвонке со статусом «Занято». Mac должен получить все три
изменения. После повторного открытия зашифрованного хранилища Android
проверяются три разных сообщения, две записи звонков и отсутствие
непрочитанных сообщений. Обе записи звонков тестовые. На Mac используется
имитация хранилища настроек, на Android работают настройки тестового пакета.
Нажатия в интерфейсе, камера и микрофон в эту проверку не входят.

21.12.2026 расширенный прогон на BV6600Pro и macOS занял 2:35.
После перезапуска соединение инициировал Android. Четыре попытки
установить сессию Veil завершились по тайм-ауту. Примерно через минуту
после первой попытки связь восстановилась автоматически, без повторной
отправки вручную и без реле Veil. Теперь стенд замеряет время от сообщения
о готовности адреса после восстановления связи до подтверждения допуска
в сессию Veil на Android. Запуск приложения и подключение Wi-Fi в замер
не входят.

Команда `python3 -B tool/yggdrasil_ng_stand.py --restart-dialer` на macOS
с Docker проверяет транспорт отдельно от сессии Veil. Два встроенных узла
подключены к изолированному соседу. Стенд дважды завершает процесс
инициатора и через 22 секунды запускает его с той же идентичностью.
Принимающий узел продолжает работать. На каждое подключение отводится
до девяти попыток по десять секунд. У каждой попытки своя метка. Получение
устаревших данных или отсутствие ответа означает ошибку.

Для проверки обычной сборки без запросов состояния выполните
`python3 -B tool/yggdrasil_ng_stand.py --restart-dialer --repeat`,
затем повторите с `--restart-listener`. В каждой серии обязательны пять
перезапусков после отключений на 22 секунды. В лимит десяти секунд входят
запуск процесса, подключение к соседу, настройка адаптера и обмен данными.
Быстрый ответ в следующей попытке не отменяет превышение лимита.
26.12.2026 все десять перезапусков прошли с первой попытки. Самый долгий
перезапуск инициатора занял 4,83 с, из них 3,83 с на обмен. Для принимающей
стороны максимум составил 4,17 с, из них 3,16 с на обмен. Изолированная
проверка TCP не включает допуск Veil.

26.12.2026 в дополнительных проверках обычного узла xVeil `66f7e325f`
с Yggdrasil-ng 0.3.2 два перезапуска инициатора заняли 70,12 и 80,14 с.
Для сравнения 0.3.2 и [0.3.3](https://github.com/Revertron/Yggdrasil-ng/releases/tag/v0.3.3)
использовали одинаковый код xVeil, одни и те же одноразовые профили
в отдельных сетях и две топологии. На каждой версии один из двадцати
перезапусков превысил десять секунд. Медленные обмены заняли 71,54 и
78,44 с соответственно. В обоих случаях после повтора пришла только
актуальная метка. Обновление маршрутизации не гарантирует быстрого
восстановления сессии. Время обмена TCP здесь не включает запуск узла.

В отдельной серии с диагностикой на 0.3.3 уложились в лимит 19 из 20
перезапусков. Один обмен занял 80,15 с. Оба узла видели маршрут, но у
инициатора отсутствовала сессия, а счётчик принятых байтов у получателя
не менялся при повторах. Даже после доставки стенд считает прогон неудачным.

Команда `python3 -B tool/yggdrasil_ng_stand.py --restart-dialer --probe --repeat`
проверяет пять отключений по 22 секунды с одним работающим принимающим
узлом. В семи байтах запроса указаны номера перезапуска и попытки.
Устаревший запрос сразу прерывает тест. Медленное восстановление остаётся
в выборке даже после успешного повтора. Если хоть одна отправка после
перезапуска заняла более десяти секунд, серия заканчивается ошибкой.
Отдельно выводятся максимумы от начала подключения и от запуска процесса
до ответа. Первичное подключение и заданная пауза в замер не входят.
Поле depth показывает глубину адресата в дереве маршрутизации.
У корня глубина нулевая. Отсутствие пути обозначается полем path=absent.

26.12.2026 четыре изолированные пары прошли 20 таких перезапусков
за 1,45–2,16 с на подключение без повторов. Два принимающих узла видели
глубину один, два других — два. На всех четырёх сессии прожили больше
минуты. В отдельной серии из пяти перезапусков максимальное время от
начала подключения составило 2,16 с, от запуска процесса — 3,18 с.
Этот результат не исключает редких задержек из прежних прогонов.

В обоих направлениях перезапуска можно заменить `--probe --repeat` на
`--probe --fixed`. Оба узла должны сохранять исходные позиции в одном
переходе от изолированного корня. После каждого ответа или тайм-аута
в десять секунд стенд получает список активных соединений корня. Каждый
узел сверяет свою позицию и сохранённый путь к соседу с данными корня.
В журнал попадают только результаты сравнения. Расхождение после
успешного обмена прерывает тест. При тайм-ауте стенд фиксирует состояние
обеих сторон до повтора. Время запуска входит в лимит каждого из пяти
перезапусков. Между замерами маршрут может меняться.

26.12.2026 на девяти изолированных парах с первой попытки прошли все
30 перезапусков инициатора и 15 перезапусков принимающей стороны.
Максимумы от запуска до ответа составили 3,17 и 5,18 с соответственно.
При всех 54 обменах с учётом первых соединений данные обеих сторон
совпали с данными корня. Долгая задержка в этой серии не повторилась.
Обычная сборка отклонила оба диагностических запроса в `--retry-uplink`.

Запустите `python3 -B tool/yggdrasil_ng_stand.py --restart-dialer --probe --cached`
и повторите с `--restart-listener`. Оба узла подключаются к одному
изолированному соседу, который остаётся корнем дерева. Перед каждой
из пяти остановок на 22 секунды стенд закрывает прикладной поток
и ждёт конца данных на другом конце. Перед запуском процесса, перед
подключением адаптера и после ответа работающий узел должен видеть
прежний маршрут. Возраст сессии должен учитывать время отключения
и не уменьшаться. Отсутствие маршрута или сессии означает ошибку.
От запуска процесса до ответа на семибайтовый запрос допускается
десять секунд. Между замерами доступность маршрута не проверяется.

26.12.2026 в итоговых сериях все пять перезапусков инициатора и пять
перезапусков принимающего узла прошли с первой попытки. От запуска до
ответа прошло 1,15–2,57 с и 1,78–5,18 с соответственно. В отдельном
прогоне после аварийной остановки перед перезапуском у принимающего
узла осталась сессия возрастом 22,12 с, но маршрут исчез. Этот прогон
в результаты для сохранённого маршрута не включён. Причина прежних
минутных задержек при аварийных остановках остаётся неясной. Проверяется
только TCP встроенного узла до допуска Veil и обработки очереди сообщений.

Для аварийного завершения процесса при открытом соединении замените
`--probe --cached` на `--probe --abrupt` в любом направлении. Второй узел
держит сокет открытым ещё 15 секунд. Через следующие семь секунд стенд
перезапускает процесс. До запуска или подключения адаптера маршрут
может исчезнуть. Счётчик возраста сессии должен учитывать весь простой.
Стенд сразу инициирует соединение. За десять секунд от запуска процесса
он должен получить ответ с номером текущей попытки и затем проверить
совпадение координат с исходными.

26 декабря 2026 года перед всеми десятью запусками маршрут отсутствовал.
Перед подключением адаптера он всё ещё отсутствовал в семи случаях.
Все ответы пришли с первой попытки. От запуска до ответа прошло
3,16–3,18 с при пяти перезапусках инициатора и 1,77–5,16 с при пяти
перезапусках принимающей стороны. После каждого ответа второй узел видел
прежние координаты. Причина задержки в 73,19 с остаётся неизвестной.
Время восстановления очереди отправки Veil здесь не измерялось.

Выполните `python3 -B tool/yggdrasil_ng_stand.py --restart-dialer --probe --pending`,
затем повторите с `--restart-listener`. После завершения процесса на одной
стороне вторая записывает 14 336 байт в прежний поток. За первую секунду
адаптер должен передать узлу минимум два пакета. Перед запуском через
22 секунды старый поток должен оставаться открытым без ответа.
Новая служба должна получить только метку текущей попытки. Для каждого
из пяти перезапусков допускается до десяти секунд от запуска до ответа,
включая ожидание закрытия старого потока. Тест проверяет TCP отдельно
от сохранённой очереди Veil.

26.12.2026 после каждого из десяти перезапусков с неподтверждённой
записью пришла метка первой попытки. За первую секунду каждого обрыва
адаптер передал узлу восемь пакетов. От запуска до ответа прошло до 9,38 с
у инициатора и до 8,77 с у принимающей стороны. Во второй серии закрытие
старого потока заняло 3,99–6,99 с, а новый обмен не более 0,77 с. Эти
замеры не объясняют прежнюю задержку в 73,19 с.

Команда `python3 -B tool/yggdrasil_ng_stand.py --restart-listener`
перезапускает принимающий процесс. Инициатор сохраняет исходный локальный
порт, сетевой адрес и разрешение для собеседника. Заново подключается
только принимающая сторона. В обоих вариантах запроса и ответа проверяются
номера перезапуска и попытки. Несовпадение завершает тест с ошибкой.
Параметры `--probe --repeat` включают описанную выше серию из пяти
перезапусков с проверкой времени восстановления.

В режиме `--restart-listener --probe --live` при двух перезапусках с паузой
в одну секунду старый локальный клиент остаётся подключённым. После каждого
перезапуска запись в старый сокет должна привести к EOF за десять секунд
без открытия нового соединения со службой. Это время измеряется отдельно.
Новый клиент через тот же порт должен передать все 65 560 байт приветствия
с первой попытки. 26 декабря 2026 года старый сокет закрылся за 3,44 и
4,39 с, обмен на новом занял 0,22 и 0,21 с. В проверке быстрого перезапуска
инициатора обмен занял 0,16 и 2,15 с. Здесь проверяется TCP через одного
изолированного соседа. Установка сессии Veil, смена мобильной сети
и доставка очереди приложения в эти замеры не входят.

Для обоих направлений перезапуска добавьте к команде `--probe --live --move`
или `--probe --live --late`. Стенд оставляет открытым сокет приложения на
работающей стороне. Требуются EOF на старом сокете, новое подключение к
службе и точное совпадение всех 65 560 байт приветствия с номером текущей
попытки. В лимит десять секунд входят запуск процесса, настройка адаптера,
завершение старого соединения и ответ. Предварительного пустого подключения
нет. Проверяется TCP встроенного узла до допуска Veil и обработки очереди
приложения.

* `--live --move` после секундной паузы меняет позицию узла в дереве на
  той же глубине один. После обмена работающая сторона должна подтвердить
  смену маршрута. 26.12.2026 четыре перезапуска на изолированном стенде Mac
  заняли 1,86–5,63 с от запуска до ответа.
* `--live --late` оставляет узел на прежнем месте после паузы 55 секунд.
  До запуска на работающей стороне нужна сессия возрастом не менее 55 секунд.
  Маршрут проверяется перед запуском и перед подключением адаптера.
  Во время обрыва маршрут может исчезнуть при сохранённой сессии.
  После обмена координаты маршрута должны совпасть с исходными.
  26.12.2026 четыре перезапуска заняли 4,27–6,61 с от запуска до ответа.
  Во всех случаях маршрут в обеих контрольных точках отсутствовал.
  Перед запуском возраст сессии составил 55–116 с. При обоих перезапусках
  принимающей стороны старый сокет сразу вернул EOF. Прежняя минутная
  задержка при непрерывно известном маршруте здесь не воспроизведена.

Команда `python3 -B tool/yggdrasil_ng_stand.py --restart-dialer --probe --live`
перезапускает инициатора через секунду. Старый сокет службы остаётся
открытым. После первого перезапуска стенд также устанавливает и отменяет
пустое TCP-соединение. Эти действия не должны затронуть службу.
Новый кадр размером 65 560 байт должен прийти на новый сокет с первой
попытки за десять секунд, а старый сокет должен закрыться. Замер начинается
с попытки передачи данных и исключает запуск узла и пустое подключение.

До исправления оба быстрых перезапуска заняли по 28,49 с, хотя пакеты
шли в обе стороны. Теперь инициатор выбирает динамический исходящий порт.
Принимающий узел до десяти секунд допускает одно дополнительное подключение
того же разрешённого участника к той же службе. Старое соединение сменяется
только после установки нового и получения данных. Проверка допуска Veil
сохраняется. Это исправляет задержку из-за старого TCP-соединения.
Задержка при отсутствии трафика в самой сети Yggdrasil исследуется отдельно.

26.12.2026 все шесть быстрых перезапусков за три прогона прошли с первой
попытки. После пустого подключения обмен занял 0,16–0,17 с, без него —
1,58–2,65 с. Отдельно `bash tool/nostr_stand.sh --ng --auto --file`
на Veil 0.12.14 нашёл маршрут с нуля за 1,83 с. Групповое вложение
и квитанция проверены без реле Veil, с локальным реле Nostr.

При паузе в 22 секунды со штатной меткой в семь байт восстановление
заняло 1,46 с и 62,20 с (шесть тайм-аутов). Дошла только актуальная
метка. Отдельный прогон с максимальным кадром занял 1,56 с и 2,29 с.
Зависимость времени восстановления от размера данных не установлена.

С параметром `--restart-dialer --probe` стенд отдельно собирает процесс
с диагностикой. Только эта сборка принимает локальный запрос о состоянии
единственного разрешённого собеседника. После тайм-аута или успешного
обмена стенд сравнивает маршрут с последним известным и выводит возраст
сессии и счётчики передачи и приёма. При исчезновении маршрута предыдущее
наблюдение сохраняется. Маршрут и сессия проверяются по отдельности.
Координаты маршрута, ключи, адреса и данные приложения в журнал не попадают.
Обычная сборка отклоняет этот запрос в `--retry-uplink`.

Для метки в семь байт используйте `--restart-dialer --probe --short`.
Стенд считает пакеты IPv6, переданные адаптеру Yggdrasil и принятые
фильтром адресов и портов перед обработкой TCP. Счётчики пакетов относятся
ко всему процессу, байтов — к текущей сессии. 26.12.2026 два из десяти
перезапусков заняли 59,99 и 60,01 с. За 50 с инициатор передал адаптеру
50 пакетов, но сессия отправила ноль байт. Приём у второй стороны не рос.

При зависании рукопожатия через соседа инициатор теперь проверяет таблицу
маршрутов на 2-й, 5-й и 8-й секундах. Для восстановления привязки подходит
только ключ, которому соответствует точный IPv6-адрес разрешённого узла.
Обычный поиск пути сохраняется. Права узлов и доступ к службам не меняются.

Команда `python3 -B tool/yggdrasil_ng_stand.py --restart-dialer --probe --cold-map`
создаёт отдельный исходящий адаптер, который пропускает уведомления о пути.
Приём и проверка адреса источника работают как обычно. Каждое подключение
должно доставить актуальную метку с первой попытки за десять секунд.
До исправления первая попытка истекла при известном пути и десяти
переданных адаптеру пакетах. После исправления подключение и два перезапуска
заняли 2,12, 2,15 и 2,16 с. Так воспроизведена одна причина задержки.
У остальных зафиксированных ранее тайм-аутов могут быть другие причины.

Для `python3 -B tool/yggdrasil_ng_stand.py --restart-dialer --probe --reroute`
нужен Python с `cryptography` версии 40 или новее. При двух перезапусках
инициатора стенд сначала добавляет, затем убирает узел без доступа к
приложению. Корень дерева меняется, ключи участников и их сосед остаются
прежними. До первого подключения принимающий узел должен увидеть новый
путь за девять секунд после появления связи с соседом. Стенд проверяет
глубину пути 1 → 2 → 1, затем отдельно требует доставить актуальную метку
за одну десятисекундную попытку. В штатной сборке запроса статуса нет.
26.12.2026 принимающий узел увидел изменения через 0,52 и 1,03 с.
Каждый последующий обмен занял 2,16 с. Редкую задержку при известном
маршруте без сессии этот прогон не объясняет.

Выполните `python3 -B tool/yggdrasil_ng_stand.py --restart-dialer --probe --move`,
затем повторите с `--restart-listener` вместо `--restart-dialer`.
Оба узла остаются на расстоянии одного перехода от корня дерева. При
первом отключении к сети присоединяется дополнительный узел, при втором
добавляется ещё один. Первый уходит только после возврата рабочего узла,
чтобы корень не назначил ему прежнюю позицию. Перед добавлением узла
стенд по списку соседей корня проверяет, что старое соединение исчезло,
а оставшийся узел сохранил свою позицию. После обмена стенд проверяет,
что перезапущенный узел действительно сменил позицию. До каждого соединения
работающая сторона должна увидеть смену маршрута при той же глубине.
На запрос и ответ с метками текущей попытки отводится десять секунд.
26.12.2026 на 0.3.3 смена пути заняла от 0 до 2,04 с, четыре обмена
заняли от 1,46 до 2,16 с.

С открытым потоком (`--live --move`) оба перезапуска инициатора прошли.
При перезапуске принимающего узла результат нестабилен. В одном случае
спустя десять секунд старый локальный поток оставался открытым. В этот
момент оба узла не видели маршрута. Стенд отличает этот тайм-аут от
ответа в старом потоке и подключения к сервису до новой попытки.
26.12.2026 с независимой проверкой позиции восемь перезапусков
инициатора заняли 1,86–7,89 с от запуска до ответа, а шестнадцать
перезапусков принимающего узла заняли 2,78–5,72 с. Все уложились
в десять секунд. Восстановление на прежнем маршруте проверяется отдельно.

С параметром `--late` после `--move` простой длится не менее 55 с вместо
22 с. Попытка соединения начинается сразу после подключения адаптера
перезапущенного узла. Отдельного ожидания смены пути нет. Новый маршрут
у работающей стороны проверяется после обмена с тем же лимитом в десять секунд.
На 0.3.3 все четыре обмена после простоя 55 с заняли от 1,46 до 2,16 с.

26.12.2026 в двух прогонах с длительным простоем и прежним периодом
проверок 36 с первый перезапуск инициатора дал 9,75 и 9,62 с. Второй
в обоих случаях превысил десять секунд. Инициаторы передали по десять
пакетов без установления сессии. Один принимающий узел видел изменённый
путь, второй не видел маршрута. При периоде проверок 54 с три пары прошли
все шесть перезапусков за 0,76–2,16 с на обмен. Ещё одна пара доставила
верные данные, но путь остался прежним. Этот прогон не прошёл проверку
смены маршрута и в результат не включён. До изменения четыре перезапуска
принимающей стороны после длительного простоя дали 3,17–4,16 с.
На других маршрутах минутная задержка по-прежнему возможна.

После исправления все шесть перезапусков штатной сборки заняли 1,46–2,16 с.
С параметром `--short` семь из восьми перезапусков заняли 1,45–2,19 с.
Один занял 70,12 с. На шести замерах с шагом в десять секунд инициатор
видел маршрут без сессии, а принимающий узел сохранял старую сессию.
На седьмом тайм-ауте возраст обеих сессий составил 0,09 с. Дошла только
актуальная метка. Задержка при известном пути без сессии пока не устранена.

26.12.2026 с меткой из семи байт связь восстановилась за 1,46 и 73,20 с.
Во втором случае принимающий узел сохранял исходную сессию в течение
шести тайм-аутов. При седьмой проверке и маршрут, и сессия отсутствовали.
После восстановления маршрут совпал с прежним. Возраст сессии составил
1,67 с у получателя и 72,15 с у инициатора. Причину задержки установить
по этим данным нельзя.

Теперь в режиме `--probe` каждая уникальная метка дополнена до 65 560 байт.
Это максимальный размер начального кадра Veil 0.12.14 с заголовком в 24 байта.
До установки TCP-соединения в сети Yggdrasil адаптер принимает один такой
кадр и замечает закрытие сокета даже при полном буфере. Лишний байт
завершает только эту попытку. На установленное соединение лимит не действует.
До исправления в `--test-policy` отмена после 16 КиБ данных не освобождала
соединение за 500 мс.
В двух опытах 26.12.2026 с максимальным размером кадра после перезапуска
потребовалось 1,56/2,24 с и 1,56/2,26 с без тайм-аутов. Для воспроизводимой
проверки отмены стенд теперь сначала завершает запись полного кадра при
отключённом приёме на другой стороне. Он ждёт закрытия локального соединения
до трёх секунд, затем включает приём и побайтно сверяет следующую метку.
Проверка с отменой прошла, перезапуски заняли 1,56 и 2,26 с.
Это не исключает минутных задержек восстановления сети.

На принимающем узле может потеряться последнее подтверждение при
установке TCP-соединения. В `--test-policy` после двух незавершённых
попыток с разных портов следующее соединение закрывалось без доставки.
Тест на двух изолированных узлах проверяет данные нового клиента в течение
пяти секунд. Заменить незавершённое соединение можно только после того,
как smoltcp примет новый SYN от разрешённого узла на тот же порт службы.
Для замены действующего соединения по-прежнему нужны данные.
Этот тест проверяет TCP. Время восстановления маршрута Yggdrasil
измеряется отдельно.

22.12.2026 обычная сборка восстановила обмен за 1,46 и 62,18 с. В двух
прогонах с диагностикой первый перезапуск занял 1,46 с, второй 74,19 и
73,25 с. Во время повторных десятисекундных тайм-аутов инициатор видел
маршрут и сессию, но оба счётчика оставались нулевыми. Счётчик приёма
у собеседника не менялся. Запрос обратного пути по полному известному
ключу маршрутизации оставил задержки в 59,98 и 74,19 с. Экспериментальную
правку убрали. Причина долгого ожидания остаётся открытой.

Команда `python3 -B tool/yggdrasil_ng_stand.py --restart-listener --probe --reroute`
меняет дерево при перезапуске принимающего узла. Инициатор сохраняет
прежний локальный порт. До исправления вторая смена маршрута дважды
завершалась ошибкой. В прогоне с диагностикой путь отсутствовал все
девять секунд. 26 декабря 2026 года после исправления в двух прогонах
первая смена обнаружена за 0,52 и 0,26 с, вторая за 1,02 и 1,03 с.
Во всех четырёх случаях актуальная метка вернулась с первой попытки.
Штатная сборка без диагностики также прошла по два отключения на 22 с
с каждой стороны. После перезапуска инициатора обмен занял 1,46 и 2,16 с,
при перезапуске принимающего узла оба раза по 3,16 с. Во встроенном
режиме без реле Veil три профиля прошли проверки WebRTC с обрывом связи,
отключением микрофона, выходом из звонка и обменом сообщениями.

После разрыва установленного соединения через соседа обе стороны могут
проверять наличие пути к разрешённому собеседнику до 12 раз. Инициатор
проверяет путь каждые три секунды. На принимающей стороне первые шесть
проверок идут через три секунды, остальные шесть — через шесть секунд.
Это увеличивает период ожидания с 36 до 54 секунд при том же числе запросов.
Проверки прекращаются при появлении маршрута или отзыве
доступа. На стороне инициатора новый локальный клиент имеет приоритет
перед поиском пути. Дополнительное подключение к службе не открывается.
При наличии маршрута сессия Yggdrasil всё ещё может задержаться.

При установке TCP-соединения через соседа или ожидании подтверждения
отправленных данных узел может заново запросить уже известный маршрут.
Первый запрос отправляется после двух секунд без продвижения, ещё два
возможны с интервалом в три секунды. При сокращении очереди TCP или
переходе в режим ожидания счётчик сбрасывается. Запрос касается только
ранее разрешённого адреса. Доступный порт и правила фильтрации остаются
прежними. Расписание попыток и изоляцию узла проверяет команда
`python3 -B tool/yggdrasil_ng_stand.py --test-policy`.

22.12.2026 повторная проверка заняла 1,46 и 73,19 секунды. В эксперименте
узел продолжал запрашивать обратный путь до 36 секунд даже при наличии
маршрута в кеше. В четырёх изолированных прогонах четыре перезапуска
заняли 1,46–2,16 секунды, ещё четыре — 60,00–60,15 секунды. Во всех случаях
пришла только метка актуальной попытки. Дополнительные запросы убрали,
поскольку они не устранили задержку. После перезапуска собеседника связь
может восстанавливаться дольше минуты.

22.12.2026 на изолированном стенде попробовали однократное обновление
маршрутов при первой задержке исходящего TCP-соединения. Восстановление
заняло 63,19 и 2,16 секунды. В первом случае потребовалось шесть повторов.
Оба раза пришла только актуальная метка. Экспериментальное обновление
убрали. В настройках конфиденциальности статус встроенного узла показывает
связь с соседом и предупреждает о возможной задержке связи с собеседником.

21.12.2026 в трёх изолированных прогонах пять из шести перезапусков
заняли 1,45–3,16 секунды. Один занял 73,19 секунды после семи тайм-аутов.
Дошла только метка актуальной попытки. Проверка истории на BV6600Pro
с подключением со стороны macOS прошла за 1 минуту 41 секунду. До
сообщения Android о готовности адреса две попытки завершились по
тайм-ауту. После сообщения допуск занял 5,86 секунды. Облако прошло
проверку между двумя встроенными узлами и в паре с системным Yggdrasil
0.5.15 в изолированном контейнере.

На macOS выполните `python3 -B tool/yggdrasil_ng_stand.py --auto --bundle /path/to/xveil.app --lock`.
Нужны Docker и подписанная сборка со встроенным узлом. Тест виджета Flutter
открывает временный скрытый том и запускает узел с изолированным соседом.
После нажатия кнопки блокировки в меню тест задерживает ответ службы
уведомлений. Пока том открыт, проверяет запрет объявления адреса и выход
процесса по PID. После ответа проверяет состояние блокировки, результат
остановки и закрытие хранилища. Контроллер начинает работу с открытым
профилем, службы VPN, фоновой работы и уведомлений заменены тестовыми.
21.12.2026 проверка прошла с подписанным процессом Debug и текущим Dart.
Блокировка только экрана сохраняет сессию для уведомлений. Фоновая работа
на телефоне требует отдельной проверки.

Для проверки профилей на macOS задайте пути к совместимым библиотекам
в `VEIL_FFI_DYLIB` и `XVEIL_HV_DYLIB`, затем запустите
`python3 -B tool/yggdrasil_ng_stand.py --profiles`. Три экземпляра
RealVeilStack открывают разные скрытые тома и запускают отдельные процессы.
Ключ каждого узла передаётся по stdin. Защита ключа при хранении зависит
от режима профиля. У профиля один адрес, у каждого из двух соседей своя
очередь пакетов и TCP-сессия. Лимит в 32 соседа и освобождение места при
ошибке подключения проверяются отдельно от передачи данных.

Стенд локально соединяет три узла попарно. Для шести одновременных личных
сообщений проверяются отправитель, одна копия у получателя и подтверждение
доставки. В ранних прогонах при холодном старте отдельные сообщения
терялись при однократной отправке через транспорт. Проверка с очередью
приложения не гарантирует доставку с первой попытки.

Владелец создаёт группу, публикует сообщение, отключает Yggdrasil и
закрывает профиль. У двух участников должна пропасть только связь с
владельцем. Они обмениваются сообщениями. После повторного открытия
владелец подключается к прежним портам участников, дважды запрашивает
синхронизацию и публикует ещё одно сообщение. Во всех трёх историях
должны быть одни и те же четыре сообщения без дублей. Проверяются
повторный запуск по прежнему адресу, остановка процессов, запрет P2P,
сбой при старте и изоляция адресов. Автоматическое соединение разных
физических устройств и запуск на телефоне требуют отдельной проверки.

Для Windows задайте в окружении сборки `XVEIL_YGG_UPLINK` с адресом
разрешённого соседа в формате `IPv4:порт#ключ`. Публичный ключ содержит
64 шестнадцатеричные цифры в нижнем регистре. Команда
`python builder.py windows --debug` передаёт настройку Flutter и помещает
`xveil-yggdrasil.exe` и `xveil-yggdrasil-LICENSE.txt` рядом с `xveil.exe`.
Сборщик сверяет архитектуру обоих исполняемых файлов. При сборке без
настройки он убирает оба файла узла. Прямой вызов Flutter пропускает
эту операцию. xVeil ищет узел только рядом со своим исполняемым файлом.
Для работы нужны разрешения профиля и участников.

22 декабря сборка MSVC на Windows 11 x64 прошла 10 нативных тестов.
Для проверки архитектуры при упаковке использован готовый исполняемый
файл клиента. Упакованный узел побайтно совпал с новой сборкой Cargo.
На Windows 10 и 11 x64 проверены этот узел и отдельная сборка MinGW.
Каждый ПК соединялся с Mac через изолированного соседа в локальной сети
с закреплённым ключом. Стенд передавал случайные ключевые данные и порт
локальной службы через stdin, проверял отказ для неизвестного маршрута
и разрешал обмен между двумя адресами сети на TCP 9000. Mac передавал
262 161 случайный байт и побайтно проверял ответ в обратном порядке.
Обе стороны закрыли маршруты и завершили процессы при закрытии каналов.
В первых попытках вспомогательный процесс PowerShell зависал на чтении
stdin. В успешных прогонах он получал свою роль из локального файла.

На Windows 11 x64 в тесте Flutter с тремя профилями при пустом окружении
иногда не запускался узел или не открывался порт. После передачи узлу
только `SystemRoot` прошли три прогона подряд. Чаты работали во всех
шести направлениях. Пока владелец был отключён, два участника продолжали
переписку. После двух запросов синхронизации у всех было ровно четыре
сообщения. После полного перезапуска по сохранённому адресу пришёл
аутентифицированный ответ. Два теста с Unix-скриптами пропущены.
Интерфейс собранного приложения, ARM64 и захват звука и видео требуют
отдельной проверки.

В прогоне с двумя профилями на Windows 11 стенд подключался к одноразовому
реле Nostr и закреплённому соседу Yggdrasil на Mac через локальные порты
SSH. После обмена подписанными адресами стенд отключил Nostr, разорвал
обе связи Yggdrasil и имитировал смену сети. Обе очереди опустели без
дублей сообщений. Файл совпал побайтно. Прошли проверки голосового,
видео- и группового звонков с синтетическими пакетами, включая отзыв
и возврат разрешения в комнате. Проверены группы, каналы, сообщества
и отложенное исключение участников после повторного обрыва. Veil 0.12.14
выдал восемь предупреждений `LIMIT tx_queue`. Они указывают на потерю
кадров и не позволяют оценить качество звонка.

На этом же стенде связанное устройство записало делегирование в журнал,
но не смогло применить его из-за прав системной временной папки.
После переноса подготовки документа в каталог, проверенный при запуске,
прогон прошёл за 48 с. Оба профиля подтвердили делегирование и отзыв.
Синхронизировалась офлайн-правка заметки, копия файла из 1 048 593 байтов
совпала побайтно. Устройство с отозванным доступом отключилось. Повторное
открытие хранилища без сети подтвердило сохранение документа. Начальный
документ для двух профилей на одном ПК стенд предоставил локально.

Используйте закрытый временный каталог. Если Windows сообщает о правах
родительского каталога, проверьте их перед передачей точного отпечатка
из сообщения теста в `XV_YGG_WINDOWS_RUNTIME_APPROVAL` на один запуск.
Тест восстанавливает прежние разрешения процесса сразу после создания
подкаталога. Каталоги с таким подтверждением требуют отдельной очистки.

Для автоматического соединения двух профилей запустите
`bash tool/nostr_stand.sh --ng --auto`. Нужны образ `xveil-ygg-stand:local`
и совместимые библиотеки Veil и hidden-volume. Стенд передаёт сборке
`XVEIL_YGG_UPLINK` с адресом IPv4, портом и публичным ключом временного
соседа Yggdrasil. Публичный сосед по умолчанию не задан. У контейнера
нет TUN и подключения к сети Docker. Для подготовки контактов используется
локальный QUIC. После перезапуска профили обмениваются подписанными адресами
через Nostr. Проверяются запрет P2P, оба адреса, доставка при отключённом
Nostr и отзыв разрешения у контакта. Сосед не получает доступ к сервису.
Локальный порт xVeil задаётся при запуске. Из объявления принимается
только адрес отдельного узла с портом TCP 9000. Проверка ограничена
локальным стендом.

Оба профиля перезапускаются при недоступном соседе. До подключения
адрес Yggdrasil не публикуется. При первом подключении приложение
само отправляет подписанный адрес. Состояние соседа проверяется раз
в секунду. Обнаружение обрыва зависит от того, когда Yggdrasil исключит
соседа из таблицы маршрутизации. Доступность конкретного контакта
проверяется отдельно.

Затем стенд отключает Nostr и разрывает оба соединения с соседом.
После потери сессий каждый профиль ставит в очередь сообщение, один
из профилей добавляет файл размером 2 МиБ и 17 байт. Возвращается только
сосед Yggdrasil. Без перезапуска профилей проверяются прежние адреса,
подтверждения и идентификаторы сообщений, отсутствие дублей в истории.
При необходимости стенд запрашивает загрузку файла и сверяет все байты.
В конце проверяется разрыв связи при отзыве разрешения контакта.

На стороне отправителя файла стенд имитирует события Wi-Fi, потери сети и
перехода на тарифицируемую мобильную сеть через `networkReconnectProvider`.
Стенд возвращает соседа после подтверждения от узла через IPC. Оба процесса
Yggdrasil и обрыв TCP реальные. Проверяются исходные идентификаторы сообщения
и содержимого, квитанция отправителя и пустые очереди обоих профилей после
загрузки. Сценарий на macOS проверяет реакцию приложения на события сети.
Физическая смена сети и NAT оператора в него не входят.

Для сквозной проверки группы и текстового канала сообщества запустите
`bash tool/nostr_stand.sh --ng --auto --handover`. После обмена подписанными
адресами оба профиля пишут в группу и канал на каждом этапе.

1. При отключённом Nostr у каждого профиля должна быть одна активная
   сессия через встроенный Yggdrasil. Проверяются членство, принятие
   приглашения, вступление по публичной ссылке, записи и очереди. Только в первом
   профиле стенд временно запрещает скачивать вложения напрямую. До и
   после первых сообщений ограничение должно отображаться на панелях
   группы и канала только в этом профиле. Сессия остаётся активной.
   После возврата разрешения предупреждение должно исчезнуть. Здесь
   проверяется доставка сообщений, само вложение не передаётся.
2. Стенд включает локальный Nostr и обрывает только входящие соединения
   между встроенными узлами и клиентами. При потере сессий оба подключения
   к соседу должны оставаться активными. Проверяются маршруты в настройках,
   приём событий Nostr, записи и квитанции. После восстановления соединений
   при работающем Nostr клиенты должны автоматически вернуться на прямой
   путь и доставить новые записи без дополнительных событий Nostr.
   Перед полным обрывом стенд отключает Nostr.
3. Стенд отключает соседа Yggdrasil и ждёт опустошения обеих таблиц
   активных соединений. Возвращается только локальное реле Nostr.
   Стенд измеряет время от публикации до совпадения истории и опустошения
   очередей, считает запросы последних событий и ответы по подписке.
   Если между началами двух обменов через Nostr прошло менее 20 с, нужны
   минимум два новых запроса последних событий и доставка с квитанциями
   быстрее чем за 30 с. Позже может понадобиться обычный опрос.
   Затем Nostr снова отключается. После новой отправки нужны хотя бы два
   отказа записи для каждой из двух меток ящиков. Возвращается только
   Nostr. Обе истории должны совпасть, обе очереди опустеть без новых
   сообщений и ручного опроса. Если реле вернулось менее чем через 15 с
   от первых публикаций по запасному пути, нужны минимум два запроса
   последних событий и доставка за 30 с после возврата.
4. При отключённом Nostr новые записи группы и канала должны остаться
   в обеих очередях. Затем стенд подключает временное реле добровольца,
   проверяет его идентификатор с обеих сторон и останавливает после доставки.
5. Первые попытки обоих профилей подключиться к другому, штатному реле
   Veil завершаются отказом. После проверки новых записей в очередях
   стенд открывает только пути к этому реле. Повторные подключения и
   отправка должны пройти автоматически.
6. Стенд обрывает оба соединения со штатным реле и останавливает его.
   После новых публикаций в обе стороны возвращается только сосед
   Yggdrasil. Оба профиля должны восстановить прямое соединение без
   ручного подключения и опроса Nostr. Проверяются единственный активный
   собеседник, статус в настройках, неизменное число принятых событий
   Nostr и доставка отложенных сообщений.
7. После остановки обоих узлов зашифрованные хранилища открываются без
   сети. Сверяются идентификаторы, авторы и тексты. В каждом профиле
   ожидаются 16 записей группы и 18 записей канала, включая две
   начальные публикации. Обе очереди должны быть пусты.

Добавьте `--long-outage`, чтобы продлить обрыв входящих соединений
на втором этапе. Через 35 и 85 секунд или позднее каждый профиль снова
пишет в группу и канал. Оба узла сохраняют связь с соседом. Для каждой
партии нужны новые события в Nostr, совпадение историй и пустые очереди.
В конце без сети ожидаются 20 записей группы и 22 записи канала в каждом
профиле. Стенд моделирует длительную потерю прямой сессии при доступном
Yggdrasil. Длительность перезапуска узла измеряется отдельно.

27.12.2026 на macOS с Veil 0.12.14 и встроенным Yggdrasil-ng 0.3.3
доставка с квитанциями на 35-й и 85-й секундах заняла 39,465 и 2,351 с.
Первая партия пришлась на паузу между окнами подписки. При обычном
опросе обмен обновлениями и квитанциями может занять несколько циклов
по 30 с. Прямая связь вернулась примерно через 28 с после открытия путей.
К 242-й секунде сценария прошли полный обрыв, восстановление через Nostr,
временное и штатное реле Veil, возврат на Yggdrasil и сверка без сети.
Время указано для одного прогона.

Для диагностики добавьте `--probe` к этой команде с `--handover`.
Используется отдельная тестовая сборка, несовместимая с `--bundle`.
Оба профиля выводят состояние и длину пути к единственному собеседнику,
возраст сессии в секундах, счётчики байтов сессии, отправленных и принятых
TCP-пакетов, открытых локальных соединений и байтов, переданных службе.
Поле `lookup_targets` показывает, скольким соседям можно передать запрос
поиска маршрута. Сам запрос при чтении счётчика не отправляется.
Сравните изменения после возврата соседа до установления обеих сессий Veil.
Сохранённый маршрут сам по себе не подтверждает доступность собеседника.
В одном тесте перезапуска принимающего узла через десять секунд обе
стороны видели по одному соседу для поиска, но маршрут отсутствовал,
а старый поток TCP оставался открытым.

На macOS выполните
`TMPDIR=/private/tmp/ flutter test --dart-define=XVEIL_YGG_UPLINK=stand test/p2p_endpoint_service_test.dart`.
Тестовая служба имитирует возврат связи. У собеседника есть адреса LAN
и Yggdrasil. При запрете P2P или отсутствии согласия на прямую доставку
сообщений клиент не должен запрашивать соединение. При обоих разрешениях
он повторяет попытку только по ранее согласованному исходящему адресу
Yggdrasil без повторной рассылки адресов. Обычные повторы выполняет Veil.

Отзовите разрешение на прямую доставку, пока встроенный узел после
возврата сети ждёт проверки сессии. Клиент должен отменить подключение.
Верните разрешение и проверьте одну попытку при следующем возврате сети.
В системном режиме во время той же проверки запретите P2P. Отдельно
измените разрешение при поиске адресов LAN и завершите попытку прямого
соединения после отзыва устройства. Клиент не должен отправлять старое
предложение или выбирать отозванное устройство. Тесты имитируют ответы
служб. Уже переданный в Veil запрос на подключение они не отменяют.

Пока исходящее подключение через встроенный узел ждёт ответа, имитируйте
ещё один обрыв и возврат сети. Раньше xVeil терял уведомление о возврате
из-за занятого соединения. Теперь после двух возвратов и ошибки старого
запроса должна начаться одна повторная попытка без параллельных вызовов
и повторной рассылки адресов. Отзыв разрешения на прямую доставку до
завершения старого запроса должен отменить повтор. Клиент по-прежнему
ждёт завершения первого запроса. Время восстановления сессии внутри
Yggdrasil в этом тесте не измеряется.

27.12.2026 на macOS с Yggdrasil-ng 0.3.3 и Veil 0.12.14 нативный тест
`--ng --auto --linked` прошёл за 48 с. Привязанное устройство
синхронизировало сделанную без сети правку заметки и облачный файл.
Оба профиля применили подписанный отзыв, удалённое устройство отключилось.
В отдельных тестах системного Yggdrasil восстановилась история после
перезапуска двух профилей, сохранились параллельные правки и продолжилась
загрузка файла после перезапуска получателя.

26.12.2026 при частичном обрыве доставка через Nostr заняла 2 с.
После открытия адаптеров прямые сессии вернулись за 3 с. После остановки
штатного реле связь с соседом восстановилась за 14 с, а прямое соединение
потребовало ещё 30 с. Исправление незавершённых TCP-соединений эту
задержку не устранило. Проверка истории и очередей без сети прошла.

При первом замере оба соседа вернулись на 84-й секунде. До 113-й секунды
ни один узел не передал новых TCP-пакетов в сеть. Допуск состоялся на
115-й секунде. После добавления повтора для исходящего соединения допуск
прошёл на 126-й и 127-й секундах двух прогонов, каждый раз примерно через
2 с после возврата обоих соседей. Во втором прогоне дополнительно проверялось
согласие на прямую доставку сообщений. История без сети совпала в обоих
случаях. Эти 2 с не включают подключение к соседу. Перезапуск одного узла
при сохранённом маршруте проверяется отдельно.

При потере подписки второй обмен через Nostr раньше ждал очередного
опроса, иногда более минуты. 26.12.2026 после добавления однократного
восстановления подписки два локальных прогона дали 1,809 и 2,077 с.
В каждом случае прокси зафиксировал два запроса последних событий и
восемь событий по подписке. Счётчики относятся ко всему ящику.
Доставка подтверждается сверкой записей и очередей.

При отдельном возврате Nostr после явных отказов записи доставка очередей
группы и канала заняла 64,083 с на исходной сборке. Одно восстановление
подписки дало 6,176 и 63,469 с. После переноса первого повтора на более
ранний срок два прогона 26.12.2026 дали 7,057 и 5,290 с. Каждый раз
зафиксированы четыре запроса последних событий на два профиля. Замеры
начинаются с возврата локального реле WSS. На публичных реле и после
закрытия подписки может потребоваться плановый опрос.

После добавления проверки обработчика группы 26.12.2026 на встроенном
узле 0.3.3 с Veil 0.12.14 отклонённые записи дошли за 5,231 с. От начала
теста истории обоих профилей совпали через временное реле на 36-й секунде
и через обычное на 42-й. Прямые соединения без реле восстановились на
50-й секунде. На 63-й проверены обе истории без сети и пустые очереди.

При каждом полном обрыве связи в профиле должны быть видны все прежние
записи и только собственные новые публикации. Для группы и канала
проверяются отложенные отправки.

На каждом этапе со связью стенд читает данные экрана группы и канала для
обоих участников. Проверяются прямой путь через Yggdrasil, недавние ответы
Nostr и приостановка Nostr по настройкам чата. Доступность путей и адреса
реле задаёт стенд. Обнаружение реле, нажатия в интерфейсе, смена сети
телефоном и выбор соседей большой группы в этот сценарий не входят.

22.12.2026 после добавления кратковременной подписки на ответы групп в
двух прогонах первая сверка через Yggdrasil прошла на 10-й секунде,
через Nostr на 14-й. Через временное реле сверка прошла на 21-й и 22-й,
через штатное на 34-й и 35-й секундах. После отключения обоих реле
Yggdrasil доставил сообщения на 50-й и 49-й секундах. Сверка без сети
прошла на 52-й и 51-й. Обрыв связи с соседом стал короче. Длительные
интервалы повторного подключения проверяются отдельно в `--retry-backoff`.

22.12.2026 до ограничения паузы в первом прогоне прямая сессия не
восстановилась за 100 с. Во втором за 35 с не удалось дождаться обоих
подключений к соседу. С ограничением паузы до 20 с истории совпали
на 10-й секунде через Yggdrasil, на 55-й через Nostr, на 61-й через
временное реле и на 73-й через штатное. На 74-й секунде штатное реле
отключили. На 80-й оба узла подключились к соседу без уведомления ОС
о смене сети. На 88-й восстановилась прямая сессия, на 89-й прошла
доставка, на 91-й завершилась сверка без сети. В повторном прогоне
после отключения на 74-й секунде те же этапы завершились на 80-й,
90-й, 91-й и 93-й секундах. Время отсчитывается от начала сценария,
дробная часть отброшена.

22.12.2026 в предыдущем прогоне с завершением на штатном реле истории
совпали на 10-й секунде через Yggdrasil, на 56-й через
Nostr, на 61-й через временное реле и на 74-й через штатное. На 76-й
секунде прошла сверка без сети. Отдельный тест в `test/chat_routes_test.dart`
проверяет подсчёт участников с разными настройками, состояниями сертификатов
и ответами реле в одной группе.

21.12.2026 три локальных прогона заняли по 94–95 секунд.
В последнем прогоне с проверкой экрана связи истории совпали и очереди
опустели на 10-й секунде через Yggdrasil, на 56-й через Nostr,
на 70-й через временное реле и на 83-й через штатное. Время отсчитывается
от начала группового сценария и включает ожидание планового опроса Nostr.

Для проверки собранного приложения выполните
`bash tool/nostr_stand.sh --ng --auto --bundle /путь/к/xveil.app`.
Стенд проверяет подпись, загружает библиотеки из приложения и запускает
процесс из `Contents/Helpers` с адресом временного соседа. Интерфейс xVeil
не запускается, обращения к соседу из настроек сборки нет. 21.12.2026
проверка прошла на macOS arm64 в сборке Debug. Отдельное тестовое
приложение с правами релизной песочницы запустило релизный процесс,
проверило локальное соединение с соседом и завершение по закрытию stdin.
Инструкции по сборке и проверке песочницы приведены в BUILDING.md.

Добавьте `--codecs` к команде проверки сборки для декодирования медиа.
После получения файла два профиля проверяют видеозвонок и ответный
голосовой вызов, обмен сообщениями в группе и канале, видеокомнату.
Во время следующего обрыва владелец исключает участника из группы
и закрытого сообщества. После восстановления связи стенд проверяет
подтверждения, запрет ответа и отсутствие последующих публикаций
в сохранённых журналах исключённого участника.

С параметрами `--codecs --three` запускается отдельная видеокомната
в трёх процессах. Через временный каталог передаются начальные приглашения
QUIC, одноразовые коды чатов, идентификатор группы и отметки о ходе теста.
После перезапуска каждый профиль получает два подписанных адреса через
Nostr. Затем Nostr отключается. Без реле Veil проверяются шесть направлений
связи, четыре при запрете медиа для одной пары и снова шесть в той же
комнате. На каждом этапе для каждого направления видеосвязи требуется
декодировать десять кадров Opus и пять кадров VP8. Стенд передаёт тестовые
тоны и изображения по шифрованным каналам на одном Mac. Камера, микрофон,
интерфейс и смена физической сети в проверку не входят. В отдельных
прогонах Veil сообщал о потере кадров при заполнении очередей отправки.
Короткие проверки декодирования не измеряют качество длительного звонка.

Для проверки паузы запустите
`python3 -B tool/yggdrasil_stand.py --triangle-video --room-idle -r expanded`.
Три профиля на одном Mac используют системный Yggdrasil без реле Veil.
После снятия запрета для одной пары все выключают микрофон и камеру.
Стенд даёт дойти уже отправленным пакетам, затем 22 секунды проверяет
тишину, состав комнаты и сохранность каналов при тайм-ауте 20 секунд.
Перед выходом участников должны пройти новые аудио- и видеопакеты по всем
шести исходным направлениям. На Veil v0.12.14 все три профиля прошли
проверку с сохранением всех шести каналов. Пакеты тестовые, захват и
кодеки не проверяются.

Чтобы прервать только звук от B к слушателю A при работающем видео, запустите
`python3 -B tool/yggdrasil_stand.py --triangle-video --room-repair -r expanded`
или `bash tool/nostr_stand.sh --ng --auto --three --room-repair`. Во втором
случае используются встроенные узлы и локальное одноразовое реле Nostr.
Стенд прекращает отправку звука только на исходном канале B → A. Он различает
потоки по размеру тестовых пакетов и измеряет время с момента приёма в
миллисекундах. Через пять секунд проверяется поступление видео без звука,
затем один адресный запрос, замена только B → A и передача новых аудио-
и видеопакетов по всем шести направлениям. Пакеты синтетические, все три
профиля работают на одном Mac. Обрыв имитирует отправитель. Сетевые потери
и декодирование WebRTC здесь не измеряются.
С Veil v0.12.14 звук у A вернулся через 13,875 с после старта проверки
на системном Yggdrasil и через 13,988 с на встроенных узлах. В каждом
прогоне было 15 предупреждений `LIMIT tx_queue`. По числу предупреждений
нельзя определить количество потерянных пакетов. Тест сервиса проверяет,
что сдвиг оценки времени старого пакета на 2 мс не отменяет нужный запрос.

Слушатель с выключенными микрофоном и камерой отправляет запрос
`repairAudio` только нужному участнику без записи в очередь. Старые версии
этот запрос игнорируют. Если включён хотя бы один поток, по-прежнему
используется адресный JOIN. Перед отправкой сервис проверяет актуальность
отложенных запросов восстановления и отменяет устаревшие.

На macOS arm64 с локальной сборкой WebRTC можно проверить штатный
движок группового звонка в трёх процессах Flutter. Стенд сверяет библиотеку
с записью о сборке и исходниками, затем включает синтетический тон и
движущееся изображение. Микрофон, динамики и камера не используются.

```bash
export TMPDIR=/private/tmp/
media_dir=$(mktemp -d /private/tmp/xveil-room.XXXXXXXX)
VEIL_MEDIA_TEST_HOOKS=1 \
  bash third_party/veil/flutter/veil_media/macos/build_veil_media_dylib.sh "$media_dir"
export VEIL_MEDIA_DYLIB="$media_dir/libveil_media.dylib"
bash tool/nostr_stand.sh --ng --auto --three --webrtc --room-outage
python3 -B tool/yggdrasil_stand.py --triangle-video --webrtc --room-outage -r expanded
```

Для обычного звонка уберите `--room-outage`. Каждый участник дважды
с интервалом от пяти секунд проверяет обоих собеседников. Должны расти
счётчики приёма аудио, воспроизведения, декодирования и доставки видео,
обновляться время кадра в приложении. Пока C отключён, A и B повторяют
проверки друг с другом. После восстановления связи проверяются все шесть
направлений с прежними ID звонка и эпохой медиа. После выхода C пара A–B
снова проверяет звук и видео. В коротких прогонах встречается
`LIMIT tx_queue`. Качество длительного разговора требует отдельной проверки.

Добавьте `--sustain` к любой из команд WebRTC для трёх минутных интервалов
до возможного отключения. Все шесть направлений остаются активными.
Участники по очереди публикуют по сообщению в группе. Каждый профиль
проверяет доставку во время разговора и точный список сообщений после
выхода. Если кадры видео или прирост счётчиков приёма и воспроизведения
аудио отсутствуют десять секунд, проверка завершается ошибкой.
`maxGapMs` измеряет интервалы между кадрами в приложении в пределах минуты.
В `maxProgressGapMs` входит период опроса статистики. Прерывания звука
показывают счётчики WebRTC `interruptions` и `interruptedMs`. Во время
тишины Opus может сокращать передачу. Эти показатели не измеряют качество
на слух и длительность последующего обрыва сети.

Для отключения участника C в том же видеозвонке выполните одну из команд.

```sh
bash tool/nostr_stand.sh --ng --auto --three --codecs --room-outage
python3 -B tool/yggdrasil_stand.py --triangle-video --codecs --room-outage -r expanded
```

На встроенном узле стенд отключает C от закреплённого соседа. На системном
стенде разрываются соединения B–C и C–A при работающих интерфейсах ygg0.
В обоих случаях C получает от стенда события потери сети и появления Wi-Fi.
Все три профиля должны подтвердить потерю сессий C и сохранение сессии A–B.
A и B продолжают передачу Opus и VP8 на прежних каналах и декодируют новые
кадры во время изоляции. После возврата сети проверяются допуск и
декодирование на всех шести направлениях в исходном звонке. Таймер включает
обнаружение обрыва, синхронизацию и декодирование. Максимальная пауза между
кадрами измеряется отдельно от этого показателя в тестах личных звонков.

При тайм-ауте запроса состояния сессии действующий прямой канал сохраняется,
только если за последний интервал проверки связи поступали пакеты и
разрешение на прямую связь подтверждено повторно. Явная потеря сессии,
запрет или ошибка чтения разрешения закрывают канал. Для открытия нового
прямого канала всегда требуется подтверждение допуска и разрешения.

21.12.2026 последний участник завершил проверку обрыва за 1,864 с на
системном стенде. На встроенном два прогона заняли 15,062 и 11,025 с.
В прогоне с `--sustain`
встроенный стенд до отключения доставил все 36 000 контрольных кадров
и проверил три сообщения группы в каждом профиле. Затем проверка обрыва
заняла 14,759 с. На обоих стендах в журнале встречался `LIMIT tx_queue`.
Подсчёт кадров охватывает только три стабильных этапа. При восстановлении
проверяются сохранение каналов A–B и декодирование, возможны потери.
Стенды отключают разные участки сети.

Чтобы проверить каждую конфигурацию комнаты в течение 30 секунд, выполните
одну из команд.

```sh
bash tool/nostr_stand.sh --ng --auto --three --codecs --sustain
python3 -B tool/yggdrasil_stand.py --triangle-video --codecs --sustain -r expanded
```

На каждом этапе по каждому активному направлению должны пройти 1 500 кадров
Opus и 750 кадров VP8. Всего проверяется 36 000 кадров. У каждого этапа свой
диапазон номеров, у каждого участника свой тон и изображение. После
завершения отправки стенд ждёт доставку до пяти секунд. Замена канала во
время передачи, пропуски, дубли или декодирование кадров от другого участника
считаются ошибкой. Часы разных процессов не сравниваются.

После проверки сигнала комнаты получатель отправляет подтверждение по
каналу звонка и сохраняет обычный способ подтверждения. Снять с очереди
можно только соответствующий сигнал группового звонка этому получателю.
В `test/realtime_call_ack_test.dart` проверяются задержка обычного ответа,
подмена отправителя, блокировка контакта, другой тип сообщения и
восстановление очереди.

21.12.2026 в двух системных прогонах с `XVEIL_LOG_STDOUT=1` доставлено
по 36 000 кадров. С быстрыми подтверждениями число записей
`fast call re-drive fid=gcall:` в сумме по трём процессам снизилось с 42
до 17. Максимальное ожидание `ipc.send_turn_wait` снизилось с 39 547 до
24 844 мс. В обоих прогонах остались предупреждения `LIMIT tx_queue`.
Это одно сравнение. Время ожидания в очереди не измеряет задержку медиа.

Для одного получателя, идентификатора сигнала комнаты и пути одновременно
выполняется одна попытка. Если срок попытки истёк, этот путь можно повторить,
пока другой занят. При поддержке со стороны транспорта Veil ограничивает
ожидание в локальной очереди и на первом участке пути для неанонимных
резервных копий сигналов и подтверждений проверенных сигналов комнаты
размером до 4 096 байт после кодирования. Более крупные кадры отправляются
обычным способом. Доставку изменения состояния комнаты подтверждает сам
получатель. Периодические сигналы присутствия не сохраняются в очереди
повторов. Проверка зависших отправок, перезапуска, размеров и повторных
подтверждений выполняется командой
`TMPDIR=/private/tmp/ flutter test --no-pub --plain-name room test/realtime_call_signal_test.dart`.

Если настроен выбор устройства и маршрут не указывает на другое
устройство, xVeil сразу отправляет сигнал изменения состояния комнаты
по каналам реального времени. Перед обычной отправкой контакту он ждёт
подтверждения до 120 мс. Если все каналы реального времени отклонили
сигнал, ожидание заканчивается досрочно. До передачи транспорту копию
можно отменить при завершении вызова, блокировке контакта или получении
проверенной квитанции. Успешная локальная отправка сама по себе оставляет
запись в очереди. Если выбрано другое устройство или механизм выбора
не подключён, оба пути начинают отправку сразу. Проверка таймера и
подтверждения во время отправки охватывает два файла.

Исключение касается первой отправки уведомления о выходе из комнаты
или изменении микрофона, камеры или экрана. На неанонимном двустороннем
транспорте реального времени, если не выбрано другое устройство, даже без функции выбора маршрута первая
быстрая копия может запросить только быструю квитанцию (поле `ra`, до
4 096 байт после кодирования). Старые версии игнорируют поле. Отправитель
ждёт проверенную квитанцию до 200 мс. В обычной копии, сохранённой записи
и повторах поля нет. При потере квитанции уходит обычная копия, а первый
повтор снова запрашивает обе квитанции. Изменения дорожек повторяются
через 250 мс. При выходе из комнаты по такому маршруту без переадресации на другое устройство
первый повтор назначен через 750 мс, чтобы успело прийти подтверждение
обычной копии. Общий обход очереди учитывает ту же задержку. Если обе
первые отправки не прошли, следующая попытка может начаться на 500 мс
позже. Проверка потери сигнала и ответа — `TMPDIR=/private/tmp/ flutter test --no-pub test/realtime_call_ack_test.dart`.

На Veil 0.12.14 для каждого варианта выполнен один прогон `--room-repair`
на трёх профилях одного Mac с `XV_YGG_QUEUE_DIAGNOSTICS=1 XVEIL_LOG_STDOUT=1`.
В таблице приведены суммы попыток AppSendSealed и нижние границы сбросов
очередей по всему трафику. Тестовый звук восстановился во всех прогонах.
Длительность различалась, судить об изменении доли потерь нельзя.

| Квитанции первой отправки | Системный, попытки | Минимум сбросов | Встроенный, попытки | Минимум сбросов |
| --- | ---: | ---: | ---: | ---: |
| Обе | 106 | 48 | 115 | 48 |
| Быстрая, 120 мс | 92 | 32 | 106 | 48 |
| Быстрая, 200 мс | 81 | 20 | 104 | 32 |

Отдельный прогон WebRTC с обрывом связи и очередью сообщений на системном
Yggdrasil прошёл с нижней границей 14 сбросов. Перегрузка транспорта остаётся.

Первые отправки ответа на прямой звонок, обновления транспорта и смены
медиа используют те же 120 мс, если маршрут ведёт на сам контакт.
При ретрансляции от имени другого абонента, приглашении, завершении
или повторе квитанцию заранее не ждём. Для одновременных проверенных
копий сигнала действует одна обычная квитанция, пока её отправка тому же
получателю при том же разрешении не завершилась. Поздний повтор снова
вызывает квитанцию. В установленном соединении одинаковый запрос обмена
адресами можно использовать повторно две секунды после отправки. При
смене адреса или устройства, ошибке отправки или отсутствии соединения
звонок сразу инициирует новый запрос.

Для периодических сигналов присутствия в комнате действует отдельное
окно 400 мс. В копии реального времени можно запросить квитанцию через
необязательное поле `rr` с UUID. Только после принятия события получатель
возвращает `room-live:<uuid>` по каналу реального времени. Отправитель
сверяет подтверждённую личность и идентификатор запроса. В памяти хранится
до 64 таких запросов. Эти квитанции не удаляют записи постоянной очереди.
Старые версии игнорируют поле. Без квитанции отправляется обычная копия
без метки, при отказе всех быстрых путей сразу. Для анонимного режима,
маршрута через другое устройство, запросов восстановления и проверок
свежести маршрутизация прежняя. См. `test/realtime_call_ack_test.dart`.

Для обновлений комнаты с меткой `ra` и сигналов присутствия с меткой
`rr` первым запускается быстрый прямой путь. Даже без отдельного реле Veil
промежуточным узлом может стать другой участник. xVeil ждёт до 100 мс
перед отправкой такой копии. Отказ прямого пути сразу завершает ожидание.
Если прямая отправка зависла или принята только локально, резервная
отправка состоится, пока нет подтверждения получателя, отмены обновления
или отзыва разрешения. Таймеры обычной копии на 200 и 400 мс работают
параллельно. Для повторов без метки и первых приглашений оба быстрых
пути запускаются сразу. Если доступен только путь через реле, а прямой
путь медленно сообщает об отказе, задержка может вырасти на 100 мс.
Проверка отказа, зависания, подтверждения и отмены выполняется командой
`TMPDIR=/private/tmp/ flutter test --no-pub test/realtime_call_ack_test.dart`.

26 декабря 2026 года на Veil 0.12.14 до и после изменения прошли четыре
описанных ниже сценария WebRTC с отключением синтетического микрофона.
При `XV_YGG_QUEUE_DIAGNOSTICS=1 XVEIL_LOG_STDOUT=1` число отмен считается
по строкам `room relay cancelled` на трёх профилях. В него входят как
подтверждённые, так и потерявшие актуальность обновления. Остальные
столбцы показывают суммы за весь прогон до и после изменения. Прогоны
единичные, длительность различалась. Сбросы сохраняются, а во встроенном
режиме без реле их нижняя граница выросла.

| Маршрут | Отменено резервных копий | Попытки быстрой квитанции (решение 10) | Попытки AppSendSealed | Сбросы очереди, минимум |
| --- | ---: | ---: | ---: | ---: |
| Системный без реле | 27 | 34 → 27 | 81 → 56 | 11 → 2 |
| Встроенный без реле | 13 | 34 → 28 | 54 → 67 | 5 → 7 |
| Системный с удалением реле | 45 | 34 → 24 | 100 → 69 | 12 → 6 |
| Встроенный с QUIC и удалением реле | 19 | 36 → 27 | 132 → 89 | 24 → 18 |

С Veil 0.12.14 и `XVEIL_LOG_STDOUT=1` системный прогон `--room-repair`
зафиксировал 10 своевременных квитанций и 20 решений об отправке резервной
копии при окне 120 мс. В отдельном прогоне при 400 мс было 18 и 9.
Оба прогона прошли, нижняя граница числа сбросов осталась равна 48.
При 400 мс на встроенных узлах было 19 квитанций и 9 решений о повторе,
в системном WebRTC с обрывом связи и очередью сообщений — 19 и 5.
Это единичные прогоны с синтетическими источниками. Решение о повторе
принимается до передачи транспорту и не доказывает отправку пакета.

22 декабря 2026 года на одном Mac с Veil 0.12.14 прошли четыре системных
прогона `--call` с видео и обратным голосовым звонком на тестовых пакетах.
При `XVEIL_LOG_STDOUT=1` первый прогон показал десять отправок адресов.
В трёх следующих с повторным использованием запроса их было шесть, пять
и шесть. В двух последних также действовало ожидание квитанции на ответ.
Во всех четырёх прогонах было по шесть предупреждений `LIMIT tx_queue`.
Снижение потерь по этим данным подтвердить нельзя.
Отдельный прогон встроенного узла `--ng --auto` прошёл за 53 с с одним
предупреждением. Он также проверил очереди после обрыва, целостность
файла, комнату для двоих, каналы, сообщества и исключение участников.

В следующей версии обычные копии сигналов звонка, адресов и подтверждений
проверенных кадров отправляются с интервалом 140 мс для каждого адресата.
Первая отправка и путь реального времени не ждут своей очереди. Учитывается
до 64 адресатов, задержка до 560 мс. Сверх этого предела решение сразу
принимает транспорт. Перед передачей повторно проверяется согласие.
В Veil 0.12.14 у сессии четыре единицы лимита надёжной отправки. Один
крупный зашифрованный кадр может занять несколько единиц задолго до
заполнения 4096 мест в канале.

При `VEIL_DIAG_FRAME_METADATA=4/6,4/7` контрольный системный прогон
`--call` и опыт с 40 мс дали по шесть предупреждений. Два прогона
с 140 мс прошли без предупреждений. На запись приняты 24 из 24 и 22 из
22 кадров типа 7. На системном Yggdrasil тестовый звонок WebRTC на троих
с обрывом и разбором очереди прошёл с девятью предупреждениями. Прогон
встроенных узлов с `--quic-pair --return-relay` также прошёл, с 14
предупреждениями. Журнал отмечает только часть отказов, по нему нельзя
подсчитать все потери.

26.12.2026 в эксперименте повторные отправки групповых сообщений и квитанции
дополнительно задерживались при одновременной отправке сигналов звонка.
На системном стенде с обрывом связи и очередью было девять предупреждений
при семи в контрольном прогоне. Дополнительную задержку убрали. В итоговом
прогоне было десять предупреждений. Тестовые звук и видео WebRTC восстановились
на трёх профилях, оба сообщения доставлены без реле Veil.

Для первой квитанции о фиксации снимка группы от подтверждённого
отправителя используется надёжная отправка с ограничением времени, если
транспорт её поддерживает. В Veil 0.12.14 ограничение в пять секунд
касается локальной очереди и приёма на первом участке пути. Оно не
гарантирует доставку за пять секунд. Одноразовые каналы ответа и анонимный
режим работают как прежде. При потере квитанции у отправителя сохраняется
снимок. На распознанный повтор получатель отвечает обычной надёжной
отправкой. Для составного снимка он сначала вновь собирает все части.
Тесты проверяют истечение срока и однократное применение снимка.

26.12.2026 после изменения в повторном прогоне на трёх устройствах с
`--room-chat --room-stress --room-pressure` без реле Veil дошли шесть
сообщений и все 16 048 синтетических пакетов RTP. На BV6600Pro, Mac
и Windows 11 зарегистрировано минимум 16, 8 и 32 отброса TX соответственно.
На двух компьютерах число медленных отправок по 219 байт снизилось с 24
до 11. По размеру нельзя однозначно определить квитанции. На Windows
отправка 1 049 байт заняла 27,701 с, максимальное ожидание очереди
составило 21,144 с. Общее снижение задержек не подтверждено.

Для первой отправки небольшого снимка группы одним кадром действует
тот же локальный срок, если транспорт поддерживает его и профиль не
анонимный. После его истечения запись остаётся в хранилище. И при явной
отправке, и при ответе из очереди синхронизации повтор идёт обычным
надёжным путём с теми же байтами до подтверждения. Составные снимки
остаются в фоновом режиме. Передача в IPC сама по себе не показывает,
ждёт ли предыдущая попытка своей очереди в Veil.

26.12.2026 после изменения отправителя на тех же трёх устройствах дошли
все шесть сообщений и 15 312 синтетических пакетов RTP. Счётчики отбросов
TX достигли как минимум 32 на Android, 8 на Mac и 16 на Windows. Максимумы
ожидания очереди составили соответственно 7,727, 2,703 и 8,718 с. В этом
прогоне на Windows ожидание сократилось, а на Android выросло. Повторные
отправки всё ещё могут превышать пять секунд. Самая долгая отмеченная
отправка заняла 14,241 с.

С этим изменением прошли два прогона на трёх профилях через системный
Yggdrasil без реле Veil в режиме
`--triangle-video --webrtc --room-outage --room-backlog`. Восстановление
вместе с изоляцией заняло 3,910–3,954 с и 4,979–5,050 с. На всех профилях
опустели очереди группы. После выхода участника оставшаяся пара проверила
доставку сообщения. Суммарно зарегистрировано минимум два и четыре отброса
TX соответственно. Звук и видео синтетические, все профили на одном Mac.

После фиксации снимка группы из одного кадра получатель может дополнительно
отправить прямую квитанцию по каналу реального времени. В первой версии
обычная квитанция отправлялась всегда. Хеш идентификатора кадра
с отдельным префиксом служит только для поиска среди 512 последних
отслеживаемых отправок и повторов. Для снятия записи с очереди проверяются
точное содержимое квитанции, подтверждённый отправитель, адресат, принятый
контакт, актуальность согласия и обработчика группы. Анонимные профили,
одноразовые ответы и маршруты через другое устройство этот путь не используют.
Проверки отказа находятся в `test/realtime_call_ack_test.dart`.

26.12.2026 в том же сценарии обрыва и очереди через системный Yggdrasil
три профиля приняли 11 прямых квитанций, включая настройку группы.
Очереди опустели, проверка после выхода участника прошла. Синтетические
звук и видео восстановились за 8,989–9,076 с с учётом изоляции, медленнее
двух прошлых прогонов. Зарегистрировано как минимум два отброса TX.
Число квитанций не равно количеству уникальных сообщений чата.

В первом прогоне с прямыми квитанциями на трёх физических устройствах
без дублей дошли шесть сообщений и все 11 000 синтетических пакетов RTP.
Максимумы ожидания очереди составили 3,251 с на BV6600Pro, 2,428 с на Mac
и 3,008 с на Windows 11. Накопительные счётчики отбросов TX достигли как
минимум 16, 8 и 16. Более короткий прогон даёт меньше пакетов, поскольку
отправка прекращается после проверки истории и очередей у всех участников.
Затем число одновременных прямых квитанций ограничили до 16. При зависшем
прямом канале в тесте отправились все 18 обычных квитанций.

При повторе с ограничением без дублей дошли шесть сообщений и все
9 254 синтетических пакета RTP. Счётчики отбросов TX достигли как минимум
16 на Android, 4 на Mac и 8 на Windows. Максимальное зарегистрированное
ожидание очереди составило 4,907 с на Android и 1,564 с на Windows.
На Mac таких записей не было. Перегрузка по-прежнему воспроизводится.

Теперь первая обычная квитанция пропускается, только если отправитель
снимка за 100 мс подтвердил приём прямой квитанции. Квитанция `gs1:`
может снять ожидающий снимок с очереди и вызвать один ответ `gs2:`.
Этот ответ завершает только соответствующее ожидание после проверки
отправителя. Он не снимает записи с очереди и не вызывает новых ответов.
При потере, ошибке или опоздании ответа и при повторной доставке работает
обычный путь. Смена разрешения контакта или обработчика группы отменяет
отложенную отправку. Одновременно ожидаются не более 16 ответов.

26.12.2026 в повторном прогоне WebRTC с обрывом связи и очередью через
системный Yggdrasil без реле Veil три профиля приняли 11 прямых квитанций.
Вовремя пришло 10 ответов, одна квитанция ушла обычным путём. Синтетические
звук и видео восстановились за 4,971–5,027 с с учётом изоляции. Очереди
опустели, проверка после выхода участника прошла. Зарегистрировано минимум
два отброса TX. За все этапы стенд зафиксировал 44 попытки отправить
AppSendSealed против 54 в прошлом прогоне, включая другой трафик приложения.

В повторе с подтверждением прямых квитанций на трёх физических устройствах
без дублей дошли шесть сообщений и 7 392 синтетических пакета RTP. На Android,
Mac и Windows отмечено минимум 2, 8 и 16 отбросов TX соответственно.
На Windows ожидание очереди достигло 2,385 с, отправка заняла до 10,806 с.
Android и Mac не записали ожидания очереди. Длительность прогонов различается,
перегрузка сохраняется.

Запустите `TMPDIR=/private/tmp/ flutter test --no-pub test/group_receipt_queue_test.dart test/group_source_queue_test.dart`.
При смене обработчиков группы во время выбора адресата квитанции, подготовки
первой отправки или повтора снимка группы старая попытка должна остановиться
до передачи транспорту. Запись в очереди остаётся для следующей разрешённой
попытки. Смена обработчиков проверяется отдельно от обрыва связи в звонке.

Задержите первую групповую квитанцию для одной личности. Другая должна
получить свою до завершения первой отправки. Одновременно обслуживаются
до четырёх личностей при общем ограничении в 128 заданий и 128 КиБ.
Для одной личности первый ответ по одноразовому пути и последующий прямой
ответ отправляются по очереди. Шесть одновременных повторов с разными
неиспользуемыми обратными путями должны дать одну прямую квитанцию.
После завершения отправки повтор должен снова получить квитанцию на случай
потери предыдущей.

26.12.2026 на одном Mac с тремя системными узлами Yggdrasil прошёл тест
обрыва и очереди с синтетическим WebRTC и диагностикой очередей.
Обе записи дошли, на всех профилях восстановились звук и видео.
На Veil 0.12.14 до разделения очередей квитанций отмечено минимум
12 сбросов, после разделения минимум 17. По одному прогону со всеми
видами трафика нельзя судить об изменении доли потерь. С новыми очередями
и локальной Veil 1a1097af (Debug) предупреждений о переполнении не было.
Из 87 прямых отправок в очередь приняты 78, два результата Missing,
семь тайм-аутов после начала ожидания. Пять тайм-аутов зафиксированы
при восстановлении связи, два при выходе. Версия зависимости не менялась.

```bash
TMPDIR=/private/tmp/ flutter test --no-pub test/realtime_call_signal_test.dart test/realtime_call_ack_test.dart
```

22.12.2026 на одном Mac с Veil 0.12.14 прошли два прогона WebRTC на трёх
профилях с синтетическими звуком и видео, разрывом сети и очередью сообщений.
Во встроенном режиме отменено 11 резервных копий сигналов, ещё у пяти истёк
таймер. Счётчик отмен включает отправки, потерявшие актуальность. На системном
стенде без выбора устройства оба пути запускались сразу. Восстановление
заняло до 18 056 и 5 991 мс соответственно с учётом разной длительности
изоляции. По редким предупреждениям очередей за весь прогон отброшено
не менее 48 и 9 попыток отправки по всем типам трафика. В обоих случаях
очередь сообщений опустела, история прошла проверку после завершения звонка.

21.12.2026 после ограничения ожидания для сигналов комнаты максимальное
значение `ipc.send_turn_wait` составило 4 534 и 4 497 мс в двух системных
прогонах (ранее 24 844 мс) и 4 732 мс во встроенном режиме (ранее 36 332 мс).
В каждом прогоне доставлено 36 000 кадров. Для встроенного режима взяты
подписанный процесс из Debug до отключения алгоритма Нейгла и текущий
Dart-код стенда. Во всех трёх прогонах остались `LIMIT tx_queue`.
Метрика отражает только ожидание очереди отправки. Во втором системном
прогоне одна операция синхронизации на 52 байта заняла в сумме 9 540 мс.

Для периодических сводок чата до 4 096 байт действует то же ограничение
локального ожидания. Запросы пропусков, явное восстановление, запросы
истории собственных сообщений, объявления нижней границы истории и
анонимная отправка сохраняют прежние пути. Блокировка с последующей
разблокировкой отменяет ещё готовящуюся сводку. После отказа локального
узла повтор возможен при следующей проверке. 21.12.2026 до добавления
параллельного чата максимальное время `ipc.send_slow` для 52 байт составило
3 703 мс на системном стенде и 1 096 мс со встроенным узлом. Это результаты
отдельных прогонов.

В комнате на троих с `--sustain` во время передачи медиа проверяется
и групповой чат. Сначала пишет A, при запрете прямой медиасвязи между
A и B пишет B, после восстановления пишет C. Каждый профиль проверяет
автора и текст в течение соответствующего 30-секундного этапа. После
выхода участников в каждом журнале должны остаться ровно три публикации
без дублей. Разрешение на переписку в группе действует всё время.

21.12.2026 оба стенда прошли совместную проверку чата и видеокомнаты.
В каждом прогоне проверены 36 000 декодированных кадров и три публикации
на каждом из трёх профилей. Максимальное значение `ipc.send_turn_wait`
составило 4 602 мс на системных узлах и 4 695 мс с ранее подписанным
процессом Debug. В обоих прогонах остались предупреждения `LIMIT tx_queue`.

Чтобы получить сводку очереди по каждому из трёх профилей, добавьте
`XV_YGG_QUEUE_DIAGNOSTICS=1` перед командой. Короткий прогон учитывает
`AppRtData` (4/6) и `AppSendSealed` (4/7). Длительный учитывает только
4/7 из-за ограничения Veil в 20 000 записей. При отсутствии данных или
достижении лимита проверка завершается ошибкой. Стенд обрабатывает
метаданные локально. Для каждой попытки в `matched` найдена отдельная
передача на запись с тем же префиксом адресата, типом и отпечатком кадра.
Повтор, смена пути и завершение процесса могут оставить попытки без пары.
Доставку проверяют отдельно по приёму медиа и сообщениям в чате.
`drops_at_least` берёт большее из двух значений — максимального счётчика
`LIMIT tx_queue` процесса и числа отдельных отказов очереди сессии.
Эти наблюдения могут пересекаться. Повреждённые записи прерывают проверку.

В режиме `XV_YGG_QUEUE_DIAGNOSTICS=strict` проверка на трёх профилях
завершается ошибкой при любом замеченном сбросе очереди отправки, включая
переподключение и выход. Режим `1` по-прежнему сообщает о сбросах и
допускает успешный результат при доставке. Оба режима видят только те
сбросы, которые сборка записывает в журнал.

В сводке очереди каждого участника `runner_exit` содержит код завершения
Flutter. Ноль означает, что прикладные проверки прошли. Строгая проверка
очереди выполняется отдельно. После запуска всех трёх узлов стенд выводит
ошибки очередей и тестов вместе с обозначением участника.

27.12.2026 на одном Mac сравнили две сборки Veil, по одному запуску
на трёх изолированных системных узлах Yggdrasil без реле Veil.

```sh
XV_YGG_QUEUE_DIAGNOSTICS=strict XVEIL_LOG_STDOUT=1 python3 -B tool/yggdrasil_stand.py --triangle-video --webrtc --room-outage --room-backlog --sustain -r expanded
```

Обе сборки прошли три минуты синтетического звонка WebRTC, изоляцию
и возврат C, сверку истории без дублей и отправку после выхода из комнаты.
На закреплённой версии 0.12.14 при переподключении C зарегистрирован
как минимум один отказ очереди отправки. Строгая проверка завершилась
ошибкой. На локальном кандидате 0.12.15 `d95a37e5` она прошла без
зарегистрированных отказов у всех трёх участников.

26.12.2026 в повторном прогоне через системный Yggdrasil с
`--triangle-video --webrtc --room-outage --room-backlog` на Veil 0.12.14
сообщения из очереди доставлены, тестовые звук и видео восстановились.
При переподключении два участника зарегистрировали минимум по два сброса.
Проверка медиа после возвращения заняла 1,33–7,23 с. На отдельной локальной
сборке Veil ae21db12 та же проверка заняла 0,51–1,83 с без замеченных
сбросов. Для каждой сборки указан один прогон. Отсчёт начинается с проверки
медиа и не включает время предшествующего обрыва. Второй прогон ae21db12
в строгом режиме тоже прошёл без замеченных сбросов, но восстановление
обоих потоков заняло 6,11–7,44 с. Ускорение по этим замерам не доказано.
В третьем прогоне ae21db12 со строгой проверкой и `--return-relay` все
три профиля прошли возврат и отключение реле, выход из звонка, опустошение
очередей комнаты и последующую доставку сообщения. Проверка медиа до
возврата реле заняла 6,42–6,72 с. Сбросов очереди отправки не замечено.
Версия зависимости в приложении осталась прежней.

После выхода из звонка трёх профилей (`leaving`) каждый профиль ждёт
уведомлений о выходе обоих собеседников и опустошения очереди комнаты
(`draining`). Затем C отправляет одно сообщение (`follow-up`). Все профили
проверяют точное содержимое истории, отсутствие повторных уведомлений
и пустые очереди публикаций. Ранние замеры не включают это сообщение.
Первый быстрый повтор удаляет отменённые объявления комнаты. Проверка
на отметке 250 мс есть в `realtime_call_signal_test.dart`.

26 декабря 2026 года на Veil 0.12.14 максимальное время в мс до получения
уведомлений / опустошения очереди / проверки сообщения составило
1653 / 2472 / 2826 для системного узла с `--room-repair`, 1025 / 2070 / 2420
для встроенного с `--ng --auto --three --room-repair` и 313 / 519 / 1932
для системного с `--triangle-video --webrtc --room-outage --room-backlog`
и синтетическими медиаданными. Отсчёт у каждого профиля начинается после
барьера `finished` и включает последующее ожидание других участников.
Суммарные нижние оценки числа сбросов в локальных очередях за все этапы
составили 48, 48 и 24 соответственно. По ним нельзя судить о числе
потерянных сообщений чата.

После включения быстрых квитанций выхода и увеличения интервала до
первого повтора в тех же сценариях зарегистрировали 12, 11 и 0 быстрых
повторов выхода (ранее 13, 16 и 4). Новые максимумы в мс в том же порядке
составили 1739 / 2045 / 2317, 2241 / 2459 / 2851 и 408 / 525 / 3003.
В каждом прогоне получатели увидели все шесть уведомлений и сообщение
после звонка ровно по одному разу. Нижние границы сбросов составили
32, 48 и 10. На встроенном узле число попыток AppSendSealed выросло со
125 до 149, проверка выхода заняла больше времени. По единичным прогонам
с разным объёмом трафика нельзя заключить, что задержка или нагрузка
на очереди стабильно уменьшилась.

Для проверенных копий одного принятого сигнала комнаты размером до
4 096 байт, пришедших по быстрым путям в течение 100 мс, достаточно
одного набора ответов. Учитываются отправитель, устройство, подтверждение
источника, идентификатор кадра и признак быстрой квитанции. Дубли
не продлевают интервал. При отзыве согласия записи собеседника удаляются.
При заполнении 128 записей новые сигналы обрабатываются как обычно.
Анонимные и одноразовые ответы, обычный входящий канал и более поздние
повторы работают по прежним правилам. При потере ответа может
потребоваться следующий повтор.

При `XVEIL_LOG_STDOUT=1` и диагностике очередей `shared_room_receipts`
считает такие дубли по локальным этапам (решение 18). По этому счётчику
нельзя определить число сэкономленных пакетов. 26 декабря 2026 года на
Veil 0.12.14 во встроенном режиме с `--room-repair` зафиксированы два
совпадения, по одному на этапах опустошения очереди и проверки сообщения.
В системном WebRTC с обрывом связи и накоплением сообщений совпадений
не было. Оба прогона прошли проверки выхода и чата. Нижние границы
сбросов составили 40 и 10 соответственно. Совпадениями объясняется
лишь малая часть ответов в этих прогонах.

Для сравнения отправок во время одностороннего обрыва звука запустите
`XV_YGG_QUEUE_DIAGNOSTICS=1 python3 -B tool/yggdrasil_stand.py --triangle-video --room-repair -r expanded`.
Стенд относит попытки в `attempts_by_phase` к этапу отправки по локальному
журналу каждого процесса. Он считает `unmatched_by_phase` после завершения
процесса, учитывая поздний приём в очередь записи. Если одинаковая попытка
повторялась на разных этапах, остаток без пары попадает в `multiple`.
По этим метрикам нельзя судить о доставке получателю.

При смене состояния микрофона, камеры или экрана отменяются повторы
предыдущего обновления даже при возврате к той же комбинации. Перед
отправкой периодических сигналов и запросов восстановления звука сервис
тоже сверяет текущее состояние. После перезапуска очередь удаляет такие
устаревшие обновления. Уже переданные транспорту пакеты отозвать нельзя.

26 декабря 2026 года на системном Yggdrasil звук восстановился в прогонах
до и после изменения. На Veil 0.12.14 за время обрыва было 52 и 45 попыток
AppSendSealed, из них 44 и 34 без пары. Все 2 359 и 2 350 попыток AppRtData
на этом этапе дошли до локальной очереди записи. Нижняя граница общего числа
сбросов за все этапы осталась равна 48 в обоих прогонах. На неопубликованной
сборке Veil ae21db12 было 48 и 40 попыток AppSendSealed за время обрыва,
из них 16 и 11 без пары. В обоих прогонах реестр сессий не зафиксировал
отказов, но число тайм-аутов при постановке в очередь прямого соединения
за все этапы выросло с 20 до 27. Длительность и объём трафика различались.
Этого недостаточно для вывода о снижении нагрузки или потерь.

Для локальных сборок Veil с поддержкой `VEIL_DIAG_QUEUE_FULL=1` стенд
группирует отказы очереди сессии в `registry_full_by_phase` по этапу
локального журнала, типу отправки, приоритету и типу внешнего кадра.
Например, `single_p2_4/7` означает одного адресата, приоритет 2 и
AppSendSealed. Эти события пересекаются с общим счётчиком, складывать
их с `drops_at_least` нельзя. Другие очереди и истечение срока здесь
не учитываются. Отправка может пройти при повторе. Внешний тип не
раскрывает содержимое. Диагностика не выводит данные, идентификаторы
участников или отпечатки кадров. В сборках без поддержки этой функции,
включая Veil 0.12.14, поле тоже будет пустым.

26.12.2026 два прогона системного Yggdrasil с `--triangle-video --webrtc
--room-outage --room-backlog` и диагностикой очередей прошли проверки
синтетического медиа и чата без реле Veil. В локальной сборке 27166364
только с диагностикой из ae21db12 было 18 отказов. Все относились к
кадрам 4/7 одному адресату на локальной линии 4 для повторяемых отправок
DATA. Два отказа пришлись на переподключение, девять на этап после
восстановления, семь на выход. По редким предупреждениям можно было
подтвердить лишь 16. Отдельная сборка ae21db12 с изменениями допуска
DATA показала ноль таких отказов и шесть принятых прямых отправок с
ожиданием свыше 250 мс. В обеих сериях на этих участках не было отказов
4/6. Это не измеряет сквозные потери RTP и не доказывает устранение
проблемы в релизе. Версия Veil в xVeil не менялась.

В сборках Veil с меткой `source_wait` попытка учитывается перед ожиданием
места в очереди. Она входит в `attempts` и отдельно в `source_wait_attempts`.
Свободное место может найтись сразу. Счётчик не измеряет время ожидания.
При поддержке `source_admitted` поле `source_wait_matched` показывает,
сколько попыток приняли в локальную очередь. Передачу на запись и доставку
проверяют отдельно. Старые библиотеки не сообщают о приёме в очередь,
поэтому нулевое значение само по себе не доказывает потерю.

Стенд очередей включает `VEIL_DIAG_DIRECT_ADMISSION=1`. В сборках Veil
с этой диагностикой `direct_outcomes` разделяет результаты до и после
первого обращения к локальному отправителю. В `direct_windows` они
сгруппированы по доступному времени ожидания с учётом срока сообщения.
В `top_polled_timeout_bytes` показаны пять наиболее частых сочетаний
времени ожидания и размера зашифрованного кадра при тайм-ауте после
обращения. В `accepted_after_250ms` входят принятые кадры, у которых
доступное и фактическое время превысили 250 мс. Для `accepted_after_1s`
порог составляет одну секунду. Время ожидания в две секунды (`2s`)
учитывается отдельно от сокращённого по сроку жизни кадра. Учитываются только
завершённые вызовы. Отсутствие сессии
и истечение срока различаются. Старые сборки оставляют эти поля пустыми.
Идентификаторы участников и содержимое сообщений для этого не нужны.

`credit_fallbacks` показывает результат после истечения времени ожидания
прямой отправки. `relay_Accepted_retry_none` означает, что локальная очередь
приняла отправку через запасной узел. Это не подтверждает доставку и не
указывает на выделенное реле Veil. При исчезновении узла возможна одна
повторная прямая отправка того же зашифрованного кадра до исходного срока.
Результат повтора входит и в `direct_outcomes`. Складывать счётчики нельзя.

В системном тесте комнаты WebRTC с обрывом и очередью каждый профиль
проверяет активные сессии перед звонком, при изоляции, после восстановления
связи и опустошения очереди. Допустимы только два других участника с
выключенным признаком анонимного реле. Во время изоляции у C нет активных
сессий, у A и B есть только связь друг с другом. Проверки фиксируют
состояние в эти моменты. Участник комнаты может быть промежуточным узлом
для обычного трафика.

26.12.2026 в системном Yggdrasil с Veil 0.12.14 и локальной сборкой Debug
3ac07cf7 прошли все 12 проверок сессий, восстановились синтетические
потоки WebRTC и доставлены обе записи. В релизе отмечено не менее 14
сбросов, в локальной сборке предупреждений о переполнении не было.
Из прямых отправок 74 приняты, шесть вернули Missing, две завершились
тайм-аутом через 250 мс. В обоих случаях локальная очередь приняла
отправку через запасной узел без прямого повтора. В прежних журналах
такой детализации нет. Отдельный тест Veil с управляемыми часами
`ordinary_credit_recovers_when_the_alternate_hop_closes` проверяет одну
прямую копию при исчезновении запасного узла и отсутствие повтора после
истечения срока. Локальное изменение ещё не выпущено.

В комнатах WebRTC поля `direct_by_phase` и `top_timeout_bytes_by_phase`
используют последнюю отметку в журнале каждого участника. Этап `startup`
включает установление шести направлений. Этап `connected` начинается
после готовности комнаты, `isolating` перед обрывом связи с C,
`reconnecting` перед восстановлением пути, `recovered` после возврата
всех потоков. Дополнительный этап `relay` начинается перед подключением
реле, `relay-gone` после его отключения, `leaving` перед выходом C.
Поле `cumulative_drop_reports` содержит максимальное показание общего
счётчика на каждом этапе. Складывать показания нельзя.
Отсутствие этапа в сводке не гарантирует, что потерь не было.
Если отправка пересекла границу этапов, учитывается момент регистрации
результата. Он сам по себе не указывает причину тайм-аута.

Диагностическая сборка Veil 27166364 при отказе фиксировала локальную
очередь, семейство, тип и размер кадра. В двух коротких звонках WebRTC
все 8 отказов на системном и 13 на встроенном узле пришлись на зашифрованные
кадры приложения в очереди 4. После отказа длина очереди была нулевой.
На отправку доступны четыре единицы. Каждые начатые 1 536 байт занимают
одну единицу, максимум четыре на кадр. Место может оставаться занятым
после извлечения кадра из очереди. Сообщение в 3 650 байт и подтверждение
в 2 719 байт одновременно не помещаются. В предупреждении указана общая
ёмкость сессии 4 096. Причины потерь в других прогонах могут отличаться.

21.12.2026 в режиме `--webrtc --sustain --room-outage` с диагностикой
очередей Veil 27166364 показал минимум 192 отказа на встроенных узлах
и 160 на системных. В локальной сборке Debug Veil de3b4f40 на macOS
отправка по подтверждённой сессии может ждать до 250 мс в пределах
исходного срока. Нижние границы составили 16 и 5. Для 313 из 509 и
294 из 469 попыток отправки зашифрованных кадров найдена передача на
запись. Это отдельные прогоны разных сборок. Счётчик охватывает весь
трафик и не позволяет вычислить долю потерь. В трёх минутных интервалах
обоих прогонов локальной сборки WebRTC не зарегистрировал прерываний
звука, часть сэмплов была восстановлена. Максимальные интервалы между
кадрами видео составили 957 и 1 057 мс. Последующая проверка обрыва
с учётом отключения заняла 17,078 и 2,964 с. Все три сообщения доставлены
по одному разу в каждый профиль. Отдельный системный прогон с кодеками
доставил 36 000 контрольных кадров без дублей при минимуме в два отказа
очереди. Изменение Veil ожидает выпуска зависимости.

При повторной диагностике встроенных узлов на базе de3b4f40 во время
подтверждений обмена адресами зафиксировано 12 отказов на обычных
зашифрованных кадрах по 2 536 байт. В локальной версии Veil aabe2a21
обычные отправки по подтверждённым сессиям тоже ждут места в очереди.
Через 250 мс копию может принять активное реле. Одного адреса в кеше
недостаточно.

21.12.2026 в трёхминутных прогонах WebRTC на Mac с aabe2a21 предупреждений
о переполнении не было. На встроенных узлах приём в очередь подтверждён
для 321 из 528 попыток с ожиданием, передача на запись для 316 из 529
попыток всего. На системных узлах показатели составили 307 из 469 и
303 из 470. Учтены повторы и устаревающие обновления. Причины недостающих
подтверждений приёма остаются открытыми. Все три сообщения доставлены
каждому профилю по одному разу. Медиа прошли в шести направлениях, WebRTC
не зарегистрировал прерываний звука. Максимальные интервалы между кадрами
составили 1 062 и 1 057 мс. Проверка обрыва с учётом отключения заняла
18,089 и 5,004 с. Отдельно в `--room --wifi` с aabe2a21 на BV6600Pro
и Mac получены все 2 250 синтетических RTP-пакетов без дублей. Использованы
локальные сборки. Версия зависимости в xVeil осталась прежней.
В режиме `--discover --wifi` Android и Mac обменялись подписанными адресами
через Nostr за 2,990 с. После отключения Nostr и перехода с USB на Wi-Fi
передача вложения 8 МиБ + 17 байт продолжилась с отметки 3 407 872 байта.

В локальной версии Veil 1a1097af для DATA с явным ограничением срока
в публичной сети ожидание места в подтверждённой прямой сессии увеличено
до секунды в пределах исходного срока. Для обычных отправок и частных
сетей осталось 250 мс. До объединения квитанций комнаты трёхминутные
прогоны WebRTC дали следующие результаты с учётом повторов и обновлений,
которые могли потерять актуальность.

| Режим | Принято | Истёк срок | Missing | Передано на запись / попыток |
|---|---:|---:|---:|---:|
| Встроенный | 342 | 169 | 5 | 337 / 517 |
| Системный | 316 | 157 | 8 | 309 / 482 |

Все тайм-ауты произошли после обращения к очереди. В системном режиме
24 кадра приняты спустя более 250 мс. В обоих прогонах прошли 9 проверок
чата и 18 минутных проверок направлений без зарегистрированных прерываний
звука. Восстановление с учётом изоляции заняло 18,038 и 4,183 с.
Счётчики относятся только к локальной отправке.

Для подтверждённых сигналов комнаты xVeil объединяет одновременные
отправки квитанции по обычному каналу при совпадении участника, адресата,
кадра и версии разрешения. После завершения отправки повтор возможен.
Со всеми изменениями во встроенном режиме прошли 9 проверок чата и 18
проверок медиапотоков. Прерывания звука не зарегистрированы, максимальный
интервал между видеокадрами 1 025 мс, восстановление с изоляцией 16,018 с.
Из 508 вызовов очередь приняла 334, из них 23 после 250 мс. Число
тайм-аутов осталось прежним, 169. Ещё пять вернули Missing. На запись
передано 329 из 509 попыток. Из 157 тайм-аутов при ожидании до секунды
90 пришлись на кадры по 2 728 байт. Прогоны не доказывают доставку без
потерь. Версия Veil в xVeil осталась прежней.

Выполните `TMPDIR=/private/tmp/ flutter test --no-pub test/realtime_call_ack_test.dart`.
Задержите обычную квитанцию проверенного приглашения в комнату на живом
соединении. Следующее обновление присутствия и подтверждение сообщения
чата должны пройти. Дубликат ожидает текущую квитанцию, а после её отправки
может запросить следующую. Блокировка отправителя во время проверки или
ожидания в очереди отменяет ещё не отправленную квитанцию. Оба канала
приёма используют отдельную очередь квитанций комнаты. Одновременно
обслуживаются до четырёх отправителей, по одному заданию на устройство
или личность. Сигналы звонка из почтового ящика по-прежнему игнорируются.

26.12.2026 на системном Yggdrasil с обеими сборками Veil прошёл тест
обрыва и очереди с синтетическим WebRTC на трёх профилях. В Veil 0.12.14
отмечено не менее 20 сбросов. В локальной 1a1097af предупреждений о
переполнении не было. Из 90 прямых отправок очередь приняла 81, восемь
закончились тайм-аутом, одна вернула Missing. Семь тайм-аутов пришлись
на восстановление связи и один на выход. Снижение нагрузки на очередь
не подтверждено.

В локальной Veil 94b7e17c прямая отправка DATA по подтверждённой сессии
публичной сети сохраняет место в очереди до двух секунд в пределах
исходного срока. Для обычной отправки через 250 мс проверяется наличие
запасного пути. В частных сетях предел остался 250 мс. Размер очереди
не менялся. 26.12.2026 две локальные сборки Debug прошли одинаковый тест
обрыва и очереди WebRTC на трёх профилях с системным Yggdrasil на одном Mac.
На 1a1097af приняты 64 прямые отправки, пять тайм-аутов, шесть Missing.
На 94b7e17c приняты 82, четыре тайм-аута и четыре Missing. Четыре принятых
кадра ждали дольше секунды. Все четыре тайм-аута пришлись на проверку
запасного пути через 250 мс. Предупреждений о переполнении не было.
Число попыток и время восстановления различались, поэтому сравнивать
долю потерь по этим прогонам нельзя. Счётчик прямых отправок не отражает
последующую доставку через реле. В xVeil остаётся опубликованная Veil 0.12.14.

С локальной 94b7e17c тест `--p2p` на двух системных узлах прошёл за 40 с.
Очередь приняла все 36 наблюдавшихся прямых отправок. После отключения
Nostr проверены групповое и личное вложения, обратная передача файла и
подлинность пакетов в синтетических видео- и голосовом звонках.

Каждые 60 секунд участники повторно объявляют возможности комнаты.
Для каждого адресата xVeil проверяет членство и доступ к каналу. Если
участник уже в комнате и с его последнего сигнала прошло меньше 20 секунд,
подписанное зашифрованное объявление проходит по доступным живым каналам
без квитанции и записи в очередь повторов. Для первого приглашения,
восстановления после смены ключей, отсутствующих участников и тех,
от кого давно нет сигналов, сохраняется доставка с подтверждением.
Зависшее обновление не задерживает приглашения другим участникам.
Способ доставки выбирается локально и не входит в подписанное событие.

21.12.2026 три профиля на Mac с локальной сборкой Veil 1a1097af повторили
`--webrtc --sustain --room-outage` без реле Veil. В обоих прогонах прошли
9 проверок чата и 18 минутных проверок направлений. На этих интервалах
WebRTC не зарегистрировал прерываний звука. Использованы синтетические
звук и видео. Время восстановления включает изоляцию.

| Режим | Принято | Истёк срок | Missing | Передано на запись / попыток | Макс. пауза видео | Восстановление |
|---|---:|---:|---:|---:|---:|---:|
| Встроенный | 337 | 36 | 10 | 332 / 384 | 1 024 мс | 17,943 с |
| Системный | 313 | 15 | 7 | 306 / 336 | 1 011 мс | 4,088 с |

Число сообщений IPC о медленной отправке 233 байт снизилось с 90 и 86
до нуля. Предыдущий системный прогон был ещё до объединения квитанций.
По отдельным прогонам нельзя оценить долю потерянных пакетов. Тайм-ауты
остались на обоих путях, в том числе 19 и 4 при ограничении 250 мс.

Квитанции подтверждённых объявлений адресов P2P идут через отдельную
очередь. Одновременно работают до четырёх отправителей, для каждого
устройства или профиля отправки последовательны. Совпасть должны автор,
устройство, обратный путь, ID кадра, хеш содержимого и версия разрешения.
Обработка адресов продолжается во время отправки. Явный вызов доставки
по-прежнему ждёт квитанции. После завершения отправки повтор возможен.
Отзыв согласия останавливает ожидающую отправку. При закрытии профиля
ожидающие задачи отменяются, активные завершаются до сохранения
итогового состояния шифрования.

При интервале проверки связи 5 с первое периодическое объявление комнаты
уходит через 57,5 с, затем раз в минуту. При создании и смене ключей
объявления уходят сразу. 21 декабря с локальной сборкой Veil 1a1097af
за три минуты истёк срок 16 из 374 попыток отправки на встроенном пути
и 3 из 331 на системном. В каждом прогоне прошли девять проверок чата
и 18 минутных проверок медиапотоков.

Команда `bash tool/nostr_stand.sh --ng --auto --three --webrtc --room-outage --quic-pair --return-relay`
использует описанную выше тестовую медиабиблиотеку. A и B уже соединены
по QUIC на одном компьютере. C использует встроенную сеть. После обмена
адресами Nostr отключается. На этапе `relay` после возврата C стенд
подключает локальное реле Veil с известным ключом, затем отключает его.
При каждом переходе участники проверяют прямые маршруты, продолжение
звонка и новое сообщение. Ключ `--soak` добавляет до обрыва 30 минутных
интервалов со сменой автора. Итоговая проверка истории сверяет авторов
и исключает дубли.

26.12.2026 короткий смешанный прогон с `--room-backlog` и
`XV_YGG_QUEUE_DIAGNOSTICS=strict` прошёл на одном Mac с локальной Veil
3ac07cf7 и синтетическими потоками WebRTC. Все три профиля получили
сообщения периода изоляции и опустошили очереди до возврата Veil.
Восстановление заняло до 16,371 с с учётом изоляции. После отключения
Veil микрофон B остался выключенным, затем передачу аудио возобновили.
Во всех историях проверено отсутствие дублей, включая сообщение после
звонка. Сбросов в журналах нет. На C две отправки ждали принятия больше
секунды. Эта версия зависимости пока не опубликована.

22 декабря 2026 года полный смешанный прогон на одном Mac с Veil 0.12.14
и синтетическими звуком и видео прошёл все 180 минутных проверок по
направлениям. Прерываний звука не зарегистрировано. Максимальная пауза
видео 957 мс. Восстановление с учётом изоляции заняло до 15,669 с.
Во всех трёх историях одинаковые 32 сообщения без повторов. Осталось
17 предупреждений `LIMIT tx_queue`. Они выводятся по мере достижения
порогов, поэтому число предупреждений не равно числу отброшенных кадров.

Для системного Yggdrasil с той же тестовой медиабиблиотекой запустите
`python3 -B tool/yggdrasil_stand.py --triangle-video --webrtc --room-outage --room-backlog --return-relay`.
Три исходных соединения идут через ygg0. После возврата участника
и доставки обоих сообщений A запускает четвёртый одноразовый узел Veil.
Каждый клиент подключает только это реле по известному ключу через отдельный
локальный порт. Стенд проверяет точный состав активных узлов и признаки
реле до и после нового сообщения группы, отключает все пути к реле
и повторяет проверку с другим автором. На каждом этапе проверяются
два прямых медиаканала в том же звонке и опустошение очереди обновлений
группы. Обнаружение публичного реле здесь не проверяется.

26.12.2026 оба коротких прогона прошли на одном Mac с локальным кандидатом
Veil 0.12.15 `d95a37e5`. Для смешанного режима QUIC и встроенного Yggdrasil
к команде выше добавили `--room-backlog`. В обоих случаях использовали
синтетические потоки WebRTC и `XV_YGG_QUEUE_DIAGNOSTICS=strict`.
Библиотеку собрали в отдельном каталоге с `MACOSX_DEPLOYMENT_TARGET=12.0`
и `CARGO_PROFILE_RELEASE_STRIP=none` командой `cargo build --locked --release
-p veilclient-ffi --features node-embedded,allow-empty-seeds,packet-tunnel`.
Проверка ABI восстановления xVeil прошла без обработки полученной библиотеки.
При стандартном удалении символов Cargo на этом Mac загрузке мешало
неверное выравнивание LINKEDIT.

Во всех шести журналах сбросов отправки не обнаружено. Все профили
доставили накопившиеся сообщения до подключения реле и сверили чат
при подключённом реле и после его отключения. Восстановление с учётом
изоляции заняло до 3,143 с на системном Yggdrasil и до 20,880 с в смешанном
режиме. В последнем случае на изоляцию этого профиля пришлось 12,654 с.
У C в смешанном режиме две отправки ждали принятия более секунды.
Это отдельные прогоны с локальной заменой библиотеки. Закреплённая
в xVeil версия Veil не менялась.

В WebRTC с тремя профилями B отключает синтетический микрофон. С флагом
`--return-relay` он делает это при работающем реле и сохраняет состояние
после его удаления. Без флага вся проверка идёт без реле Veil. Все профили
должны видеть выключенный звук и включённое видео B. Для каждого из двух
замеров стенд ждёт, пока отметка времени статистики WebRTC продвинется
хотя бы на две секунды. До первого замера могут дойти пакеты в пути.
Между замерами у B не должны расти счётчики отправленных аудиопакетов
и байтов полезной нагрузки, а у A и C — счётчики аудиопакетов от B.
Для контроля проверяется продолжение приёма звука по путям C → A,
A → B и A → C.

После включения микрофона счётчики отправки у B должны расти. Все профили
должны снова получать звуковые отсчёты и видеокадры от обоих собеседников
в том же звонке и медиасеансе. Счётчики относятся только к интервалу между
замерами. Они не подтверждают тишину сразу после нажатия кнопки, работу
физического микрофона, воспроизведение на динамике или уровень звука.

26 декабря 2026 года все четыре прогона на одном Mac с Veil 0.12.14
прошли. Для прогона без реле уберите из команд выше `--return-relay`,
а для встроенного узла также `--quic-pair`. Во всех четырёх интервалах
прирост счётчиков аудио B на отправке и у обоих получателей равен нулю.
В колонке контроля указан минимальный прирост по трём проверенным потокам.
Последняя колонка даёт нижнюю границу сбросов за все этапы прогона.

| Маршрут | Пакеты B в обоих замерах | Байты нагрузки B в обоих замерах | Минимальный прирост контрольных пакетов | Сбросы очереди, минимум |
| --- | ---: | ---: | ---: | ---: |
| Системный без реле | 449 | 65 064 | 24 | 11 |
| Встроенный без реле | 214 | 14 332 | 40 | 5 |
| Системный с удалением реле | 216 | 18 595 | 10 | 12 |
| Встроенный с QUIC и удалением реле | 968 | 137 444 | 10 | 24 |

Ранее 26 декабря 2026 года оба прогона со сменой маршрута на одном Mac с Veil 0.12.14 прошли.
Заключительные проверки медиа после второй публикации при смене маршрута
заняли до 1 833 мс в системном режиме и 1 728 мс во встроенном с QUIC.
В это время не входят удаление реле и обновление списка участников.
Нижние границы сбросов очередей составили 13 и 24 соответственно.
В обоих прогонах счётчик объединённых быстрых ответов остался нулевым.

Отдельный тест в `test/group_call_test.dart` задерживает отправку обновления
присутствия до повторного входа в тот же звонок группы или закрытого
голосового канала. Новая отправка должна начаться сразу. Завершение
старой отправки не должно разрешать дубли, пока новая ещё выполняется.
Повторный системный прогон 26.12.2026 с Veil 0.12.14 прошёл проверки
обрыва, доставки очереди, возврата и отключения реле. Истории совпали,
хотя три процесса зарегистрировали не менее 8, 2 и 8 сбросов кадров.

26.12.2026 в обоих системных прогонах прошли 24 проверки состава
активных узлов, шесть проверок очередей после публикации и проверка
точного состава истории у каждого участника. На Veil 0.12.14 самое
долгое восстановление с учётом изоляции заняло 8,061 с. Суммарно
зафиксировано минимум десять сбросов кадров. На локальной версии Veil
`3ac07cf7` восстановление заняло 12,190 с. Предупреждений о переполнении
не было. Из 114 прямых отправок 107 получили допуск, для одной не было
сессии, шесть истекли через 250 мс. Все шесть приняли альтернативные
первые узлы маршрута. Прогон со встроенным Yggdrasil, парой QUIC и Veil
0.12.14 тоже прошёл, зарегистрировано минимум 56 сбросов. Проверка
синтетического WebRTC подтверждает продолжение звука и видео, но не
гарантирует доставку каждого пакета RTP.

Добавьте `--room-backlog` к `--room-outage` в любом из двух стендов
WebRTC. Пока C изолирован, A и C пишут в группу. Стенд проверяет запись
новых кадров для недоступных участников в очередь. B должен получить
сообщение A, пока C его не видит. Сообщение C пока видно только ему.
До возврата реле у каждого участника проверяются точный состав истории,
пустая очередь обновлений группы, звук и видео в том же звонке. После
выхода всех участников история проверяется снова. В журнале раздельно
показаны время до восстановления пути C стендом (`isolatedMs`), ожидание
взаимного допуска (`readmitMs`) и ожидание всех медиапотоков (`mediaMs`).
Время включает синхронизацию трёх процессов.

26.12.2026 на трёх узлах системного Yggdrasil с синтетическими
источниками WebRTC все шесть направлений восстановились за 11,920 с
с учётом изоляции на Veil 0.12.14. Очереди группы опустели, дублей
сообщений не было. При `XV_YGG_QUEUE_DIAGNOSTICS=1` транспорт сообщил
минимум о 16 сбросах кадров суммарно по трём процессам. После изменения
для слушателя с выключенным микрофоном повтор занял 5,032 с, сбросов
было минимум 14. Время взаимного допуска в двух прогонах различалось
от 0,419 до 5,406 с. В отдельном
прогоне на неопубликованной версии Veil `3ac07cf7` восстановление заняло
12,032 с. Предупреждений о переполнении не было, четыре попытки допуска
к прямой отправке истекли по тайм-ауту. Эти счётчики не измеряют потери
декодированного видео.

На Mac запустите `flutter test --no-pub test/call_bitrate_adapter_test.dart
test/veil_group_call_media_test.dart` с `TMPDIR=/private/tmp/`. Тесты
проверяют ограничения битрейта для пяти прямых получателей на каждом
шаге восстановления и после перезапуска. Если новый слушатель получает
наш звук, но выключил свой микрофон, перед добавлением его канала
приложение временно снижает частоту кадров и битрейт. Расчёт учитывает
средний размер кадра. При пиковых нагрузках и передаче ключевых кадров
возможны превышения.

При позднем подключении участника число активных сессий может всё время
оставаться положительным за счёт других участников. Для ожидающих снимков
групп и их частей xVeil читает локальный список соединений и приближает
повтор для активных адресатов Yggdrasil, включая выбранное устройство
контакта. После прошлой отправки остаётся десять секунд на квитанцию.
Ошибка чтения сохраняет прежний график повторов. Сама проверка не
открывает соединений. Запустите
`flutter test --no-pub test/outbox_peer_lanes_test.dart` для проверки
позднего подключения, объединения запросов и ожидания квитанций на части.

22.12.2026 оба прогона на трёх процессах Mac с Veil 0.12.14 и
синтетическими потоками WebRTC прошли. С системным Yggdrasil все шесть
направлений восстановились за 13,204 с, включая изоляцию. Со встроенным
Yggdrasil и парой QUIC полный интервал составил 26,494 с, из них 14,056 с
этот участник был изолирован. Обе записи дошли до подключения реле.
В смешанном прогоне проверены новые сообщения при возврате Veil и после
его отключения. В журналах осталось 12 и 15 предупреждений
`LIMIT tx_queue` соответственно. Длительность изоляции различалась,
поэтому напрямую сравнивать скорость транспортов по этим замерам нельзя.

22 декабря в одном прогоне с локальной сборкой Veil 1a1097af сообщение A
дошло до B с третьей попытки через 33 секунды. Теперь для обновления
группы в одном кадре активность получателя может приблизить первые два
повтора до 3 и 6 секунд после предыдущей попытки. Перед отправкой очередь
проверяет допуск и подтверждение. Последующие интервалы и сроки повторов
для фрагментированных снимков сохранены.

22 декабря до изменения повторов на Veil 0.12.14 прошёл системный прогон
`--triangle-video --webrtc --soak --room-outage`. Все 30 сообщений дошли
до каждого профиля. Прошли 180 проверок медиа. На 23-й минуте WebRTC
зарегистрировал прерывания 168 и 164 мс на двух входящих аудиопотоках C.
Максимальная пауза видео 1 023 мс. Восстановление с учётом изоляции
заняло до 1 962 мс. По пороговым предупреждениям очередь отбросила
не менее 64 отправок. На том же Mac параллельно шли другие проверки.

После изменения повторов на Veil 0.12.14 прошли короткие проверки очереди
на системном и смешанном маршрутах. В трёх смешанных прогонах с локальной
сборкой Veil 1a1097af участник B увидел сообщение A через 215–313 мс после
подтверждения разрыва. Предупреждений о переполнении не было, но истёк
срок 49 прямых отправок. Тест в `message_retry_route_up_test.dart`
удерживает подтверждения и проверяет два ранних повтора с последующим
возвратом к штатным интервалам.

21.12.2026 перед запросом восстановления аудио или видео получатель
стал ждать открытия локального канала и ещё 5 секунд. На одном Mac
оба длительных прогона прошли без запросов восстановления аудио.
В каждом получены все 36 000 кадров и девять подтверждений наличия
сообщений в чатах. В системном режиме с передачей на запись совпали
159 из 243 попыток 4/7, общий счётчик трёх процессов показал минимум
64 сброса. Для ранее подписанного процесса Debug с обновлённым Dart
совпали 170 из 283 попыток, минимум 96 сбросов. По одному прогону
нельзя сравнивать частоту потерь между режимами.

Для более длительной проверки укажите `VEIL_FFI_DYLIB` и
`HIDDEN_VOLUME_FFI_DYLIB`, как описано выше, и выполните одну из команд.

```sh
bash tool/nostr_stand.sh --ng --auto --codecs --sustain
bash tool/nostr_stand.sh --call --codecs --sustain -r expanded
```

Во встроенном и системном режимах после 60 секунд видео со звуком
следует обратный голосовой звонок на 30 секунд. Каждая сторона отправляет
50 кадров Opus в секунду, а во время видеозвонка ещё и 25 небольших
кадров VP8 в секунду. Стенд каждые десять секунд проверяет прямой маршрут
и даёт пять секунд на доставку оставшихся кадров. Смотрите последнюю
сводку каждого звонка. Все 12 000 кадров должны декодироваться у нужного
получателя с уникальными номерами внутри каждого потока. Задержка включает
кодирование, передачу, декодирование и вызов обработчика на одном компьютере.

21.12.2026 встроенный узел в режиме Debug доставил все 12 000 кадров
в каждом из двух прогонов. До отключения алгоритма Нейгла 95-й процентиль
задержки по потокам составлял 48–87 мс, после отключения — 44–45 мс.
При смене звонков остались предупреждения Veil `LIMIT tx_queue`.
Подсчёт медиакадров не отражает потери управляющих сообщений.

В прогоне `--codecs` с двумя профилями 21.12.2026 оба счётчика потерь
достигли как минимум 16 при ёмкости очереди 4096. Первое предупреждение
появилось между сигналом входящего голосового вызова и установлением связи.
Это накопительные счётчики сессий. По журналу нельзя определить тип
потерянных кадров.

21.12.2026 сборка Debug для macOS arm64 прошла проверку двух профилей
и два последовательных прогона с тремя процессами. Та же проверка
видеокомнаты прошла на трёх изолированных системных узлах. В одном
из ранних прогонов истекло время ожидания ответа тестового прокси Nostr.
При восстановлении соединения канал может смениться, поэтому стенд
теперь подаёт RTP с заданным интервалом до подтверждения всех участников.

Для загрузки группового вложения после перезапуска двух профилей выполните
`bash tool/nostr_stand.sh --ng --auto --bundle /путь/к/xveil.app --file`.
Каждому встроенному узлу нужен подписанный адрес второго устройства.
После публикации запроса обратного адреса клиент может оставить подписку
Nostr открытой до 30 секунд. Через неё на штатную проверку поступают только
предложения адресов. Если реле закроет подписку, остаётся плановый опрос.

Сначала получатель запрещает обмен адресами. После доставки состава группы
и ссылки на файл прокси блокирует обычное чтение почты. Получатель разрешает
обмен и один раз запрашивает файл. Стенд ждёт новое событие после выдачи
истории, сверяет адреса в обоих изначально пустых кешах и даёт на соединение
12 секунд. После отключения Nostr сверяются 1 МиБ + 17 байт, подтверждение
запроса и активные соединения через встроенные узлы. 21.12.2026 в двух
прогонах на одном Mac arm64 соединение заняло 1,83 и 1,62 с. Стенд использует
текущий код Dart, локального соседа и процесс из подписанной сборки Debug
до изменения TCP_NODELAY.

Для проверки связанных устройств выполните
`bash tool/nostr_stand.sh --ng --auto --bundle /путь/к/xveil.app --devices`.
Два профиля с принятыми контактами обмениваются кодом Nostr с разрешением
передачи адресов при локальном подключении QUIC. Стенд создаёт подписанную
группу устройств, делегирует второй ключ, сохраняет общий документ личности
на обоих устройствах и перезапускает профили. Документ передаётся локальной
проверке подписей. Адресат выбирается из состава группы. Сохранённый код
содержит физические ключи. После привязки он служит только для обмена
адресами. Получатель проверяет общую личность, членство, подпись устройства,
адресата и срок действия, затем сохраняет только адрес Yggdrasil. Обе стороны
заранее разрешили обмен и сохранили данные для доступа к почте Nostr.

Для настройки **после** привязки замените `--devices` на `--linked`.
Стенд создаёт группу устройств через локальный QUIC, удаляет тестовые
контакты и проверяет настройку без прямого соединения и без сохранённого
сертификата почты. Оба профиля сохраняют один секретный код `xvd1`.
Перед обменом адресами через WSS профили ещё раз перезапускаются.
На втором профиле работают штатные провайдер Nostr и контроллер P2P
с группой, службой сообщений и локальными настройками стенда. На первом
согласие задаёт стенд. Прокси считает открытия WebSocket. Запрос адресов
устройств без согласия или без связи с соседом не должен открывать
соединение. После проверки облака запрет P2P на втором профиле должен
остановить узел и исключить новый запрос к реле.

Для проверки распространения документа на macOS выполните
`bash tool/nostr_stand.sh --ng --auto --linked` с указанными выше
библиотеками. Исходный документ устанавливается локально. После обмена
адресами стенд отключает прокси Nostr. При обрыве связи между встроенными
узлами один профиль добавляет в документ третий тестовый ключ и ставит
обновление в очередь. Второй профиль сохраняет правку заметки. После
восстановления связи штатная синхронизация второго профиля применяет
документ и отправляет сохранённую версию обратно. Стенд сверяет байты
в каждом направлении и проверяет полномочия трёх ключей одной личности
после объединения. Состав группы и список получателей должны сохраниться.
Оба устройства привязаны до создания общего документа, поэтому в списке
может быть и запасной адрес личности.

После копирования файла первый профиль отзывает третий ключ. Второй
должен сохранить отзыв, отклонить этот ключ, подтвердить полномочия двух
привязанных устройств и отправить обновлённый документ обратно. При
отдельном удалении второго устройства стенд по-прежнему обновляет
документ для проверки подписей локально. После остановки обоих узлов
стенд открывает второе хранилище без сети и побайтно сверяет документ
с отзывом третьего ключа. 22.12.2026 проверка прошла за 54 секунды на
одном Mac с Veil 0.12.14 и встроенными узлами.

В личном облаке откройте «Настройки облака» и нажмите «Связь для
синхронизации». Откроется раздел «Устройства». Режим хранения останется
прежним, публикация адресов не включится. В меню нужного устройства
выберите «Связь для синхронизации». Переход доступен, даже если устройство
ещё не сообщило ни об одной копии файла. В `test/devices_screen_test.dart`
этот путь до меню проверяется на экране 360 × 740 на русском, английском
и испанском языках.

Проверка читает локальные данные о соединениях
и разрешениях. Сверяется физический ключ, поэтому подключение другого
устройства той же личности не засчитывается. После смены разрешений
нажмите «Проверить ещё раз». Окно показывает прямую связь, доступность
реле Veil и состояние обмена адресами через Nostr. Ответ реле сам по себе
не подтверждает доставку заметки или файла. Проверка не публикует адреса
и не открывает соединений с реле.

Если обмен адресами разрешён, окно до минуты показывает ошибку подготовки
адреса, явный отказ реле или отсутствие подтверждения. Успешное чтение с
реле не снимает предупреждение. При принятой публикации оно исчезает.
Ограничения текущих настроек имеют приоритет. Проверки с имитатором реле
есть в `test/nostr_call_lookup_test.dart`, тексты на русском, английском
и испанском проверяются в `test/chat_routes_test.dart`.

После запуска без сети `--linked` ждёт автоматического запроса адреса
в течение пяти секунд после подключения обоих узлов и первой публикации.
На другом устройстве P2P пока запрещён. После разрешения оно должно
получить подписанный адрес за пять секунд без ручного опроса. До исправления
первый этап показал ноль запросов. Замеры не включают запуск узлов и не
ограничивают время подключения и синхронизации. Дальше при проверке
соединения стенд опрашивает обе стороны. Событие от встроенного узла
запускает проверку только для связанных устройств. Состав и разрешения
проверяются заново. Объединение повторов, отмену при обрыве и загрузку
настроек проверяют `test/nostr_poll_test.dart` и
`test/p2p_policy_follows_the_identity_test.dart`.

Если группу создали до перехода на общий идентификатор, создатель
сохраняет в локальной настройке `devices.creatorRoute.v1` идентификаторы
группы, владельца и своего устройства. На том же устройстве общий адрес
дублировал рассылку участникам. Запись позволяет лишь убрать этот повтор.
Она не даёт прав доступа или подписи за владельца. Старые группы,
профили без записи и другие физические устройства сохраняют прежний
запасной маршрут. В двух сценариях со встроенным узлом после повторного
открытия профиля у создателя должен остаться один адрес второго устройства.

После подтверждений в сценариях `--ng --auto --linked`,
`--ng --auto --devices` и `--cloud` с системным Yggdrasil проверяем всю
очередь каждого тестового профиля. Даже если для физического адреса
второго устройства очередь пуста, в ней может остаться копия на общий
адрес. На этапе `--cloud`, когда доступен только Nostr, прямую связь
возвращаем после двух секунд с пустыми очередями и неизменным числом
принятых реле событий.

27.12.2026 на macOS с локальным кандидатом Veil 0.12.15 `d95a37e5` три
прогона `--linked` остановились при проверке первых квитанций. Заметка
дошла. В прогонах с диагностикой в очередях остались два объявления
адресов для устройств и одно для общей личности. `Device cloud pending`
выводит только количество записей по сторонам, категориям получателей
и типам данных. Теперь квитанции за объявления адресов от общей личности
с первой попытки идут обычным надёжным способом. Сохранились выбор
устройства, ограничение частоты и проверка разрешений. Для других
контактов по-прежнему действует сокращённый срок отправки квитанции.
С прежним лимитом 35 с на этап два прогона заняли 72 и 71 с целиком.
Все очереди опустели, предупреждений `LIMIT tx_queue` не было.

При проверке снимков группы на собственном адресе и запросов содержимого
очередь один раз за проход читает ключ подписи группы устройств. При
ошибке или ожидании дольше двух секунд зависимые кадры остаются в очереди.
Отправка остальных продолжается. Два теста `unavailable authority check`
в `durable_redrive_test.dart` имитируют ошибку и зависание. Пока чтение
не завершилось, повторное не запускается. Устаревшие копии удаляются
только после новой успешной проверки.

26.12.2026 оба сценария со встроенным узлом прошли. В одном прогоне
системного Yggdrasil без реле Veil метаданные третьей версии пришли
через локальное реле Nostr на 41,07 с от старта. На 43,93 с содержимое
ещё отсутствовало. Прямая связь вернулась на 44,14 с. На 44,95 с
содержимое пришло и обе очереди опустели. На 45,71 с проверили, что
исключённое устройство потеряло доступ.

В паре прогонов `--linked` 26.12.2026 число попыток отправки на общий
адрес снизилось с 49 до 26, медленных отправок IPC — с 16 до 9.
Учтены оба профиля и повторы. Оба прогона зарегистрировали сброс в
очереди. По предупреждению нельзя определить конкретный кадр. Привязанное
устройство может использовать общий адрес, пока физический адрес
владельца не подтверждён.

После исправления 26.12.2026 повторные прогоны заняли 54 с
(`--linked`), 44 с (`--devices`) и 46 с (системный `--cloud`). Только
в `--linked` было предупреждение очереди. Во всех трёх случаях
отозванное устройство исключено.

26.12.2026 на одном Mac за 54 с прошёл сценарий `--linked` со встроенными
узлами, включая правки из очереди, автоматическую передачу файла и отзыв
доступа. Veil выдал одно предупреждение `LIMIT tx_queue`. Отдельный тест
`--cloud` на системных узлах прошёл за 45 с без этого предупреждения.
После перезапуска через Nostr пришли только метаданные. Содержимое пришло
и очереди опустели после восстановления связи через ygg0.

21.12.2026 оба сценария, `--devices` (44 с) и `--linked` (46 с), проверили
эти данные на двух профилях одного Mac с ранее подписанным процессом Debug.
Проверены отсутствие связи с соседом, запрет P2P, прямое соединение через
Yggdrasil, обрыв, восстановление и отзыв ключа. Тесты Flutter отдельно
проверяют обновление окна, закрытие профиля и связь с другим устройством.

В разделе «Устройства» откройте меню второго устройства и выберите
«Адреса устройств через Nostr». Создайте код на одном устройстве,
передайте его через QR или вставьте по защищённому каналу на другом.
Укажите хотя бы одно общее реле WSS и разрешите обмен на обоих устройствах.
Код защищает данные об адресах, включая IP и порты. Реле видит IP
подключения, время и размер событий. Одного кода для доступа недостаточно.
Перед использованием адреса Yggdrasil получатель проверяет подпись
по актуальному документу личности и членство в группе. Для смены кода
замените его на обоих устройствах. Удаление настройки отключает этот
маршрут. Потерянное устройство нужно отозвать отдельно.

Без Nostr и реле Veil передаётся заметка. При обрыве связи второе устройство
ставит в очередь правку размером 512 КиБ и 17 байт. После восстановления
проверяются текст и подтверждения. Выбранный для репликации файл размером
1 МиБ и 17 байт загружается автоматически и сверяется побайтно. После отзыва
ключа и исключения из группы сессия закрывается, локальный узел продолжает
работать, подключение по прежнему адресу отклоняется. 21.12.2026 проверка
прошла на одном Mac arm64 с двумя процессами узлов, текущим кодом Dart
и нативными компонентами из подписанной сборки Debug. Интерфейс привязки,
публикация документа в сети и разные физические устройства в тест не входят.

Для согласования P2P запустите `bash tool/nostr_stand.sh --ng --p2p -r expanded`.
Вместо `--p2p` используйте `--call`, `--room` или `--file` для поиска до первого
планового опроса либо `--yggdrasil` для личной переписки и возврата реле.
21.12.2026 сигнал видеозвонка пришёл за 814 мс, приглашение в комнату
на двоих за 826 мс. Пакеты RTP тестовые. В сценарии P2P после отключения
Nostr проверены загрузка группового вложения, передача файла в обратную
сторону, видео и голос.

Для проверки совместимости на macOS нужен образ Docker
`xveil-ygg-stand:local`. Команды для запуска приведены ниже.

```sh
python3 -B tool/yggdrasil_ng_stand.py --mixed
bash tool/nostr_stand.sh --ng --p2p --mixed --codecs -r expanded
bash tool/nostr_stand.sh --ng --room --mixed --codecs -r expanded
python3 -B tool/yggdrasil_stand.py --triangle-video --codecs -r expanded
```

С параметром `--mixed` системный Yggdrasil 0.5.15 в изолированном
контейнере подключается к Yggdrasil-ng 0.3.3 через сеть Yggdrasil.
Узлы устанавливают соседство через отдельный локальный сокет. Стенд
проверяет открытый ключ системного узла и счётчики ygg0. Проверяются
синхронизация облака после перезапуска, согласование через Nostr,
вложения в обе стороны, видеовызов, обратный голосовой вызов и комната
на двоих. Последняя команда запускает три системных узла и три отдельных
процесса Flutter.

26.12.2026 все три смешанных теста прошли с 0.3.3 и Veil 0.12.14.
После возврата разрешения в комнате восстановились Opus и VP8. На двух
встроенных узлах привязанные устройства автоматически восстановили
синхронизацию облака. При смене маршрута Nostr опустошил очереди к 28-й
секунде. На 55-й секунде без сети проверены обе истории и пустые очереди.

Для `--codecs` на macOS нужны clang и доступные через pkg-config библиотеки
`opus` и `vpx`. В каждом активном направлении передаются десять кадров Opus
по 20 мс и для видео пять независимых ключевых кадров VP8 размером 64×48.
При получении проверяются частота звука и рисунок яркости отправителя
после декодирования полезной нагрузки RTP. После возврата разрешения
проверка повторяется. Для трёх участников проверяются шесть направлений,
четыре при отключении связи A–B и снова шесть. Стенд проверяет короткие
серии на одном Mac. Захват и воспроизведение на устройствах, качество
длительной связи и обработку в WebRTC приложения нужно проверять отдельно.

Дополнительная проверка метаданных запускается командой
`bash tool/nostr_stand.sh --cloud -r expanded` или с `--ng --cloud` для
встроенных узлов. Оба варианта используют временное реле Nostr в Docker.
При первой связи включите обмен группами у обоих контактов, оставив
обмен адресами выключенным. После правки без сети перезапустите оба
профиля. Без прямой связи дождитесь новой версии и опустошения очередей
без ручного опроса Nostr. Проверьте одну версию и отсутствие файла на
получателе. Отключите Nostr, верните прямой маршрут по известному адресу,
проверьте текст и отзыв доступа. 21.12.2026 с ygg0 в Docker метаданные
пришли на 39,8 с, очереди опустели на 129,1 с, текст проверен на 130,3 с.
С Yggdrasil-ng те же этапы заняли 39,1, 128,4 и 129,6 с от начала теста.
22.12.2026 при повторе с ygg0 в Docker те же этапы завершились на 41,6,
130,9 и 131,9 с. От появления версии до опустошения очередей прошло
около 89 с. После отключения Nostr стенд сам запрашивает соединение
по известному адресу. Автоматический возврат маршрута здесь не измеряется.

На встречные обновления и квитанции уходило три интервала опроса по 30 с.
Теперь, когда реле Nostr принимает новый снимок группы или его часть,
клиент может подписаться на ответы на срок до 30 с один раз в минуту.
На одном маршруте это время делят до 16 групп. Для ответов от каждого
реле одновременно используется не более одного дополнительного WebSocket.
После обрыва новая принятая публикация снимка или его части позволяет
один раз восстановить подписку до истечения исходного срока. Третье и
последнее подключение возможно, если за это время то же реле явно
отклонило и затем приняло кадр с тем же ранее не опубликованным
идентификатором. В памяти маршрута хранится до 16 пар из реле и
идентификатора отклонённого кадра. При остановке маршрута и по истечении
срока список очищается. Действующие соединения с другими реле сохраняются. Реле видит время каждого
дополнительного подключения WebSocket и прежнюю метку
входящего ящика. Идентификатор группы остаётся внутри зашифрованного
сообщения. Если в открытом окне ни одно реле не приняло новый одиночный
кадр снимка и хотя бы одно явно отказало, плановая проверка очереди может
повторить эту отправку через три секунды после первой попытки. При получении
отказа маршрут контакта должен оставаться прежним. Перед отправкой заново
проверяются разрешения. Части снимка и последующие повторы сохраняют
прежний график. Отказ записи не запускает подписку, повторы не продлевают её.
Перед подпиской и доставкой повторно проверяются разрешения. Остальные
группы и личные сообщения забираются при обычном опросе. Проверка
выполняется командой `flutter test --no-pub test/nostr_call_lookup_test.dart`.

22.12.2026 после изменения с системным Yggdrasil версия появилась на
40,56 с, очереди опустели на 41,39 с, текст проверен на 42,40 с.
Со встроенным узлом те же этапы прошли на 40,01, 40,83 и 42,02 с.
В обоих случаях проверен отзыв доступа. Замеры локальные. Первая
версия по-прежнему поступила при очередном опросе.

После опустошения очереди может появиться встречное обновление. Теперь
перед включением Yggdrasil стенд две секунды проверяет, что обе очереди
пусты и число событий, принятых реле, не меняется. При повторе с этой
проверкой метаданные, завершение обмена квитанциями и текст зафиксированы
для системного узла на 40,455, 43,291 и 44,328 с, для встроенного
на 39,709, 42,802 и 43,994 с.

В одном из ранних запусков во время пересборки на внешнем диске процесс
перестал отвечать. Теперь каждый запуск использует отдельную копию
программы. Точную причину зависания установить не удалось.

Для переноса истории запустите
`python3 -B tool/yggdrasil_stand.py --plain-name 'device history survives both' -r expanded`.
На одном Mac два изолированных системных узла Yggdrasil соединяются по
известному адресу без реле Veil и Nostr. Два принятых контакта связывают
устройства через подписанный снимок. В первом опыте без принятия контакта
снимок не поступил за 60 с. Стенд предполагает предварительное согласие
и пропускает интерфейс привязки. У каждого профиля отдельный зашифрованный
том и пустой локальный кеш настроек при каждом открытии.

После переноса двух сообщений, контакта, звонка и языка стенд разрывает
связь. На одном устройстве появляется непрочитанное сообщение, на другом
скрываются реакции. После перезапуска обоих профилей без сети стенд
побайтово сверяет кадры очереди группы устройств. При восстановлении связи
второе устройство запрашивает историю, отмечает сообщение прочитанным,
переименовывает контакт и добавляет звонок. При повторном запросе проверяются
новая временная отметка на источнике и две секунды пустых очередей.
После второго запуска без сети в обоих профилях должны остаться три
сообщения без дублей, одинаковые позиция и время прочтения, два звонка,
закреплённый контакт с новым именем и обе настройки. Непрочитанных нет.
26.12.2026 последняя проверка прошла через 17,637 с на Veil 0.12.14
и через 17,671 с на локальном кандидате 0.12.15 `d95a37e5`.

- `personal cloud` проверяет правки заметки в обе стороны. Выключите
  второй узел, сохраните на первом текст размером 512 КиБ и ещё 17 байт,
  перезапустите оба. Проверьте текст, одну версию, пустые очереди
  и отсутствие записей в личном чате. После исключения второго узла
  его подписанный запрос следующей версии должен получить отказ.
- `concurrent cloud` разрывает соединение после второй версии заметки.
  Сохраните разные правки на двух узлах и перезапустите оба с непустыми
  очередями. После подключения проверьте оба текста на каждом узле.
  На втором объедините их, указав оба родительских ID. Повторите
  синхронизацию. После загрузки текста устройство ещё может отправить
  подтверждение о наличии копии. Дождитесь, пока оба узла увидят две копии
  и обе очереди останутся пустыми две секунды. Откройте узлы по одному
  без сети. Проверьте всю исходящую очередь до запуска облака и после
  чтения текста. Оба подтверждения должны сохраниться. В прогоне 21.12.2026 обе правки стали доступны за 2,14 с
  после подключения. При повторном запуске каждый узел прочитал одну
  объединённую версию с номером 4.
- `interrupted cloud` проверяет два обрыва при загрузке файла размером
  6 МиБ и ещё 17 байт. После передачи минимум 2 МиБ стенд разрывает
  соединение и проверяет первую часть. В первом случае загрузка по
  запросу остаётся открытой. Во втором получатель перезапускается
  с выбранной автозагрузкой. После подключения проверьте целостность,
  одну запись и объём передачи меньше размера файла с учётом накладных
  расходов. Повторно нажимать кнопку загрузки не требуется.

#### Запросы контактов и группы

В первых трёх сценариях два пустых профиля, без реле и принятых контактов.
Один участник получает приглашение Yggdrasil от другого. Проверяются
входящий запрос, явное принятие, приветствие, ответ и оба подтверждения.
В обеих историях должны быть ровно два одинаковых ID без повторов.
В варианте без перезапуска первый участник создаёт группу и добавляет
второго. Проверяются отправка и ответ с нативными подписями и ключами
эпохи группы. В обеих историях каждое сообщение встречается ровно один раз.
Начните групповой голосовой звонок и войдите со второго клиента. Стенд
использует штатную сигнализацию и нативные парные каналы с тестовым
аудиодвижком. Проверьте аутентифицированные пакеты RTP в обе стороны.
Отзовите разрешение через тестовые функции на обоих клиентах, дождитесь
закрытия каналов, верните разрешение и проверьте новые пакеты в той же
комнате. Тестовый движок принимает только прямые каналы. Проверьте выход
второго участника и завершите звонок на первом клиенте.
Затем проверяются приглашение в приватное сообщество, отсутствие членства
до явного принятия, два сообщения в новом текстовом канале и вступление
в отдельное публичное сообщество по заранее переданной ссылке.
На двух изолированных узлах ygg0 с Veil v0.12.14 вступление завершилось
через 20,25 с от запуска 21.12.2026. Оба участника онлайн. Восстановление
после отключения и публичный поиск проверяются отдельно ниже.
Для отдельного запуска добавьте к команде Python `--plain-name 'first contact'`.
Переходники заменяют только адрес TCP. Стенд формирует приглашение и
подключает узел через нативный API без камеры и буфера обмена.

Запустите `python3 tool/yggdrasil_stand.py --plain-name 'partitioned group' -r expanded`
на двух изолированных узлах ygg0 без реле Veil. После обмена сообщениями
в группе и канале приватного сообщества стенд разрывает единственное
соединение. Каждый пишет в обе беседы без связи. Стенд меняет сохранённые
отметки времени, имитируя пять часов без ответа, перезапускает оба узла
и открывает зашифрованные профили. В каждой истории должны быть два
исходных сообщения и только своё новое. Стенд подключается по сохранённому
приглашению и сообщает обеим службам обмена сообщениями об открытии сеанса.
После подключения в каждой беседе сверяются четыре пары «автор и номер
сообщения», тексты, отсутствие дублей и пустые очереди.

Затем стенд публикует пятое сообщение канала и разрывает прямую связь после
сохранения у получателя, до отправки быстрой или обычной квитанции. После
перезапуска обоих узлов без сети сверяются идентификаторы и все байты
каждого снимка канала в очереди для этого получателя. В очереди должен
быть сохранённый снимок с тем же идентификатором в кадре. Проверяются
ссылка на запись у получателя и повторный приём того же снимка через
ygg0. После ещё одного перезапуска без сети у обоих участников должны
остаться четыре сообщения группы и пять сообщений канала, очереди пусты.

Пока связи нет, владелец исключает участника из группы и сообщества
и снова пишет в обе беседы. До подключения перезапускаются оба узла.
Проверьте получение обоих решений, пустые очереди и ещё один запуск без
сети. Новые сообщения видит только владелец. Исключённый участник не может
писать. Проверяются сохранённые права и видимая история двух настольных
клиентов. Автопоиск адреса и реальное ожидание пяти часов в тест не входят.

Выполните `bash tool/nostr_stand.sh --group-handover -r expanded` с двумя
системными узлами Yggdrasil и одноразовым локальным реле Nostr. Оба контакта
разрешают групповую почту до разрыва. После имитации пяти часов тишины и
перезапуска обоих профилей стенд ждёт отказов по обеим меткам Nostr и
проверяет обе очереди группы и канала. Затем включается только Nostr.
Стенд оставляет первую запись без ответа и ждёт, пока клиент закроет
соединение. На каждый этап восстановления с учётом повторов отводится до 100 с.
Без ручной отправки реле должно принять события по обеим меткам, истории
должны совпасть, а очереди опустеть при отключённом прямом пути. Стенд
повторно подключает Yggdrasil по сохранённому приглашению. Две новые записи
должны дойти без дополнительных публикаций на доступном реле Nostr. Затем
стенд отключает Nostr и проверяет повторную доставку записи канала через
Yggdrasil при потере подтверждения. Для другой записи после перезапуска
обоих профилей прямой путь остаётся закрытым. Через Nostr должна прийти
точная копия сохранённых данных, а подтверждение должно очистить очередь.
После нового запуска без сети в истории должна быть ровно одна запись
с исходным идентификатором. Владелец без сети исключает участника из обеих
бесед. После перезапуска доступен только Nostr. Для каждого восстановления
проверяются новые события по обеим меткам при отсутствии активных соседей.
После очередного запуска без сети исключённый участник не может писать
и не видит более поздних записей владельца.

Команда `bash tool/nostr_stand.sh --group-handover --long-outage -r expanded`
добавляет второй обрыв после первого возврата прямой связи. Оба профиля
и системные интерфейсы Yggdrasil продолжают работать. Прокси TCP отклоняет
повторные подключения. Сразу после обрыва и ещё раз спустя минимум 85 с
оба профиля пишут в обе беседы. Каждый раз нужны новые события по обеим
меткам Nostr, совпадение историй и пустые очереди. Стенд открывает только
прокси и ждёт нового трафика и допуска на обеих сторонах без ручного
подключения или уведомления о готовности сессии. Следующие записи группы
и канала должны получить подтверждения без новых публикаций в Nostr.
Далее выполняются обычные проверки повторной доставки, перезапуска без
сети и исключения участника.

27.12.2026 на macOS с Veil 0.12.14 обе партии через Nostr прошли
за 1,7 и 1,9 с. Прямая связь вернулась через 33,1 с после открытия
прокси. Позже при потере прямого подтверждения уже сохранённая запись
пришла повторно через Nostr без дубля в истории. Оставшиеся очереди
опустели через 84,9 с после повтора. Оба исключения сохранились после
перезапуска. Время включает ожидание опросов и повторных попыток.
Это один прогон за 333 с на двух изолированных системных интерфейсах
с локальным реле Nostr.

Если старая запись сообщества приходит раньше уведомления об исключении,
клиент повторно отправляет квитанцию о хранении. До исправления три такие
квитанции оставались у бывшего участника после очистки очереди владельца.
Теперь транспорт подтверждает получение такой квитанции от знакомого
контакта, если принятый журнал управления подтверждает его прежнее
членство. История остаётся закрытой, бывший участник не учитывается как
хранитель данных. Обычные запросы синхронизации, неверный формат квитанции
и запросы посторонних по-прежнему отклоняются.

В журнале стенда указаны типы кадров в очередях, число принятых записей по каждой
метке и число запросов чтения и записи без ответа. Через восемь секунд
ожидания ответа реле стенд закрывает соединение. Клиент не получает
ложного подтверждения или сообщения о пустом ящике. Намеренно потерянный
запрос учитывается отдельно.

Если принятый контакт разрешил групповую почту, очередь может отправить
запись группы или её фрагмент через Nostr во время ожидания прямой связи.
Интервал повторов рассчитывается отдельно для каждого кадра. Сохранённое
время проверки связи при этом не меняется. Если прямая сессия вернулась до
подтверждения, в течение 10 с очередь может один раз отправить каждый такой
кадр напрямую с обычными ограничениями очереди. Приём события реле сам по
себе не удаляет кадр из очереди.

26 декабря 2026 года расширенная проверка прошла с системным Yggdrasil
и локальным реле Nostr на закреплённой версии Veil 0.12.14 и локальной
сборке d95a37e5. Обе очереди опустели через 33,2 и 33,0 с после постановки
уведомлений об исключении в очередь соответственно. Проверка без сети
завершилась через 100,2 и 99,4 с от начала теста. На 0.12.14 клиент
восстановился после одного тайм-аута чтения с реле.

В прежнем коротком тесте на Veil 0.12.14 при намеренной потере ответа
обе очереди опустели за 27,8 с
после включения Nostr. В том же прогоне проверены прямая доставка, повтор
без дублей и сохранение исключений участников после перезапуска. Весь
сценарий занял 55,6 с. В одном предыдущем прогоне локальное реле неожиданно
не ответило, и истории не совпали за 60 с. Проверка с намеренной потерей
ответа показывает восстановление клиента. Время доставки через публичное
реле может отличаться.

Команда `python3 tool/yggdrasil_stand.py --plain-name 'group recovery through a returning' -r expanded`
повторяет разрыв, оставляя прямой путь закрытым после перезапуска.
Каждый клиент регистрирует одно локальное тестовое реле с известным ID.
Стенд отклоняет первые подключения и открывает оба пути. Клиенты должны
сами подключиться только к этому реле и доставить обе очереди. После
сохранения следующего сообщения канала, до отправки подтверждения,
стенд отключает получателя, останавливает реле и открывает оба профиля
заново. Проверяются ID и байты кадров канала в очереди и запись у получателя.
После подключения через ygg0 по сохранённому приглашению получатель должен
снова обработать те же данные. В истории остаётся одна запись, очередь
отправителя пустеет. Затем повторяются проверка историй без сети и исключение.

26.12.2026 оба сценария с системным Yggdrasil и Veil 0.12.14 прошли.
После допуска прямого соединения до совпадения историй и опустошения
очередей при повторе прошло 2,232 с после потери прямой связи и 2,435 с
после потери реле. В обоих случаях байты очереди сохранились после
открытия профилей, сообщение осталось в одном экземпляре, исключение
участника сохранилось после перезапуска. Стенд перезапускает узлы внутри
одного тестового процесса. Отключение питания не моделируется.

Команда `python3 -B tool/yggdrasil_stand.py --plain-name 'group recovery through a volunteer' -r expanded`
проверяет потерю двух подтверждений подряд. После перезапуска профилей
стенд отклоняет обе попытки подключения к штатному реле. Очереди группы
и канала должны опустеть через временное реле. Получатель сохраняет ещё
одну запись канала, но до подтверждения стенд отключает временное реле.
Оба клиента продолжают работать 75 секунд без связи. Каждую секунду
стенд сверяет идентификаторы и байты кадров канала в очереди и проверяет
отсутствие активных соседей. Оба клиента должны повторить подключение
к штатному реле ещё во время обрыва. После открытия путей к нему истории
должны совпасть, а очереди опустеть без нового приглашения и ручной
отправки. Следующее подтверждение теряется на штатном реле. Затем стенд
повторяет перезапуск без сети, доставку через ygg0 и проверку исключения.
Реле работают на локальном интерфейсе с разными закреплёнными ключами.
Обрыв длится реальные 75 секунд. Предыдущие пять часов тишины имитируются
в записях о повторных попытках.

26.12.2026 оба прогона прошли. На Veil 0.12.14 клиенты подключились
к штатному реле с разницей 26,7 с. Стенд увидел обе сессии через 62,5 с
после открытия путей. Ещё через 53,6 с очереди опустели. На локальной
сборке d95a37e5 эти интервалы составили 5,3 с, 49,1 с и 3,7 с. В обоих
случаях после второй потери подтверждения осталась одна копия записи,
а исключение сохранилось после перезапуска. У клиентов независимые таймеры
повтора. Отправитель может восстановить связь с реле раньше получателя.
По одному прогону на версию нельзя судить о разнице в быстродействии.

Если число сессий выросло с нуля и клиент за первые 20 с повторил
отправку групповой записи одним кадром, после третьей или более поздней
попытки очередь один раз сокращает интервал. Следующая попытка назначается
через 30–40 с с учётом разброса по кадрам. Счётчик попыток продолжает
расти. Проверки очереди, разрешений, срока действия и занятости транспорта
сохраняются. Это интервал планирования, срок доставки не гарантирован.
Команда `TMPDIR=/private/tmp/ flutter test --no-pub test/outbox_peer_lanes_test.dart --plain-name 'a late relay recipient'`
проверяет разницу в 27 с на управляемых часах. Отдельно проверяются
полученное подтверждение, прежний график фрагментов и кадр другого типа
с префиксом групповой записи.

После изменения в тесте с обрывом на 75 с обе версии повторно отправили
тот же неподтверждённый кадр. На 0.12.14 разница между подключениями
составила 18,9 с, повтор состоялся через 35,1 с после первой отправки
при восстановлении. Обе очереди опустели за 16,2 с после подключения
второго клиента. На d95a37e5 эти интервалы составили 14,9 с, 34,2 с
и 19,4 с. В обоих случаях прошли последующие проверки повтора через
Yggdrasil и сохранения исключения без сети. Если получатель к моменту
повтора ещё не подключился, доставка может занять больше времени.

Команда `python3 -B tool/yggdrasil_stand.py --plain-name 'group attachment switches to relays' -r expanded`
проверяет отзыв согласия у отправителя и получателя в отдельных прогонах.
Групповое вложение размером 8 МиБ + 17 байт начинает передаваться через
ygg0 без реле. На отметке 2 МиБ один участник запрещает прямую передачу
файла. Соединение между участниками остаётся открытым. Отправитель
проверяет разрешение перед записью каждого блока, в том числе после
ожидания подтверждения получателя. Получатель проверяет разрешение перед
отправкой идентификатора файла и каждого подтверждения, а при чтении
без подтверждений — не реже раза за 64 КиБ. При запрете, ошибке или
тайм-ауте проверки он прекращает прямую загрузку и может попробовать
анонимный маршрут. Уже переданные транспорту данные
могут дойти позже. Право на получение файла в группе сохраняется.

Если после проверки части файла повторный прямой поток закрывается до
заголовка манифеста, получатель может открыть анонимный поток с последней
проверенной позиции. Источник отдельно проверяет права на файл. Отказ при
первом запросе без прогресса не запускает этот повтор. Команда
`flutter test --no-pub test/content_stream_transfer_test.dart` проверяет
ошибки чтения политики, ожидание подтверждения, короткие ссылки,
отмену во время проверки разрешения и отзыв права на файл.

26.12.2026 в двух прогонах с системным Yggdrasil и Veil 0.12.14 передача
через два вернувшихся реле продолжилась с позиции 2 097 152. В обоих
случаях источник прочитал ещё ровно 6 291 473 байта без перекрытий.
Прямая сессия осталась активной, очереди опустели, у каждого участника
в группе осталось одно вложение без копии в личном чате. Стенд меняет
ответ проверки разрешений у одной стороны, настройки сети ОС не меняются.

Команда `python3 tool/yggdrasil_stand.py --plain-name 'group attachment resumes through' -r expanded`
проверяет штатное и временное реле по отдельности. Два принятых контакта
начинают одну загрузку группового файла размером 4 МиБ + 17 байт через ygg0
при недоступном реле. После 2 МиБ стенд обрывает прямой путь, проверяет
начало файла и возвращает только локальное реле. Проверяются источник,
опустевшие очереди, одно вложение в группе, отсутствие личной копии и все
байты файла. Смещения чтения у источника проверяются отдельно от объёма TCP
с учётом служебного трафика. Стенд заранее передаёт адрес и ключ реле.
Поиск реле и смена физической сети в сценарий не входят.

Единственный источник вложения группы может подключиться к реле позже
получателя. Если начало файла проверено и остаток помещается в лимит
датаграмм, через 2 с ожидания потока получатель запрашивает последний
фрагмент. Возможны повторы ещё через 3 и 6 с. На одном смещении допустимы
три запроса с учётом повторных открытий потока. Каждый раз проверяются
допуск источника в группе и статус контакта. После проверки ответа
загрузка продолжается датаграммами.

21.12.2026 прогоны со штатным и временным реле заняли 84 и 85 секунд.
В обоих случаях отправитель прочитал 2 097 186 байт начиная со смещения
2 097 152, включая пробный запрос 17 байт. По TCP к каждому реле прошло
около 4,68 МБ. Клиенты и реле работали на одном Mac, а два интерфейса
Yggdrasil находились в изолированных контейнерах.

Ещё два сценария той же команды используют два соединённых штатных
реле и файл размером 8 МиБ + 17 байт. Оба клиента сначала получают отказ
при подключении к обоим реле. После 2 МиБ стенд отключает прямой путь.
Оставшиеся 6 МиБ + 17 байт превышают лимит докачки датаграммами и требуют
потока. В сценарии с обратным переходом после 4 МиБ общего прогресса
стенд разрывает соединения с обоими реле, проверяет сохранённое начало
и возвращает только ygg0. Узлы должны восстановить связь без нового
приглашения и повторной команды загрузки. Проверяется последовательное
чтение остатка без перекрытий. Часть данных уже в пути, поэтому смещение
возобновления может оказаться больше порога отключения. Выбрать эти два
сценария можно с помощью `--plain-name 'group attachment resumes through two'`.

Для группового аудиозвонка запустите
`python3 tool/yggdrasil_stand.py --triangle -r expanded`, для видео со звуком
вместо `--triangle` укажите `--triangle-video`. Три процесса на одном Mac
обмениваются тестовыми RTP через три интерфейса ygg0 без реле Veil. Проверяются
все шесть направлений. При запрете прямых медиа между A и B четыре канала
с C должны сохранить соединения и принять новые пакеты. После возврата
разрешения проверяются все шесть направлений в том же звонке. Размер
пакета зависит от отправителя, этапа и типа медиа. Для проверки кодеков,
камеры, микрофона и воспроизведения нужны отдельные испытания.

Запустите `python3 tool/yggdrasil_stand.py --directory -r expanded` для
проверки публичного поиска на трёх изолированных настольных узлах с DHT
Veil через ygg0 без реле Veil. A публикует только сообщество с разрешённым
поиском. B получает точный ID через файл стенда, находит сообщество и
подписывается. Пока объявление распространяет только A, поиск по названию
на C ничего не возвращает. После публикации на B узел C находит сообщество
по названию в нижнем регистре, проверяет ID обоих распространителей и
вступает из результатов поиска. Проверьте членство на A и C и отсутствие
ожидающих заявок на C. Оба прогона 21.12.2026 прошли без каталога Nostr.

Запустите `python3 tool/yggdrasil_stand.py --attachment -r expanded` на
трёх изолированных узлах ygg0 без реле Veil. A публикует потоковый файл
размером 6 МиБ + 17 байт. B скачивает его и проверяет. B откладывает
обработку подписанного запроса C до начала передачи от A к C. На отметке
2 МиБ стенд разрывает соединение C–A, проверяет сохранённую часть файла и
отключает A от B. Загрузка на C должна завершиться без повторного запуска.
Проверяются вклад обоих источников, совпадение всех байтов и объём передачи
от B к C меньше размера файла с учётом служебного трафика. Стенд разрешает
прямые потоки между принятыми контактами. Смена физической сети не проверяется.

С параметром `--attachment-restart` вместо `--attachment` стенд также
отключает B и перезапускает узел и службы C с прежним зашифрованным
профилем. На C должны сохраниться часть файла и одно сообщение. После
возврата B получатель C снова запрашивает файл. Автор A остаётся вне сети.
Проверяются все байты файла и объём передачи от B к C. Для этого сценария
нужен повторный запрос после запуска.

В режиме `--attachment-revoke` узел B выдаёт отключённому C разрешение,
затем A исключает C. Узел B должен отозвать разрешение и отклонить старый
и новый запросы. После перезапуска C ещё считает себя участником и остаётся
личным контактом B. За 12 секунд повторных попыток у C не должно появиться
подтверждённого источника или полного файла. Стенд отменяет оставшиеся
попытки и проверяет, что B передал C менее 256 КиБ с учётом служебных данных.

26.12.2026 обе проверки прошли на трёх изолированных системных узлах
Yggdrasil с закреплённой Veil 0.12.14. После обрыва на 2 097 152 байтах
и перезапуска C повторный запрос восстановил все 6 291 473 байта исходного
файла. В истории осталось одно сообщение. B передал 4 705 474 байта
с учётом служебного трафика. В отдельном прогоне с отзывом разрешения
B отклонил новый запрос. C не получил ни подтверждённого источника,
ни полного файла. Через B прошло 43 362 байта с учётом служебного трафика.

Запустите `python3 -B tool/yggdrasil_stand.py --attachment-legacy-restart -r expanded`
и повторите с `--attachment-legacy-revoke`. На B тест пропускает запись
групповой отметки. До начала загрузки на C узел B закрывает зашифрованный
профиль и открывает его штатным кодом. Стенд сверяет файл, сообщение,
статус контакта и отсутствие отметок групповой и личной копии. Если C
остаётся участником, после перезапуска он должен докачать файл у B.
После исключения B должен отказать. Отсутствие отметки воспроизводится
в текущем формате хранилища. Старая версия приложения не запускается.

Для старой копии без записи о доступе нужно новое разрешение группы
или отдельная личная отправка. Старое предложение файла без сообщения
может потребовать повторной отправки. Проверенную личную копию, целиком
полученную от одного источника в зашифрованное хранилище, по-прежнему
могут получить другие принятые контакты до появления групповой отметки.
Файл, сохранённый открытым на диске, можно вернуть отправителю. Частичная
передача сама по себе таких разрешений не создаёт.

В варианте `offline restart=true` получатель выключается до постановки
приветствия в очередь. Оба узла перезапускаются и открывают прежние
зашифрованные профили. При запуске порт по умолчанию меняется на 64,
как при переключении профиля. Проверьте, что Yggdrasil использует прежний
TCP-порт из зашифрованного профиля и текущий сетевой интерфейс. Стенд
сохраняет IPv6-адрес. Если прежний порт занят, приложение пробует новый
порт по умолчанию. При смене адреса или порта может понадобиться новое
приглашение. Кеш подтверждённых маршрутов пуст. Адрес берётся из приглашения для этого запроса. Ручная
синхронизация и повторный импорт не требуются. Стенд подставляет разрешения
P2P и не имитирует аварийную остановку посреди записи.

Для третьего сценария добавьте `--plain-name 'long silence=true'`. Тест
имитирует пять часов без ответа и последнюю попытку минуту назад с помощью
записей в профиле отправителя. До очередной проверки оставалось 29 минут.
До исправления тест прерывался через 30 секунд. На стенде из двух узлов
соединение установилось за 5,2 секунды, оба подтверждения пришли за 8,2 секунды.

Между плановыми проверками процесс может дополнительно проверить каждый
ожидающий запрос один раз. За проход запускаются до двух таких проверок.
На подтверждение соединения с адресатом нативным клиентом даётся пять
секунд. Используется только действующее приглашение с учётом обоих разрешений
P2P. Общий поиск не запускается, расписание плановых проверок сохраняется.

В настройках конфиденциальности включите системный Yggdrasil. Если
адрес недоступен, проверьте, что xVeil предлагает проверить системный узел
и заново открыть профиль. При наличии адреса статус объясняет, кому он
виден. Сетевых запросов для проверки доступности нет. Запретите P2P
на этом экране и проверьте, что статус изменился сразу. Для закрытия
уже открытого порта повторно откройте профиль. Команда
`flutter test test/yggdrasil_settings_test.dart` проверяет эти переходы
с имитацией системного узла.

Оставьте настройки открытыми и уберите системный адрес, на котором xVeil
открыл порт. Оставьте на компьютере другой адрес Yggdrasil. При следующей
проверке исходный адрес должен стать недоступным. Верните его и проверьте
восстановление статуса. Проверка раз в пять секунд читает список локальных
интерфейсов без обращения к собеседнику. Для перехода на другой адрес
заново откройте профиль. Тесты с имитацией интерфейса также проверяют,
что из предложения исчезает старый адрес, остаётся адрес локальной сети,
а поиск связанных устройств через Nostr ждёт возврата исходного адреса.

22 декабря 2026 года отдельный прогон `--p2p` с двумя системными узлами
прошёл за 39 с. После отключения Nostr доставлены групповое вложение и
файлы в обоих направлениях, прошли видео- и голосовой звонки с тестовыми
пакетами. Интерфейсы `ygg0` отправили 1 368 616 и 2 322 501 байт
соответственно. Адреса в этом прогоне оставались постоянными.

Для ручной проверки включите системный Yggdrasil и поддержку Yggdrasil
в двух тестовых профилях, перезапустите xVeil и проверьте разрешения P2P.
Для незнакомых участников нужно разрешить P2P со всеми. Это разрешает
прямые подключения и другим участникам, поэтому проверяйте в изолированной
сети. При добавлении контакта на вкладке отправки включите **Добавить мой
адрес Yggdrasil**. По умолчанию передача адреса выключена. Требуется
совпадение ID узла и личности. Передайте приглашение приватно, адрес увидит
каждый обладатель ссылки. На другом устройстве проверьте источник,
отсканируйте код или вставьте ссылку, подтвердите подключение и отправьте
приветствие. Примите запрос и ответьте.

Отправьте приветствие в течение 15 минут после последнего импорта.
Зашифрованный профиль позволяет повторить доставку по адресу из приглашения
до семи дней с момента импорта, пока разрешены Yggdrasil и прямой обмен.
После принятия, отмены, блокировки или смены ID запроса этот адрес для
повтора больше не используется. Это не гарантирует стирание байтов.
Новый запрос и подготовленный адрес сохраняются одной зашифрованной
транзакцией. Адрес остаётся локальным. Обновление адреса уже ожидающего
запроса выполняется отдельно. Текст сохраняется до постановки в очередь.

Запустите `TMPDIR=/private/tmp/ python3 tool/yggdrasil_request_crash.py -r expanded`
с указанной выше библиотекой хранилища. Для каждой проверки стенд создаёт
временный том, завершает процесс записи без закрытия тома и открывает его
в другом процессе. При остановке до фиксации остаётся только локальный текст.
Повторный импорт и повторная отправка должны сохранить ID приветствия.
После фиксации ожидаются один запрос в очереди и соответствующий адрес.
Стенд проверяет обе границы транзакции. Прерывание дисковой операции внутри
библиотеки не моделируется. Для проверки потери ответа и ошибки чтения
запустите `TMPDIR=/private/tmp/ flutter test --no-pub test/contact_initial_request_race_test.dart`.

В варианте с перезапуском сравните отметки `direct session` и
`incoming request`. На одном Mac время сократилось с 11,8 до 2,9 с.
Перед первым повтором действует пауза в одну секунду, затем очередь
обрабатывается в обычном цикле. При частых переподключениях пауза растёт.
Замер включает интервал опроса и не гарантирует срок доставки.

В четвёртом сценарии два принятых контакта подключены к одному штатному
реле Veil. Через него клиенты обмениваются адресами Yggdrasil. В каждом
зашифрованном профиле проверяются ID и TCP-адрес собеседника. Стенд задаёт
список контактов и разрешения P2P, отключает прямое подключение на этапе
подготовки. Адреса сохраняет само приложение.

1. Доставить сообщение через реле и дождаться подтверждения. Остановить реле
   и получателя. Поставить второе сообщение в очередь. По отметкам времени
   в профиле имитировать пять часов без ответа и попытку связи минуту назад.
2. Перезапустить оба узла без точек встречи. При запуске зарегистрировать
   только прежнее реле. Оба пути TCP к нему отклоняют подключения.
   Открыть прежние профили. Проверить, что отправитель видит пять часов без ответа,
   автоматически подключается по полученному адресу и доставляет сообщение
   с прежним ID. Через Yggdrasil проверить ответ, оба подтверждения и по
   одному уведомлению на сообщение. У каждого клиента единственный активный
   пир — собеседник.
3. Снова остановить получателя. Отправитель без перезапуска ставит четвёртое
   сообщение в очередь. Получатель возвращается с новым портом. Проверить
   отказы на обоих путях TCP. Запустить реле с прежними ID и портом.
   Открыть оба пути через loopback и дождаться автоматического подключения.
   Дождаться доставки до повторной синхронизации. Проверить единственное
   активное реле и одно уведомление. В обеих заново открытых историях
   проверить четыре ID без повторов, тексты, подтверждения исходящих и статус
   контактов. При переходе возможны отказы подключения к старому порту.

Для отдельного запуска добавьте `--plain-name 'offline chat'`. Отдельной проверки
требуют обнаружение интерфейса на устройстве, работа с VPN и сканирование
QR-кода между физическими устройствами.

#### Подпись адресов Yggdrasil

Запустите `flutter test --no-pub test/native/yggdrasil_binding_live_test.dart`
с той же нативной библиотекой. Тест создаёт две временные гибридные личности.
Устройство отправителя подписывает объявление, а получатель проверяет
полномочия по документу личности. Проверяются адресация личности и устройства,
срок действия, подмена порта и получателя, отсутствие и повреждение документа.
Команда `python3 tool/yggdrasil_stand.py -r expanded --plain-name 'hybrid profiles'`
запускает два нативных узла с отдельными гибридными документами через два
интерфейса ygg0 в Docker. ID каждой личности отличается от ID устройства.
Стенд задаёт принятые контакты, доступ к документам, разрешения P2P
и первое подключение. При первом объявлении документ отправителя
недоступен. Проверьте, что получатель запросил его и не сохранил адрес.
Верните документ, обменяйтесь подписанными адресами и разорвите связь.
После закрытия обеих сессий запрос к контакту должен вызвать новое
подключение к указанному в объявлении устройству.

Проверьте два сообщения с подтверждениями в чатах личностей, файл размером
2 МиБ и ещё 17 байт, видео- и голосовой вызовы, переписку в группе,
голосовую комнату на двоих, вступление в сообщество, обмен сообщениями
в канале и вступление по публичной ссылке. Чаты устройств остаются пустыми.
В комнате стенд отправляет тестовый звук каждые 20 мс. Каждый действующий
канал должен принять минимум три пакета до отзыва разрешения и ещё три
другого размера после его возврата. Повторный JOIN может заменить канал
при передаче первого пакета. Проверяется возобновление передачи. Возможны
потери пакетов. Поиск документов, работа камеры, микрофона и динамиков,
настройка системного VPN и поиск публичных сообществ требуют отдельных проверок.

#### Передача файлов после обмена адресами через Nostr

Выполните `bash tool/nostr_stand.sh --p2p -r expanded` с указанными выше
образом Yggdrasil и нативными библиотеками. Два контакта перезапускаются
с сохранёнными сертификатами без реле Veil. Стенд управляет разрешениями,
проверяет отказ для устаревших и будущих объявлений и отзыв согласия перед
публикацией. После штатного опроса Nostr и установки прямого соединения
стенд отключает Nostr и побайтно сверяет файл размером 64 КиБ и ответ
размером 2 МиБ + 17 байт.

При включённых группах и запрете обмена адресами у одного из участников
стенд передаёт через Nostr состав группы, сообщение, подписанный запрос
вложения и ответ о наличии копии. До согласия P2P проверяем отсутствие
прямой связи, адреса у запретившей стороны и файла у получателя.
После разрешения та же загрузка завершается через Yggdrasil. Стенд
сверяет 1 МиБ + 17 байт, единственную запись в группе и отсутствие
файла в личной переписке.

При отключённом Nostr первый контакт начинает видеозвонок, второй
перезванивает голосом. Оба клиента используют CallService и
P2PEndpointService.ensureReady. Стенд проверяет входящий вызов, переход
на активный P2P, получение тестовых RTP-пакетов через нативные медиаканалы
в обе стороны и закрытие обоих каналов после отбоя. Приёмник сверяет
размеры пакетов после проверки подлинности. Кодеки, микрофон, камера,
динамик и вывод видео требуют отдельной проверки.

Клиенты подключаются к двум интерфейсам ygg0
в Docker через локальные TCP-адаптеры. Прохождение NAT и интерфейс
настройки разрешений на устройствах требуют отдельной проверки.

#### Групповое вложение до следующего планового опроса почты

Выполните `bash tool/nostr_stand.sh --file -r expanded`. После перезапуска
двух профилей участник получает состав группы и ссылку на файл при запрете
обмена адресами. Стенд проверяет отсутствие адреса отправителя, прямого
соединения и файла. После разрешения обмена участник один раз запрашивает
вложение. При наличии свежего зашифрованного адреса даётся 12 секунд
на соединение без ручного опроса. После отключения Nostr стенд сверяет
1 МиБ + 17 байт, ссылку в группе, отсутствие файла в личной переписке
и удаление запроса из очереди. 21.12.2026 в двух прогонах с системным
Yggdrasil на одном Mac с двумя узлами Docker соединение заняло 1,01 с.

#### Отзыв разрешений во время обмена через Nostr

Выполните `TMPDIR=/private/tmp/ flutter test --no-pub test/nostr_call_lookup_test.dart test/nostr_group_queue_test.dart`.
Имитатор реле задерживает запись в сокет, ответ на опрос или подтверждение
публикации. При отзыве доступа у контакта должны отмениться текущий опрос,
четыре активные проверки фрагментов и два фрагмента в очереди, даже если
доступ сразу вернуть. Изменение разрешения только на обмен адресами должно
сохранить обычную переписку. Отменённая отправка не считается сбоем реле.
Реле может принять уже отправленное событие, но его позднее подтверждение
не должно возобновить отменённую подписку. При новом опросе отложенные
сообщения должны дойти один раз.

Добавьте `test/group_source_queue_test.dart` для проверки зависшей отправки.
При наличии разрешения отправка через Nostr начинается, пока прямое
соединение ещё ждёт ответа. Если обработчик группы сменился во время
проверки разрешения, ожидания места в очереди или перед записью на реле,
старая попытка не должна публиковать данные. Запись в очереди сохраняется
для новой попытки. Смена маршрута Nostr также отменяет старую запись.
Эти сценарии используют имитацию транспорта.

26.12.2026 на двух системных узлах Yggdrasil в Docker с локальным WSS
прошёл тест `--p2p` за 40 с. После отключения Nostr удалось получить
групповое вложение, передать файлы в обе стороны и провести видео- и
голосовой звонки с синтетическими данными. В общем прогоне Veil выдал
три предупреждения `LIMIT tx_queue`. По отдельности `--call`, `--room`
и `--file` прошли за 9, 20 и 23 с без этого предупреждения. В комнате
после возврата разрешения на P2P восстановились и звук, и видео.
Отдельно за 3 мин 43 с прошёл `nostr_mail_native_test.dart`, включая
вступление в сообщество, подтверждения в канале, перезапуск профиля,
возврат прямого маршрута и доставку из очереди через сменное временное
реле после отключения Nostr.

#### Возврат связи во время поиска адреса через Nostr

Выполните `TMPDIR=/private/tmp/ flutter test --no-pub test/nostr_call_lookup_test.dart`.
Задержите ответ почтового реле и восстановите маршрут, при котором настройки
приостанавливают Nostr. Запоздалый адрес не должен попасть в обработчики
звонка, вложения, обычного обмена адресами или проверки связанного устройства.
При следующем разрешённом опросе ещё актуальный адрес можно принять один раз.
Уже полученный текст от принятого контакта должен дойти ровно один раз.
Задержка воспроизводится на имитации реле. Нативные проверки обнаружения
описаны отдельно.

26.12.2026 на одном Mac с локальным WSS и двумя системными узлами Yggdrasil
в Docker прошли видеозвонок с обратным голосовым вызовом за 8 с, проверка
вложения за 23 с и комнаты на двоих за 19 с. После возврата разрешения
в комнате снова пошли тестовые звук и видео. Отдельный прогон встроенных
узлов `--ng --auto --linked` за 48 с проверил правку из очереди, копирование
файла, отзыв доступа и открытие без сети. Указана длительность тестов,
включая подготовку соединений.

#### Звонок до первого планового опроса почты

Выполните `bash tool/nostr_stand.sh --call -r expanded`. После перезапуска
обоих профилей получатель публикует зашифрованный адрес. У звонящего обмен
адресами пока запрещён. Стенд проверяет отсутствие адреса и активных
соединений. После разрешения стенд начинает видеозвонок без ручного опроса
и ждёт входящий вызов до 12 секунд. Он сверяет адрес получателя, проверяет
прямое соединение и отключает Nostr до ответа. Проверяются тестовые пакеты
RTP и отбой в обе стороны, включая обратный голосовой вызов. Для сценария
нужен свежий доступный адрес в почте.

Выполните `bash tool/nostr_stand.sh --call-request -r expanded` для
проверки с пустой почтой после перезапуска. У получателя обмен адресами
разрешён при запуске. До вызова ни один профиль не публиковал адрес.
Стенд проверяет обе зашифрованные публикации, получение адресов обеими
сторонами и входящий вызов за те же 12 секунд. Медиа по-прежнему проверяются
при отключённом Nostr. Если разрешены P2P, обмен адресами и сам маршрут
Nostr, при каждом опросе раз в 30 секунд xVeil может открывать подписку
на объявления адресов до 29 секунд на каждом реле. При обрыве подписки
остаётся обычный опрос. Если подписка прервалась или получатель не в сети,
вызов может не успеть дойти.

Выполните `bash tool/nostr_stand.sh --call-handover -r expanded`. Перед
вызовом только получатель подключается к локальному временному реле Veil.
Подписка на адреса в Nostr должна закрыться и снова открыться после
остановки реле Veil. Оба кэша адресов и почта пока пусты. После появления
вызова стенд проверяет закрытие всех подписок при работающем реле Nostr.
Стенд использует события сессий и штатный опрос соседей раз в четыре
секунды. На каждое переключение отведено шесть секунд, меньше периода
опроса почты и тайм-аута прокси. Здесь параллельная работа отключена.
Если она разрешена, подписка может оставаться открытой при наличии реле
Veil, но закрывается при прямом соединении с этим контактом.

Для видеозвонка двух участников группы или загрузки группового вложения
без предварительной публикации адреса замените `--call-request` на
`--room-request` или `--file-request`. Пока инициатор запрещает обмен
адресами, опрос Nostr доставляет состав группы и при необходимости
ссылку на вложение. Только в этих сценариях стенд запрещает отвечающей
стороне автоматически начинать обмен адресами при отправке квитанций
до получения первого адреса. Иначе инициатор мог бы использовать заранее
опубликованный адрес и не проверить ответ на запрос. Подписка на запросы,
проверки согласия и поведение приложения вне стенда сохранены.
В начале проверки оба кэша адресов пусты.
Оба участника должны получить адрес друг друга без дальнейшего ручного
опроса. При загрузке стенд разрешает только запросы последних объявлений,
отключает Nostr после установки прямого соединения и проверяет содержимое
файла и квитанцию, как в `--file`.

26.12.2026 на изолированном стенде с системным Yggdrasil маршрут для
файла установился за 5,31 с с параметром `--file-request` и за 1,01 с
с параметром `--file`. В обоих случаях после отключения Nostr проверены
вложение и квитанция. С параметром `--room-request` звонок поступил
за 1,85 с. После отзыва и повторной выдачи разрешения возобновились
оба потока синтетических медиаданных.

Для вложения группы размером 16 МиБ + 17 байт выполните
`bash tool/nostr_stand.sh --file-resume -r expanded`. Для встроенных узлов
добавьте `--ng` перед `--file-resume`. После выдачи разрешения получатель
запрашивает файл один раз. Стенд отключает Nostr при установке прямого
соединения, разрывает соединение при первом отчёте о получении хотя бы
4 МиБ и сверяет сохранённые первые 4 МиБ. Оба узла должны потерять сессию
и автоматически восстановить её без Nostr. Источник должен прочитать
остаток подряд со смещения не менее 4 МиБ. Получатель проверяет все байты,
единственную запись в группе и квитанцию.

26.12.2026 с Veil 0.12.14 маршрут установился за 5,32 с на системном
Yggdrasil и за 5,06 с на встроенном. В обоих случаях источник продолжил
со смещения 4 194 304 и однократно прочитал оставшиеся 12 582 929 байт.
С локальным кандидатом Veil 0.12.15 `d95a37e5` маршрут установился
за 5,31 с и 5,06 с соответственно. В обоих случаях совпали смещение,
число прочитанных байтов, содержимое файла и квитанция.
Измеряли чтение файла без перезапуска процесса. Повторные отправки
сетевых пакетов в этот счётчик не входят.

Для двух участников группы выполните
`bash tool/nostr_stand.sh --room -r expanded`. Состав группы приходит
через Nostr при запрете обмена адресами у звонящего. В начале нет
активных соединений и сохранённых адресов. После разрешения обмена
начинается видеозвонок. Стенд ждёт входящий вызов до 12 секунд и отключает
Nostr до присоединения второго участника. Проверяются тестовые пакеты
аудио и видео в обе стороны через Yggdrasil, закрытие обоих каналов при
отзыве разрешения и приём новых пакетов в той же комнате после его возврата.
Захват имитируется, кодирование и воспроизведение не проверяются.

#### Veil → Yggdrasil → Nostr → Veil на двух профилях

После сборки образа Yggdrasil выполните из корня проекта
`bash tool/nostr_stand.sh --yggdrasil -r expanded` с теми же библиотеками.
Стенд запускает временный nostr-rs-relay за локальным WSS и использует
те же два зашифрованных профиля, что и в четвёртом сценарии. Пока работает
Yggdrasil, стенд настраивает общий код Nostr и проверяет сохранённые
сертификаты. После остановки получателя он ждёт отзыва допуска и закрытия
прямой сессии. Первый запрос публикации отклоняется. Получатель открывает
профиль заново, стенд разрешает публикацию. Сообщение из очереди, ответ
и оба подтверждения должны пройти без активных пиров Veil со штатным
опросом Nostr раз в 30 секунд.

Затем стенд скрывает от отправителя ответы Nostr. Следующий текст уже есть
у получателя, а отправитель ещё ждёт подтверждения. Стенд запрещает
публикацию, в очередь попадает ещё один текст. Оба пути TCP закрыты,
пока каждый клиент ещё раз не попробует подключиться по адресу,
полученному при запуске. Стенд возвращает прежнее реле и открывает пути.
На автоматическое подключение обоих клиентов отводится 85 секунд суммарно.
Оба подтверждения должны прийти до явной сверки истории. Проверяются
уведомления без повторов и семь уникальных ID в каждой заново открытой
истории, тексты и подтверждения исходящих. Стенд задаёт разрешения и адрес
реле при запуске. Смена физической сети и срок хранения на публичных реле
здесь не проверяются.

21.12.2026 с Veil `436726de` оба пути открывали сразу после отказа
последней публикации. При стандартных настройках восстановление заняло
18 и 156 секунд. Во встроенном клиенте xVeil базовая пауза теперь ограничена
60 секундами. Veil сохраняет случайное отклонение до 20% и увеличение
паузы при низком заряде. На стенде заряд не влияет на паузу, в лимит
подключения включено время на установку сессии через loopback. При долгом
отказе сети попытки могут стать чаще.

После дополнительного отказа подключения оба пути открылись на 170-й
секунде. К 228-й секунде оба клиента подключились, к 242-й пришли оба
подтверждения и приостановилась доставка через Nostr. При повторном
открытии в каждой истории было по семь уникальных ID. Весь прогон занял
245 секунд.

Команда `flutter test --no-pub test/yggdrasil_test.dart test/p2p_endpoint_service_test.dart`
проверяет выбор интерфейса, разрешения, обмен адресами и перезапуск с имитацией
хранилища профиля. Переключатель действует после перезапуска xVeil.
Нужен неанонимный профиль с разрешёнными входящими соединениями P2P.
Проверенный адрес контакта можно восстановить в течение семи дней с момента
локальной записи.

### Chat connection status

Run `TMPDIR=/private/tmp/ flutter test test/p2p_policy_follows_the_identity_test.dart`
to check local permissions independently of connectivity. For messages,
files and calls, a pending or failed policy read cannot authorize a direct
connection. An explicit choice in the current profile takes effect immediately.
A delayed contact lookup must be discarded even after switching back to the
original profile. Check again under the current profile before dialing.

In an accepted chat on a non-anonymous native profile, expand **Chat
connections** in the conversation menu. Use **Check again** after a
network change. The snapshot reads the OS and local peer table. Opening
it must not dial the contact or send a probe to a public service. Android
can report whether the OS validated internet access. With no validation
signal, a network attachment alone says nothing about internet access.
Local links can work even with no default network.

Check a direct Yggdrasil session, a connected relay without the contact,
and a failed peer query separately. Only an active session with the contact
or its currently verified device counts as direct. The same rule pauses
Nostr even when parallel relay use is on. The direct connection takes
precedence in the pause explanation. Without it, check the separate
messages for a confirmed relay and an unclassified peer. Neither blocks
parallel use if explicitly allowed. A failed peer query must show unknown
status without attributing a pause to a relay or reporting an outage.
Nostr uses the saved chat policy. Successful publication, subscription completion or a verified
event on this route within the preceding minute counts as a relay response.
A response cannot substitute for a recipient receipt. No endpoint, relay
URL or contact ID is shown in this snapshot.

With Nostr disabled, refresh while a direct link is active. The file
warning must appear if local P2P settings deny all connected devices of
the contact. A failed or pending lookup or a changed device list leaves
permission unknown. One local grant removes the warning but cannot confirm
the other party's permission or delivery. A relay alone triggers no file
policy lookup.

When Nostr address exchange is enabled, expanding or refreshing the
snapshot reads the sender's current local P2P policy. Denial and an
unavailable policy are distinct. A changed route invalidates a delayed
answer. A relay response cannot grant permission. The check does not
publish an address or change the independent group setting.

Run `TMPDIR=/private/tmp/ flutter test --no-pub test/chat_routes_test.dart test/network_observation_test.dart test/network_reconnect_test.dart`.
The Android state smoke test is `test/native/DefaultNetworkStateSmoke.kt`.
A change in validation alone must leave the network revision unchanged.

### Choosing group and channel recipients

Run `TMPDIR=/private/tmp/ flutter test --no-pub test/group_service_test.dart test/chat_routes_test.dart`.
In the sparse group test, four remote members compete for two slots.
The ring successor keeps one. Check the recipient of both a post and a sync
request as a direct device proof is approved and withdrawn, a relay appears
or disappears and permission for parallel Nostr use changes. A recent Nostr
response can influence selection only under the current contact policy.
An unknown relay capability requires explicit parallel permission. A failed
peer read gives no route preference. Ordinary durable sends remain eligible.

With all members connected, deny P2P for one accepted contact. Check that
the direct session stays in the count while the panel reports the local
restriction on group call audio and video. A verified device and its owner
count once under the owner's room policy. Missing contacts are ineligible.
A failed or pending policy read is unknown. The panel spends at most one
second on these local policy reads and leaves unqueried permissions unknown.
Neither an active session nor local consent proves remote admission.
The call transport still requires an explicit grant and session admission.
Run `TMPDIR=/private/tmp/ flutter test --no-pub test/chat_routes_test.dart test/p2p_policy_follows_the_identity_test.dart test/veil_group_call_media_test.dart`.

Check direct attachment downloads separately. The panel uses the
downloader's local policy for each connected member, including the
exception for a verified device of the same account. Pending or failed
reads must not grant a direct stream. The one-second budget is shared
with the call checks. This snapshot does not request content, open a
stream or establish that a member has a copy. The actual transfer still
requires a valid source and grant. Run `TMPDIR=/private/tmp/ flutter test --no-pub test/content_stream_transfer_test.dart test/nostr_group_content_test.dart`.

The group and channel connection panel counts identities once, within the
current roster. For partial connectivity without a confirmed Veil relay, check the
number lacking a direct path and the call and file limitations. A chat that
allows Nostr only without Veil relays is shown as paused when a relay is
connected or its capability is unknown. The panel does not probe the network.
Check the latest contact publication separately for preparation errors,
explicit rejection and missing confirmation. A timeout or transport error
must never count as a rejection. Run `bash tool/nostr_stand.sh` to check
that a local WSS rejection removes group route preference and that a
successful deposit after restart restores it.
The selector caches physical sessions for three seconds and rechecks device
proofs and settings on each selection. Sending still requires a separate
transport permission check. The tests simulate route changes. Use the native
Nostr stand below to check actual relay delivery.

For a local TCP check, use the same verified Veil and hidden-volume libraries
as the native Nostr test. The command creates a private directory for the
test identities and timings. Keep it outside the repository. The test uses
12 nodes in one process and provisions the initial roster locally. Four
senders each post once. Check for one copy per node and a single incoming
event per remote recipient. This checks forwarding with direct connections.
It does not exercise Yggdrasil or Nostr.

```sh
export TMPDIR=/private/tmp/
export GROUP_OVERLAY_EVIDENCE="$(mktemp -d /private/tmp/xv-group-live.XXXXXXXX)"
GROUP_OVERLAY_LIVE=1 GROUP_OVERLAY_DHT=0 flutter test --no-pub test/native/group_overlay_live_test.dart
```

On 2026-12-21 all 12 nodes received each post exactly once. The last
recipient saw the first post after 15.446 s. For the other three posts
the maximum delays were 2.412, 1.771 and 1.623 s. All 12 listeners closed.
These timings cover a single local run and include connection setup work.

### Состояние связи в чате

Команда `TMPDIR=/private/tmp/ flutter test test/p2p_policy_follows_the_identity_test.dart`
проверяет разрешения отдельно от доступности сети. Для сообщений, файлов
и звонков прямое соединение запрещено, пока настройки загружаются или
если чтение завершилось ошибкой. Явный выбор в текущем профиле действует
сразу. После смены профиля результат начатой ранее проверки контакта
отбрасывается даже при возврате в исходный профиль. Перед подключением
нужно повторить проверку.

В нативном приложении откройте меню чата с принятым контактом в обычном
профиле и разверните **Связь с собеседником**. После смены сети нажмите
**Проверить ещё раз**. Снимок состояния использует системные данные и
локальную таблицу узлов. Открытие раздела не должно вызывать соединение
с собеседником или проверочные запросы к публичным службам. Android может
сообщить, подтвердила ли система доступ в интернет. Без этого признака
подключение к сети не доказывает наличие интернета. Локальная связь
может работать даже без основной сети.

Проверьте прямое соединение через Yggdrasil, подключение к реле без
прямой связи и ошибку чтения таблицы узлов. Учитывается только активная
сессия с самим контактом или его устройством с действующим подтверждением.
В обоих случаях обмен через Nostr приостанавливается даже при разрешении
параллельной отправки. В пояснении паузы приоритет у прямого соединения.
При его отсутствии проверьте отдельные сообщения для подтверждённого реле
и узла с неизвестными возможностями. Оба допускают параллельный обмен,
если он явно разрешён. При ошибке чтения таблицы статус неизвестен.
Интерфейс не должен сообщать о паузе из-за реле или потере сети. Для Nostr действуют сохранённые настройки чата. Ответом реле
за последнюю минуту считается успешная публикация, завершение выборки
или проверенное событие этого маршрута. Доставку подтверждает получатель.
Адреса, URL и ID в разделе не показываются.

При выключенном Nostr обновите сведения во время прямого соединения.
Если местные настройки P2P запрещают прямую передачу файлов всем
подключённым устройствам собеседника, появится предупреждение. При
ошибке чтения, незавершённой загрузке или смене списка устройств
разрешение остаётся неизвестным. Достаточно одного разрешённого устройства,
чтобы предупреждение исчезло. Согласие получателя и доставка проверяются
отдельно. При связи только с реле эта проверка не запускается.

Если включён обмен адресами через Nostr, при открытии или обновлении
сведений о связи xVeil проверяет локальное разрешение P2P тем же способом,
что при отправке. Отказ и ошибка проверки показаны отдельно. После смены
маршрута запоздавший ответ не учитывается. Ответ реле не даёт разрешения
на P2P. Проверка не публикует адрес и не меняет настройки групп.

Запустите `TMPDIR=/private/tmp/ flutter test --no-pub test/chat_routes_test.dart test/network_observation_test.dart test/network_reconnect_test.dart`.
Проверка состояния Android находится в `test/native/DefaultNetworkStateSmoke.kt`.
Изменение только статуса проверки интернета не должно менять поколение сети.

### Выбор получателей в группе и канале

Запустите `TMPDIR=/private/tmp/ flutter test --no-pub test/group_service_test.dart test/chat_routes_test.dart`.
В тесте группы из четырёх удалённых участников выбираются два получателя.
Одно место сохраняет следующий участник кольца. Для сообщения и запроса
синхронизации проверьте выбор второго адресата при подтверждении устройства
и отзыве подтверждения, смене состояния реле и изменении разрешения на
параллельное использование Nostr. Недавний ответ Nostr учитывается только
при действующем разрешении. Если возможности реле неизвестны, требуется
явное разрешение на параллельный обмен. При ошибке чтения таблицы узлов
отправка через очередь сохраняется без предпочтения маршрута.

При прямой связи со всеми участниками запретите P2P для одного
подтверждённого контакта. Число соединений должно остаться прежним,
а на панели должно появиться ограничение прямой передачи звука и видео
в групповом звонке. Проверенное устройство и его владелец учитываются
один раз по правилам владельца. Без подтверждённого контакта передача
запрещена. При ошибке чтения или загрузке настроек разрешение неизвестно.
На все местные проверки отводится одна секунда. Для остальных участников
разрешение остаётся неизвестным. Локальное согласие и наличие соединения
не гарантируют готовности другой стороны. Для прямой передачи по-прежнему
требуются разрешение и допуск к сессии.
Запустите `TMPDIR=/private/tmp/ flutter test --no-pub test/chat_routes_test.dart test/p2p_policy_follows_the_identity_test.dart test/veil_group_call_media_test.dart`.

Отдельно проверьте скачивание вложений. Для каждого участника на связи
панель применяет те же настройки, что и при загрузке, включая исключение
для подтверждённого устройства того же пользователя. Пока настройки
не загружены или при ошибке чтения прямой поток не открывается.
На проверку звонков и вложений вместе отводится одна секунда. Панель
не запрашивает файл, не открывает поток и не проверяет наличие копии.
Для загрузки по-прежнему нужны подходящий источник и разрешение на выдачу.
Запустите `TMPDIR=/private/tmp/ flutter test --no-pub test/content_stream_transfer_test.dart test/nostr_group_content_test.dart`.

В группе и канале каждый участник текущего состава учитывается один раз.
Если подключение к реле Veil не подтверждено и связь есть лишь с частью
участников, проверьте число остальных и пояснение об ограничениях звонков и файлов. Если в чате
Nostr разрешён только при отсутствии реле Veil, при подключённом реле или
неизвестных возможностях узла отображается пауза. Проверка не создаёт
сетевых запросов. Для последней публикации контакту отдельно проверьте
ошибку подготовки, явный отказ и отсутствие подтверждения. Тайм-аут и
ошибка транспорта не должны учитываться как отказ. Команда
`bash tool/nostr_stand.sh` проверяет потерю приоритета после отказа
локального реле WSS и его возврат после перезапуска и успешной публикации.
При выборе получателей таблица соединений хранится три
секунды. Подтверждения устройств и настройки проверяются при каждом выборе.
Перед отправкой транспорт отдельно проверяет разрешение. В этих тестах
смена маршрутов имитируется. Доставку через реле проверяет нативный стенд
Nostr.

Для проверки передачи по локальному TCP используйте команду из раздела
**Choosing group and channel recipients** и те же проверенные библиотеки
Veil и hidden-volume, что на стенде Nostr. Временный каталог с тестовыми
ключами и замерами должен остаться вне репозитория. В одном процессе
запускаются 12 узлов. Начальный состав группы передаётся локально.
Четыре отправителя публикуют по сообщению. На каждом узле должна быть
одна копия каждой записи, у каждого удалённого получателя по одному
событию на запись. В этом сценарии используются прямые соединения TCP
без Yggdrasil и Nostr.

21.12.2026 все 12 узлов получили каждую запись по одному разу. До
последнего получателя первая запись дошла за 15,446 с, остальные за
2,412, 1,771 и 1,623 с. Все 12 портов освободились. Это замеры одного
локального прогона с учётом подготовки соединений.

### Nostr chat fallback

With the native libraries above, matching bindings, the embedded Veil Nostr
mail API and OpenSSL on PATH, run
`flutter test --no-pub test/nostr_mail_native_test.dart`. Check that the
test actually ran. A skipped case provides no evidence of delivery.

Run `TMPDIR=/private/tmp/ flutter test --no-pub test/nostr_poll_test.dart test/nostr_call_lookup_test.dart`
for polling during route changes. A transition to permitted fallback prompts
one early poll. Repeated notifications during a poll coalesce. A restored
direct route cancels a queued wake and invalidates a pending publication
check. Independent contacts keep polling if another contact stalls. The
ordinary interval remains 30 seconds.

The native stand revokes permission during the WSS upgrade. The socket
must close without a REQ or mailbox label. A relay can still observe the
connection itself. Check for `Nostr mirrored group and community poll passed`.
Two WSS paths on one local test server serve the same signed events. One
path waits until the group entry and community invitation arrive through
the other. Releasing it must not duplicate either event. Each relay batch
is processed in completion order. If local delivery declines an event, a
later poll can retry it. Mirrors cannot retry it within the same poll.

Check for `Nostr signed file request and holder metadata passed`. With
direct transport down, the request leaves the outbox and the holder replies.
The requester has neither a stored file nor a new direct-chat file entry.

Save the fallback settings on a live direct connection. Each node stores
the contact's public identity document, instance registry and certificates
in its encrypted profile. Veil revalidates the records on use. A different
peer, a corrupted registry signature and malformed snapshots are rejected.

The test cuts the TCP link and the local WSS relay rejects the first
deposit. Both embedded nodes stop and both profiles close. Only the sender
restarts. The relay accepts a retry from the existing queue while the
recipient is still offline. The sender must automatically post another
signed event in a later second while the original message stays unconfirmed.
The recipient then starts, receives a single copy and sends a reply.
Only authenticated receipts settle messages.

Next, only the recipient connects to an isolated Veil relay. With the
original settings, the recipient stops polling Nostr even though the
sender cannot reach that relay. After the recipient opts in to parallel
delivery, verify the queued text and its receipt while the partition
persists. The sender's opt-in survives the earlier restart. The test
withholds the fourth Nostr receipt until direct Veil service returns.
Both routes must then suspend Nostr, and the fourth text must be confirmed
through Veil.

Look for `Chat routes matched partition, opt-in and direct return`.
The native test reads the same snapshot as the chat menu with no OS
network signal. It compares the real peer table and Nostr status with
the receiver's permission check before and after parallel use is enabled
and after direct reconnection. These observations do not initiate delivery.
On 2026-12-26 the local WSS run passed in 3 min 35 s on macOS with
Veil 0.12.14 and hidden-volume 2.8.0. The direct return used loopback TCP.

The stand then corrupts the saved contact certificates in the sender's
test profile and restarts the sender. Sealing must fail and the fifth
message must stay queued. When direct Veil service returns, the message
gets acknowledged and the 30-second timer refreshes the snapshot without
a settings change. After another restart the sender can seal with no
active peers. The stand initiates both direct connections. It never
requests a queue retry or signals the chat service that a peer is back.
The receiver must emit one incoming message notification for each of
the five incoming IDs, including the text confirmed via Veil after Nostr
delivery. The sixth text exercises volunteer replacement as described
below. Both reopened histories must contain exactly the same six IDs.

Run `cargo test --locked -p veil-node-runtime --lib nostr_snapshot` in
Veil with the configured external target to test actual expiry separately.
An isolated clock advances past certificate expiry, renewal and a cold
restart, then past identity document expiry. This requires Veil bd13c21a
or a compatible build. With older libraries lacking the lifetime query
the UI cannot confirm validity. Sealing always runs its own checks.

To exercise a live rotation, run
`flutter test --no-pub test/nostr_rotation_native_test.dart` with the
same libraries. The test selects a rotation period between eight and nine
days with the next epoch boundary 25–120 seconds away. It leaves the host
clock and runtime timers untouched. Check the recipient log for
`node.mlkem_dk.rotated` during the original connection.

The sender seals a payload before rotation and requests fresh seals every
five seconds after the boundary until the verified public key changes.
The recipient opens the new payload and then the pending old one. The
normal poller must save the new key. The sender then restarts with no
peers, restores the exact key from its profile and seals a third payload.
The harness passes these blobs directly to the recipient. This checks
key rollover during active use. It does not measure idle refresh latency
or delivery over WSS.

On 2026-12-20 the macOS run took 2 min 33 s with Veil 8ab94038 and
hidden-volume 580232b. With a period of 701717 seconds, the recipient
advanced from epoch 2561 to 2562. All three payloads opened with the
expected sender ID, including the one sealed after the offline restart.

The relay implements EVENT, OK, REQ and EOSE
with a test-only pinned certificate. The partition exchange uses the
normal startup and 30-second periodic polls. Other stages poll explicitly
to shorten waits.

With both contacts isolated after restart, the group stage checks the
separate per-contact opt-in. Old two- and three-field settings default to
off. A personal-only route must reject group frames and receipts, including
sealed inbound events. With consent, check creation, two-way text and
drained group queues. A private community invitation must wait for acceptance.
Check the new channel for exactly two posts on each side. The public link
case uses existing contacts and passes the link outside Nostr. Control
and data retries use the normal outbox. The stand explicitly polls both
mailboxes. Do not infer public discovery, file transfer or call support.
On 2026-12-21 the full scenario passed on macOS in 3 min 48 s on the local
WSS fixture and 3 min 51 s on nostr-rs-relay with Veil v0.12.14. Both
profiles restarted before the group was created. No restart occurred
during the channel exchange. Each group had two members.

For an independent implementation run `tool/nostr_stand.sh` with the same
libraries, Docker (linux/amd64), curl and OpenSSL. The script starts a pinned
nostr-rs-relay container with a temporary in-memory database on a random
loopback port, then removes it on exit. The test handles TLS and injects the
initial rejection locally. The TLS endpoint also withholds the fourth
receipt subscription and simulates rejection of one or both tag filters.
The independent relay handles successful deposits and the remaining
subscriptions. Only the built-in test relay injects corrupt frames and
duplicates.

After at least one relay accepts a message, the next publication of
that ID can occur after one second. This gives another chance to a
message hidden by a crowded timestamp. Further successful publications
of the same message are spaced by at least 30 seconds. Receipts have
a separate 30-second interval from the first success. A rejected write
does not start a timer. The current route tracks at most 256 recent
entries with IDs up to 340 characters. Switching delivery policy keeps
the consumed event IDs for the same contact and incoming label. Neither
mechanism marks the chat message delivered.

For a sustained chat run on either relay, use the same libraries and run

```sh
XV_NOSTR_LOAD_MINUTES=10 flutter test --no-pub test/nostr_mail_native_test.dart
XV_NOSTR_LOAD_MINUTES=10 bash tool/nostr_stand.sh
```

The optional load phase runs after the offline reply and before Veil
returns. Set 3–60 whole minutes, or omit the variable for the normal test.
Every 20 seconds each client queues a distinct text. Each round checks
that neither node has active peers. Only the normal 30-second mailbox
polls run during this phase. For three rounds starting at the midpoint
rounded down to a whole minute, the local TLS endpoint refuses writes
and closes subscriptions. The test requires evidence of both refusals.
The clients have three minutes after the load phase to settle all receipts.
The log counts relay events, including retries and receipts. One event
accepted by the relay does not prove a chat message was delivered.

A ten-minute run adds 30 messages per sender to the six baseline messages.
Check incoming notifications for duplicate IDs and both reopened histories
for the exact 66 IDs. For the added messages the test also checks the
original text, direction and persisted outgoing delivery status.

On macOS on 2026-12-20 both initial runs missed the 65-second receipt
deadline after the receiver joined an isolated Veil relay. With xVeil
2375b783f, Veil 8ab94038 and hidden-volume 580232b both runs confirmed
all 60 load messages in 621 s from the start of the load phase. The
subsequent partition receipt and return to direct delivery passed.
Each reopened history contained 65 distinct IDs. The built-in relay run
took 13 min 11 s and the Docker run took 13 min 13 s. The TLS endpoint
refused 37 and 36 writes respectively, and six reads in each run. These
are local runs with two clients and one relay per run.

Both modes also exercise 345 encrypted transport frames on a separate
label. The test queues 44 older frames, then signs two bursts of 150
events each in two distinct seconds. The test TLS endpoint silently caps
history and head requests at 12 results. One more frame arrives while the
reader is catching up. The next poll must deliver that new frame. All
345 IDs must arrive exactly once across repeated polls. A fresh reader
repeats the check while the TLS endpoint rejects every `#b` query with
`CLOSED`. On another label the stand publishes three events in one second
with the same `b` and distinct `c` values. At response limits of two and
one, the reader must recover all three event IDs using `#c`. These checks
skip the chat database and accelerate polling.

With a one-event limit, the TLS endpoint then closes both filtered
subscriptions. After the filters recover, the same reader must find all
three events. A separate reader facing persistent rejection must make
only two attempts at that second before moving on. Each poll keeps its
usual request budget.

Another case uses two different encrypted messages signed in the same
second with identical values for both tags. With a one-event limit, the
reader sees only one. The harness explicitly sends the missing message
again in a later second with its original chat ID in a fresh envelope.
The reader must recover both chat IDs. The original hidden event remains
unavailable.

Use Veil `c93fc0f4` or a compatible build on both sides. New events include
`b` and `c` tags with the first and second bytes of the disposable author's
public key in hex. The new reader accepts earlier events missing either
the second index or both. Older experimental readers reject the extra tag.
Each poll requests the newest 32 events and at most one inclusive history
page plus two filtered requests for a crowded second. The reader divides
the 256 possible values into smaller groups. If the primary filter fails
or one group fills a page at the smallest size, it retries that second
using the second index. The test relay image returned no events for short
ID or author prefixes, so these searches use exact tag values.

A relay that ignores both filters, saturation of both indexes, or a burst
of older events without the needed tags can still leave events unread.
Each exchange remains limited to 128 frames and a 1 MiB budget for ASCII JSON.
The route remembers up to 1024 consumed event IDs in memory.
Unacknowledged messages stay queued.

For a manual check, open **Nostr fallback** in each accepted contact's chat
menu. Share one code via a trusted channel and save at least one common WSS
relay on both sides. Use a non-anonymous profile. If the peers can see
different Veil relays and cannot exchange messages, enable **Use Nostr
even when Veil relays are available** on both devices for this chat.
This also sends encrypted copies to Nostr when a Veil relay can deliver
the message. A direct session with the contact suspends Nostr. The
option defaults to off for new and existing routes. The relay sees the IP,
a directional label, timing and size. Events expire locally after 24 hours.
A relay can keep copies. The current limits are four relays, 16 KiB per
chat frame and 32 KiB per sealed blob. The route list shares one 2048-byte
profile setting. Removing a route deletes its stored certificate snapshot.
A first contact or renewal without a source of valid records, public relay
policies and sustained high-volume delivery are outside this test.

To test a private temporary relay invitation, start a volunteer and have
one client connect using its direct invitation. In the saved Nostr chat
settings, choose **Send my relay address to this contact**. On the other
device choose **Find this contact’s relay**, check the IP and node ID, then
connect separately. These actions follow the same network policy as chat.
Sharing requires an active inbound session from a different identity.
Another profile on the same host can satisfy this condition. Verify external
reachability separately. Only an authenticated
active session with the advertised relay ID and relay capability confirms
the connection on the recipient. The node can retry until restart.

The stand uses a loopback-only test node, a separate mailbox app ID and
a separate directional Nostr label. Each lookup reads up to eight recent
offers per relay without advancing chat history. Check that changing any
signed field invalidates the offer, that refused consent prevents exchange
and that lookup alone opens no session. The node signature expires within
15 minutes. Early shutdown can leave a stale invitation until expiry.
The encrypted outer event follows the 24-hour mail policy. This requires
an existing shared route and does not provide public discovery.

Stop the isolated Veil relay before testing the first volunteer. After the
recipient connects, stop the volunteer early. Both clients must lose all
active peers. Its signed invitation remains discoverable while valid.
Start another volunteer with a different ID in a later second and have a
third test client confirm inbound access. Share the replacement over Nostr.
Check that lookup returns the newer invitation without connecting.

Disable Nostr on both clients and queue a text while they have no peers.
The recipient uses the discovered invitation, the sender uses the local
invitation. Check that the replacement is the sole active peer of both
clients through delivery and receipt. After shutdown, check the text, ID,
direction and sender's delivery status. The stand uses loopback addresses
and explicit joins. It does not test public reachability or invitations
issued in the same second.

On 2026-12-21 the six-message run passed on macOS with the local WSS
server in 2 min 21 s and with nostr-rs-relay in 2 min 24 s. These runs
used the development Veil checkout at 8ab94038 and no optional load phase.

### Запасная связь через Nostr

С указанными выше библиотеками, совместимыми Dart-привязками, поддержкой
почты Nostr во встроенном Veil и доступным через PATH OpenSSL запустите
`flutter test --no-pub test/nostr_mail_native_test.dart`. Убедитесь, что тест
выполнился. Пропущенный тест не подтверждает доставку.

Команда `TMPDIR=/private/tmp/ flutter test --no-pub test/nostr_poll_test.dart test/nostr_call_lookup_test.dart`
проверяет опрос при смене маршрута. Когда резервная доставка становится
доступна, клиент назначает внеочередной опрос. Повторные запросы во время
чтения объединяются. Возврат прямой связи отменяет отложенный опрос и
делает устаревший результат проверки перед публикацией недействительным.
Задержка одного контакта не мешает остальным. Обычный интервал — 30 секунд.

На нативном стенде разрешение отзывается во время установки WSS-соединения.
Сокет должен закрыться без отправки REQ и метки ящика. Сам факт подключения
реле по-прежнему видит. Проверьте строку `Nostr mirrored group and community poll passed`.
Два WSS-адреса одного локального сервера отдают одинаковые подписанные
события. Один адрес ждёт, пока через другой придут запись группы и приглашение
в сообщество. После снятия задержки оба события должны остаться в одном
экземпляре. Клиент обрабатывает ответы по мере поступления. Если приложение
отклонило событие, повтор возможен со следующего опроса.

Проверьте строку `Nostr signed file request and holder metadata passed`.
Без прямого соединения запрос уходит из очереди, а участник с копией
отвечает. У получателя нет сохранённого файла и новой записи о файле в личном чате.

Стенд сохраняет настройки при прямой связи. Каждый узел записывает
публичный документ контакта, реестр устройств и сертификаты в зашифрованный
профиль. Veil заново проверяет записи при использовании. Стенд проверяет
отказ при несовпадении контакта, повреждении подписи реестра и ошибке формата.

После разрыва TCP локальное WSS-реле отклоняет первую отправку. Стенд
останавливает оба узла и закрывает оба профиля. Сначала запускается только
отправитель. Реле принимает повторную отправку из очереди, пока получатель
выключен. Отправитель должен автоматически опубликовать новое подписанное
событие в другую секунду, пока исходное сообщение ждёт подтверждения.
Затем получатель запускается, видит одну копию текста и отвечает.
Доставку подтверждает только собеседник.

Затем только получатель подключается к изолированному реле Veil.
При исходных настройках получатель прекращает опрос Nostr, хотя отправитель
не видит это реле. После включения параллельной доставки у получателя
проверяются сообщение и подтверждение при сохранении разрыва. Настройка
отправителя переживает перезапуск. Стенд задерживает четвёртое подтверждение
через Nostr до восстановления прямой связи Veil. После этого оба клиента
приостанавливают использование Nostr для чата. Четвёртое сообщение получает
подтверждение через Veil.

Проверьте строку `Chat routes matched partition, opt-in and direct return`.
Стенд использует ту же проверку, что и меню чата, без данных о сети от ОС.
Он сверяет таблицу соединений и состояние Nostr с разрешением на обмен
у получателя до и после включения параллельной доставки, а затем после
возврата прямой связи. Проверка состояния не запускает отправку.
26.12.2026 на macOS с Veil 0.12.14 и hidden-volume 2.8.0 проверка через
локальный WSS прошла за 3 мин 35 с. Прямая связь вернулась по локальному TCP.

Затем стенд повреждает сохранённые сертификаты контакта в тестовом профиле
отправителя и перезапускает клиент. Шифрование должно завершиться ошибкой,
а пятое сообщение остаться в очереди. После восстановления прямой связи
через Veil приходит подтверждение. Таймер с интервалом 30 секунд обновляет
сертификаты без повторного сохранения настроек. После ещё одного запуска
отправитель может зашифровать сообщение без активных соединений. В обеих
историях после повторного открытия должны остаться ровно шесть одинаковых
ID сообщений. Стенд устанавливает оба прямых соединения. Клиент сам
обнаруживает восстановление связи и повторяет отправку. У получателя
проверяется по одному уведомлению на каждый из пяти входящих ID,
включая сообщение, доставленное через Nostr и подтверждённое через Veil.
Шестое сообщение проверяет смену добровольца, описанную ниже.

Для отдельной проверки срока действия запустите в Veil с настроенным
внешним каталогом сборки команду
`cargo test --locked -p veil-node-runtime --lib nostr_snapshot`.
На изолированных часах проверяются истечение срока сертификата, обновление,
повторный запуск и истечение срока документа личности. Для проверки нужна
сборка Veil bd13c21a или совместимая. Со старой библиотекой без запроса
срока интерфейс не может подтвердить актуальность сертификата. При
шифровании клиент всегда выполняет отдельную проверку.

Для проверки смены ключа без разрыва сессии выполните
`flutter test --no-pub test/nostr_rotation_native_test.dart` с теми же
библиотеками. Стенд подбирает период от восьми до девяти дней так, чтобы
граница эпохи наступила через 25–120 секунд. Часы устройства и таймеры
узла работают в обычном режиме. Проверьте в журнале получателя событие
`node.mlkem_dk.rotated` при исходном соединении.

Отправитель шифрует данные до смены ключа, а после границы эпохи повторяет
шифрование каждые пять секунд до смены проверенного открытого ключа.
Получатель сначала открывает новые данные, затем отложенные старые.
Штатный таймер должен сохранить новый ключ. После перезапуска без активных
узлов отправитель восстанавливает этот же ключ из профиля и шифрует третью
порцию данных. Стенд передаёт шифротексты получателю напрямую. Здесь
проверяется смена ключа при активном использовании. Задержка обновления
в простое и доставка по WSS требуют отдельных проверок.

20.12.2026 прогон на macOS с Veil 8ab94038 и hidden-volume 580232b
занял 2 мин 33 с. При периоде 701717 секунд получатель перешёл от эпохи
2561 к 2562. Все три порции данных открылись с ожидаемым ID отправителя,
включая данные, зашифрованные после перезапуска без связи.

Реле обрабатывает
EVENT, OK, REQ и EOSE. Временный сертификат закреплён только в тесте.
При разделении сети работают штатный опрос при запуске и таймер на 30 секунд.
На других этапах стенд вызывает опрос вручную для сокращения ожидания.

После перезапуска у обоих контактов нет активных соединений. Старые
настройки из двух или трёх полей оставляют группы выключенными. Проверяется
отказ передачи групповых данных и подтверждений, а также приёма зашифрованных
групповых событий без согласия. После включения проверяются создание группы,
переписка и освобождение очередей. До принятия приглашения в приватное
сообщество членства быть не должно. В новом канале у обоих ровно две записи.
Ссылка на публичное сообщество передаётся отдельно между знакомыми контактами.
Очереди штатные, стенд явно опрашивает оба ящика. Проверка не охватывает
публичный поиск, передачу файлов и звонки.
21.12.2026 полный сценарий прошёл на macOS с Veil v0.12.14 за 3 мин 48 с
на локальном WSS и за 3 мин 51 с на nostr-rs-relay. Оба профиля перезапускались
до создания группы. Во время переписки в канале перезапусков не было.
В каждой группе два участника.

Для проверки независимой реализации запустите `tool/nostr_stand.sh`
с теми же библиотеками, Docker (linux/amd64), curl и OpenSSL. Скрипт
запускает закреплённый по хешу образ nostr-rs-relay с временной базой
в памяти на случайном локальном порту и удаляет контейнер при выходе.
Стенд обслуживает TLS, имитирует отказ первой отправки и одного или
обоих фильтров по меткам, задерживает подписку на четвёртое подтверждение.
Успешные публикации и остальные подписки обрабатывает независимое реле.
Повторы и повреждённые события добавляет только встроенное тестовое реле.

После приёма сообщения хотя бы одним реле повторная публикация того же
ID возможна через секунду. Это помогает, когда реле показывает лишь часть
событий с одной временной меткой. Между последующими успешными публикациями
проходит не менее 30 секунд. Для подтверждений действует отдельный интервал
30 секунд с первой успешной записи. Отказ записи таймер не запускает.
Маршрут хранит в памяти до 256 последних записей с ID длиной до 340 символов.
При смене режима доставки сохраняются ID обработанных событий того же
контакта с той же входящей меткой. Статус доставки по-прежнему меняется
только после подтверждения собеседника.

Для длительной проверки чата на каждом реле с теми же библиотеками выполните

```sh
XV_NOSTR_LOAD_MINUTES=10 flutter test --no-pub test/nostr_mail_native_test.dart
XV_NOSTR_LOAD_MINUTES=10 bash tool/nostr_stand.sh
```

Этап нагрузки проходит после ответа в изоляции и до возврата Veil.
Допустимы целые значения от 3 до 60 минут. Без переменной этот этап
пропускается. Каждые 20 секунд оба клиента ставят в очередь по одному
уникальному сообщению. В каждом раунде проверяется отсутствие активных
узлов. Почту забирает только штатный таймер с интервалом 30 секунд.
В середине прогона с округлением вниз до целой минуты локальный сервер
TLS на три раунда отклоняет запись и закрывает подписки. Стенд требует
зафиксировать оба вида отказа. После нагрузки на получение оставшихся
подтверждений отводится три минуты. Счётчик принятых реле событий включает
повторы и подтверждения. Сам факт приёма события не доказывает доставку.

За десять минут к шести исходным сообщениям добавляется по 30 от каждого
клиента. Проверяются отсутствие повторных уведомлений и точное совпадение
66 ID после повторного открытия обеих историй. Для дополнительных сообщений
проверяются также тексты, направления и сохранённые статусы доставки
исходящих.

20.12.2026 на macOS в обоих исходных прогонах после подключения
получателя к изолированному реле Veil подтверждение не пришло за 65 секунд.
С xVeil 2375b783f, Veil 8ab94038 и hidden-volume 580232b оба стенда
подтвердили все 60 сообщений за 621 секунду от начала нагрузки. Затем
прошли подтверждение при разделении сети и возврат прямой доставки.
В каждой заново открытой истории осталось 65 уникальных ID. Весь прогон
со встроенным реле занял 13 мин 11 с, с Docker — 13 мин 13 с. Сервер TLS
отклонил соответственно 37 и 36 попыток записи и по шесть запросов чтения.
В каждом прогоне работали два клиента и одно локальное реле Nostr.

На обоих стендах отдельно проверяются 345 зашифрованных кадров транспорта.
После 44 старых кадров стенд подписывает две серии по 150 событий, каждую
за одну секунду. Тестовый сервер TLS ограничивает ответы на запросы
истории и свежих событий до 12 записей. Ещё один кадр приходит во время
чтения истории. Он должен дойти при следующем опросе. Все 345 ID должны
прийти ровно по одному разу. Новый клиент повторяет чтение, пока тестовый
TLS-сервер отвечает `CLOSED` на каждый запрос с `#b`. На отдельной метке
стенд публикует три события за одну секунду с одинаковым значением `b`
и разными значениями `c`. При ограничении ответа двумя событиями и затем
одним клиент должен получить все три ID через `#c`. Эти проверки идут
без базы чата и с ускоренным опросом.

Обеим сторонам нужна сборка Veil `c93fc0f4` или совместимая. В подписанных
событиях метки `b` и `c` содержат первый и второй байты открытого ключа
одноразового автора в шестнадцатеричном виде. Новый клиент читает события
без второй метки или без обеих. Прежние экспериментальные сборки отвергают
дополнительную метку. За один опрос клиент запрашивает 32 свежих события,
до одной страницы истории с включением граничной секунды и до двух выборок
для перегруженной секунды. Клиент делит 256 возможных значений на группы.
Если первый фильтр не работает или даже одно значение заполняет страницу,
клиент повторяет выборку за ту же секунду по второй метке. Стендовое реле
возвращало пустой ответ на короткие префиксы ID событий и ключей авторов,
поэтому для поиска используются точные значения меток.

При лимите в одно событие сервер TLS закрывает обе подписки с фильтрами.
После восстановления фильтров тот же клиент должен найти все три события.
При постоянном отказе отдельный клиент делает только две попытки чтения
этой секунды и переходит к более старой истории. Лимит запросов за один
опрос сохраняется.

Ещё одна проверка использует два разных зашифрованных сообщения,
подписанных в одну секунду с одинаковыми значениями обеих меток.
При лимите выдачи в одно событие клиент видит только одно сообщение.
Стенд явно отправляет пропущенное сообщение в другую секунду в новом
конверте с исходным ID чата. Клиент должен получить оба ID. Исходное
скрытое событие при этом остаётся недоступным.

Если реле игнорирует оба фильтра, переполнены обе группы или пришло много
старых событий без нужных меток, часть событий может остаться непрочитанной.
Каждый обмен ограничен 128 кадрами и 1 МиБ для JSON в ASCII. Клиент помнит
до 1024 обработанных ID событий на маршрут в памяти. Неподтверждённые
сообщения остаются в очереди.

Для ручной проверки откройте **Запасная связь через Nostr** в меню чата
с принятым контактом. Передайте общий код по доверенному каналу и сохраните
хотя бы одно общее WSS-реле с обеих сторон. Нужен неанонимный профиль.
Если собеседники видят разные реле Veil и связь не работает, включите
**Использовать Nostr и при доступных реле Veil** на обоих устройствах для
этого чата. Тогда зашифрованные копии попадают в Nostr, даже когда реле
Veil может доставить сообщение. При прямой связи с собеседником обмен
через Nostr приостанавливается. По умолчанию опция выключена для новых
и существующих маршрутов. Реле видит IP, метку направления, время и размер. Через 24 часа клиент
перестаёт принимать событие, но реле может хранить копии. Ограничения
составляют четыре реле, 16 КиБ на кадр чата и 32 КиБ на зашифрованный
конверт. На список маршрутов выделено 2048 байт в профиле. Удаление
маршрута удаляет сохранённые для него сертификаты. Стенд не проверяет
первый контакт и обновление без источника действующих сертификатов, совместимость
с публичными реле и длительную работу под нагрузкой.

Для проверки приглашения запустите временное реле и подключите к нему
одного клиента по прямому приглашению. В сохранённых настройках Nostr
чата нажмите **Передать адрес моего реле собеседнику**. На втором устройстве
нажмите **Найти реле собеседника**, сверьте IP и ID, затем подтвердите
подключение. Действуют те же ограничения сети, что и для чата. Для отправки
нужно активное входящее соединение с другим ID. Другая личность на том
же устройстве тоже подходит, поэтому доступность извне проверяйте отдельно. Получатель подтверждает подключение
по активной сессии с указанным ID и признаком реле. Узел может повторять
подключение до перезапуска.

Стенд использует локальный узел, отдельный ID приложения и отдельную
метку направления Nostr. Поиск запрашивает до восьми свежих объявлений
на каждом реле и не меняет позицию чтения чата. Проверьте отказ при
изменении любого подписанного поля, запрете обмена и отсутствие
автоподключения при поиске. Подпись узла действует до 15 минут. Если реле
остановили раньше, приглашение может оставаться видимым до истечения срока.
Для внешнего зашифрованного события действует срок почты в 24 часа.
Нужен заранее настроенный общий канал. Публичного поиска нет.

Перед проверкой первого добровольца остановите изолированное реле Veil.
После подключения получателя досрочно остановите добровольца. У обоих
клиентов должны исчезнуть все активные узлы. Пока подпись действительна,
поиск по-прежнему возвращает приглашение. В следующую секунду или позже
запустите добровольца с другим ID. Третий клиент проверяет входящее
подключение. Передайте новое приглашение через Nostr. Поиск должен вернуть
более свежее приглашение без автоматического подключения.

Отключите Nostr у обоих клиентов и поставьте текст в очередь без активных
узлов. Получатель использует найденное приглашение, отправитель — локальное.
До получения подтверждения у каждого клиента единственным активным узлом
должен быть новый доброволец. После остановки проверьте текст, ID, направление
и статус доставки у отправителя. Стенд использует loopback и явное подключение.
Внешняя доступность и выпуск двух приглашений в одну секунду не проверяются.

21.12.2026 на macOS сценарий с шестью сообщениями прошёл за 2 мин 21 с
на локальном WSS и за 2 мин 24 с на nostr-rs-relay. Использовалась рабочая
версия Veil 8ab94038 без дополнительной фазы нагрузки.

### Temporary volunteer relay

Use matching embedded Veil bindings with `veil_node_start_volunteer`, the
native libraries above and `TMPDIR=/private/tmp/` on macOS. Run
`flutter test --no-pub test/volunteer_relay_native_test.dart`. Check that
all eight tests ran. The default uses public test identities on loopback.
Set `XVEIL_VOLUNTEER_FRESH=1` to provision a new identity for the chat
case. Canonical proof of work runs on at most two workers and can take
minutes in a debug build. The lease starts at native node boot.

To time preparation separately from boot on macOS, run

```sh
TMPDIR=/private/tmp/ XVEIL_VOLUNTEER_PREPARE=1 flutter test --no-pub \
  test/volunteer_relay_native_test.dart --plain-name 'single volunteer carries pending chat'
```

One Mac loopback run took 34,781 ms to prepare and 353 ms to start the
native relay. The second number excludes UI jitter and peer connection.
Check queued delivery, reply, both receipts and rejection of identity reuse.
These timings do not predict Android performance.

The first-contact case starts with empty encrypted stores. The sender
knows only the recipient ID. Check that the request stays queued while
only the sender has a relay. Stop that relay early, restart both clients
with fresh node directories and reopen their original stores. Register
the still-valid invitation to the stopped relay and check that the active
session count stays zero. The original request frame and greeting ID must
survive. Supply a different volunteer invitation to both clients out of
band. Wait for automatic delivery, accept the contact and reply. Check
both receipts and reopen both stores to verify exactly two matching IDs.
This loopback test uses fixed identities and the native dial path. It
does not exercise the UI or discover a route without a shared channel.

The sender queues a text before the volunteer exists. Each client receives
only the volunteer's bootstrap invite. No seed, public discovery service or
Nostr route is configured. A separate embedded node forwards traffic and
serves Veil DHT records in memory. The isolated chat needed DHT service to
resolve recipients. Exit proxy and mailbox storage remain off. The test
checks both messages, both receipts, the only active peer, unique IDs and
shutdown when permission is withdrawn. Another case checks expiry, release
of the listener and removal of the temporary directory.

Run `flutter test --no-pub test/volunteer_capacity_native_test.dart`
with the same libraries and check that the test ran. On loopback, eight
clients fill the volunteer. A ninth queues a message while two connected
clients exchange a message and receipt. After one client leaves, the ninth
reconnects and delivers its queued message automatically. The test waits
for a receipt, then requests reconciliation and checks for a single copy.
Only the volunteer should appear as an active peer of the participants.
The handshake caps sessions at eight. The congestion monitor uses a scale
of 16 so seven or eight idle sessions no longer suppress forwarding. A full
transmit queue can still trigger overload. The session then receives a
simulated loss of external power. The test waits for shutdown, checks
directory removal and binds the same port again.

On systems with a Unix admin socket, set `XV_VOLUNTEER_LOAD_SECONDS=60`
before the command to add continuous two-way chat at full occupancy
(30–480 seconds, disabled by default). Both stores must contain each
message exactly once and every outgoing message must have a receipt.
The test reads live dispatcher counters. Each direction allows 128,000
bytes/s plus a 256,000-byte burst reserve. The legacy `*_kbps` fields
use KiB/s, so 125 corresponds to 1024 kbit/s. These counters exclude
some protocol overhead. This checks sustained delivery under moderate
load. Physical battery drain and CGNAT reachability require separate tests.

For a separate burst run, unset `XV_VOLUNTEER_LOAD_SECONDS` and set
`XV_VOLUNTEER_SATURATE=1` for the same command. Two clients send up to
120 pairs of messages and stop as soon as a sample shows a drop. The test
requires both a nonzero drop count and outgoing chat rows still awaiting
receipts. A machine too slow to reach the limit fails this check.
Use `XV_VOLUNTEER_SATURATE=restart` to stop both clients at this point,
restart their native nodes with the same test identities and reopen their
encrypted stores offline. At least one sent message must still need a
receipt before rejoining the volunteer. Neither mode explicitly flushes the
queue after the burst. Both check receipts and compare message IDs and
bodies in both stores after reopening them again.

On macOS loopback with Veil `8ab94038`, the 60.155 s sample delivered
222 messages with receipts and no duplicates. The dispatcher counted
2,227,207 inbound and 2,285,054 outbound bytes with zero drops in both
directions. The simulated power loss released the port and working directory.
With xVeil `5268b054d` and the same Veil build, the 480.208 s run delivered
1,758 messages and receipts with eight active sessions. Both stores had
one copy per message. The dispatcher counted 18,472,647 inbound and
19,025,463 outbound bytes with zero drops. This is moderate sustained
traffic on loopback. The burst test exercises the bandwidth limit.

In a separate restart run, six outgoing messages awaited receipts when the
relay hit its limit. Five of those IDs remained pending offline after both
clients restarted. Every message marked delivered already had a matching
copy on the other side. All 64 burst messages were acknowledged within
9.027 s of the first send. Neither history contained duplicates. The test
restarts both messaging services and embedded client nodes gracefully.
The volunteer stays up. This does not simulate a crash or a power cut.

With the Yggdrasil image above, run
`python3 tool/yggdrasil_stand.py --volunteer` to carry the sender's link
to the relay across two isolated ygg0 interfaces. The recipient connects
locally to the same relay. This is a single-host lab. The invite is passed
by the harness. Public reachability, CGNAT, discovery, mobile power policy,
load shedding and multi-host recovery still need separate tests.

The handover test starts two clients and a pinned relay, stops the relay,
and queues a reply with no active peers. The temporary node takes over.
A fresh process-local relay instance boots with the original identity
and port. With explicit permission, the temporary node connects to this
pinned relay. Check that the overlap message and its receipt arrive before
the temporary node stops, and that only the regular relay remains active.
Both reopened chat stores must contain the same five IDs exactly once.
The test uses the real 30-second recovery interval and simulated power.
In Yggdrasil mode only the first client's connection to the volunteer
crosses ygg0. The links to the regular relay use loopback.

To test a staggered return, use the same libraries and run either command.
The second command requires the local Yggdrasil image built above.

```sh
XV_VOLUNTEER_SPLIT=1 flutter test --no-pub test/volunteer_relay_native_test.dart --plain-name 'live pinned relay'
XV_VOLUNTEER_SPLIT=1 python3 tool/yggdrasil_stand.py --volunteer --plain-name 'live pinned relay' -r expanded
```

The clients register their regular relay at startup only. The harness
keeps Bob's path to it closed when it returns. Once the volunteer has
connected to the regular relay, the harness cuts Alice's path to the
volunteer. Alice must have only the regular relay and Bob only the
volunteer. Check these peer sets before and after sending a text and a
reply with receipts across the link between relays. In the Docker variant
Bob's connection to the volunteer crosses ygg0. Restore Bob's path and
wait for automatic reconnection before the volunteer shuts down. Both
reopened histories must contain the same seven unique IDs, matching
bodies, directions and outgoing receipts. This covers a temporary split
within the 30-second recovery window. A longer partition can outlast the
volunteer, whose shutdown still depends on its own view of the network.

Add group and channel traffic to the long split with
`XV_VOLUNTEER_GROUPS=1 XV_VOLUNTEER_SPLIT=late python3 tool/yggdrasil_stand.py --volunteer --plain-name 'live pinned relay' -r expanded`.
Alice posts to the group and Bob posts to the private community channel.
Both queue updates during the outage and receive them through the volunteer.
Repeat the exchange while the clients have different relays. Queue another
pair when the volunteer shuts down. Check delivery on the regular relay
before manual reconciliation. After reconciliation, post again and compare
author/sequence references, bodies and empty group queues in both reopened
profiles. Only Bob's path to the volunteer uses ygg0.

Set `XV_VOLUNTEER_SPLIT=late` instead to keep Bob's path down until
the volunteer has stopped and Bob has no active peers. Queue another
text from Bob, then restore his path. The sender must receive the receipt
for the original ID before explicit reconciliation. Check eight IDs in
each reopened history. On 2026-12-21 with Veil `124a1cb5`, the short
split took 49 s over loopback and 54 s with Yggdrasil. The longer split
took 52 s and 58 s respectively. These are total test durations on one
Mac. The harness controls the two TCP paths and supplies the invitations.

The partition test starts two disconnected groups, each with a client and
a volunteer. Each client queues a message. The test reopens both encrypted
stores, connects the volunteers and waits for delivery and receipts in
both directions. It then cuts the TCP link for at least five seconds,
queues another message and allows automatic redial. A fourth message
checks the restored link. Both reopened histories must contain the same
four IDs exactly once. Each client must see only its local volunteer at
the checkpoints. In Yggdrasil mode the inter-relay link traverses ygg0.
The test supplies a trusted invitation directly to the relay. The separate
controller and UI tests cover accepting the invitation.

#### Shared IPv4 and blocked UDP

Use the same native libraries and Flutter packages. The Docker engine must
support internal networks, NET_ADMIN and iptables with connection tracking.
Run the cases sequentially. Both reserve the isolated 100.100.96.0/24 subnet.

```sh
docker build -t xveil-nat-stand:local tool/nat
python3 tool/nat_stand.py -r expanded
python3 tool/nat_stand.py --partition -r expanded
```

Two subscriber LANs have separate Linux routers. A third router translates
both addresses to one IP. The relay adapter accepts only that IP. Before chat,
the stand sends a UDP datagram from each LAN and initiates TCP from the
relay side towards each subscriber router. All four DROP counters must
increase. Each subscriber must then transfer at least 1 KiB of TCP traffic
per direction through both NAT layers.

The first run sends queued text, a reply and both receipts through an
accessible volunteer. With `--partition`, one client and its local volunteer
share the first LAN. That volunteer and the second client independently
dial the accessible volunteer. The test cuts the link between volunteers
and checks automatic reconnect, all four receipts and both histories as
above. NAT counters include retries during shutdown.

This is a single-host CGNAT simulation. The native nodes run on the host.
Only the specified TCP links cross Docker via stdio adapters. The UDP drop
check uses separate probes. This does not test a carrier network, UDP
filtering on the whole device, or discovery without an invitation. A relay
behind NAT still needs a reachable peer to link the groups.

#### Incoming Wi-Fi connection from Android

On a trusted LAN, connect a physical Android device by USB with authorized
ADB. Select it with ANDROID_SERIAL if needed. Use the Mac's private IPv4
address on that same Wi-Fi subnet. Replace en0 if needed. The test requires
Android netcat, macOS lsof and the same native libraries as above.

```sh
python3 tool/android_lan_stand.py "$(ipconfig getifaddr en0)" -r expanded
```

The test generates a fresh identity and opens a temporary volunteer listener
on that interface for up to 90 seconds after boot. Other LAN peers could
reach it during that time. The first client sends its encrypted stream over
USB to Android netcat, which opens an outbound Wi-Fi connection to the Mac.
The stand checks the established connection against the phone's Wi-Fi IP.
The second client dials locally. Check queued delivery, reply, both receipts
and listener shutdown. Both xVeil clients run on the Mac. This does not
exercise an Android installation, mobile power policy or cellular NAT.
On a BV6600Pro and a Mac, the run took 3 min 18 s, including about
three minutes of identity generation in a debug build. The queued text
and reply were acknowledged and the listener port was released.

#### Native Android sender and Mac receiver

Connect an authorized ARM64 phone over USB and put both devices on a trusted
Wi-Fi LAN. Select the phone with ANDROID_SERIAL when needed. Use the same
verified macOS libraries and Flutter dependencies as above. Set ANDROID_HOME
and ANDROID_NDK_HOME. The stand uses SDK build-tools 36.0.0, cargo-ndk,
the aarch64-linux-android Rust target, a cached Flutter pub resolution,
the local Gradle wrapper and the pinned media download. Mount the external
build volume at /Volumes/cfb. Replace en0 with the LAN interface if needed.

```sh
export TMPDIR=/private/tmp/
python3 tool/android_chat_stand.py "$(ipconfig getifaddr en0)" ../veil-p0-mainline -r expanded
XV_ANDROID_INTERRUPT=1 python3 tool/android_chat_stand.py "$(ipconfig getifaddr en0)" ../veil-p0-mainline -r expanded
```

The runner stages committed sources in a temporary directory, builds the
two ARM64 libraries in separate external targets, compares their stripped
bytes with the APK entries and installs a debug package with a unique ID.
It stops and removes only that package. The test uses public fixture
identities and a new Mac relay reachable on the LAN for up to 210 seconds.
Keep the phone available while the Mac generates the relay identity.

The Android entrypoint runs the embedded node, encrypted store and xVeil
messaging service on the phone. The first launch queues a message without
peers. Normally it closes and reopens the store before the host stops the
process. With XV_ANDROID_INTERRUPT=1 the host stops it with the store open.
ADB passes the test peer ID, invitation, message IDs and synchronization
signals. Chat traffic goes through the temporary relay over Wi-Fi. Both
clients must see only that relay, confirm delivery and reopen their histories
with the same two IDs exactly once. External power is sampled on the phone.
The phone also checks the Android validation signal and expects the relay
status to change from absent to connected. The host checks that its own
session alone cannot qualify the relay for sharing and that the Android
session qualifies it. This check does not publish an address.

On 2026-12-20 the interrupted BV6600Pro run with xVeil 01f4137fc,
Veil 6070aacc and hidden-volume 580232b passed in 3 min 22 s including
the fresh relay identity. Android reported validated internet access and
no connected Veil relay before the restart. After the invitation, the
phone detected the relay and the Mac saw a distinct inbound peer. This
exercised the status logic in a QA entrypoint on Wi-Fi. The chat menu
and the verified-device policy are covered separately in Flutter tests.

On the BV6600Pro both restart modes delivered the original queued message
and reply with both receipts. Both reopened stores contained the same two
IDs. One interrupted run took 5 min 31 s, including 4 min 54 s from
Mac client startup to relay startup. That interval includes the first phone
launch and fresh identity generation in a debug build. It is not a delivery
latency measurement. The normal onboarding UI, battery transitions and
cellular data need separate testing.

##### Android remains on the volunteer during recovery

```sh
XV_ANDROID_HANDOVER=1 XV_ANDROID_INTERRUPT=1 python3 tool/android_chat_stand.py "$(ipconfig getifaddr en0)" ../veil-p0-mainline -r expanded
```

Use the same Wi-Fi setup without Nostr or phone relay mode. The Mac runs
a regular test relay on loopback and a fresh volunteer on the LAN. A TCP
forwarder for the regular relay binds only to the selected Mac LAN address
and accepts only the phone's Wi-Fi IP. It initially refuses connections.
The phone registers both invitations once when reopening the queued text.

1. Check the original text and reply via the volunteer. The Mac joins
   the regular relay and grants the volunteer permission to connect to it.
2. Cut the Mac chat client's path to the volunteer. Confirm the Mac sees
   only the regular relay and the phone only the volunteer. Exchange a
   second text and reply with receipts through the link between relays.
3. After the 30-second recovery window, wait for the volunteer to stop.
   The phone must have no active peers and queue another text. Restore
   its path without sending a new invitation. Verify the same Android
   process reconnects, receives a receipt and retains the queued ID.
   Reopen both encrypted histories and compare all five unique IDs.

This test simulates the Mac power signal and controls individual TCP paths.
It leaves the phone's network settings unchanged. ADB supplies invitations
and synchronizes phases. No public discovery or cellular link is involved.

On 2026-12-21 the interrupted run with BV6600Pro, Veil `124a1cb5`
and hidden-volume `580232b` passed in 172 s including the first start,
relay key generation and recovery. The phone registered both invitations
after the forced stop. A Mac socket check confirmed the Wi-Fi session
during the bridge exchange. The Android PID stayed the same through
volunteer shutdown and reconnection. Both histories contained five IDs
without duplicates. The test stopped and removed the QA package.
A separate single-volunteer run with a clean phone shutdown passed
in 142 s and verified the original two-message exchange.

#### Android as the only volunteer relay

Use the Android setup above on a trusted private Wi-Fi LAN. Keep the
phone plugged in and the test app in the foreground. Leave
`XV_ANDROID_NOSTR` unset. Set 30–480 whole seconds of load.

```sh
XV_ANDROID_RELAY_SECONDS=300 python3 tool/android_chat_stand.py "$(ipconfig getifaddr en0)" ../veil-p0-mainline -r expanded
```

The debug APK uses an optimized Veil library with `allow-empty-seeds`.
Android starts a VolunteerSession with real power checks and a fresh
temporary identity. The phone listens on its Wi-Fi address for at most
the requested duration plus 210 seconds. Other LAN devices may reach
the port during this interval. ADB passes the invitation and controls
the test. The relay address is not published.

Two embedded clients run on the Mac with separate encrypted stores.
One queues a message before learning the address. Both must authenticate
the phone as their only active peer. Once the first receipt arrives,
each sends roughly one 1 KB text per second. After all receipts arrive,
the host requests a normal stop. Check that the phone removed the relay
directory and could bind the port again, both sessions ended and both
reopened histories matched by ID, text, direction and delivery status.
This exercises a powered phone on Wi-Fi. Physical disconnection of the
charger, mobile data and background suspension need separate tests.

On 2026-12-21 the BV6600Pro run with Veil 8ab94038 and hidden-volume
580232b took 13 min 44 s excluding the build and installation. The Mac
observed the invitation after 507 s, including phone provisioning. The
five-minute load phase and the initial queued text produced 579 messages
with receipts. Each reopened history contained all 579 IDs once. During
the run a separate macOS lsof check found two TCP connections to the
same phone endpoint. Android recorded 161 successful power checks and
released the listener. The single relay could forward ordinary chat but
could not provide a multi-hop anonymity circuit. Relay startup time is
a single observation and can vary with identity generation.

##### Reuse the Android relay identity after a process restart

```sh
XV_ANDROID_RELAY_REUSE=1 XV_ANDROID_RELAY_SECONDS=30 python3 tool/android_chat_stand.py "$(ipconfig getifaddr en0)" ../veil-p0-mainline -r expanded
```

Run in the foreground with the phone powered. The QA app generates a
relay identity once and stores it in its own encrypted volume. A fixed
test ID selects the storage namespace because this app has no messaging
profile. The relay uses a newly generated key. Saving it and starting
the relay are separate actions.

After the first receipt, the relay stops and a client queues another
message offline. The harness stops the Android process, checks it exited
and starts it again with the same volume. The relay must use the saved
ID on a different port. ADB passes the updated invitation to both clients.
The harness checks delivery and the receipt for the original queued ID,
then runs the two-way load and history checks. Start timings exclude key
generation. The restart interval includes process control and polling.

On 2026-12-21 the BV6600Pro debug run with Veil `8ab94038` and
hidden-volume `580232b` produced its first invitation after 2,267 s.
The same ID returned on another port after 19.336 s including process
restart and polling. Starting the relay itself took 999 ms and 1,010 ms
respectively. Both reopened histories matched all 60 unique messages
with receipts, including the text queued during downtime. Both ports
were released. This is one Wi-Fi run with two Mac clients.

##### Background relay and simulated power loss

With the same setup, leave the QA activity open until the harness
returns to the Android home screen. Keep the USB cable connected.

```sh
XV_ANDROID_RELAY_BACKGROUND=1 XV_ANDROID_RELAY_SECONDS=180 python3 tool/android_chat_stand.py "$(ipconfig getifaddr en0)" ../veil-p0-mainline -r expanded
```

After the first receipt the host verifies the foreground package
and opens Home. The load starts only when Flutter reports `paused`.
Returning to the app during the load fails the test. The phone must
continue checking external power while paused. After all receipts arrive
the QA power callback reports a simulated loss of power. The session must
reach `VolunteerPhase.power` within 25 seconds, including native shutdown.
The test also checks listener release, directory removal, disconnection
and reopened histories. It leaves Android battery settings unchanged.
This checks a running process with a paused activity. It cannot establish
behavior under Android process freezing, Doze or a physical unplug.

On 2026-12-21 the first BV6600Pro run timed out during provisioning
after 15 minutes. The stand now allows 45 minutes for provisioning,
independent of the relay lease. With Veil 8ab94038 and hidden-volume
580232b the next invitation arrived after 1020 seconds. The three-minute
background run confirmed 348 texts plus the initial queued text sent
before Home. Both reopened histories contained the same 349 IDs once
each. Android recorded 37 successful power checks while paused and 241
overall. The simulated power loss stopped the relay and freed the port.
The full test took 20 min 22 s, excluding build and installation.

##### Pause the whole QA relay process

```sh
XV_ANDROID_RELAY_FREEZE=1 XV_ANDROID_RELAY_BACKGROUND=1 XV_ANDROID_RELAY_SECONDS=30 python3 tool/android_chat_stand.py "$(ipconfig getifaddr en0)" ../veil-p0-mainline -r expanded
```

After all receipts arrive in the background, the host uses `run-as` for
the unique QA package to send `SIGSTOP` to its process. Verify the same
PID is stopped at both ends of an 18-second interval. The host sends
`SIGCONT` in cleanup after checking the PID again. External power remains
connected throughout. A sample at least 15 seconds old must stop the
relay when execution resumes, even if the lease guard runs first. Verify
the sample gap, the current power reading, both disconnected clients,
port release, directory cleanup and matching histories. This isolates a
scheduler pause. Android Doze and a physical unplug need separate checks.

On 2026-12-21 the BV6600Pro with the session logic from 575607716,
Veil 8ab94038 and hidden-volume 580232b confirmed 59 messages over Wi-Fi.
The app recorded 350 successful power checks, six while paused. After
the 18-second process stop, the measured gap reached 23,207 ms. The
session stopped on stale power evidence and the port was released.
The host saw the first invitation after 1,692 seconds including one-time
key preparation. The run took 29 min 45 s excluding build and install.
It did not use the subsequent reusable identity feature.

##### Deep Doze on a powered Android relay

```sh
XV_ANDROID_RELAY_DOZE=1 XV_ANDROID_RELAY_BACKGROUND=1 XV_ANDROID_RELAY_SECONDS=30 python3 tool/android_chat_stand.py "$(ipconfig getifaddr en0)" ../veil-p0-mainline -r expanded
```

Use a dedicated phone on a trusted Wi-Fi LAN. This temporarily forces
deep idle for the **whole device**. Other apps can lose network access.
Keep external power and ADB connected. Start with the device active
and no forced idle. Run this separately from freeze and reuse tests.

After 30 seconds of background traffic the device shell requests deep
idle for 25 seconds. An exit trap releases it, with a second cleanup
check on the host. The test checks both DeviceIdleController and
PowerManager before sending one text in each direction and again after
15 seconds. It records the two statuses, waits for active mode with
the same relay PID, then requires receipts and both original IDs in
the reopened histories. The final shutdown uses the QA power callback.
This exercises forced idle with the phone plugged in. It does not
simulate a physical unplug or prove that the CPU slept.

On 2026-12-21 the BV6600Pro hosted the only relay for two Mac clients
over Wi-Fi with Veil `27166364` and hidden-volume `580232b`. Both texts
sent in deep idle still showed `sent` after 15 seconds. After idle ended,
both clients reconnected without a new invitation. All 61 texts had
receipts and both histories contained the same 61 IDs exactly once.
The relay made 171 successful power checks, including 12 while paused.
The longest observed background gap was 5,002 ms. The simulated power
loss stopped the relay and released its port. The test lasted 14 min
35 s including 771 s until the invitation. After cleanup Android reported
`ACTIVE` with forced idle off and the QA package was absent.

#### Public Nostr relay with two disposable profiles on macOS

Use the native Veil and hidden-volume libraries above. Set `RELAY_WSS`
to one approved `wss://hostname`. This sends real encrypted test events.
The relay sees the source IP, timing and sizes and may retain events.
The test skips by default. It generates two new identities, pairs over
loopback and reopens the two stores without Veil peers. It checks private
delivery and acknowledgement, group membership, two matching post IDs and
empty outboxes. Both clients use the same host network.

```sh
TMPDIR=/private/tmp/ XV_PUBLIC_NOSTR_TEST_WSS="${RELAY_WSS:?}" \
  flutter test --no-pub -r expanded test/public_nostr_native_test.dart
```

On 2026-12-22 the test passed with `wss://relay.primal.net` on macOS
arm64 and Veil 0.12.14 in 3 min 38 s including identity generation.
This confirms delivery during that run only. Mobile connectivity and
direct endpoint exchange were outside this test.

The same two-profile test with fresh identities on `wss://nos.lol` passed
on 2026-12-22 in 3 min 18 s, including the group reply and empty queues.

#### Android on mobile data and Mac via a public Nostr relay

For several cellular runs with one installation add `XV_ANDROID_SESSION=1`.
After each run the stand stops the QA app, verifies process exit and clears
only its disposable package. Enter `again` or another approved WSS URL
to run with fresh identities. Enter `done` to uninstall. EOF or ten minutes
of inactivity also ends the session. A failed trial still causes a nonzero
exit even if a later trial succeeds. Changes to the APK require a new install.

For phones with a short installation prompt, set `XV_ANDROID_WAIT_INSTALL=1`
in the command below. After verifying the APK the runner waits up to ten
minutes. Unlock the phone, type `install` and press Enter in the terminal,
then confirm on the phone. Any other input or timeout cancels the run before
the APK is sent.

Use a test phone with USB debugging, mobile data on and Wi-Fi off.
Set `RELAY_WSS` to an approved `wss://hostname`. The relay can observe
IP addresses, message sizes and timing and can retain encrypted events.
This opt-in test creates two disposable identities. ADB prepares the
contact certificates on a loopback connection and reads test status.
Before delivery the stand removes port forwarding and restarts both
profiles without Veil peers. The phone uses normal TLS validation.
The runner checks for a mobile route on rmnet and disabled Wi-Fi.
This covers the Nostr path only. It does not establish inbound reachability.

```sh
XV_ANDROID_NOSTR_GROUPS=1 python3 tool/android_chat_stand.py "$RELAY_WSS" third_party/veil -r expanded
```

On 2026-12-22 three Poco to Mac delivery runs with Veil 0.12.14 and
`wss://relay.primal.net` timed out after 120 s. Both contact certificates
survived restart. There were no Veil peers or ADB forwarding and Wi-Fi was
off. In the final run the phone reported successful reads but publication
timeouts at 40, 70 and 100 s. The Mac never received the queued message.
The group phase was not reached. The cause of the timeout remains unknown.

On the same day two LTE trials with `wss://nos.lol` used one Poco install
and separate disposable profiles. The second trial started with `again`
without another MIUI prompt. Both trials exchanged the queued private
message, reply and receipts after restart with ADB forwarding removed.
In both trials the Poco received only part of the group snapshot within
240 seconds. The second trial logged chunk 1 twice. The stand removed
the QA package on exit.

A separate local WSS test simulates two polls that stall after the same
verified event before EOSE. On the second stall the client probes history
once, including the oldest verified second, without moving the normal
cursor. The test checks delivery of an earlier message and no duplicates
after replay. This change was not in the APK used for the two LTE trials.

With the updated APK (`7e6f57c61`), the same Poco and Mac completed one
LTE trial via `wss://nos.lol` in 5 min 15 s on 2026-12-22. Both private
receipts arrived and each reopened store contained two unique message IDs.
The phone received all five snapshot chunks, some repeatedly. Both group
histories matched and both queues emptied. The stand removed its QA package
and left no ADB forwarding. The local WSS suite passed in 3 min 35 s.
This single LTE pass does not establish reliability across carriers or
prove which relay requests stalled.

#### Android and Mac via Nostr only

Use the Android prerequisites above plus Docker and OpenSSL. Run from
the repository root on a trusted LAN.

```sh
XV_ANDROID_NOSTR=1 python3 tool/android_chat_stand.py "$(ipconfig getifaddr en0)" ../veil-p0-mainline -r expanded
```

Add `XV_ANDROID_NOSTR_GROUPS=1` to this command for a group exchange.
Both profiles must retain their per-contact group permission across restart.
After receiving the private reply, the phone starts a group service. The Mac
creates a group, adds the phone and posts a message. The phone replies and
both clients check that the group histories have the same two references
and both outboxes are empty. The phone reports references over ADB only
after processing the group messages. The test uses normal Nostr polling.
On 2026-12-21 the BV6600Pro and Mac passed over Wi-Fi in 2 min 37 s
with a local Nostr relay. Both group histories matched and both queues drained.

The stand starts one disposable nostr-rs-relay on loopback. The phone
connects via WSS over Wi-Fi and the Mac uses a second WSS listener on
127.0.0.1. Both listeners forward to that same relay and accept only the
phone and loopback addresses. The test clients connect directly and pin
the temporary certificate to their respective host and port. The stand
passes the test contact code and setup parameters over ADB. Only the initial exchange of peer certificates uses direct
Veil connectivity. The test removes that path before queuing the text.
The TLS endpoint rejects the initial deposit. Android is force-stopped
with its encrypted store open and the Mac node restarts. Both clients
must restore their contact data offline and exchange a message, reply
and both receipts over WSS using normal Nostr polling. Both reopened
histories must contain the same two IDs exactly once. No public mailbox
or Veil relay participates.

On 2026-12-20 the BV6600Pro and Mac passed this test in 1 min 39 s
with xVeil e56335240 plus the stand changes, Veil 8ab94038 and
hidden-volume 580232b. The first attempt with both clients using the
Wi-Fi IP timed out on the Mac. The successful run used the separate
loopback listener for the Mac. This covers cached certificates, Wi-Fi
and foreground operation. Certificate rotation and cellular service
were outside that run.

To test a change of mailbox key for the same Mac identity, run

```sh
XV_ANDROID_RENEW=1 XV_ANDROID_NOSTR=1 python3 tool/android_chat_stand.py "$(ipconfig getifaddr en0)" ../veil-p0-mainline -r expanded
```

The first disposable Mac node uses a nine-day rotation interval. Android
stores the contact certificate and the route in its encrypted profile.
The stand closes the direct path and stops both processes. The next Mac
node uses the default eight-day interval. This selects a different key
epoch without changing the system clock. Check the two epoch numbers in
the Mac log. Android must update the saved certificate over a new direct
session without changing the contact code. The stand then closes that
path and runs the interrupted Nostr-only exchange above. This exercises
a change across restarts. It does not measure a natural rotation interval
or continuous operation through a scheduled rotation.

The BV6600Pro and Mac run on 2026-12-20 took 1 min 52 s with Veil
8ab94038 and hidden-volume 580232b. Mac logs showed epochs 2311 and
2600. Android retained the contact code and replaced the certificate.
After the interrupted send and another restart, both messages and
receipts arrived through Nostr. Each reopened history contained exactly
the original two IDs. The phone did not need a new invitation for Nostr.

To keep Android running during the Mac key change, run

```sh
XV_ANDROID_RENEW=live XV_ANDROID_NOSTR=1 python3 tool/android_chat_stand.py "$(ipconfig getifaddr en0)" ../veil-p0-mainline -r expanded
```

The stand checks the Android process ID before and after the reconnect.
It passes only a new direct invitation. Android must replace the stored
certificate with the contact code unchanged. The interrupted send and
Nostr-only restart follow this check. On the original build the second
direct session opened, but the certificate stayed unchanged for 120 s.

On 2026-12-20 the BV6600Pro and Mac passed over Wi-Fi in 2 min 3 s
with xVeil 9d9079bb7, Veil 8ab94038 and hidden-volume 580232b. Android
kept the same process and contact code across epochs 2311 and 2600.
Both messages and receipts arrived through Nostr after restart. Each
reopened history held just the two original message IDs. With the retry
changes in 2375b783f the same test passed in 2 min 4 s. This exercises
a new connection. The separate macOS test in
`nostr_rotation_native_test.dart` covers rotation on one connection.

#### Manual volunteer setup

One-time identities are the default. For faster later starts, enable
**Reusable relay identity** and confirm **Create and use**. Connect
external power for initial generation. The app saves a separate relay
key and the selected mode in the encrypted profile under the local
transport device ID. It does not use a chat key or publish the address.
Each run still requires explicit permission and ends within 15 minutes.
Other peers can correlate sessions and IPs by the stable relay ID.

Turn the switch off for one-time identities. The saved key remains
available when you switch back. To rotate it, stop the relay, enable the
saved mode and confirm **Replace relay identity**. The previous key stays
active in storage until the new key and mode commit together. Send fresh
invitations after rotation. Replacing the active key does not erase older
backups or prevent others from retaining earlier addresses.

Run the native test with `--plain-name 'separate relay identity'` and
`XVEIL_VOLUNTEER_FRESH=1` for two real key generations. Use three ports,
reopen the encrypted profile before each start, disable and re-enable
reuse and check that another device ID and another profile see no key.
The first two IDs must match and the third must differ. All three queued
texts must arrive once with receipts. In one macOS loopback run the starts
took 361, 338 and 346 ms including key loading and excluding generation
and connecting peers. The three-run test took 97 seconds overall.

With external power connected, try **Prepare in advance** in **Temporary
relay** while a regular relay is available. Verify that no listener,
invitation or relay directory appears. Starting still requires a separate
action. A regular relay blocks startup and preserves the preparation.
The first permitted launch consumes it. Discard, profile closure or one
hour releases the in-memory reference. Dart strings cannot be reliably
wiped. Cancellation drops late results but native computation can finish.

In native builds with both volunteer symbols, open the peer details in
privacy settings under a non-anonymous profile. Expand **Temporary relay**,
choose an address both peers can reach and start on external power.
Optionally enable **Link relays when service returns** before starting.
This is off by default and applies to one run. One returning pinned relay
can learn the volunteer's IP and relay ID. Without that link, messages
may wait until the volunteer stops if the relays cannot reach each other.
Copy the invitation and send it privately to both peers. Each recipient must
check the address and node ID before connecting. After registration the
app checks for an active session with that ID and the relay capability.
If it cannot confirm the session, the node may still retry until restart.
Confirm delivery and receipts in chat. No public
announcement or automatic start occurs. The installed stable build lacks
these symbols.

To connect two isolated groups, one volunteer owner privately sends
their relay invitation to the other. While the second relay is running,
its owner pastes the invitation, verifies the IP and ID and selects
**Link two temporary relays**. This registers one destination for retries
until the relay stops. The other relay sees the volunteer's IP and temporary
ID. Check delivery across groups. Registration alone does not confirm
connectivity. This action is independent of the regular relay handover.

Run `flutter test --no-pub test/volunteer_session_test.dart` for the
controller and invitation UI. Simulated power loss, profile retirement,
manual cancellation and expiry revoke the lease. A pinned relay must stay
connected for 30 seconds before automatic shutdown. A new lease lasts at
most 15 minutes. Cancelling during preparation prevents activation but
computation already in progress may finish. These unit tests simulate power
and regular peers. Device power behavior still requires physical tests.

### Временное добровольное реле

Нужны совместимые привязки Veil с функцией `veil_node_start_volunteer`,
указанные выше нативные библиотеки и `TMPDIR=/private/tmp/` на macOS.
Запустите `flutter test --no-pub test/volunteer_relay_native_test.dart`.
Убедитесь, что выполнились все восемь тестов. По умолчанию стенд использует
публичную тестовую личность на локальном интерфейсе. При
`XVEIL_VOLUNTEER_FRESH=1` для чата создаётся новая личность. Подбор
nonce при штатной сложности использует до двух потоков и в отладочной
сборке может занять несколько минут. Отсчёт срока начинается с запуска узла.

Для раздельного замера подготовки и запуска на macOS выполните

```sh
TMPDIR=/private/tmp/ XVEIL_VOLUNTEER_PREPARE=1 flutter test --no-pub \
  test/volunteer_relay_native_test.dart --plain-name 'single volunteer carries pending chat'
```

В одном локальном прогоне на Mac подготовка заняла 34 781 мс, запуск
нативного реле — 353 мс без задержки интерфейса и подключения клиентов.
Проверьте доставку из очереди, ответ, оба подтверждения и отказ при
повторном использовании личности. На Android время может отличаться.

В сценарии первого контакта оба зашифрованных хранилища пусты.
Отправитель знает только ID получателя. Пока реле есть лишь у отправителя,
запрос должен оставаться в очереди. Остановите реле досрочно, перезапустите
оба узла с чистыми рабочими папками и откройте прежние хранилища.
Регистрация ещё действующего приглашения остановленного реле должна
оставить число активных сессий на нуле. Сверьте исходный кадр запроса
и ID приветствия. Передайте обоим клиентам приглашение другого добровольца
по отдельному каналу. Дождитесь автоматической доставки, примите запрос
и ответьте. Проверьте оба подтверждения и ровно два одинаковых ID в заново
открытых историях. Стенд использует фиксированные личности и локальные
соединения. Интерфейс и поиск без общего канала в этот тест не входят.

Отправитель ставит сообщение в очередь до появления добровольца. Оба
клиента получают только приглашение добровольца. Штатные точки входа,
публичный поиск и Nostr отключены. Отдельный узел пересылает трафик
и обслуживает DHT Veil в памяти. На стенде эта служба понадобилась для
получения данных адресата. Интернет-выход и хранение почты выключены.
Проверяются сообщение, ответ, оба подтверждения, единственный активный
сосед, отсутствие дублей и остановка при отзыве согласия. Отдельный тест
проверяет истечение срока, освобождение порта и удаление временной папки.

С теми же библиотеками выполните
`flutter test --no-pub test/volunteer_capacity_native_test.dart`
и убедитесь, что тест запустился. На локальном интерфейсе восемь клиентов
занимают все места. Девятый ставит сообщение в очередь, пока два участника
обмениваются сообщением и подтверждением. Когда один клиент уходит, девятый
автоматически подключается и отправляет сообщение из очереди. Тест ждёт
подтверждения и только затем запускает повторную синхронизацию, чтобы
проверить отсутствие дублей. Единственным активным соседом обоих клиентов
должно быть реле.
При установке соединения действует лимит в восемь сессий. Для оценки
нагрузки используется шкала до 16, чтобы семь или восемь открытых сессий
сами по себе не блокировали пересылку. При заполненной очереди отправки
защита от перегрузки сохраняется. Затем тест имитирует отключение
внешнего питания, ждёт остановки реле, проверяет удаление рабочего
каталога и повторно занимает тот же порт.

На системах с управляющим Unix-сокетом задайте перед командой
`XV_VOLUNTEER_LOAD_SECONDS=60` для непрерывного обмена в обе стороны
при восьми занятых местах (30–480 секунд, по умолчанию выключено).
Тест проверяет, что в обоих хранилищах каждое сообщение есть ровно
один раз и все исходящие получили подтверждения. Счётчики диспетчера
должны укладываться в 128 000 байт/с с запасом 256 000 байт на всплески
в каждом направлении. Старые поля `*_kbps` принимают КиБ/с, поэтому
125 соответствует 1024 кбит/с. Часть служебного трафика в счётчики
не входит. Это проверка доставки при умеренной постоянной нагрузке.
Расход батареи и доступность за CGNAT требуют отдельных проверок.

Для отдельной проверки насыщения канала уберите `XV_VOLUNTEER_LOAD_SECONDS`
и задайте `XV_VOLUNTEER_SATURATE=1` для той же команды. Два клиента
отправляют до 120 пар сообщений и останавливают отправку, как только
счётчики показывают потери. Тест требует, чтобы реле отбросило часть
трафика и в истории остались исходящие сообщения без подтверждений.
Если стенд слишком медленный для насыщения канала, тест завершится ошибкой.
В режиме `XV_VOLUNTEER_SATURATE=restart` тест в этот момент останавливает
обоих клиентов и заново запускает нативные узлы с прежними тестовыми
личностями. После открытия зашифрованных хранилищ до подключения к реле
хотя бы одно сообщение должно ждать подтверждения. В обоих режимах
тест ждёт автоматической доставки, проверяет подтверждения и сверяет
ID и тексты в обоих хранилищах после повторного открытия.

На локальном интерфейсе macOS с Veil `8ab94038` за 60,155 с доставлены
222 сообщения с подтверждениями без дублей. Диспетчер пропустил
2 227 207 байт на вход и 2 285 054 на выход без отбрасывания. После
имитации потери питания реле освободило порт и удалило рабочий каталог.
На xVeil `5268b054d` с той же сборкой Veil за 480,208 с при восьми
активных сессиях доставлены 1 758 сообщений с подтверждениями.
В обеих историях по одной копии каждого сообщения. Диспетчер пропустил
18 472 647 байт на вход и 19 025 463 на выход без отбрасывания. Это
умеренная постоянная нагрузка на локальном интерфейсе. Достижение
лимита проверяется отдельно короткими сериями.

В отдельном прогоне при насыщении канала шесть исходящих сообщений
ждали подтверждения. После перезапуска обоих клиентов без сети в очереди
остались пять из этих ID. Для каждого сообщения со статусом «доставлено»
у получателя уже была соответствующая копия. За 9,027 с от начала
отправки подтверждены все 64 сообщения, дублей в обеих историях нет.
Тест штатно перезапускает обе службы сообщений и встроенные клиентские
узлы. Реле продолжает работать. Аварийное завершение процессов и
физическое отключение питания в этом прогоне не проверялись.

Для проверки с образом Yggdrasil из раздела выше выполните
`python3 tool/yggdrasil_stand.py --volunteer`. Соединение отправителя
с реле проходит через два изолированных интерфейса ygg0. Получатель
подключён к тому же реле локально. Стенд работает на одном компьютере
и сам передаёт приглашение. Отдельно нужно проверить внешнюю доступность,
CGNAT, поиск, расход батареи, ограничения под нагрузкой и восстановление
связи на разных устройствах.

Четвёртый тест запускает два клиента и штатное реле, отключает реле
и ставит ответ в очередь при отсутствии активных узлов. После доставки
через добровольца штатное реле запускается заново с прежней личностью
и портом. С отдельного разрешения доброволец подключается к этому реле.
Сообщение и подтверждение должны пройти до остановки добровольца.
Затем у клиентов должно остаться только штатное реле. В обеих заново
открытых историях проверяются пять одинаковых ID без дублей. Питание
имитируется, отсчёт 30 секунд идёт в реальном времени. В режиме Yggdrasil
через ygg0 проходит связь первого клиента с добровольцем. Соединения
со штатным реле идут через локальный интерфейс.

Для проверки поэтапного возврата реле используйте одну из команд.
Второй вариант требует локальный образ Yggdrasil из инструкции выше.

```sh
XV_VOLUNTEER_SPLIT=1 flutter test --no-pub test/volunteer_relay_native_test.dart --plain-name 'live pinned relay'
XV_VOLUNTEER_SPLIT=1 python3 tool/yggdrasil_stand.py --volunteer --plain-name 'live pinned relay' -r expanded
```

Клиенты регистрируют штатное реле только при запуске. Когда оно возвращается,
путь второго клиента к нему остаётся закрытым. После соединения реле друг
с другом стенд разрывает связь первого клиента с добровольцем. У первого
остаётся только штатное реле, у второго только доброволец. Состав подключений
проверяется до и после обмена сообщением, ответом и подтверждениями через
связь между реле. В Docker второй клиент подключён к добровольцу через ygg0.
Затем стенд открывает путь к штатному реле и ждёт автоматического подключения
второго клиента до остановки добровольца. В обеих историях после открытия
проверяются семь уникальных ID, тексты, направления и подтверждения исходящих.
В этом сценарии связь восстанавливается за 30 секунд. При более долгом
разделении доброволец может остановиться раньше, поскольку учитывает
доступность сети только со своей стороны.

Для проверки группы и канала при долгом разделении запустите
`XV_VOLUNTEER_GROUPS=1 XV_VOLUNTEER_SPLIT=late python3 tool/yggdrasil_stand.py --volunteer --plain-name 'live pinned relay' -r expanded`.
Первый клиент пишет в группу, второй — в канал приватного сообщества.
Во время сбоя оба ставят сообщения в очередь и получают их через временное
реле. Обмен повторяется, когда у клиентов разные реле. После остановки
временного реле в очередь попадает ещё одна пара сообщений. Доставка через
штатное реле проверяется до ручной сверки. После сверки клиенты пишут снова.
При повторном открытии профилей проверяются авторы, номера сообщений,
тексты и пустые очереди групп. Через ygg0 проходит только соединение
второго клиента с временным реле.

При `XV_VOLUNTEER_SPLIT=late` второй клиент теряет последнего активного
пира после остановки добровольца. Он ставит в очередь ещё одно сообщение.
Затем стенд восстанавливает путь. Подтверждение исходного ID должно прийти
до явной сверки. В обеих историях проверяются восемь ID. 21.12.2026
с Veil `124a1cb5` короткий сценарий занял 49 с на локальном TCP и 54 с
через Yggdrasil, длинный — 52 и 58 с соответственно. Это длительность
всего теста на одном Mac. Стенд управляет двумя TCP-соединениями
и передаёт приглашения.

Пятый тест запускает две изолированные группы. В каждой по клиенту
и добровольцу. Каждый клиент ставит сообщение в очередь. Стенд заново
открывает оба зашифрованных хранилища, связывает реле и ждёт доставки
и подтверждений в обе стороны. Затем он разрывает TCP-соединение минимум
на пять секунд, ставит ещё одно сообщение в очередь и разрешает повторное
подключение. Четвёртое сообщение проверяет восстановленную связь.
В обеих заново открытых историях должны быть одни и те же четыре ID
без дублей. В контрольных точках каждый клиент видит только своё реле.
В режиме Yggdrasil связь между реле проходит через ygg0. Стенд передаёт
доверенное приглашение прямо реле. Принятие приглашения проверяется
отдельно в тестах контроллера и интерфейса.

#### Общий IPv4 и заблокированный UDP

Используйте те же нативные библиотеки и пакеты Flutter. Нужен Docker
с поддержкой внутренних сетей, NET_ADMIN и iptables с отслеживанием
соединений. Запускайте сценарии последовательно. Оба используют
изолированную подсеть 100.100.96.0/24.

```sh
docker build -t xveil-nat-stand:local tool/nat
python3 tool/nat_stand.py -r expanded
python3 tool/nat_stand.py --partition -r expanded
```

У каждой из двух абонентских сетей свой маршрутизатор Linux. Третий
маршрутизатор подменяет оба адреса одним IP. Адаптер реле принимает
соединения только с этого IP. Перед проверкой чата стенд отправляет UDP
из каждой сети и пытается открыть TCP со стороны реле к каждому абонентскому
маршрутизатору. Должны сработать все четыре правила DROP. Затем для каждого
абонента проверяется передача минимум 1 КиБ по TCP в каждом направлении
через оба уровня NAT.

В первом прогоне через доступное реле проходят сообщение из очереди, ответ
и оба подтверждения. С флагом `--partition` первый клиент и его доброволец
находятся в одной локальной сети. Этот доброволец и второй клиент независимо
подключаются к доступному реле. Стенд разрывает связь между реле и проверяет
автоматическое восстановление, четыре подтверждения и обе истории, как описано
выше. Счётчики NAT учитывают повторные подключения при остановке.

Это модель CGNAT на одном компьютере. Нативные узлы работают на хосте.
Через Docker проходят только указанные TCP-соединения с переходниками
через стандартный ввод и вывод. Для UDP используются отдельные проверочные
пакеты. Сеть реального оператора, блокировка UDP на всём устройстве и поиск
без приглашения требуют отдельных испытаний. Реле за NAT для объединения
групп по-прежнему нужен доступный узел.

#### Входящее подключение с Android по Wi-Fi

В доверенной локальной сети подключите физический телефон Android по USB
и разрешите ADB. При необходимости выберите устройство через ANDROID_SERIAL.
Укажите частный IPv4-адрес Mac в той же подсети Wi-Fi. Замените en0, если
нужен другой интерфейс. Понадобятся netcat на Android, lsof на macOS и
указанные выше нативные библиотеки.

```sh
python3 tool/android_lan_stand.py "$(ipconfig getifaddr en0)" -r expanded
```

Стенд создаёт новую личность и открывает на выбранном интерфейсе временное
реле максимум на 90 секунд после запуска узла. Пока оно работает, к нему
могут обратиться другие устройства локальной сети. Зашифрованный поток
первого клиента идёт по USB к netcat на Android. Телефон подключается к Mac
по Wi-Fi. Стенд сверяет адрес установленного соединения с Wi-Fi-адресом
телефона. Второй клиент подключается локально. Проверяются сообщение из
очереди, ответ, оба подтверждения и закрытие порта. Оба клиента xVeil
работают на Mac. Приложение на Android, режим питания телефона и NAT
мобильного оператора требуют отдельной проверки.
На BV6600Pro и Mac прогон занял 3 мин 18 с, включая около трёх минут
на создание личности в отладочной сборке. Сообщение из очереди и ответ
получили подтверждения, порт освободился.

#### Отправитель на Android и получатель на Mac

Подключите телефон ARM64 по USB, разрешите ADB и подключите оба устройства
к доверенной сети Wi-Fi. При необходимости выберите телефон через
ANDROID_SERIAL. Нужны проверенные библиотеки macOS и зависимости Flutter
из раздела выше. Задайте ANDROID_HOME и ANDROID_NDK_HOME. Стенд использует
SDK build-tools 36.0.0, cargo-ndk, цель Rust aarch64-linux-android, локальный
кеш pub, Gradle Wrapper и загрузку закреплённой версии медиадвижка.
Подключите внешний диск к /Volumes/cfb. При необходимости замените en0.

```sh
export TMPDIR=/private/tmp/
python3 tool/android_chat_stand.py "$(ipconfig getifaddr en0)" ../veil-p0-mainline -r expanded
XV_ANDROID_INTERRUPT=1 python3 tool/android_chat_stand.py "$(ipconfig getifaddr en0)" ../veil-p0-mainline -r expanded
```

Скрипт копирует исходники из коммитов во временную папку, собирает обе
библиотеки ARM64 в разных каталогах на внешнем диске и сверяет файлы
после удаления отладочных символов с содержимым APK. Для отладочного
пакета создаётся уникальный ID. Скрипт останавливает и удаляет только
этот пакет. Используются открытые тестовые личности. Новое реле Mac
доступно в локальной сети максимум 210 секунд. Пока Mac создаёт личность
реле, оставьте телефон подключённым.

На телефоне работают встроенный узел, зашифрованное хранилище и служба
сообщений xVeil. Первый запуск ставит сообщение в очередь без подключения
к другим узлам. В обычном режиме перед остановкой процесса хранилище
закрывается и открывается заново. При XV_ANDROID_INTERRUPT=1 процесс
останавливается с открытым хранилищем. По ADB передаются ID собеседника,
приглашение, ID сообщений и сигналы для синхронизации теста. Чат идёт
по Wi-Fi через временное реле. Оба клиента должны видеть только это реле,
получить подтверждения и после повторного открытия увидеть два одинаковых
ID без дублей. Телефон проверяет внешнее питание, наличие системного
признака проверки интернета и переход от отсутствия реле к подключению.
Mac проверяет, что одного собственного соединения для передачи приглашения
недостаточно, а после подключения Android проверка проходит. Адрес при
этом не публикуется.

20.12.2026 прогон с прерыванием на BV6600Pro с xVeil 01f4137fc, Veil
6070aacc и hidden-volume 580232b прошёл за 3 мин 22 с с учётом создания
личности реле. Перед перезапуском Android подтвердил доступ в интернет
при отсутствии подключённых реле Veil. После получения приглашения телефон
обнаружил реле, а Mac увидел входящее соединение с другим узлом. Проверка
состояния выполнялась в тестовом приложении по Wi-Fi. Меню чата и учёт
подтверждённых устройств проверяются отдельно в тестах Flutter.

На BV6600Pro в обоих режимах перезапуска дошли исходное сообщение и ответ
с обоими подтверждениями. В обеих историях совпали ID двух сообщений, дублей не было.
Один прогон с прерыванием занял 5 мин 31 с. От запуска клиента Mac до старта
реле прошло 4 мин 54 с, включая первый запуск на телефоне и создание новой
личности в отладочной сборке. Время доставки отдельно не измерялось.
Штатный интерфейс регистрации, смена режима питания и мобильная сеть
требуют отдельного испытания.

##### Android остаётся на добровольном реле при восстановлении сети

```sh
XV_ANDROID_HANDOVER=1 XV_ANDROID_INTERRUPT=1 python3 tool/android_chat_stand.py "$(ipconfig getifaddr en0)" ../veil-p0-mainline -r expanded
```

Используйте тот же стенд Wi-Fi без Nostr и без запуска реле на телефоне.
Mac запускает штатное тестовое реле на локальном интерфейсе и добровольное
реле с новой личностью в локальной сети. TCP-переходник к штатному реле
слушает выбранный адрес Mac и принимает подключения только с адреса телефона
в Wi-Fi. Сначала он отклоняет соединения. При открытии очереди телефон
один раз регистрирует оба приглашения.

1. Проверьте доставку исходного сообщения и ответа через добровольца.
   Mac подключается к штатному реле. Доброволец с отдельного разрешения
   устанавливает связь с этим реле.
2. Стенд отключает клиент Mac от добровольца. У Mac остаётся только штатное
   реле, у телефона только доброволец. Через связку реле должны пройти
   второе сообщение, ответ и подтверждения.
3. После 30 секунд устойчивой связи со штатным реле доброволец останавливается.
   Телефон теряет всех пиров и ставит ещё один текст в очередь. Стенд открывает
   путь к штатному реле. Тот же процесс Android должен подключиться без нового
   приглашения и получить подтверждение исходного ID. После открытия обеих
   зашифрованных историй проверяются все пять уникальных ID.

Стенд имитирует сигнал питания Mac и управляет отдельными TCP-соединениями.
Сетевые настройки телефона сохраняются. ADB передаёт приглашения и согласует
этапы проверки. Сотовая связь и публичный поиск не используются.

21.12.2026 прогон с прерыванием на BV6600Pro с Veil `124a1cb5`
и hidden-volume `580232b` прошёл за 172 с с учётом первого запуска,
генерации ключа реле и восстановления. После принудительной остановки
телефон зарегистрировал оба приглашения. Проверка сокетов на Mac
подтвердила соединение по Wi-Fi во время обмена между реле. При остановке
добровольца и переподключении PID Android сохранился. В обеих историях
совпали пять ID без дублей. Тестовый пакет остановлен и удалён.
Отдельный прогон с одним добровольцем и штатным закрытием хранилища
на телефоне прошёл за 142 с. Проверены исходное сообщение и ответ.

#### Android как единственное добровольное реле

Используйте описанный выше стенд Android в доверенной локальной сети
Wi-Fi. Оставьте телефон на внешнем питании, а тестовое приложение на
переднем плане. Не задавайте `XV_ANDROID_NOSTR`. Длительность нагрузки
задаётся целым числом секунд от 30 до 480.

```sh
XV_ANDROID_RELAY_SECONDS=300 python3 tool/android_chat_stand.py "$(ipconfig getifaddr en0)" ../veil-p0-mainline -r expanded
```

В отладочный APK входит оптимизированная библиотека Veil с
`allow-empty-seeds`. На телефоне VolunteerSession проверяет питание через
Android и создаёт отдельную временную личность. Реле слушает адрес Wi-Fi
не дольше выбранного времени плюс 210 секунд. В это время к порту могут
подключиться другие устройства локальной сети. ADB передаёт приглашение
и управляет тестом. Адрес реле не публикуется.

Два встроенных клиента на Mac используют отдельные зашифрованные
хранилища. Первый ставит сообщение в очередь до получения адреса.
У обоих единственным активным соседом должен быть телефон с проверенным
ID и ролью реле. После первого подтверждения каждый отправляет примерно
по одному тексту размером 1 КБ в секунду. Получив все подтверждения, стенд
запрашивает штатную остановку. Телефон проверяет удаление каталога реле
и повторную привязку порта. На Mac проверяются закрытие обеих сессий
и совпадение ID, текстов, направлений и статусов доставки при повторном
открытии историй. Физическое отключение зарядки, сотовая сеть и приостановка
приложения в фоне требуют отдельных проверок.

21.12.2026 прогон на BV6600Pro с Veil 8ab94038 и hidden-volume 580232b
занял 13 мин 44 с без сборки и установки. Mac получил приглашение через
507 с с учётом подготовки временной личности на телефоне. За пять минут
нагрузки с учётом первого сообщения из очереди доставлено 579 сообщений
с подтверждениями. В каждой заново открытой истории все 579 ID встретились
ровно один раз. Дополнительно через lsof на Mac подтверждены два соединения
TCP с одним портом телефона. Android выполнил 161 успешную проверку питания
и освободил порт. Одного реле хватило для личного чата. Для анонимного
маршрута через несколько узлов нужны дополнительные реле. Время подготовки
измерено один раз и зависит от генерации личности.

##### Повторный запуск реле Android с сохранённой личностью

```sh
XV_ANDROID_RELAY_REUSE=1 XV_ANDROID_RELAY_SECONDS=30 python3 tool/android_chat_stand.py "$(ipconfig getifaddr en0)" ../veil-p0-mainline -r expanded
```

Оставьте телефон на питании, а приложение на переднем плане. Тестовое
приложение один раз создаёт личность реле и сохраняет её в отдельном
зашифрованном томе. У него нет профиля переписки, поэтому для выбора
раздела хранилища задан тестовый ID. Реле получает новый ключ при первой
генерации. Сохранение и запуск реле выполняются отдельно.

После первого подтверждения реле останавливается, клиент ставит следующее
сообщение в очередь без связи. Стенд завершает процесс Android, проверяет
его остановку и запускает приложение с тем же томом. Реле должно сохранить
ID и сменить порт. Оба клиента получают новое приглашение через ADB.
Стенд проверяет доставку и подтверждение исходного ID сообщения из очереди,
затем обмен в обе стороны и истории. Время запуска реле исключает генерацию
ключа. Время перезапуска включает управление процессом и опрос состояния.

21.12.2026 на BV6600Pro в отладочной сборке с Veil `8ab94038` и
hidden-volume `580232b` первое приглашение появилось через 2 267 с.
Тот же ID на другом порту появился через 19,336 с с учётом перезапуска
процесса и опроса. Запуск самого реле занял 999 и 1 010 мс соответственно.
После открытия обеих историй совпали все 60 уникальных сообщений
с подтверждениями, включая сообщение из очереди за время отключения.
Оба порта освобождены. Это один прогон по Wi-Fi с двумя клиентами на Mac.

##### Фоновая работа реле и имитация отключения питания

При тех же условиях оставьте тестовое приложение открытым, пока стенд
сам не перейдёт на домашний экран Android. Оставьте USB подключённым.

```sh
XV_ANDROID_RELAY_BACKGROUND=1 XV_ANDROID_RELAY_SECONDS=180 python3 tool/android_chat_stand.py "$(ipconfig getifaddr en0)" ../veil-p0-mainline -r expanded
```

После первого подтверждения стенд проверяет, что на переднем плане
находится тестовое приложение, и открывает домашний экран. Нагрузка
начинается только после перехода Flutter в состояние `paused`. Если
вернуться в приложение во время обмена, проверка завершится ошибкой.
Телефон должен продолжать проверять внешнее питание в фоне. Получив все
подтверждения, стенд имитирует потерю питания в функции проверки тестовой
сессии. За 25 секунд с учётом остановки нативного узла сессия должна
перейти в состояние `VolunteerPhase.power`. Проверяются освобождение порта,
удаление каталога, отключение клиентов и повторно открытые истории.
Системные настройки батареи не меняются. Тест охватывает свёрнутую
активность при работающем процессе. Заморозку процесса Android, режим
Doze и физическое отключение кабеля нужно проверять отдельно.

21.12.2026 первый прогон на BV6600Pro остановился по таймеру во время
подготовки через 15 минут. Теперь стенд ждёт подготовки до 45 минут
независимо от срока работы реле. С Veil 8ab94038 и hidden-volume 580232b
во втором прогоне приглашение пришло через 1020 секунд. За три минуты
в фоне подтверждены 348 сообщений. Вместе с первым сообщением из очереди
до сворачивания в обеих заново открытых историях совпали 349 ID без дублей.
Android выполнил 37 успешных проверок питания в фоне и 241 за весь прогон.
При имитации потери питания реле остановилось и освободило порт. Весь
тест занял 20 мин 22 с без сборки и установки.

##### Приостановка всего процесса тестового реле

```sh
XV_ANDROID_RELAY_FREEZE=1 XV_ANDROID_RELAY_BACKGROUND=1 XV_ANDROID_RELAY_SECONDS=30 python3 tool/android_chat_stand.py "$(ipconfig getifaddr en0)" ../veil-p0-mainline -r expanded
```

Получив все подтверждения в фоне, стенд через `run-as` одноразового
тестового пакета посылает его процессу `SIGSTOP`. В начале и конце паузы
в 18 секунд проверяется остановка процесса с тем же PID. В блоке очистки
стенд повторно сверяет PID и посылает `SIGCONT`. Внешнее питание остаётся
подключённым. Если последней проверке питания уже 15 секунд, после
возобновления процесса реле должно остановиться независимо от порядка
срабатывания таймеров. Проверяются длительность паузы, текущее питание,
отключение обоих клиентов, освобождение порта, очистка каталога и совпадение
историй. Режим Doze и физическое отключение кабеля проверяются отдельно.

21.12.2026 на BV6600Pro с контроллером из 575607716, Veil 8ab94038
и hidden-volume 580232b подтверждены 59 сообщений по Wi-Fi. Из 350
успешных проверок питания шесть прошли в фоне. После остановки процесса
на 18 секунд интервал с последней проверки достиг 23 207 мс. Сессия
остановилась из-за устаревшей проверки питания, порт освободился.
Приглашение получено через 1 692 секунды с учётом подготовки одноразовой
личности. Прогон занял 29 мин 45 с без сборки и установки. Многоразовая
личность добавлена позже и в этом прогоне не использовалась.

##### Глубокий Doze на реле Android с внешним питанием

```sh
XV_ANDROID_RELAY_DOZE=1 XV_ANDROID_RELAY_BACKGROUND=1 XV_ANDROID_RELAY_SECONDS=30 python3 tool/android_chat_stand.py "$(ipconfig getifaddr en0)" ../veil-p0-mainline -r expanded
```

Используйте выделенный телефон в доверенной сети Wi-Fi. Тест временно
включает глубокий Doze **для всего устройства**. Другие приложения могут
потерять связь. Оставьте питание и ADB подключёнными. В начале телефон
должен быть активен, принудительный Doze выключен. Проверки остановки
процесса и повторного использования ключа запускайте отдельно.

После 30 секунд фоновой нагрузки оболочка телефона включает глубокий
Doze на 25 секунд. При выходе она отменяет принудительный режим.
Mac дополнительно проверяет отмену. Стенд сверяет DeviceIdleController
и PowerManager перед отправкой сообщения в каждую сторону и через
15 секунд. Он записывает оба статуса и ждёт активного режима с тем же
PID реле. Затем проверяет подтверждения и исходные ID в обеих заново
открытых историях. В конце тестовая функция сообщает об отключении
питания. Физическое отключение кабеля и сон процессора здесь не проверяются.

21.12.2026 на BV6600Pro работало единственное реле для двух клиентов
на Mac по Wi-Fi. Veil `27166364`, hidden-volume `580232b`. Через 15 секунд
оба текста, отправленных в глубоком Doze, оставались в статусе `sent`.
После выхода из Doze оба клиента подключились без нового приглашения.
Подтверждены все 61 сообщение. В обеих историях совпал 61 ID без повторов.
Из 171 успешной проверки питания 12 прошли в фоне. Наибольший наблюдаемый
интервал в фоне составил 5 002 мс. Имитация потери питания остановила реле,
порт освободился. Прогон занял 14 мин 35 с, включая 771 с до получения
приглашения. После очистки Android показал `ACTIVE`, принудительный режим
отключён, тестовый пакет удалён.

#### Публичное реле Nostr и два одноразовых профиля на macOS

Подключите указанные выше библиотеки Veil и hidden-volume. Задайте в
`RELAY_WSS` один согласованный адрес `wss://имя-узла`. Стенд отправляет
реальные зашифрованные события. Реле видит IP-адрес, время и размер
сообщений и может хранить события. По умолчанию тест пропускается.
Две новые личности знакомятся через локальное соединение и открывают
хранилища заново без соседей Veil. Проверяются личное сообщение и квитанция,
вступление в группу, совпадение идентификаторов двух записей и пустые
очереди. Оба клиента используют сеть одного компьютера.

```sh
TMPDIR=/private/tmp/ XV_PUBLIC_NOSTR_TEST_WSS="${RELAY_WSS:?}" \
  flutter test --no-pub -r expanded test/public_nostr_native_test.dart
```

22.12.2026 проверка через `wss://relay.primal.net` на macOS arm64 с
Veil 0.12.14 прошла за 3 мин 38 с с учётом создания личностей. Результат
относится к этому прогону. Сотовая сеть и обмен адресами для прямой связи
здесь не проверялись.

22.12.2026 тот же тест двух профилей с новыми личностями через `wss://nos.lol`
прошёл за 3 мин 18 с, включая ответ в группе и проверку пустых очередей.

#### Android через сотовую сеть и Mac через публичное реле Nostr

Для нескольких прогонов с одной установкой добавьте `XV_ANDROID_SESSION=1`.
После каждого прогона стенд останавливает приложение, проверяет завершение
процесса и очищает данные только своего тестового пакета. Введите `again`
или другой согласованный адрес WSS для запуска с новыми личностями.
Команда `done`, закрытие ввода или десять минут бездействия завершают сеанс
и удаляют пакет. Если хотя бы один прогон упал, итоговый код возврата
ненулевой. При изменении APK нужна новая установка.

Если окно установки на телефоне быстро закрывается, добавьте в команду
ниже `XV_ANDROID_WAIT_INSTALL=1`. После проверки APK стенд ждёт до десяти
минут. Разблокируйте телефон, введите `install` в терминале, нажмите Enter
и подтвердите установку на телефоне. При другом вводе или по истечении
времени стенд завершится до отправки APK.

На тестовом телефоне включите отладку по USB и мобильные данные,
отключите Wi-Fi. Укажите в `RELAY_WSS` согласованный адрес `wss://имя-узла`.
Реле видит IP-адреса, размер и время отправки и может хранить зашифрованные
события. Стенд создаёт две одноразовые личности. По USB через ADB идёт
подготовка сертификатов по локальному соединению и чтение состояния теста.
Перед доставкой стенд убирает проброс порта и перезапускает оба профиля
без узлов Veil. Телефон использует обычную проверку TLS. Проверяется
маршрут через rmnet при отключённом Wi-Fi. Этот сценарий проверяет Nostr.
Доступность входящих соединений проверяется отдельно.

```sh
XV_ANDROID_NOSTR_GROUPS=1 python3 tool/android_chat_stand.py "$RELAY_WSS" third_party/veil -r expanded
```

22.12.2026 на Poco и Mac с Veil 0.12.14 через `wss://relay.primal.net`
три проверки доставки завершились без квитанции за 120 секунд. Сертификаты
обоих контактов сохранились. После перезапуска не было ни соседей Veil,
ни перенаправления ADB, Wi-Fi выключен. В последнем прогоне на 40-й, 70-й
и 100-й секундах реле отвечало на чтение, но время ожидания подтверждения
публикации истекло. Mac не получил исходное сообщение. До групповой
переписки стенд не дошёл. Причина тайм-аута не установлена.

В тот же день два прогона через `wss://nos.lol` по LTE прошли с одной
установкой на Poco и разными одноразовыми профилями. Команда `again`
запустила второй прогон без повторного запроса MIUI. После перезапуска
и снятия проброса ADB в обоих случаях дошли личное сообщение из очереди,
ответ и квитанции. В обоих прогонах за 240 секунд Poco получил только
часть снимка группы. Во втором прогоне фрагмент 1 пришёл дважды. При
выходе стенд удалил тестовое приложение.

На локальном стенде WSS два запроса подряд зависают после одного и того
же проверенного события до EOSE. При повторном зависании клиент один раз
запрашивает историю, включая секунду самого раннего проверенного события.
Основной курсор остаётся на месте. Тест проверяет доставку более раннего
сообщения и отсутствие дублей при повторной выдаче. В APK для этих двух
прогонов по LTE этого изменения ещё не было.

22.12.2026 с обновлённым APK (`7e6f57c61`) те же Poco и Mac успешно
завершили один прогон через `wss://nos.lol` по LTE за 5 минут 15 секунд.
Обе квитанции дошли. После повторного открытия в каждом хранилище было
два уникальных идентификатора личных сообщений. Телефон получил все пять
фрагментов снимка группы, некоторые повторно. Истории группы совпали,
обе очереди опустели. Стенд удалил тестовое приложение, пробросов ADB
не осталось. Локальный тест WSS прошёл за 3 минуты 35 секунд. По одному
прогону нельзя судить о стабильности на других операторах или установить,
какие именно запросы к реле зависали.

#### Android и Mac только через Nostr

В дополнение к условиям выше нужны Docker и OpenSSL. Запускайте из корня
репозитория в доверенной локальной сети.

```sh
XV_ANDROID_NOSTR=1 python3 tool/android_chat_stand.py "$(ipconfig getifaddr en0)" ../veil-p0-mainline -r expanded
```

Добавьте к команде `XV_ANDROID_NOSTR_GROUPS=1` для проверки группы.
После перезапуска оба профиля должны сохранить разрешение на групповой
обмен для контакта. Когда телефон получит личный ответ, Mac создаёт группу,
добавляет телефон и отправляет сообщение. Телефон отвечает. Проверяются
совпадение ID двух записей в обеих историях группы и пустые очереди.
Телефон передаёт ID через ADB только после обработки сообщений группы.
Используется штатный опрос Nostr.
21.12.2026 проверка на BV6600Pro и Mac по Wi-Fi с локальным реле Nostr
прошла за 2 мин 37 с. Истории группы совпали, обе очереди опустели.

Стенд запускает одно временное реле nostr-rs-relay. Телефон подключается
через WSS по Wi-Fi, Mac использует второй вход WSS на 127.0.0.1.
Оба входа ведут к одному реле и принимают подключения только с адреса
телефона и локального интерфейса. Каждый тестовый клиент подключается
напрямую с проверкой временного сертификата для своего адреса и порта.
Через ADB передаются код контакта и параметры
стенда. Прямое соединение Veil нужно для подготовки сертификатов.
Стенд закрывает его до постановки сообщения в очередь. Сервер TLS отклоняет
первую публикацию. Стенд принудительно останавливает тестовое приложение
Android с открытым хранилищем и перезапускает узел Mac. Оба клиента должны
восстановить данные контакта без сети Veil и передать сообщение, ответ
и оба подтверждения через WSS при штатном опросе Nostr. После повторного
открытия в обеих историях должны быть два одинаковых ID без дублей.
Публичные почтовые ящики и реле Veil в проверке не участвуют.

20.12.2026 проверка на BV6600Pro и Mac прошла за 1 мин 39 с.
Использовались xVeil e56335240 с изменениями стенда, Veil 8ab94038
и hidden-volume 580232b. При общем адресе Wi-Fi запрос Mac завершился
по тайм-ауту. Успешный прогон использовал отдельный вход для Mac на
локальном интерфейсе. Проверены сохранённые сертификаты и работа
по Wi-Fi при открытом приложении. Смена сертификатов и сотовая сеть
в этот прогон не входили.

Чтобы проверить смену ключа почтового ящика при прежнем ID Mac, выполните

```sh
XV_ANDROID_RENEW=1 XV_ANDROID_NOSTR=1 python3 tool/android_chat_stand.py "$(ipconfig getifaddr en0)" ../veil-p0-mainline -r expanded
```

Для первого тестового узла Mac задан период ротации девять дней.
Android сохраняет сертификат контакта и маршрут в зашифрованном профиле.
Стенд закрывает прямое соединение и останавливает оба процесса. Следующий
узел Mac использует штатный период восемь дней. Так выбирается другая
эпоха ключа без перевода системных часов. Сверьте номера эпох в журнале
Mac. В новой прямой сессии Android должен обновить сохранённый сертификат
и сохранить прежний код контакта. Затем стенд закрывает прямой путь и
выполняет описанную выше проверку с прерыванием и доставкой только через
Nostr. Так проверяется смена ключа между запусками. Переход через границу
эпохи при непрерывной работе требует отдельного прогона.

Проверка 20.12.2026 на BV6600Pro и Mac с Veil 8ab94038 и hidden-volume
580232b заняла 1 мин 52 с. В журнале Mac зафиксированы эпохи 2311 и 2600.
Android сохранил прежний код контакта и заменил сертификат. После прерывания
отправки и нового перезапуска сообщение, ответ и оба подтверждения прошли
через Nostr. В обеих историях после повторного открытия осталось ровно
два исходных ID. Заново передавать код контакта Nostr не потребовалось.

Чтобы оставить Android запущенным при смене ключа Mac, выполните

```sh
XV_ANDROID_RENEW=live XV_ANDROID_NOSTR=1 python3 tool/android_chat_stand.py "$(ipconfig getifaddr en0)" ../veil-p0-mainline -r expanded
```

Стенд сверяет ID процесса Android до и после переподключения. На телефон
передаётся только новое приглашение для прямой связи. Android должен
заменить сохранённый сертификат и оставить прежний код контакта. Затем
стенд прерывает отправку и перезапускает клиентов с доступом только к
Nostr. На исходной сборке вторая прямая сессия открылась, но за 120 с
сертификат так и не обновился.

20.12.2026 проверка на BV6600Pro и Mac по Wi-Fi заняла 2 мин 3 с
с xVeil 9d9079bb7, Veil 8ab94038 и hidden-volume 580232b. При смене
эпохи с 2311 на 2600 сохранились процесс Android и код контакта.
После перезапуска оба сообщения и подтверждения дошли через Nostr.
В каждой заново открытой истории осталось ровно два исходных ID.
После изменения повторных отправок в 2375b783f тот же тест прошёл
за 2 мин 4 с. Смена ключа внутри одной непрерывной сессии проверена
отдельно на macOS в `nostr_rotation_native_test.dart` с выбранным
для теста периодом ротации.

#### Ручная настройка временного реле

По умолчанию каждый запуск использует одноразовую личность. Для ускорения
следующих запусков включите **Многоразовая личность реле** и нажмите
**Создать и использовать**. Для создания подключите питание. Приложение
сохранит отдельный ключ реле и выбранный режим в зашифрованном профиле
с привязкой к ID транспортного узла этого устройства. Ключи переписки
отдельны. Публикации адреса нет. Каждый запуск требует согласия и длится
до 15 минут. По постоянному ID другие узлы могут связать сеансы и IP-адреса.

Выключите переключатель для одноразовых запусков. При повторном включении
можно использовать сохранённый ключ. Для смены ID остановите реле,
включите многоразовый режим и подтвердите **Заменить личность реле**.
Прежний ключ остаётся выбранным до совместной записи нового ключа и режима.
Затем передайте новые приглашения. Старые резервные копии и уже известные
другим участникам адреса при замене сохраняются.

Запустите нативный тест с `--plain-name 'separate relay identity'` и
`XVEIL_VOLUNTEER_FRESH=1` для двух настоящих генераций ключей. На трёх
разных портах каждый раз заново открывается профиль, проверяется выключение
и включение режима, изоляция другого профиля и другого ID устройства.
Первые два ID реле совпадают, третий отличается. Три сообщения из очереди
получены по одному разу с подтверждениями. На macOS через loopback запуск
с чтением ключа занимал 361, 338 и 346 мс без генерации и подключения
клиентов. Тест с генерацией занял 97 секунд.

Подключите питание и нажмите **Подготовить заранее** в разделе
**Временное реле**, пока штатное реле доступно. Проверьте, что порт
закрыт, приглашения и рабочей папки реле нет. Запуск требует отдельного
действия. Доступное штатное реле блокирует запуск, сохраняя подготовку.
Первая разрешённая попытка запуска расходует её. При сбросе, закрытии
профиля или через час приложение освобождает ссылку на личность в памяти.
Гарантированно стереть строки Dart нельзя. При отмене приложение отбросит
результат, но нативное вычисление может продолжаться до завершения.

В нативной сборке с обеими функциями добровольного реле откройте
сведения об узлах в настройках приватности обычного профиля. Разверните
**Временное реле**, выберите доступный обоим собеседникам адрес и
подключите внешнее питание. Перед запуском можно включить **Связать реле
при восстановлении сети**. По умолчанию опция выключена и действует только
на один запуск. Одно вернувшееся штатное реле увидит IP и ID
добровольца. Если у реле нет связи друг с другом, сообщения могут ждать
остановки добровольца. Запустите реле, скопируйте приглашение и передайте
обоим по доверенному каналу. Каждый получатель сверяет адрес и ID узла,
затем нажимает **Подключиться к этому реле**. Приложение проверяет
активную сессию с указанным ID и признаком реле. Если подтвердить связь
не удалось, узел может повторять попытки до перезапуска. Проверьте
доставку и подтверждения в чате. Автозапуска и публичного
объявления нет. В установленной стабильной сборке этих функций пока нет.

Чтобы связать две изолированные группы, один доброволец передаёт
приглашение своего реле второму по доверенному каналу. Второй при работающем
реле вставляет приглашение, сверяет IP и ID и нажимает **Связать два
временных реле**. До остановки реле может повторять попытки подключения
к одному выбранному адресу. Соседнее реле увидит IP и ID узла.
После регистрации адреса проверьте доставку между группами. Разрешение
на подключение к вернувшемуся штатному реле задаётся отдельно.

Команда `flutter test --no-pub test/volunteer_session_test.dart` проверяет
управление реле и интерфейс приглашения. Реле отключается при потере
питания, закрытии профиля, ручной отмене и истечении срока до 15 минут.
Для остановки при возврате штатного реле нужна устойчивая связь с известным
при запуске реле в течение 30 секунд. Отмена подготовки предотвращает
запуск, хотя начатые вычисления могут завершиться позже. Питание и возврат
связи имитируются. На устройствах эти сценарии требуют отдельной проверки.

### Environment gates

| Variable | What it must be |
| --- | --- |
| `XVEIL_E2E_VEIL_CLI` | absolute path to a prebuilt `veil-cli` |
| `VEIL_FFI_DYLIB` | absolute path to `libveilclient_ffi` |
| `HIDDEN_VOLUME_FFI_DYLIB` | absolute path to `libhidden_volume_ffi` |
| `VEIL_MEDIA_DYLIB` | absolute path to the real media engine; connected-call cases skip without it |

The three base gates must be absolute and must exist; a path that is neither is treated as
unset, because an env override that turns out to be stale otherwise fails much
later as "the node never came up", which is the one thing it does not mean.

With any base gate unset the native cases **skip** with a message naming
what is missing. A skipped test is not coverage. Connected calls additionally
require the media gate. The oracle and deadline tests always run.

It runs nightly anyway, in `.github/workflows/nightly.yml`, on a Linux runner with
the libraries built from the same tree the way the section above says to build
them. Everything here except case 10 runs, and `mailbox_carriers_live_test` runs
without gating the result: it is the one case that leaves the island, so a red
there can mean somebody else's relay rather than this code. The live carrier
check also requires the deployment PSK file at `assets/prod/obfs4_psk.b64`.
Case 10 is excluded by name because it probes a stronger offline guarantee than
the accepted architecture provides. Nothing here has ever run on Linux before
that workflow, so the timings below are this machine's, not the runner's.

Optional knobs:

| Variable | Effect |
| --- | --- |
| `XVEIL_E2E_QUIET=1` | silence the harness's progress lines |
| `XVEIL_E2E_RUST_LOG` | `RUST_LOG` for the relay processes (default `info,veil_node_runtime=debug,veil_mailbox=debug`) |

### Crash before applying overlapping history replies

`multi_source_history_process_e2e_test.dart` normally holds the first history
apply until two sibling sources have delivered complete authenticated replies.
With `XVEIL_E2E_HISTORY_OVERLAP_CRASH_BEFORE_APPLY=1`, it instead kills the
receiver at that barrier. Both sources stop before the receiver restarts.
The container is inspected before networking starts, then only one source
returns. All 512 archived rows and the receiver's existing history must
converge by exact ID, body, delivery state, canonical positions and order.
A final receiver restart with every source offline checks durable retention.

Besides the base native gates, this fixture requires
`XVEIL_E2E_HISTORY_OVERLAP=1`, `XVEIL_E2E_STORAGE_TIMING=1`,
`XVEIL_E2E_HISTORY_WIRE_TRACE=1` and an existing private
`XVEIL_E2E_EVIDENCE_DIR`. Evidence includes synthetic identifiers and content
witnesses; it is private stand data, not an anonymous diagnostic export.
This scenario does not enable a sibling mailbox or qualify long offline,
every crash stage, or mobile network handover.

`XVEIL_E2E_HISTORY_OVERLAP_ROWS` selects an archive size between 32 and 100000
rows (default 512). Use 100000 for the large-history stress run; both native
sources must contain the entire selected archive and the final oracle still
checks every row, body, delivery state, canonical position and order. The worker
enforces the same bounds before seeding storage. Setup uses batches of 16 up to
10000 rows and 64 above that, outside the migration window; a failed/existing
insertion rejects the fixture. Application publication limits are unchanged.
Overlap wire observation admits up to 262144 records; its census admits 100001
unique append keys, including the prior row. Default census users stay at 20000.

Above 10000 rows the controller polls only durable cursors, gate/error counters
and the count-only census. These progress responses contain no message rows,
row count or full wire history and cannot satisfy the data oracle. Once cursors
finish, a separate full live-owner snapshot checks every selected row; the cold
retention oracle still runs before any source can reconnect. This avoids
serializing and hashing the entire 100000-row archive on every progress poll.
Use `XVEIL_E2E_HISTORY_OVERLAP_POLL_MS=5000` for this run. The large migration
wait admits 20 minutes, within a 45-minute test bound; setup has its own bound.

With storage timing enabled, the overlap controller requests the census and
starts opt-in CPU/timeline capture. It resets the receiver window immediately
before releasing apply. `XVEIL_E2E_CONTACT_READ_FRONTIER=0` disables only the
test adapter's optional queue witness for an unshared-read control; the app's
authorization checks and native request order stay the same.

---

### Worker ports and kernel cache

Process workers choose an isolated loopback API port at runtime through
`XVEIL_E2E_WORKER_HOOK_PORT`. Do not turn the random port into a Dart define:
that creates another large tracked kernel cache for every worker/restart.
The build-level hook opt-in, loopback binding and per-run key remain required.

Run the cache qualification case by itself (no simultaneous test compilation
in this checkout), with the native variables above:

```bash
TMPDIR=/private/tmp/ flutter test --no-pub test/e2e/runtime_hook_port_process_e2e_test.dart
```

It checks three independently keyed native workers, a restart on a different
port, and no additional kernel cache entry for that restart. Normal compiler
cache growth for distinct tests/configurations remains possible. Inspect
`build/test_cache` during long campaigns; remove only closed generated kernels,
never user containers or `.git` objects, and preserve kernels used by active
runs. A cache purge during a measurement invalidates timing comparisons.

## What is in here

| File | What it is |
| --- | --- |
| `e2e_env.dart` | the gate, `waitUntil`/`waitFor` (deadline **and** diagnostic), free ports, `teardownLegs`, the `/tmp` temp root |
| `relay_cluster.dart` | spawns, peers, waits on and tears down a sealed local island of `veil-cli` relays |
| `device_fixture.dart` | app-level devices (container + embedded node + real providers) and the device-link ceremony |
| `convergence_oracle.dart` | the pure oracle: two device readings in, a verdict out |
| `convergence_oracle_test.dart` | **ungated** — the oracle's own break-check |
| `relay_cluster_test.dart` | smoke test for the island alone |
| `device_fixture_test.dart` | smoke test for the app stacks and the link ceremony alone |
| `multi_device_e2e_test.dart` | the checklist cases |
| `multi_device_extended_e2e_test.dart` | concurrent writers, interrupted backlog, message state, media, call races, groups and revocation probes |
| `device_process_fixture.dart` / `device_process_worker_test.dart` | a separate OS process and authenticated debug API per device |
| `multi_device_process_e2e_test.dart` | independent history, B→C authentication, reconnect, stale-device revoke, call race and abrupt crash probes |
| `multi_device_partition_e2e_test.dart` | four independent live devices, two transport partitions, concurrent messages/edit/delete/reactions/read state, then ordered convergence without a restart; optional global deletion and offline receiver restart |
| `expired_mirror_process_e2e_test.dart` | real thirty-second TTL with B offline; source journal bodies are retired, A restarts and sends a fresh message to B/C; expired copies stay absent from the conversation and journal after B cold-restarts with A/C stopped |
| `expiry_outbox_process_e2e_test.dart` | proves queued snapshots contain expiring bodies mixed with retained state; observes automatic rewriting, reads stopped A's raw native Outbox before any application cleanup, then checks reconnect/fresh delivery and cold B retention |
| `expired_edit_process_e2e_test.dart` | keeps C offline while a real edit expires; checks automatic replacement, stopped raw native roots, first cold C read before the old TTL timer, durable void ACK and fresh delivery |
| `pending_mutation_convergence_e2e_test.dart` | three native app stacks; a controlled peer unsend arrives before its post, then an offline sibling recovers the deletion without that peer and retains it after restart |
| `e2e_env_test.dart` | unresponsive probes/diagnostics cannot disable the wait deadline |
| `fixtures/*.toml` | test-only, committed node identities (see "Why identities are committed") |

The partition test uses local deletion by default. With the usual native gate
variables configured, set `XVEIL_E2E_PARTITION_DELETE_EVERYONE=1` to test a
concurrent edit versus **delete for everyone**. It first requires the edit in
A/C and the deletion in B/D while the halves are still isolated. After healing,
all four must agree that the target is absent. It then stops A/C/D and restarts
B, checking retained ordered history, deletion, reactions and read position.
The no-restart assertion applies to the live partition and its merge; the
additional cold restart happens only after stable convergence was verified.

Set `XVEIL_E2E_PARTITION_AUTOMATIC_HEAL=1` to heal with admin unban alone,
without calling `/add_peer` again for known siblings. This separately checks
native reconnect/discovery and application anti-entropy without a join kick.
Reaction comparisons reject unknown actors and duplicate raw slots belonging
to one logical identity; identical wrong extra actors on all replicas are not
accepted as convergence.

The two smoke files exist so that failures separate. "The relays never came up",
"the app stack never booted", "the two devices never linked" and "the state did
not converge" are four different problems that a case reports identically. When
the smoke files are green and a case is red, the harness is not the suspect.

---

## The oracle, and why its test is not gated

Every case ends by calling `convergenceOf(a, b)`. An oracle that answers
"converged" to everything therefore turns the entire gated suite green without a
single defect being caught, and nothing downstream notices. So the oracle:

* imports nothing from `lib/` — it takes plain readings and returns a verdict,
  which is what lets its test run under a plain `flutter test` with no dylib, no
  relay and no container;
* has a test that feeds it one deliberately-wrong pair per failure mode and
  demands a specific reason, not merely `agree == false`.

**"Agree" means**, per the campaign's own criterion:

1. the **device-group bundle digest** matches. The digest covers the signed,
   shared rows — control entries and messages — and deliberately excludes the
   per-device local fold state (`localEpochKeys`, the `*Receipts` maps,
   `retentionCuts`), which the design says diverges by construction: an envelope
   is minted per recipient and a receipt records the LOCAL moment a row arrived.
   An oracle that hashed those would call every healthy pair divergent;
2. **no duplicates** — one `(author, seq)` per chain, per device;
3. **no numeric gaps for contiguous logs** — checked per signing writer for
   append-only rows. Sovereign device messages are compactable LWW state, not
   a contiguous history: author counters can advance on another device, and
   superseded rows may disappear. Production explicitly writes no hash chain
   for these state rows. The fixture obtains this distinction from the trusted
   manifest; duplicate checks and control-chain gap checks always remain.
4. **expected conversation data** — scenarios may pass the complete expected
   message-ID list, checked throughout convergence. Cases 3/8 and 20 do so;
   both devices losing the same expected message, duplicates, or unexpected
   rows still fail, including when their state-log digests are identical.

These checks run per device as well as between devices. A sparse state-log
snapshot alone cannot prove completeness of unseen historical events; the case
must name the expected logical data. Numeric density is not a substitute for
that expectation and must not diagnose legitimate state rows as lost messages.

---

## The cases

### case 3/8 — a stranger writes to an identity with two devices up

C sends to identity X while A and B are both running. The message must appear on
A **and** on B, **exactly once each**, and the pair must agree.

Proves: the identity address resolves, the multi-device mirror carries the row to
the sibling, and no row lands twice. "It arrived" and "it arrived once" are
different claims and the second is the one this project has had to fix — a row
keyed by `msgId ?? contentId` used to land twice under two keys.

### case 10 — no-source limit, followed by recovery

B is down; A sends to C; then A **and** C go down and B comes up. The probe
asks whether B can recover its own outgoing message without a live source.
The accepted architecture does not promise that recovery. The test asserts
absence throughout three minutes with B alone, then brings A back and requires
the same outgoing message to arrive exactly once. This tests the agreed limit
and eventual recovery without introducing a device mailbox.

With A gone there is no live sibling to ask. The test first confirms that C
received the message and A committed its device-group mirror, then takes A and
C down. Current policy skips mailbox deposits to sibling device addresses, so
the case measures whether any other recovery path can supply B.

### Extended checklist

`multi_device_extended_e2e_test.dart` exercises concurrent writers, a backlog
of 100 messages, interrupted catch-up, read markers in both directions,
reactions and their removal, edits/replies/pins, contact preferences/blocking,
PNG and 4 MiB file persistence, call decline/reconnect/answer races, pre-link
group history, offline revocation/relink refusal and a third device E of X.
The 4/9 case in the core file includes five real minutes with B offline.

These are app/provider and native-node tests on one host. The native document
registry is process-global: shared-process results must not be cited as proof
of cross-process revocation propagation or rejection of stolen keys. Long
offline periods, real network partitions, OS crashes and host clock skew need
separate runs. A failed or unexecuted subcase is not covered by another subcase
sharing its checklist number.

### case 20 — an edit and a sibling deletion on one identity

A edits a row while B calls `deleteMessageLocally` for the same id, with neither
able to see the other. B publishes a `msgGone` event to the signed device log.
After A reconnects, both devices must apply that event and omit the row. The
test checks the shared log and the visible conversation, including a restart of
A so the folded journal replay is exercised. A delete-for-everyone conflict and
a truly simultaneous network partition require separate tests.

### case 29 variant — cold C sends before a new application message from A

The process suite also runs `offline C sends before post-revoke master message`.
It primes B→C and C→A/B, stops B and C, and revokes B on A. After both processes
restart, C sends to X without a manual post-revoke A/C join or application
message from A. The message must reach A and remain absent on old B. A watcher
starts before that send and checks old B and C with 500-ms pauses between
rounds, including 60 seconds after old B attempts a new message. C must reject
that attempt. An A→C positive
control follows the observation window.

```bash
TMPDIR=/private/tmp/ flutter test --no-pub \
  test/e2e/multi_device_process_e2e_test.dart \
  --plain-name 'offline C sends before post-revoke master message'
```

This is a process-restart case with C's saved contact and P2P policy. Normal
native document propagation/resolution is allowed. It does not freeze a running
node's certificate cache during a network partition, inspect every ciphertext
recipient, or qualify calls from revoked B.

### case 29 variant — C remains alive with warm caches during isolation

`warm C survives a transport partition during revoke` primes B→C and C→A/B,
then uses the existing native `peers ban` administration commands on the owned
workers and all three local relays. Both directions are blocked, including
previous direct A/C and B/C links. C must report zero native sessions before
and after A revokes offline B, while its worker PID remains unchanged and its
local document is still stale. No host firewall or public relay is modified.

After unbanning the island, C sends first and old B attempts messages. Local
admin DHT reads observe when C learns A's current signed document; they do not
force a lookup or inject it. The test distinguishes traffic accepted before
that knowledge from a cache bypass afterwards. If needed, B keeps attempting
every five seconds for up to two minutes. After the current-document barrier,
C sends another marked message to A and B attempts another to C. For at least
60 seconds the former must remain absent from B and the latter absent from C.
A→C is a final positive control.

```bash
TMPDIR=/private/tmp/ flutter test --no-pub \
  test/e2e/multi_device_process_e2e_test.dart \
  --plain-name 'warm C survives a transport partition during revoke'
```

This is a protocol-level isolation test using the existing Unix admin sockets,
with independent native processes and retained in-memory caches. It does not
assert instantaneous global revocation, audit ciphertext recipients, simulate
every physical network failure, or qualify revoked calls.

### case 37 — B answers without a B-C session

C calls identity X and both A and B ring. The fixture verifies that B has no
direct session to C before answering. B sends its answer to the physical return
address in C's offer, while the call id gates the relayed answer at C. A stops
ringing, C connects to B, both directions receive sealed media packets, and C
receives B's hangup. The test runs against the ordinary native library and
does not pre-pair B with C.

---

## How the harness is put together

### The relay island

Three `veil-cli` processes on loopback, mirroring `scripts/dev-mailbox-onion.sh`
(the proven local arrangement):

* `mailbox` — hosts the mailbox and is receive-anonymous, so it can also be a
  rendezvous target;
* `mid1`, `mid2` — `relay_capable`. **Two**, because `select_onion_relay_path`
  forces `hop_count >= 2` and excludes the rendezvous relay from the middle-hop
  pool. One relay is not a smaller island, it is an island where no circuit can
  be built.

All three are pairwise peered and every one of them is written with
`builtin_seed_policy = "never"` and `meeting_points = "off"`, which
`RelayCluster.assertSealed()` re-reads off the config **file** before the suite
proceeds. The app devices also disable bundled seeds and meeting points. These
checks keep the island on its configured loopback peers instead of discovering
nodes on another network.

`--features allow-empty-seeds` builds without a seed list. It does not disable
meeting-point discovery by itself; the explicit `meeting_points = "off"` and
`builtin_seed_policy = "never"` settings seal the relay config. A stock binary
logs `builtin seeds refused (policy=never)` when it rejects that list.

### The devices

Each device is a deniable container + a real embedded node
(`RealVeilStack.startDeniable`, FFI — not a spawned `veil-cli`) + a real
`ProviderContainer` reading this project's own providers.

It is a `ProviderContainer` and **not** a `HeadlessRuntime` for one specific
reason: the daemon composes a genuinely real stack, but the multi-device mirror
(`msgMirror` emit + apply) and the device-sync bridge are wired in
`lib/state/group_service_providers.dart`, inside `groupServiceProvider`, and
nowhere else. A harness built on `HeadlessRuntime` would bring up two real nodes
that never mirror anything to each other — and a mirror hand-written in the
harness to make up for it would go green while the app's own mirror was broken.

There is exactly **one seam**: `_E2eAppController` replaces
`AppController.build()` so the session starts "already unlocked as this
identity" instead of running the onboarding/preferences boot. It stands in for
the USER, not for any mechanism — the fixture opens the container and starts the
node itself, and every provider downstream is the real one.

The device-link ceremony in `E2eFleet.linkDevice` is a faithful transcription of
the stand's three hooks in `lib/debug/soak_hook.dart`
(`_deviceLinkPrepareHook` → `_deviceAdoptPrepareHook` → `_deviceSnapshotSendHook`),
including the fail-closed document check and the retro-delegation pass. Those
hooks are the source of truth; when they change, this changes. Every step is the
same public service call the hook makes.

### Why identities are committed

veil's anti-sybil PoW is the canonical difficulty (24 leading zero bits) and the
node **refuses to start** below it — `config init -d 8` produces a config that
fails validation with `identity.nonce: must produce at least 24 leading zero
bits`. Minting costs ~45 s and ~12 CPU-minutes per relay identity through
`veil-cli`, and ~5 minutes per device identity through the FFI. Seven of them
would be twenty minutes of mining before the first assertion.

So `fixtures/*.toml` holds them, exactly like
`test/native/fixtures/public_discovery_identity_*.toml` already does. They are
test-only keys, deliberately public, and must never be used off a loopback
island. A missing fixture is minted and cached on the spot, with a loud log line.

The two master phrases are committed as constants in `device_fixture.dart` for
the same reason: device A's node key is DERIVED from identity X's phrase, so a
random phrase per run would re-mine every time and never match the cache.

This also keeps the suite away from the stand's worst trap: minting fresh
identities from one host over and over is exactly what the anti-abuse ladder is
for, and it escalates.

### Waiting, and failing

* Every wait has a **deadline and a diagnostic**. `waitUntil` takes what it is
  waiting FOR and a callback describing what it last SAW, and puts both into the
  failure — plus a progress line every 15 s, because a live case takes minutes
  and silence is indistinguishable from a hang.
* Nothing is synchronised by sleeping where a condition can be polled. Case 20
  waits for A and B to remove the row after the device log converges.
* Teardown runs **every leg** and then rethrows the first failure
  (`teardownLegs`). A leaked `veil-cli`, a live node runtime or a held container
  lock poisons every later run, and the next run then fails for a reason that
  has nothing to do with its own code. `E2eFleet.start` tears itself down on a
  half-built fleet for the same reason: a throw out of `start` never reaches the
  caller's `addTearDown`.
* A device that has been taken DOWN gets a zone that swallows its own late
  async errors (`_BootScope`). `groupServiceProvider` starts maintenance passes
  with `unawaited`, and one already in flight when the container closes throws
  "storage is locked" into whatever test is running. While a boot is alive every
  error is forwarded untouched.

---

## What a run costs (measured on this machine)

| Step | Time |
| --- | --- |
| relay island up (3 nodes, cached identities) | ~1.5 s |
| one device boot (container + embedded node + providers) | ~1–3 s |
| device-link ceremony A→B, including B adopting the group | ~40–50 s |
| contact handshake between two identities | seconds, with the direct-dial hint below |
| minting one relay identity (`veil-cli`, all cores) | ~45 s |
| minting one device identity (FFI, single-threaded) | ~5 min |

### Why the device invites carry a loopback transport

`RealVeilStack.myInvite` deliberately carries no `t=`: a loopback address in an
invite that leaves the machine is worse than useless, so a node whose only
listener is 127.0.0.1 publishes an identity-only invite and is reached over the
rendezvous by node id. That is right for the product, and on a fresh island it
is slow and wildly variable — the cold onion handshake between two strangers
measured 13 s on one run and had not completed after 91 s on the next, on the
same code.

The fixture keeps the sovereign contact invite identity-only and uses a
separate device invite carrying the loopback address to warm the direct route.
The transport answers with the **device key**; putting its address into the
sovereign identity invite makes the native handshake correctly reject the
connection for a key mismatch. The direct device route leaves consent, the
mirror, mailbox deposits and the fold unchanged.

After admission, the newly linked device reboots under its adopted sovereign
identity. Refreshing the document in a node still running under its throwaway
identity cannot switch that node's identity in place.

The deadlines stay generous anyway, because the mailbox legs still ride the
rendezvous.

Note what the boot-time island gate does and does not buy: `E2eDevice.start`
waits for an ACTIVE peer, so a node that has not dialled the island at all
cannot be mistaken for a slow one. That is a different (and much earlier) fact
than "the onion rendezvous is usable", which has no cheap probe from this side.

---

## Current results

See [the 2026-10-21 report](../../doc/validation/multi-device-2026-10-21/README.md)
and its 63-row ledger for topology, results, partial coverage and open failures.
Earlier campaign passes are not carried into that ledger without a fresh run.

---

## Known limits, and what comes next

The core, extended, process and supplementary suites now include two linked
identities, a 100-message interrupted catch-up, files up to 4 MiB, revoke,
sender SIGKILL, and call answer races. Their existence does not imply they pass:
the current report records failed and unstable cases as well as passing ones.

Remaining coverage includes real network partitions with both sides operating,
hours/days offline, independent OS clock skew, packet-level forced replays,
5–10 devices, very large files and precise 50% transfer interruption, and
crashes at receive/decrypt/DB/ACK or file/link/revoke boundaries. Physical audio
output, speech quality and phone/Windows UI need separate device runs.

`multi_device_supplementary_e2e_test.dart` adds authenticated anonymous-call
compatibility (`E2eFleet.start(anonymous: true)`), mixed A/D availability,
two-identity calls, local attachment-cache eviction, loss of the calling app,
and offline group removal with an epoch/commitment change. The default fleet
remains non-anonymous. Removed peers can retain stale membership metadata;
the group-removal test records that separately from receiving new group data.


### Independent-process qualification

The ordinary fixture has isolated native nodes and stores, but its devices
share the native identity registry and the mocked preferences singleton in one
Flutter process. It cannot certify propagation of device authorization or the
isolation of platform preferences. The process fixture gives A, B and C separate
native caches and storage workers. It still substitutes the unlocked app
controller and does not certify Android/Windows UI or live-speech quality.

Run the process suite with the same binary environment as above:

```bash
TMPDIR=/private/tmp/ flutter test --no-pub \
  test/e2e/multi_device_process_e2e_test.dart --reporter expanded
```

Only the worker is compiled with the authenticated debug hook. Its secret stays
in its temporary runtime directory and is not printed or included in the report.
Set `XVEIL_E2E_EVIDENCE_DIR` to preserve worker logs and owned process IDs before
temporary containers are removed. Graceful shutdown joins the messaging ratchet
flush before closing the native stack and encrypted store. Abrupt-crash cases
instead kill only the worker's recorded process group. After the campaign,
audit owned relay PIDs and worker process groups independently.

The current report is in `doc/validation/multi-device-2026-10-21/`.
Its per-case statuses distinguish passes, failures, accepted architecture
limits, partial coverage and scenarios not executed. A failed earlier step prevents
coverage claims for later assertions in the same test. In particular, passing
one incoming message on three X devices does not certify every three-device
scenario, and a timer-based eventual call settlement does not prove an immediate
single-device answer election.

### Certificate identity linking through the QR screens

On macOS, with the same native binary environment above and a private IPv4
interface, run:

```bash
TMPDIR=/private/tmp/ flutter test --no-pub \
  test/e2e/qr_device_link_ui_e2e_test.dart --reporter expanded
```

This test opens the production source and target device-link sheets. It uses
an XVRC certificate/code for the source identity, decodes the actual painted
QR pixels with macOS Vision, and supplies that result at the camera route's
return boundary. Swift/Xcode command-line tools are required. No camera or
production control endpoint is introduced.

The test operates the confirmation checkbox and recovery-code field, performs
the encrypted LAN exchange, restarts B's actual native node before releasing
the readiness handshake, and checks the snapshot, both visible rosters and
history/message convergence. It also stops B, sends A to C, stops C and restarts
B to verify recovery from A. Encrypted recovery credentials are intentionally
part of the pinned device-group snapshot; a fresh incorrect recovery code
must not open the copied certificate.

Only fixture code supplies the unlocked controller and restart ownership.
The test pumps UI-owned asynchronous work while joining native/storage
shutdown; waiting with the widget clock stopped would hang the stand. Default
process workers retain their existing restart behavior. Every native node is
real, but this UI test's devices share one Flutter process and mocked platform
preferences. Use the independent-process suite for cache/authorization
propagation claims. This does not qualify physical scanning, OS permissions,
Windows 10, Android or the production app controller's complete unlock path.

Optional `XVEIL_E2E_EVIDENCE_DIR` output is private: it can contain the owned
temporary root and a failed QR image. Keep it outside the repository and never
attach it as an anonymous report. Published results must contain only the
bounded stage/pass/cleanup summaries.


### Receiver crash during a large initial migration

`multi_device_backlog_process_e2e_test.dart` has an opt-in crash mode. With the
usual native-library/CLI gates configured, set:

```sh
TMPDIR=/private/tmp/ \
XVEIL_E2E_MIGRATION_ONLY=1 \
XVEIL_E2E_BACKLOG_BASE_ROWS=2000 \
XVEIL_E2E_MIGRATION_CRASH_AFTER_ROWS=1000 \
XVEIL_E2E_STORAGE_POSITIONS=1 \
XVEIL_E2E_EVIDENCE_DIR=/private/tmp/xveil-crash-evidence \
flutter test --no-pub test/e2e/multi_device_backlog_process_e2e_test.dart
```

Create the evidence directory privately before running. The test uses real
A→C sends and checks delivered status before linking B. It sends SIGKILL to
B's owned process group after observing at least the requested partial count,
asserts the negative SIGKILL exit status, and restarts B. A fixture-only probe
reads synthetic backlog rows through an isolated storage owner, closes it, and
only then constructs B's application owner and starts its **network**: a
nonempty incomplete on-disk prefix is required. A missed crash threshold or a
fully completed transfer does not qualify as a successful crash.

The final oracle compares all IDs, order, source positions and delivered
statuses, rejects duplicate snapshots and completed-history retries, then
restarts B without A/C and rechecks its retained state. The count-only boot
probe writes no message IDs, bodies, peer identifiers or keys. It is disabled
without the crash option; no production debug endpoint or callback is added.
This is a process-crash/reconnect check, not a claim to inject a failure at
one exact fsync/ratchet/ACK instruction. Its timing includes restart and boot
inspection work and must not be compared as uninterrupted migration speed.


Add `XVEIL_E2E_MIGRATION_CRASH_SOURCES_OFFLINE=1` to stop A and C immediately
following B's crash, restart B without them, and require an incomplete local
prefix after reconnect. Only A then returns; C remains stopped throughout the
remaining history recovery. This mode requires a positive crash threshold.
The legacy summary field `offlineScenarioExecuted=false` refers to the separate
100-message/five-minute backlog phase; the crash-specific fields describe the
source-offline steps here. Storage census windows belong to their worker boot;
post-crash counters do not include the killed boot's earlier operations.


### Opt-in call diagnostic snapshots in process fixtures

`XVEIL_E2E_DIAGNOSTICS=1` passes the normal `XVEIL_DIAGNOSTICS=true` compile
flag to owned device workers. With `XVEIL_E2E_EVIDENCE_DIR` set, each worker
writes its ordinary allowlisted diagnostic snapshot there on teardown. The
fixture-only `storage-inspect.json` command `callDiagnostics: true` reads the
same snapshot from a live owner; it is not an application API. Neither switch
adds identifiers or payload fields to the diagnostic report.

`call_signaling_reconnect_process_e2e_test.dart` needs the existing Veil/HVS
native environment, `XVEIL_E2E_ANONYMOUS=1`, and this diagnostic switch. It
checks exact-call ringing, a cold sibling, an offline primary, sibling outgoing
calls, and joining a still-ringing call. Ending checks use fresh diagnostic
terminal evidence and the exact durable journal row because the live slot is
cleared immediately. It does not accept media or qualify audible speech.


The call signaling process fixture also checks finished-call restoration on a
cold sibling. Its private `replayFinishedOffer` file command sends an authenticated
on-behalf-of sibling offer for a previously finished logical call, with a fresh
transport frame ID. It uses the existing anonymous send and native authorization;
this is not a production API or a raw ciphertext-replay test. The receiver must
record replay rejection without any transient callState, then accept fresh calls.

### Historical signed neighbour directory, xVeil 0.14.13

Run `TMPDIR=/private/tmp/ flutter test --no-pub test/mesh_directory_test.dart`
offline. Set `XV_DIRECTORY_TEST_WORKER` to the verified standalone worker
and add `--dart-define=XVEIL_YGG_UPLINK=auto` only for an intentional
public test. This sends requests to GitHub and public TCP neighbours.
Both fresh and cached launches on macOS reached a pinned neighbour and
closed the worker. A separate pipe test changed an unreachable loopback
neighbour to a public one and refused to replace a connected peer. All
15 native tests passed. The DHT test used a separate publisher and reader.
Twelve nodes acknowledged the public snapshot and the reader verified it.

### Open neighbour rendezvous

The current client uses BEP 5 with topic `xveil-yggdrasil-bootstrap-v1`.
Run `dart --packages=.dart_tool/package_config.json tool/mesh_directory.dart lookup`.
An operator with a reachable public TCP Yggdrasil listener can replace
`lookup` with `announce 12345 --public-ip` using their forwarded port.
Repeat approximately every 15 minutes while serving. This announces the
source address as seen by DHT nodes. It does not publish an arbitrary
third party IP. The app never announces its own address to this swarm.
Explicit Mainline seeds and cached routers can bootstrap without DNS.
An empty cold cache otherwise tries three independent BitTorrent routers.
Only public IPv4 ports above 1023 are tried, one address per /24 and six
candidates per round. Unknown endpoints must first send a valid signed
Yggdrasil greeting. Discovery cannot prove operator reputation.

The cold/warm worker test now uses Mainline plus the offline reserves.
Connection success by itself does not identify which candidate succeeded.
The standalone public lookup received 12 distinct router replies without
announcing. Seventeen native tests cover pin rotation, signed greetings,
private address refusal and route isolation.
