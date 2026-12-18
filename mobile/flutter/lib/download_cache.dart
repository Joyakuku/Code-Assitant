part of 'offline.dart';

// Only completed ranges can advance a checkpoint. A restarted reader still
// needs a matching remote ETag and a complete local digest before export.
class DownloadCache {
  DownloadCache(this.shelf, String binding, String route)
    : _id = _digest(jsonEncode(['download-v1', binding, route]));
  final OfflineShelf shelf;
  final String _id;
  Future<Object?> _call(String op, [Json args = const {}]) => shelf.library
      ._serial(() => shelf._call(op, {'id': _id, 'download': true, ...args}));
  Future<void> clear() async {
    _require(await _call('drop') == true);
  }

  Future<({int offset, String tag})?> resume(int size) async {
    try {
      final raw = await _call('pending') as Uint8List?;
      if (raw == null) return null;
      final data = obj(jsonDecode(utf8.decode(raw)));
      final offset = data['offset'], tag = str(data['tag']);
      _require(
        data['size'] == size &&
            offset is int &&
            offset > 0 &&
            offset < size &&
            offset % (8 * _chunk) == 0 &&
            RegExp(r'^"(?:sha256-)?[a-f0-9]{64}"$').hasMatch(tag),
      );
      return (offset: offset as int, tag: tag);
    } catch (_) {
      await clear();
      return null;
    }
  }

  Future<void> save(
    String tag,
    int offset,
    Uint8List bytes,
    int total,
    void Function() check,
  ) async {
    _require(
      offset % (8 * _chunk) == 0 &&
          bytes.length == 8 * _chunk &&
          offset + bytes.length < total,
    );
    for (int pos = 0; pos < bytes.length; pos += _chunk) {
      check();
      _require(
        await _call('stage', {
              'version': _digest(tag),
              'index': (offset + pos) ~/ _chunk,
              'data': Uint8List.sublistView(bytes, pos, pos + _chunk),
            }) ==
            true,
      );
    }
    check();
    _require(
      await _call('checkpoint', {
            'data': utf8.encode(
              jsonEncode({
                'tag': tag,
                'offset': offset + bytes.length,
                'size': total,
              }),
            ),
          }) ==
          true,
    );
  }

  Stream<Uint8List> restore(
    String tag,
    int offset,
    void Function() check,
  ) async* {
    for (int pos = 0; pos < offset; pos += _chunk) {
      check();
      final data = await _call('block', {
        'version': _digest(tag),
        'index': pos ~/ _chunk,
      });
      _require(data is Uint8List && data.length == _chunk);
      check();
      yield data as Uint8List;
    }
  }
}
