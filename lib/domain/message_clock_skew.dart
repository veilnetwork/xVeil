/// How far ahead of the RECEIVING device's own clock a message may claim to
/// have been sent and still be stored at its own word.
///
/// Five minutes is the tolerance the rest of the project already applies to a
/// stranger's stamp (`kSpacePublicClockSkew`, and `kDeviceSyncClockSkew` after
/// it) — one skew convention here, not a third one.
const Duration kMessageClockSkew = Duration(minutes: 5);
