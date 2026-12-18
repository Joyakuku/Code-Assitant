import 'dart:async';
import 'dart:math';
import 'dart:typed_data';
import 'package:code_assistant/documents.dart';
import 'package:code_assistant/transport.dart';
import 'package:crypto/crypto.dart';
import 'project_fixture.dart';

class TestDocument implements Document {
  TestDocument(this.name, this.bytes, {int? length})
    : size = length ?? bytes.length;
  @override
  final String name;
  @override
  final int size;
  final Uint8List bytes;
  int pos = 0;
  bool closed = false;
  @override
  Future<Uint8List> read(int count) async {
    if (closed) throw StateError('closed');
    final start = pos;
    pos = min(pos + count, bytes.length);
    return Uint8List.sublistView(bytes, start, pos);
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}

class FileFixture extends ProjectFixture implements BinaryTransport {
  final uploads = <String, Json>{};
  final posted = <String>[], ranges = <String?>[], validators = <String?>[];
  final chunkBuffer = BytesBuilder();
  bool lostUpload = false,
      lostFinish = false,
      nameConflict = false,
      wrongRange = false,
      badDigest = false,
      badReceipt = false,
      replaceReference = false,
      changedTag = false;
  int policy = 20;
  String? watchVersion;
  String uploadVersion = '9' * 24;
  Uint8List content = Uint8List.fromList('Atlas project'.codeUnits);
  List<int> chain = Uint8List(32);
  @override
  Future<Json> request(String path, [Json? body]) async {
    final uri = Uri.parse(path), q = uri.queryParameters;
    if (uri.path.endsWith('/draft-upload')) {
      calls.add(path);
      return uploads[q['id']] ?? {};
    }
    if (path == '/api/file-transfer') return {'clickDownloadMiB': policy};
    if (uri.path.endsWith('/workspace/info') ||
        uri.path.endsWith('/workspace/download')) {
      calls.add(path);
      final file = q['path']!;
      return {
        'path': file,
        'name': file.split('/').last,
        'kind': file == 'lib' ? 'directory' : 'file',
        'size': file == 'lib' ? null : content.length,
        'absolutePath': replaceReference ? '/other/$file' : '/demo/Atlas/$file',
        'clickDownloadMiB': policy,
      };
    }
    final data = await super.request(path, body);
    if (data['meta'] != null) {
      data['meta']['uploadVersion'] = uploadVersion;
      data['sourceVersion'] = version;
    }
    if (q['mode'] == 'watch') return {'version': watchVersion ?? version};
    if (uri.path.endsWith('/delivery') && body != null) {
      messages.last['attachments'] = [
        for (final id in body['attachments'] ?? [])
          {...?uploads[id], 'type': 'file'},
        for (final ref in rows(body['references']))
          {'type': 'file', 'name': ref['path']},
      ];
    }
    return data;
  }

  @override
  Future<Json> upload(String path, Uint8List data) async {
    final uri = Uri.parse(path), q = uri.queryParameters;
    posted.add(path);
    if (uri.path.endsWith('/draft-upload')) {
      final result = uploads[q['id']!] = {
        'id': q['id'],
        'name': q['name'],
        'size': data.length,
        'image': null,
        'sha256': sha256.convert(data).toString(),
      };
      if (lostUpload) throw TimeoutException('lost');
      return badReceipt ? {...result, 'size': 0} : result;
    }
    final dest = q['path']!, op = q['uploadAction'];
    final offset = int.parse(q['offset']!);
    if (op == 'start') {
      chunkBuffer.clear();
      chain = Uint8List(32);
    }
    if (op == 'append') {
      final hash = sha256.convert(data);
      if (q['digest'] != hash.toString() ||
          offset != chunkBuffer.length ||
          data.length > mib) {
        throw StateError('bad upload');
      }
      chain = sha256.convert([...chain, ...hash.bytes]).bytes;
      chunkBuffer.add(data);
    }
    if (op == 'finish') {
      if (nameConflict) throw UploadNameConflict();
      if (q['digest'] != Digest(chain).toString()) {
        throw StateError('bad chain');
      }
      content = chunkBuffer.takeBytes();
      if (lostFinish) throw TimeoutException('lost');
    }
    return {
      'name': dest.split('/').last,
      'path': dest,
      'size': int.parse(q['total']!),
      'offset': offset + data.length + (badReceipt && op == 'append' ? 1 : 0),
      if (op == 'finish') ...{
        'existing': false,
        'sha256': sha256.convert(content).toString(),
      },
    };
  }

  @override
  Future<BinaryResponse> download(
    String path, {
    String? range,
    String? ifRange,
  }) async {
    calls.add(path);
    ranges.add(range);
    validators.add(ifRange);
    final digest = badDigest || changedTag && ifRange != null
        ? '1' * 64
        : sha256.convert(content).toString();
    final tag = path.contains('archive=1') || path.contains('download=1')
        ? '"$digest"'
        : '"sha256-$digest"';
    if (range == null) {
      return BinaryResponse(
        200,
        content.length,
        tag,
        '',
        Stream.value(content),
      );
    }
    final halves = range.substring(6).split('-');
    final start = int.parse(halves.first),
        end = min(content.length, int.parse(halves.last) + 1);
    final bytes = Uint8List.sublistView(content, start, end);
    return BinaryResponse(
      206,
      bytes.length,
      tag,
      'bytes ${wrongRange ? 1 : start}-${end - 1}/${content.length}',
      Stream.value(bytes),
    );
  }
}
