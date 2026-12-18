part of 'offline.dart';

const _chunk = 512 * 1024;
const _base = '/api/history-transfer';
final _hash = RegExp(r'^[0-9a-f]{64}$');
final _job = RegExp(r'^[0-9a-f]{32}$');

extension OfflineFiles on OfflineShelf {
  Future<Uint8List> attachment(OfflineEntry entry, Json file) =>
      library._serial(() async {
        final digest = str(file['digest']), size = file['bytes'];
        _require(
          _hash.hasMatch(digest) && size is int && size > 0 && size <= 20 * mib,
        );
        final raw = await _call('get', {'id': entry.id});
        _require(raw is Map && raw['header'] == entry.header && !entry.damaged);
        final records = rows(
          jsonDecode(utf8.decode((raw as Map)['body'] as Uint8List)),
        );
        _require(
          records
              .expand((r) => [r, ...rows(r['steps'])])
              .expand((m) => rows(m['attachments']))
              .any((f) => jsonEncode(f) == jsonEncode(file)),
        );
        final out = BytesBuilder(copy: false);
        while (out.length < size) {
          final part = await _call('block', {
            'id': entry.id,
            'version': digest,
            'index': out.length ~/ _chunk,
          });
          _require(
            part is Uint8List &&
                part.length == min(_chunk, (size as int) - out.length),
          );
          out.add(part as Uint8List);
        }
        final bytes = out.takeBytes();
        _require(sha256.convert(bytes).toString() == digest);
        return bytes;
      });
}

// The archive stores only locally constructed references. No descriptor URL,
// path, cursor, or remote request can be executed by the disconnected reader.
class OfflineTransfer {
  OfflineTransfer(this.shelf, this.s, this.current, this.progress);
  final OfflineShelf shelf;
  final Snapshot s;
  final bool Function() current;
  final void Function(String) progress;
  Transport get io => shelf.library.io;
  late final String _id = _digest('session:${s.binding}');
  late final String _cache = jsonEncode([
    s.deep ? s.chat.entry.id : 'codex',
    s.chat.entry.host,
    s.chat.id,
  ]);
  final _refs = <(String, int), Json>{};
  int get count => _refs.length;
  String _transfer = '', _source = '';
  String? _prior;
  Uint8List? _state;
  void _guard([bool ok = true]) {
    if (!ok || !current()) throw StateError('附件来源、内容或会话已变化，原副本保留');
  }

  bool _matches(Json item) =>
      item['sessionId'] == s.chat.id &&
      item['client'] == s.chat.entry.family &&
      item['host'] == s.chat.entry.host &&
      item['entry'] == (s.deep ? s.chat.entry.id : s.chat.entry.host) &&
      item['archived'] ==
          (s.meta['archived'] == true || s.chat.row['archived'] == true) &&
      item['cacheSessionId'] == _cache &&
      _hash.hasMatch(str(item['id']));

  Future<Json> _read(String path) async {
    _guard();
    final data = await io.request('$_base/$path');
    _guard();
    return data;
  }

  Future<String> _catalog() async {
    var cursor = 0;
    String? match;
    for (var page = 0; page < 2000; page++) {
      final result = await _read('catalog?cursor=$cursor');
      final sessions = rows(result['sessions']);
      _guard(
        result['sessions'] is List &&
            sessions.length == (result['sessions'] as List).length,
      );
      for (final item in sessions.where(_matches)) {
        _guard(match == null);
        match = item['id'];
      }
      final next = result['nextCursor'];
      if (next == null) {
        if (match == null) throw StateError('传输目录中未找到原会话，可仅保存消息');
        return match;
      }
      _guard(sessions.isNotEmpty && next == '${cursor + sessions.length}');
      cursor += sessions.length;
    }
    throw StateError('传输目录过长');
  }

  Future<Uint8List?> _pending() async =>
      await shelf._call('pending', {'id': _id}) as Uint8List?;
  Future<void> _same() async {
    final live = (await shelf._list()).where((e) => e.id == _id).singleOrNull;
    final state = await _pending();
    _guard(
      live?.header == _prior &&
          (state == null
              ? _state == null
              : _state != null && utf8.decode(state) == utf8.decode(_state!)),
    );
  }

