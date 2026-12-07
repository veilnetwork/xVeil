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

## Music and playlist queue

Music now plays the selected set in its library/playlist order, starting
at the explicitly chosen item; video playlists use the same queue. Normal
previous/next controls are separate from automatic completion. Repeat-one
replays only on natural completion, repeat-all wraps, and shuffle initially
keeps the selected track first. Enabling shuffle during a queue edit mixes
its upcoming suffix without moving the current item. Disabling it keeps
the explicit edited order for the rest of that queue.

Advanced settings expose repeat, shuffle and sorting. The item menu can
append a file or schedule it next, and both the active player and a saved
queue can reorder, remove or select entries. Preferences and exact
content-revision queue references are persisted separately for music and
video in the identity's catalogue. A queue is limited to 2,000 entries with
an explicit message rather than silently dropping the rest. Resume checks
the current source projection and never substitutes a replacement cloud
revision or bypasses a channel's admission. Finished queues are cleared;
closed/incomplete queues remain resumable. No queue operation deletes an
original or grants network-serving permission.

Queue qualification: navigation, shuffle, repeat modes, saved order,
atomic add/next, old-catalogue defaults and native encrypted reopen are
tested. A widget regression exercised actual route transitions, previous
player retirement, editing/jumping and wrapping to the first remaining
entry on completion. Playback currently remains an owned player route;
background/minimized music playback and rich album/artist metadata are
not claimed by this slice.

## Video creator tools and signed supplements

Video Studio uses the current identity's member channels and their existing
publication ACL. A video can be published, scheduled, edited or withdrawn
using the same signed publication lifecycle as the channel. Upload requires
one primary video in the studio. Optional cover is regenerated as a bounded
PNG (512 pixels, 64 kB), subtitle supplements are validated UTF-8 SRT or VTT,
and tags are readable hashtags in the signed body. No new wire fields or
central upload service are required. Supplements are ordinary signed media
references with distinct kinds; ambiguous multi-video associations and
retention-hidden media do not receive a supplement projection. The library
does not show cover or subtitle references as separate videos.

The Video library exposes tags, the actual publication title, a details
view, comments, reactions and the channel. Decoder filenames remain distinct
from display titles. Cover and subtitle loading is scoped to the current
admitted post and identity, with bounded storage reads and cancellable
network waits. The selected subtitle is retrieved only on demand; closing
the player retires the selection and discards late results.

Qualification: Unicode tag normalization, old media reference codec,
retention and association checks, generated PNG, current-authority checks
for held subtitles, actual signed creator-composer publication and player
retirement during a deferred subtitle selection. These tests do not qualify
native multi-track or broad desktop codecs.

## Windows system playback

Windows registers the pinned BSD-3-Clause `video_player_win 3.3.2` platform
implementation, using the OS Media Foundation decoder rather than adding a
bundled LGPL codec stack. The shared loopback response explicitly forbids
HTTP caching, and controller initialization is accepted only when the
platform actually reports it initialized. The WebM native branch is retained.
The pinned Windows backend was subsequently adapted locally to expose
Media Foundation audio-track enumeration and actual selection through
the current platform API. See the qualification below.

On the owner's Windows 11 stand (all new build and fixture files on Y:), a
separate release-mode Flutter probe with the actual shared loopback range
server played synthetic H.264/AAC MP4, MP3, and FLAC on Media Foundation;
position advanced, seek to 3 s and 1.5x rate advanced to 4.62–4.72 s within
1.2 s, and all three sources closed. Opening took 60–163 ms on the final
probe. Earlier all-silent FLAC produced one raw position beyond duration;
the official controller clamps display position, but this is not evidence
of correct FLAC seeking for all encodings. No codec installers were run,
no microphone was used, and the runner exited. This is backend
qualification, not yet full xVeil physical playback qualification. The
31 focused player, library and range-server regressions passed.

## Music tags and categories

The music library now uses title, artist, album, genre and track number
when the bytes actually contain them. Device imports index the newly
stored private copy; an advanced action indexes already-held cloud or
channel tracks, never downloads a remote library to read tags. Tags are
local, revision-bound derived data; replacing the cloud content invalidates
its old metadata, and deleting a local import removes its metadata too.
The original filename still determines the playback MIME. Artist, album
and genre filters, search, sorting, playlist labels and playback titles use
the metadata. The optional tag index is bounded without blocking playback.

