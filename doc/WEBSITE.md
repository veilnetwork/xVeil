# Обновление документации

Меняйте обе языковые версии Markdown в одном коммите xVeil. [Оглавление](README.md) служит
входом и в репозитории, и на сайте. После push в main [Pages](../.github/workflows/pages.yml)
собирает страницы и добавляет проверенный архив Web. Главный сайт
[veilnetwork.github.io](https://github.com/veilnetwork/veilnetwork.github.io)
ссылается на эти страницы по пути `/xVeil/`. Отдельно копировать тексты
и коммитить сгенерированный HTML не нужно.

## Локальная проверка

Запустите из корня xVeil с Python 3.10 или новее.

```sh
python3 scripts/check-docs.py --self-test
python3 scripts/check-docs.py
preview=$(mktemp -d)
python3 -m venv "$preview/venv"
"$preview/venv/bin/python" -m pip install --require-hashes -r scripts/docs-requirements.txt
mkdir "$preview/site"
cp -R docs "$preview/site/xVeil"
"$preview/venv/bin/python" scripts/build-docs.py "$preview/site/xVeil"
python3 -m http.server 8000 --bind 127.0.0.1 --directory "$preview/site"
```

Откройте [оглавление](http://127.0.0.1:8000/xVeil/docs.html). Локальный
просмотр документации не включает сборку приложения по пути `app/`.

## Новый раздел

1. Добавьте ссылки в [русское](README.md) и [английское](README-EN.md) оглавления и запись в `PAGES` в
   [генераторе](../scripts/build-docs.py). Укажите имя страницы и пути к двум файлам
   в порядке RU, EN. Для разделов, которые остаются только в репозитории,
   задайте первый исключаемый заголовок в `CUTOFF`.
   Для архитектурных решений используйте `DESIGNS` и оглавления
   [RU](DESIGN-RU.md) и [EN](DESIGN.md). Сохраняйте исходный язык в основном
   файле, добавляя к имени перевода `-RU` или `-EN`. Отмечайте отдельно,
   что уже работает и что осталось предложением.
2. Сохраняйте одинаковый порядок и уровень заголовков в переводах. Переключатель
   RU / EN находит соответствующий раздел по его позиции. Старые адреса
   `*.html` открывают русскую версию, `*.en.html` — английскую.
3. Если путь ещё не охвачен `paths` или `sparse-checkout` в Pages, добавьте его.
   Используйте относительные Markdown-ссылки. Генератор проверяет якоря
   опубликованных разделов, ссылки на исходники ведут на GitHub.
4. Перед выпуском сверьте названия файлов в [установке](../INSTALL.md)
   с вложениями стабильного релиза. При изменении интерфейса обновите
   [первые шаги в браузере](../browser/README.md) вместе с Web.