  Future<void> _checkpoint(String job) => shelf.library._serial(() async {
    await _same();
    final data = utf8.encode(jsonEncode({'source': _source, 'job': job}));
    _guard(await shelf._call('checkpoint', {'id': _id, 'data': data}) == true);
    _state = data;
  });

  Future<void> _start() async {
    progress('正在核对附件来源…');
    _source = await _catalog();
    await shelf.library._serial(() async {
      _prior = (await shelf._list())
          .where((e) => e.id == _id)
          .singleOrNull
          ?.header;
      _state = await _pending();
    });
    if (_state != null) {
      final saved = obj(jsonDecode(utf8.decode(_state!)));
      _transfer = str(saved['job']);
      if (saved['source'] != _source || !_job.hasMatch(_transfer)) {
        throw StateError('上次清单回执未确认或来源变化，未重新请求。核对后可选择「重新准备附件」。');
      }
      return;
    }
    await _checkpoint('');
    _guard();
    try {
      final ack = await io.request('$_base/manifest', {
        'ids': [_source],
      });
      _transfer = str(ack['id']);
      _guard(
        _job.hasMatch(_transfer) &&
            ack['status'] == 'preparing' &&
            ack['sessionCount'] == 1 &&
            ack['estimate'] == false,
      );
      await _checkpoint(_transfer);
    } catch (_) {
      throw StateError('清单回执未确认，不会自动重试。核对后可选择「重新准备附件」。');
    }
  }

  Future<List<Json>> _manifest() async {
    final items = <Json>[];
    var cursor = 'a0', polls = 0;
    progress('正在准备附件清单…');
    while (true) {
      final page = await _read('manifest?id=$_transfer&cursor=$cursor');
      _guard(
        page['id'] == _transfer &&
            page['estimate'] == false &&
            page['sessionCount'] == 1 &&
            page['failedSessions'] == 0,
      );
      if (page['status'] == 'preparing' && cursor == 'a0' && polls++ < 120) {
        await Future<void>.delayed(const Duration(milliseconds: 750));
        continue;
      }
      _guard(page['status'] == 'ready' && page['items'] is List);
      final batch = rows(page['items']);
      _guard(
        batch.length == (page['items'] as List).length &&
            batch.length <= 60 &&
            items.length + batch.length <= 10000,
      );
      for (final item in batch) {
        final session = obj(item['session']);
        _guard(
          item['kind'] == 'attachment' &&
              _matches(session) &&
              session['id'] == _source &&
              item['cacheSessionId'] == _cache &&
              _hash.hasMatch(str(item['id'])) &&
              _hash.hasMatch(str(item['version'])) &&
              item['chunkBytes'] == _chunk,
        );
        items.add(item);
      }
      if (page['nextCursor'] == null) return items;
      final next = str(page['nextCursor']);
      _guard(
        batch.isNotEmpty &&
            RegExp(r'^a[0-9]{1,15}$').hasMatch(next) &&
            int.parse(next.substring(1)) > int.parse(cursor.substring(1)),
      );
      cursor = next;
    }
  }

  Future<Uint8List> _download(
    Json item,
    int index,
    int length,
    String digest,
  ) async {
    final offset = index * _chunk;
    final response = await (io as BinaryTransport).download(
      '$_base/content?id=$_transfer&item=${item['id']}&offset=$offset&length=$length',
    );
    if (!current() ||
        response.status != 206 ||
        response.length != length ||
        response.etag != '"sha256-${item['version']}"' ||
        response.chunkHash != digest ||
        response.contentRange !=
            'bytes $offset-${offset + length - 1}/${item['bytes']}') {
      await response.data.listen(null).cancel();
      throw StateError('附件分块回执不一致，已停止读取');
    }
    final data = BytesBuilder(copy: false);
    await for (final block in response.data) {
      _guard(data.length + block.length <= length);
      data.add(block);
    }
    final part = data.takeBytes();
    _guard(part.length == length && sha256.convert(part).toString() == digest);
    return part;
  }

