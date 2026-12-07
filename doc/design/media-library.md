# Video and music library — implementation scope

This is an identity-scoped, decentralized media library, not a clone
of an existing player and not a new centralized catalogue. Use the
existing storage, cloud, signed channel posts and owned playback
lifetimes; do not add an external indexing/analytics service.

## Viewer features
- Separate menu destinations for Video and Music; All, On this device,
  Cloud, Channels, Favorites, History, and playlists.
- Import explicitly selected local files without silently scanning
  other users' directories or sharing them to the network. Explicitly import a
  private managed copy, so moving the original file does not break playback.
  The owner can delete that copy without touching the original or any shared
  content. Report missing/corrupt managed copies and allow reimport.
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

## Storage implementation notes

The local catalogue is a bounded, versioned file inside each identity's own
storage. Local imports use random private blob IDs (not network content IDs),
bounded range reads, and an intention persisted before the first piece. The
completed entry is published only after the stored size and completeness have
been confirmed. Failed/interrupted imports and explicit local deletion keep
retriable cleanup intentions. A malformed catalogue is not reset silently;
the cleanup namespace excludes content-addressed shared blobs. A possibly
committed publication whose acknowledgment is lost is reread before cleanup.

Playlists, favorites and recent playback positions are local to the identity.
A playback position is bound to the exact content revision, not only the
logical cloud item. Channel projection uses the same admitted feed as the
existing UI, retains the signed-post context and continues across pages with
no media. The feed's own subscription and visibility policy still applies.
The local history never grants access to an unavailable cloud or channel row.

## Library UI baseline

The menu now routes to separate Video and Music screens. Both expose source
categories, title/channel search, favorites, recent playback and playlists.
Local imports use the system picker and an opened range source (not a whole
file allocation). Playlist creation, additions, renames, reordering and
deletion are persisted; concurrent appends are serialized and edits reject a
stale base. Playback re-resolves cloud and signed channel rows before opening,
and waits for requested content with a cancellable UI. A channel wait expires
on inactivity, not simply because the file is large; stopping the wait does
not cancel a shared background transfer. The player's position is recorded
after applying resume, and a completed playlist item advances to the next.
Identity changes retire both the player and playlist dialogs.

This baseline does not yet qualify the platform codec matrix, advanced
playback controls, track/subtitle selection, music queue modes or creator
workflow. Those are separate release gates, not asserted by the library UI
tests.

## Playback controls

The common player has a settings dialog for actual playback rate
(0.5–2x), per-player volume where supported, enumerated audio tracks
and textual SRT/WebVTT subtitles. Native video rate uses the audio clock or
an anchored rate-adjusted silent clock. Volume is a native per-player gain,
not a change to system audio. The platform track selection is read back
after a command; an unconfirmed optional change is reported without ending
playback. The viewer can expand the video within the app and load UTF-8
subtitles from a local file. Captions are bounded and rendered as text over
the current playback position, independent of the decoder. A playlist
completion event is deferred while the settings dialog or subtitle picker
owns focus.

This slice uses video_player 2.13 audio-track APIs on supported platforms
and a new additive Veil native volume symbol. macOS engine provenance was
verified against the current source digest, 108 required symbols matched,
and a real native player accepted/rejected the expected gain values without
opening a microphone or speaker. The native WebM multi-track demux,
embedded captions, broad desktop codec support and persistent/creator
subtitle associations still require qualification. The current expanded
view is in-app, not a system window-mode change.
