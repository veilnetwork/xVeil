import 'display_text.dart';

/// Longest name we accept or produce, in UTF-16 code units.
///
/// The common filesystem limit is 255 BYTES per component, which for non-Latin
/// names is fewer characters than this — so the leaf is additionally trimmed
/// to fit when encoded. This bound is the cheap one, applied first so a
/// megabyte of name never reaches the encoder.
const int maxFileNameChars = 255;

/// Bytes a single path component may occupy on the filesystems we target.
const int maxFileNameBytes = 255;

/// Path separators and control characters forbidden in a plain file label.
final RegExp fileSeparatorOrControl = RegExp(r'[/\\]|[\x00-\x1f\x7f]');

/// True when [name] is a plain filename: no path in it, nothing a shell or a
/// filesystem reads as structure, and not one of the directory aliases.
///
/// Deliberately strict about `\` as well as `/`: it is a separator on Windows,
/// and a name carrying one is either hostile or already broken on half the
/// platforms this runs on.
bool isSafeFileLabel(String name) {
  if (name.isEmpty || name.length > maxFileNameChars) return false;
  if (name != name.trim()) return false;
  if (name == '.' || name == '..') return false;
  if (invisibleOrReordering.hasMatch(name)) return false;
  return !fileSeparatorOrControl.hasMatch(name);
}
