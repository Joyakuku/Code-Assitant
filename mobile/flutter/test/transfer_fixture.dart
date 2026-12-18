import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:code_assistant/transport.dart';
import 'archive_fixture.dart';
import 'fixture.dart';
import 'project_fixture.dart';

class TransferFixture extends ArchiveFixture {
  TransferFixture() {
    content = base64Decode(samplePng);
    messages.first.addAll({
      'version': version,
      'turnId': 't1',
      'attachments': [
        {'name': '项目概览.png', 'uploadId': second, 'type': 'image'},
      ],
    });
  }
  static const step = 524288;
  final parts = <String, Uint8List>{};
  final offsets = <int>[];
  final native = PrivateTransport();
  bool device = false;
  String fault = '', client = 'codex', host = 'local';
  Future<void> Function()? beforeBytes;
  String get digest =>
      fault == 'whole' ? '9' * 64 : sha256.convert(content).toString();
  Json get session => {
    'id': 'c' * 64,
    'entry': client == 'codex' ? host : client,
    'client': client,
    'host': host,
    'sessionId': first,
    'cacheSessionId': jsonEncode([client, host, first]),
    'archived': false,
  };
  Uint8List piece(int n) => Uint8List.sublistView(
    content,
    n * step,
    min((n + 1) * step, content.length),
  );
  Json chunk(int i) => {
    'sha256': sha256.convert(piece(i)).toString(),
    'index': i,
    'offset': i * step,
    'bytes': piece(i).length,
  };
  Json get item => {
    'id': 'd' * 64,
    'session': fault == 'host' ? {...session, 'host': cli} : session,
    'cacheSessionId': session['cacheSessionId'],
    'kind': 'attachment',
    'key': 'user',
    'recordKey': 'user',
    'turnId': fault == 'turn' ? 'other' : 't1',
    'recordVersion': fault == 'version' ? '0' * 24 : version,
    'attachmentKey': second,
    'uploadId': fault == 'wrong id' ? first : second,
    'name': '项目概览.png',
    'mime': 'image/png',
    'variant': fault == 'thumb' ? 'thumb' : 'original',
    'version': digest,
    'bytes': fault == 'large' ? 21000000 : content.length,
    'chunkBytes': step,
    if (fault != 'chunk api')
      'chunks': [for (int i = 0; i * step < content.length; i++) chunk(i)],
  };
  @override
  Future<Object?> archiveRequest(Json request) async {
    if (device) return native.archiveRequest(request);
    final path = "${request['host']}/${request['owner']}/${request['id']}/";
    final block = "$path${request['version']}/${request['index']}";
    switch (request['op']) {
      case 'reset':
        parts.remove('${path}pending');
        return true;
      case 'pending':
        return parts['${path}pending'];
      case 'checkpoint':
        parts['${path}pending'] = request['data'];
        return true;
      case 'block':
        return parts[block];
      case 'stage':
        parts[block] = request['data'];
        return true;
      case 'put':
        if (request['replaceParts'] == true) {
          parts.removeWhere(
            (k, v) =>
                k.startsWith(path) &&
                !(request['versions'] as List).contains(k.split('/')[3]),
          );
        }
      case 'forget':
        parts.removeWhere((k, v) => k.startsWith("${request['host']}/"));
      case 'drop':
        parts.removeWhere((k, v) => k.startsWith(path));
        if (request['download'] == true) return true;
    }
    return super.archiveRequest(request);
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    if (!path.startsWith('/api/history-transfer/')) {
      return super.request(path, body);
    }
    calls.add(path);
    if (offline) throw TimeoutException('offline');
    final uri = Uri.parse(path), q = uri.queryParameters;
    final meta = {'id': 'e' * 32, 'estimate': false, 'sessionCount': 1};
    switch (uri.pathSegments.last) {
      case 'catalog':
        if (q['cursor'] == '0') {
          return {
            'sessions': [
              {...session, 'sessionId': second},
            ],
            'nextCursor': '1',
          };
        }
        return {
          'sessions': [session, if (fault == 'duplicate') session],
        };
      case 'manifest':
        if (body != null) {
          writes.add(path);
          bodies.add(body);
          if (fault == 'lost') throw TimeoutException('lost');
          return {...meta, 'status': 'preparing'};
        }
        if (q['id'] != meta['id']) throw StateError('wrong job');
        return {
          ...meta,
          'failedSessions': 0,
          'status': 'ready',
          'items': [item, if (fault == 'ambiguous') item],
          if (fault == 'loop') 'nextCursor': 'a0',
        };
      case 'chunk':
        return chunk(int.parse(q['index']!));
      default:
        throw StateError(path);
    }
  }

  @override
  Future<BinaryResponse> download(
    String path, {
    String? range,
    String? ifRange,
  }) async {
    if (!path.startsWith('/api/history-transfer/content?')) {
      if (fault == 'disconnect' && ifRange != null) {
        throw TimeoutException('lost');
      }
      return super.download(path, range: range, ifRange: ifRange);
    }
    calls.add(path);
    final q = Uri.parse(path).queryParameters;
    final offset = int.parse(q['offset']!), length = int.parse(q['length']!);
    offsets.add(offset);
    await beforeBytes?.call();
    if (offline || fault == 'interrupt' && offset > 0) {
      throw TimeoutException('interrupted');
    }
    final data = piece(offset ~/ step);
    if (q['id'] != 'e' * 32 || q['item'] != 'd' * 64 || data.length != length) {
      throw StateError(path);
    }
    return BinaryResponse(
      fault == 'status' ? 200 : 206,
      length,
      fault == 'etag' ? 'invalid' : '"sha256-$digest"',
      fault == 'range'
          ? 'wrong'
          : 'bytes $offset-${offset + length - 1}/${content.length}',
      Stream.value(fault == 'data' ? [1, 2] : data),
      chunkHash: fault == 'hash' ? '0' * 64 : sha256.convert(data).toString(),
    );
  }
}
