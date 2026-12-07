# Windows video player — pinned local adaptation

Based on the BSD-3-Clause pub.dev archive `video_player_win 3.3.2`,
SHA-256 `4a7241f37439edca261c93034c5325edf402b39194e845ad8f7480e428c3de2f`.
Upstream: https://github.com/jakky1/video_player_win. LICENSE is unchanged.
The package is kept locally to expose actual Media Foundation audio streams
through the current video_player audio-track API and to acknowledge native
control failures, without bundling a codec stack or requiring codec packs.
