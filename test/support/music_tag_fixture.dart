import 'dart:convert';
import 'dart:typed_data';

Uint8List taggedMp3({
  String title = 'Track name',
  String artist = 'Альфа',
  String album = 'Album One',
  String genre = 'Jazz',
}) {
  List<int> synchsafe(int n) => [
    (n >> 21) & 127,
    (n >> 14) & 127,
    (n >> 7) & 127,
    n & 127,
  ];
  List<int> frame(String key, String value) {
    final data = [3, ...utf8.encode(value)];
    return [...ascii.encode(key), ...synchsafe(data.length), 0, 0, ...data];
  }

  final body = [
    ...frame('TIT2', title),
    ...frame('TPE1', artist),
    ...frame('TALB', album),
    ...frame('TCON', genre),
    ...frame('TRCK', '3/12'),
  ];
  return Uint8List.fromList([
    ...ascii.encode('ID3'),
    4,
    0,
    0,
    ...synchsafe(body.length),
    ...body,
    0xff,
    0xfb,
    0,
    0,
  ]);
}
