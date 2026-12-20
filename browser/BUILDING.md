# Сборка xVeil Web

## Инструменты и проверка

Запускайте команды в POSIX-оболочке из корня xVeil. В [CI](../.github/workflows/ci.yml)
используются Flutter 3.44.0, Chrome, Node.js 26 и Rust 1.97.1. Установите
также Python 3 и unzip. Версия wasm-bindgen-cli должна совпадать с
wasm-bindgen в [Cargo.lock](protocol/Cargo.lock). Два отдельных временных
каталога нужны для нативных тестов и сборки WebAssembly.

```sh
git submodule update --init --recursive
cd browser
# macOS: export TMPDIR=/private/tmp/
work=$(mktemp -d)
rustup target add wasm32-unknown-unknown
cargo install --locked wasm-bindgen-cli --version 0.2.130
npm ci
flutter pub get --enforce-lockfile
CARGO_TARGET_DIR="$work/tests" cargo test --locked --release --lib --manifest-path protocol/Cargo.toml
CARGO_TARGET_DIR="$work/wasm" npm run build
flutter test --no-pub --platform chrome
npm test
node test/policy.js
node test/chrome.js
python3 src/package.py
unzip -q build/xveil-web-preview.zip -d "$work/preview"
XVEIL_WEB_ROOT="$work/preview" node test/pages.js --smoke
XVEIL_WEB_ROOT="$work/preview" node test/update.js
python3 -m http.server 8090 --bind 127.0.0.1 --directory "$work/preview"
```

## Просмотр и публикация

Откройте [локальную сборку](http://127.0.0.1:8090/). Остановите сервер
сочетанием Ctrl+C. Для полной проверки создания тестовой личности без сети
запустите `XVEIL_WEB_ROOT="$work/preview" node test/pages.js` в той же оболочке.
Проверка открывает сборку из /xVeil/app/, отключает сеть, перезагружает страницу,
создаёт тестовый ключ и сверяет ID после повторного входа.

Для статического хостинга распакуйте `build/xveil-web-preview.zip` на HTTPS-сервере.
Скрипт упаковки проверяет хеши ресурсов и выводит SHA-256 архива. Ручной запуск
CI сохраняет артефакт `xveil-web-preview` с архивом и контрольной суммой.
Чтобы обновить сайт, выпустите отдельный релиз с тегом `web-vX.Y.Z` и обновите
`RELEASE` и `SHA256` в [Pages](../.github/workflows/pages.yml). После проверки
архива Pages публикует его в `app/`. Все пути относительные.

## Кеш и изоляция

При первом открытии загружается весь комплект ресурсов, включая резервные
варианты рендерера. После заполнения кеша интерфейс открывается без сети.
При установке браузер проверяет SHA-256 каждого файла по списку из
сервис-воркера. Если часть файлов относится к другой версии, обновление
отклоняется, а прежняя сборка остаётся доступной. При потере отдельного
файла из кеша повторная загрузка тоже требует совпадения контрольной суммы.
Новая версия кеша активируется после закрытия старых вкладок.
Шрифты Roboto и их лицензия включены в сборку. Подключение внешних
HTTP-ресурсов запрещено политикой страницы. Для символов вне локальных
шрифтов может отображаться пустой квадрат.

Для публикации выделите отдельный origin. На GitHub Pages подкаталоги
одного домена разделяют доступ к IndexedDB. Скрипт из другого проекта
на том же домене может прочитать зашифрованные записи или стереть их.
При компрометации сайта кеш не защищает от подмены следующего обновления.
Используйте только отдельную тестовую личность.
