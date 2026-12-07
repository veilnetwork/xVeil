# xVeil 0.13.131 release qualification

The candidate keeps the original identity during certificate rewrapping. A new
file or password does **not** revoke already exported offline credentials.
The default is the generated recovery code; a password or an unprotected
bearer file is an explicit choice. The password envelope uses native Argon2id
(128 MiB, four passes), and should still be protected with a strong unique
password. Trusted-device renewal uses the OS-protected secret and remains
opt-in. Local archival export is not dependent on network authorization.

## Native and physical checks

- Veil v0.11.63 and hidden-volume 580232b are the pinned native source revisions.
  The compiled Veil ABI matched the Dart/C contract. The seven Android/Linux/
  Windows native media engines were published in engine-2026.12.07.1 and every
  binary matched the pinned source digest and its recorded SHA-256.
- BlackView BV6600Pro (arm64): a separate testnet profile AOT app created an
  encrypted test identity with a password-protected certificate and saved the
  v2 certificate to disk. The trusted-device setting was enabled and confirmed
  in the devices screen. Reissue to the file-only format required the existing
  secret and explicit acknowledgment; the new v2 file and its identity header
  were verified. No production identity or original files were changed.
- macOS arm64: the signed ad-hoc release bundle compiled and started; the
  separate profile AOT test app restored the Android identity. An incorrect
  certificate password was rejected and the correct password restored the
  exact same node ID. Both test app processes exited. Android's synthetic
  exported files and source fixtures were removed when testing ended.
- BlackView: Android's system file picker imported MP3 and H.264/AAC MP4 into
  the private library. MP3 displayed the expected ID3 title, artist and album;
  playback advanced, and minimizing exposed the compact player's play/pause
  control. MP4 displayed the 8-second duration, reached the end, and offered
  playback speed, volume and external subtitle controls.
- Linux x64: real GStreamer decode, two audio streams with selection, embedded
  text selection, MP3/FLAC decode, rate and seek; optional-codec-absent startup.
- Windows 11 x64: real Media Foundation decode and audio stream selection;
  MP3/FLAC seek and rate; rejected invalid media without breaking the next
  player. Full application and native transport built on Y: (no build on C:).
- External SRT/VTT works on supported video players. Embedded subtitle
  selection is exposed on Linux GStreamer; not all OS decoders expose embedded
  subtitles or support every container/codec. No central media processing or
  automatic AI translation is introduced.

## Regression

The initial complete native-enabled Flutter run produced 13,786 passes,
225 skips, and five failures (unreachable translation, three AppBar back
affordances, two legacy fixture/gesture regressions, and a raw-exception
guard false positive). The five failed cases were corrected. The targeted
recheck (40 tests) passed and the final analyzer reported no issues. A repeat
of the full suite is running against the final source; the release workflow
also requires checks to pass before publishing.
