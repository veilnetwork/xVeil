# Building xVeil Web

## Tools and checks

Use a POSIX shell in the xVeil repository root. [CI](../.github/workflows/ci.yml)
uses Flutter 3.44.0, Chrome, Node.js 26 and Rust 1.97.1. Install Python 3
and unzip too. Match wasm-bindgen-cli to wasm-bindgen in
[Cargo.lock](protocol/Cargo.lock). Keep native tests and WebAssembly builds
in separate temporary directories.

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

## Preview and deployment

Open the [local build](http://127.0.0.1:8090/) and stop the server with Ctrl+C.
For the full offline identity test, run
`XVEIL_WEB_ROOT="$work/preview" node test/pages.js` in the same shell.
It loads the app under /xVeil/app/, disables networking, reloads the page,
creates a test key and checks that signing in again returns the same ID.

For static hosting, extract `build/xveil-web-preview.zip` on an HTTPS server.
The packaging script verifies resource hashes and prints the archive SHA-256.
A manual CI run saves the archive and checksum as the `xveil-web-preview`
artifact. To update the site, publish a separate `web-vX.Y.Z` release and
update `RELEASE` and `SHA256` in [Pages](../.github/workflows/pages.yml).
Pages verifies the archive before deploying it under `app/`. All paths are relative.

## Cache and isolation

The first visit downloads all resources including fallback renderers.
After caching, the interface opens offline. The service worker verifies each
file against its SHA-256 manifest during installation and when fetching missing
cache entries. A mixed-version update fails and leaves the previous build
available. Close old tabs to activate the new cache. The build includes Roboto
and its license. Page policy blocks external HTTP resources. Missing glyphs
can appear as empty squares.

Use a separate origin for hosting. GitHub Pages paths on one domain share
IndexedDB access. Another project on that origin could read encrypted records
or delete them. The cache cannot protect against a malicious update from a
compromised site. Use a separate test identity.
