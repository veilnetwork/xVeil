# Updating the documentation

Edit both Markdown versions in the same xVeil commit. The [index](README-EN.md)
serves readers in the repository and on the site. After a push to main,
[Pages](../.github/workflows/pages.yml) renders the guides and adds the verified
Web archive. The [main site](https://github.com/veilnetwork/veilnetwork.github.io)
links to these pages under `/xVeil/`. There is no need to copy the text or
commit generated HTML.

## Local checks

Run these commands from the xVeil root with Python 3.10 or later.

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

Open the [index](http://127.0.0.1:8000/xVeil/docs.en.html).
The local documentation preview omits the app bundle under `app/`.

## Adding a guide

1. Link the guide from the [Russian](README.md) and [English](README-EN.md)
   indexes and add its route and both source paths (RU, EN) to `PAGES` in
   the [generator](../scripts/build-docs.py). To keep a section and everything
   after it in the repository only, set its first heading in `CUTOFF`.
   For architecture decisions use `DESIGNS` and the [RU](DESIGN-RU.md) and
   [EN](DESIGN.md) indexes. Keep the original in its existing file and append
   `-RU` or `-EN` to the translated file name. Distinguish current behavior
   from proposals.
2. Keep the same heading order and levels in both translations. The RU / EN
   switch finds the matching section by position. Existing `*.html` URLs
   open in Russian and `*.en.html` URLs open in English.
3. Include new paths in the Pages triggers and sparse checkout. Use relative
   Markdown links. The generator checks published anchors and sends source
   code links to GitHub.
4. Before a release, compare file names in [Installation](../INSTALL.md)
   with the stable release assets. Update the [Web guide](../browser/README-EN.md)
   alongside any browser interface changes.