Readers use at most 1 MiB of tag data plus a small header budget and a finite
read deadline. ID3v2/v1, FLAC comments, Ogg Opus/Vorbis comments, M4A metadata
and WAV INFO are parsed without decoding audio or spilling plaintext.
Unsupported/malformed tags leave the file name available. Cover/audio
blocks are skipped by offsets when the container permits.

Five independently encoded FFmpeg fixtures (MP3, FLAC, Opus, M4A, WAV)
returned their actual tags, reading 146–265 bytes per fixture. Regression
tests cover Unicode, bounds, large FLAC picture skipping, actual local
import, held-only remote indexing, source revision replacement, category
selection and native encrypted catalogue reopen. There is no external
music metadata lookup.

## Minimized music player

Music uses an identity-owned panel within the music library. Its full and
compact presentations share the same player, so minimizing does not reopen
the file, reset the clock, or create another native decoder. While compact,
the library can be searched and filtered, queue items can be selected, and
a different selection replaces the previous queue only after retiring its
player. The mini-player exposes previous/next, play/pause and close; the
expanded presentation retains the timeline, settings and queue editing.
Leaving the music destination or locking/switching the identity retires
the panel and its playback claim. This is in-library minimization, not a
promise of playback over the system lock screen.

Twenty player/library regressions pass, including minimize/expand without
decoder recreation, queue advance while minimized, switching to an item
outside the current queue, and synchronous privacy-cover retirement.

## Optional Linux system decoder and background music

Linux builds an optional system-media module when the distribution
GStreamer development libraries are available (the release runners install
those headers). The executable loads that module from its own installed
bundle only. It does not link the main runner to GStreamer or redistribute
GStreamer/libav codecs. A missing module or missing runtime libraries leaves
the previous native WebM path available; users of a minimal Linux install
can install their distribution's GStreamer base/good plugins and, if they
need the additional formats, its libav plugin. Existing native playback
is not removed. The optional module uses an owned loopback source, bounded
RGBA textures, actual audio track enumeration/selection and embedded text
track selection through the installed decoder. External SRT/VTT still works
and the app selects at most one caption source.

On Ubuntu 22.04 x64 with GStreamer 1.20 and the pinned Flutter 3.44 engine,
native component probes decoded an MP4 with two audio tracks and one
embedded text track, MP3 and FLAC. The initial probe found and corrected a
seek/rate race (an asynchronous seek's old position was accidentally sent
back to the decoder by an immediately following rate change). An actual
release-mode Flutter/GTK probe using the same module and Dart range server
then opened all three formats, confirmed both selected audio and embedded
caption tracks on MP4, advanced and sought every file, and closed all
players. The test used synthetic fixtures and a null audio sink, not user
content. The Linux UI/control adapter also has lifecycle and rejected
creation regressions.

Advanced music settings optionally allow continuing when the app is
backgrounded, subject to OS policy and process lifetime. This is disabled
by default. A native player pauses/resumes with app visibility when the
option is off; the platform player uses the corresponding system plugin
option. Identity lock/switch always retires playback, even when background
music is enabled. The option does not promise playback after Android or
another OS has terminated the app.


## Windows native track selection

The Windows backend is now a local BSD-preserving adaptation of the exact
3.3.2 package. It queries the actual Media Foundation audio streams and
their selected state, changes the selection only among audio streams,
applies it and reads it back; native control errors are returned rather
than reported as successes. It acknowledges rate/seek/volume failures
and handles a rejected open without a duplicate completion. The native
selection uses the stream's actual language when reported by the OS.

On Windows 11, the release-mode probe opened an MP4 with English and
Russian audio, switched away from the default selected track and back,
confirmed both selection changes, sought and changed playback rate.
A deliberately invalid MP4 failed visibly, then MP3 and FLAC opened and
played in the same process. All runs exited, and all new stand files
were on Y:. The stand did not install additional codecs. Windows
embedded text tracks are not claimed by this backend; supplied SRT/VTT
captions remain available.
