# Video and music library — implementation scope

This is an identity-scoped, decentralized media library, not a clone
of an existing player and not a new centralized catalogue. Use the
existing storage, cloud, signed channel posts and owned playback
lifetimes; do not add an external indexing/analytics service.

## Viewer features
- Separate menu destinations for Video and Music; All, On this device,
  Cloud, Channels, Favorites, History, and playlists.
- Import explicitly selected local files without silently scanning
  other users' directories or sharing them to the network. Show
  unavailable/moved files and let the owner select a replacement.
- Use the existing personal cloud index (including remote devices);
  resolve actual content availability through the cloud service.
  Present admitted channel media from the existing signed feed,
  excluding deleted/retention-hidden objects. Do not download whole
  libraries merely to build their indexes.
- Search/filter/sort, recent playback and resume, favorites, playlists,
  ordered/reorderable queue, next/previous, shuffle and repeat.
  Local preferences are owned by the current identity and must not
  survive across a switch to somebody else's identity.
- Reuse and extend the video/owned-playback path: timeline, seek,
  duration, speed, volume, fullscreen, subtitles and audio-track
  selection **when the actual backend/container supplies them**.
  Offer playlist playback and useful music metadata on supported
  backends. Surface format limitations, never simulate playback.
  Keep plaintext streaming and cancellation consistent with the
  existing range server and native playback ownership.
- Basic controls obvious; advanced audio/video options in settings.

## Creator features
- Use channel's existing publication and content-addressed upload
  path for own videos. Support title, description, cover/thumbnail,
  categories/tags when the existing post schema can carry them,
  audience/visibility, drafts, edit/withdraw, and subtitles/audio tracks
  supplied by the creator. Comments/reactions and subscriptions use
  existing decentralized channel capabilities; never invent server-side
  counts or promise centralized recommendation, monetization or moderation.
- Preserve existing rights, retention, consent, and validation. No
  automatic upload of a user's local library and no network-wide scans.

## Implementation gates
1. Typed source references, classification/filtering without conflating
   equal bytes from unrelated ownership scopes (first domain slice).
2. Identity-scoped persistence, live source aggregation, local file picker,
   video/music screens and routes.
3. Playback queue, real backend controls and supported format/track handling;
   offline/moved/cancelled/error paths.
4. Creator workflow, advanced settings and channel integration.
5. Focused tests + current native-backed regression, physical macOS,
   Windows, Android checks and artifact qualification. Release Veil/
   hidden-volume changes first when required; then xVeil, only after
   the agreed media and recovery functionality is ready.

Do not build AI translation, centralized global search/recommendation,
or any feature requiring infrastructure not present in the application.