  Future<void> _file(Json item) async {
    final total = item['bytes'] as int, version = str(item['version']);
    final chunks = rows(item['chunks']);
    final out = BytesBuilder(copy: false);
    _guard(
      item['chunks'] == null || chunks.length == (total + _chunk - 1) ~/ _chunk,
    );
    for (int i = 0; out.length < total; i++) {
      final length = min(_chunk, total - out.length);
      final piece = chunks.isEmpty
          ? await _read('chunk?id=$_transfer&item=${item['id']}&index=$i')
          : chunks[i];
      final digest = str(piece['sha256']);
      _guard(
        piece['bytes'] == length &&
            piece['offset'] == out.length &&
            piece['index'] == i &&
            _hash.hasMatch(digest),
      );
      final ref = {'id': _id, 'version': version, 'index': i};
      Uint8List? part;
      try {
        part = await shelf.library._serial(
          () async => await shelf._call('block', ref) as Uint8List?,
        );
      } catch (_) {
        await shelf._guard();
      }
      _guard();
      if (part == null ||
          part.length != length ||
          sha256.convert(part).toString() != digest) {
        final fresh = await _download(item, i, length, digest);
        await shelf.library._serial(() async {
          await _same();
          _guard(await shelf._call('stage', {...ref, 'data': fresh}) == true);
        });
        part = fresh;
      }
      out.add(part);
      progress('附件 ${count + 1} · ${(out.length * 100 / total).floor()}%');
    }
    _guard(sha256.convert(out.takeBytes()).toString() == version);
  }

  Future<void> run(List<Json> messages, {bool restart = false}) async {
    final withFiles = messages
        .where((r) => rows(r['attachments']).isNotEmpty)
        .toList();
    if (withFiles.isEmpty) return;
    if (restart) {
      await shelf.library._serial(() async {
        _guard();
        _guard(await shelf._call('reset', {'id': _id}) == true);
      });
    }
    await _start();
    final byKey = <String, List<Json>>{};
    for (final item in await _manifest()) {
      byKey.putIfAbsent(str(item['key']), () => []).add(item);
    }
    int total = 0;
    for (final message in withFiles) {
      final key = str(message['key']),
          turn = str(message['turnId']),
          version = str(message['version']);
      if (turn.isEmpty ||
          !RegExp(r'^[a-f0-9]{24}$').hasMatch(version) ||
          message['interaction'] == 'response') {
        continue;
      }
      final files = rows(message['attachments']);
      for (final (i, file) in files.indexed) {
        final field = [
          'uploadId',
          'desktopId',
          'path',
        ].where((k) => str(file[k]).isNotEmpty).firstOrNull;
        if (field == null ||
            file['type'] == 'toolImage' &&
                (field != 'desktopId' || !_hash.hasMatch(str(file[field]))) ||
            !validFileName(str(file['name'])) ||
            files.where((f) => f[field] == file[field]).length != 1) {
          continue;
        }
        final candidates = (byKey[key] ?? [])
            .where(
              (item) =>
                  item['recordKey'] == key &&
                  item['recordVersion'] == version &&
                  item['turnId'] == turn &&
                  item[field] == file[field] &&
                  item['attachmentKey'] == file[field] &&
                  item['name'] == file['name'] &&
                  ['original', 'thumb'].contains(item['variant']),
            )
            .toList();
        final originals = candidates
            .where((a) => a['variant'] == 'original')
            .toList();
        final item = (originals.isEmpty ? candidates : originals).singleOrNull;
        if (item == null) continue;
        if (file['type'] == 'toolImage' && item['variant'] == 'original') {
          _guard(item['version'] == file['desktopId']);
        }
        final size = item['bytes'];
        if (size is! int ||
            size <= 0 ||
            size > 20 * mib ||
            total + size > 100 * mib) {
          continue;
        }
        total += size;
        await _file(item);
        _refs[(key, i)] = {
          'digest': item['version'],
          'bytes': size,
          'thumb': item['variant'] == 'thumb',
          'image': [
            'image/png',
            'image/jpeg',
            'image/webp',
            'image/gif',
          ].contains(item['mime']),
        };
      }
    }
  }

  void _attach(Json record) {
    for (final (i, file) in rows(record['attachments']).indexed) {
      final ref = _refs[(str(record['key']), i)];
      if (ref != null) file.addAll(ref);
    }
  }
}
