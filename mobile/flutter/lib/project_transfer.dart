import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'documents.dart';
import 'gateway.dart';
import 'offline.dart';
import 'project.dart';
import 'transport.dart';
import 'workbench.dart';

void _require(bool ok, [String message = '项目或文件已变化，请重新核对']) {
  if (!ok) throw StateError(message);
}

class _Digest implements Sink<Digest> {
  late final input = sha256.startChunkedConversion(this);
  late Digest value;
  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
  String finish() {
    input.close();
    return value.toString();
  }
}

class DownloadInfo {
  DownloadInfo(this.path, this.directory, Json data) {
    final limit = data['clickDownloadMiB'];
    _require(
      projectPath(path) &&
          data['name'] == path.split('/').last &&
          data['path'] == path &&
          data['scope'] != 'host' &&
          data['kind'] == (directory ? 'directory' : 'file') &&
          limit is int &&
          limit > 0 &&
          limit <= 1048576 &&
          (directory
              ? data['size'] == null
              : data['size'] is int &&
                    data['size'] >= 0 &&
                    data['size'] <= 1073741824),
    );
    size = data['size'];
    explicit = directory || size! > limit * mib;
  }
  final String path;
  final bool directory;
  late final int? size;
  late final bool explicit;
  String get name => path.split('/').last + (directory ? '.zip' : '');
  String route(Chat chat) =>
      "${chat.route('workspace/download')}&path=${encode(path)}${explicit ? '&explicit=1' : ''}${directory ? '&archive=1' : ''}";
}

class ProjectTransfer {
  ProjectTransfer(this.reader, {this.progress});
  final ProjectReader reader;
  final void Function(int, int)? progress;
  BinaryTransport get binary => reader.w.io as BinaryTransport;
  Chat get chat => reader.snapshot.chat;
  bool cancelled = false, publishing = false, used = false;
  late final String pendingKey =
      'upload:${jsonEncode([reader.w.scope, reader.snapshot.binding])}';
  void check() => _require(!cancelled && reader.current, '传输已中断');
  void cancel() {
    if (!publishing) cancelled = true;
  }

  Future<int> _policy() async {
    check();
    final s = await reader.w.verifyTarget(reader.snapshot, reader.ticket);
    check();
    _require(
      s.caps['workspace'] != false && s.access['canWriteWorkspace'] != false,
    );
    final limit = (await reader.w.io.request(
      '/api/file-transfer',
    ))['clickDownloadMiB'];
    check();
    _require(limit is int && limit > 0 && limit <= 1048576);
    return (limit as int) * mib;
  }

  String _stageKey(String path) =>
      'stage:$pendingKey:${sha256.convert(utf8.encode(path))}';

  Future<String?> staged(String path) async {
    check();
    final value = await reader.w.io.read(_stageKey(path));
    check();
    return value;
  }

  Future<void> discard(
    String path,
    String marker,
  ) => reader.w.projectMutation(() async {
    await _policy();
    _require(await pending() == null && await staged(path) == marker);
    final stage = _parseStage(marker, path);
    final uri =
        "${chat.route('workspace/upload')}&path=${encode(path)}&uploadId=${stage['id']}"
        "&uploadAction=cancel&total=${stage['size']}&offset=0&digest=${'0' * 64}";
    _require(reader.w.projectWriteCurrent);
    final result = await binary.upload(uri, Uint8List(0));
    check();
    _require(result['cancelled'] == true && await staged(path) == marker);
    await reader.w.io.save(_stageKey(path), null);
  });

  Json _parseStage(String marker, String path) {
    final data = obj(jsonDecode(marker));
    _require(
      projectPath(path) &&
          data['path'] == path &&
          RegExp(
            r'^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$',
          ).hasMatch(str(data['id'])) &&
          data['size'] is int &&
          data['size'] >= 0 &&
          data['offset'] is int &&
          data['offset'] >= 0 &&
          data['offset'] <= data['size'] &&
          RegExp(r'^[a-f0-9]{64}$').hasMatch(str(data['chain'])),
    );
    return data;
  }

  Future<bool> upload(
    Document file,
    String directory,
    String name, {
    String? resumeMarker,
  }) => reader.w.projectMutation(() async {
    check();
    _require(!used);
    used = true;
    final path = directory.isEmpty ? name : '$directory/$name';
    _require(validFileName(name) && projectPath(path), '文件名或目标目录无效');
    final io = reader.w.io;
    _require(await io.read(pendingKey) == null, '请先核对上次项目上传');
    _require(file.size >= 0 && file.size <= await _policy(), '文件超过网关上传限制');
    final stageKey = _stageKey(path);
    _require(await staged(path) == resumeMarker, '上次上传尚未完成，请先核对暂存');
    final stage = resumeMarker == null ? null : _parseStage(resumeMarker, path);
    _require(
      stage == null ||
          stage['size'] == file.size && stage['source'] == file.name,
      '请选择原文件，或清除上次暂存',
    );
    final uploadId = stage?['id'] ?? uuid.v4();
    final url =
        "${chat.route('workspace/upload')}&path=${encode(path)}&uploadId=$uploadId";
    final zero = '0' * 64, empty = Uint8List(0);
    String route(String action, int offset, String digest) =>
        '$url&uploadAction=$action&total=${file.size}&offset=$offset&digest=$digest';
    Future<Json> send(
      String action,
      int offset,
      String digest,
      Uint8List data,
    ) async {
      check();
      _require(reader.w.projectWriteCurrent);
      final result = await binary.upload(route(action, offset, digest), data);
      check();
      _require(reader.w.projectWriteCurrent);
      _require(
        result['name'] == name &&
            result['path'] == path &&
            result['size'] == file.size &&
            (action == 'start' && stage != null
                ? result['offset'] is int &&
                      result['offset'] >= 0 &&
                      result['offset'] <= file.size &&
                      (result['offset'] == file.size ||
                          result['offset'] % mib == 0)
                : result['offset'] == offset + data.length),
        '无法核对上传位置',
      );
      return result;
    }

    var offset = 0;
    List<int> chain = Uint8List(32);
    Future<void> checkpoint(int end, List<int> next) async {
      check();
      final marker = jsonEncode({
        'id': uploadId,
        'source': file.name,
        'size': file.size,
        'path': path,
        'offset': offset,
        'chain': Digest(chain).toString(),
        'end': end,
        'next': Digest(next).toString(),
      });
      await io.save(stageKey, marker);
      _require(await io.read(stageKey) == marker, '未能保存上传进度');
      check();
    }

    if (stage == null) await checkpoint(0, chain);
    bool keepStage = stage != null;
    try {
      final start = await send('start', 0, zero, empty);
      final remote = start['offset'] as int;
      if (stage != null) {
        _require(
          remote == stage['offset'] || remote == stage['end'],
          '暂存位置已变化，请核对后清除暂存',
        );
      }
      final whole = _Digest();
      await for (final block in blocks(file)) {
        check();
        whole.input.add(block);
        final part = sha256.convert(block);
        final next = sha256.convert([...chain, ...part.bytes]).bytes;
        final end = offset + block.length;
        if (offset < remote) {
          if (end == remote) {
            final expected = remote == stage!['offset']
                ? stage['chain']
                : stage['next'];
            _require(
              expected == Digest(next).toString(),
              '文件内容与已上传部分不同，请重新选择原文件',
            );
          }
        } else {
          keepStage = false;
          await checkpoint(end, next);
          await send('append', offset, part.toString(), block);
        }
        chain = next;
        offset = end;
        progress?.call(offset, file.size);
      }
      final expected = whole.finish();
      _require(offset == file.size && file.size <= await _policy());
      final marker = jsonEncode({
        'path': path,
        'size': file.size,
        'sha256': expected,
      });
      await io.save(pendingKey, marker);
      _require(await io.read(pendingKey) == marker, '未能保存发布核对记录');
      bool publishable() =>
          reader.current && !cancelled && reader.w.projectWriteCurrent;
      Future<Never> abortUnsent() async {
        if (await io.read(pendingKey) == marker) {
          await io.save(pendingKey, null);
        }
        throw StateError('上传已中断');
      }

      if (!publishable()) return abortUnsent();
      await io.save(stageKey, null);
      if (!publishable()) return abortUnsent();
      publishing = true;
      final result = await send(
        'finish',
        offset,
        Digest(chain).toString(),
        empty,
      );
      _require(
        result['sha256'] == expected &&
            (!result.containsKey('existing') || result['existing'] is bool),
      );
      await io.save(pendingKey, null);
      return result['existing'] == true;
    } catch (error) {
      if (publishing && error is UploadNameConflict) {
        publishing = false;
        keepStage = false;
        await io.save(pendingKey, null);
      }
      if (publishing) throw StateError('上传结果待核对，请查询目标文件。不会自动重传');
      if (!cancelled &&
          (keepStage ||
              error is TimeoutException ||
              error is SocketException ||
              error is HttpException ||
              !reader.current)) {
        if (error is StateError && keepStage) rethrow;
        throw StateError('上传已暂停。重新选择原文件并确认后可继续');
      }
      if (reader.current && reader.w.projectWriteCurrent) {
        try {
          await binary
              .upload(route('cancel', 0, zero), empty)
              .timeout(const Duration(seconds: 4));
          await io.save(stageKey, null);
        } catch (_) {}
      }
      rethrow;
    }
  });

  Future<String?> pending() async {
    check();
    final marker = await reader.w.io.read(pendingKey);
    check();
    return marker;
  }

  Future<bool> verifyUpload(String marker) async {
    _require(await pending() == marker);
    final data = jsonDecode(marker) as Json,
        path = str(data['path']),
        size = data['size'];
    _require(
      projectPath(path) && size is int && size >= 0 && size <= await _policy(),
    );
    final response = await binary.download(
      "${chat.route('workspace/download')}&path=${encode(path)}",
      range: size > 0 ? 'bytes=0-0' : null,
    );
    final expected = size > 0 ? 1 : 0;
    var received = 0;
    await for (final bytes in response.data) {
      check();
      received += bytes.length;
      _require(received <= expected);
    }
    check();
    return received == expected &&
        response.length == expected &&
        (size > 0
            ? response.status == 206 &&
                  response.contentRange == 'bytes 0-0/$size'
            : response.status == 200) &&
        response.etag == '"sha256-${data['sha256']}"';
  }

  Future<void> acknowledge(String marker) => reader.w.projectMutation(() async {
    await reader.verify();
    _require(await pending() == marker);
    final path = str(obj(jsonDecode(marker))['path']);
    _require(projectPath(path));
    await reader.w.io.save(_stageKey(path), null);
    await reader.w.io.save(pendingKey, null);
  });

  Future<DownloadInfo> info(String path, bool directory) async {
    _require(projectPath(path));
    check();
    await reader.verify();
    check();
    final data = await reader.w.io.request(
      "${chat.route('workspace/download')}&path=${encode(path)}&info=1",
    );
    check();
    return DownloadInfo(path, directory, data);
  }

  Future<bool> download(
    DownloadInfo expected,
    Future<bool> Function(File, String) save,
  ) async {
    check();
    _require(!used);
    used = true;
    final verified = await info(expected.path, expected.directory);
    _require(
      verified.size == expected.size && verified.explicit == expected.explicit,
    );
    final w = reader.w;
    final shelf =
        verified.size != null && verified.size! > 4 * mib && w.archiveAvailable
        ? await w.library.shelf(w.host, scope: w.scope)
        : null;
    check();
    final cache = shelf == null
        ? null
        : DownloadCache(shelf, reader.snapshot.binding, verified.route(chat));
    try {
      return await verifiedDownload(
        binary,
        verified.route(chat),
        expected.size,
        cache: cache,
        check: check,
        progress: progress,
        consume: (file) async {
          await reader.verify();
          check();
          return await save(file, verified.name);
        },
      );
    } finally {
      if (cancelled && reader.current) await cache?.clear();
    }
  }
}

// Shared by project downloads and authenticated reply files. Never expose
// partial bytes to the preview or the system document picker.
Future<T> verifiedDownload<T>(
  BinaryTransport binary,
  String route,
  int? size, {
  required void Function() check,
  void Function(int, int)? progress,
  required Future<T> Function(File) consume,
  void Function(String)? onVerified,
  DownloadCache? cache,
}) async {
  final temp = await AndroidDocument.staging();
  try {
    final file = File('${temp.path}/verified');
    final output = await file.open(mode: FileMode.write);
    try {
      final hash = _Digest();
      int offset = 0;
      int? total = size;
      String? tag;
      final previous = cache == null ? null : await cache.resume(size!);
      if (previous != null) {
        tag = previous.tag;
        offset = previous.offset;
        check();
        progress?.call(offset, size!);
      }
      var restored = previous == null;
      do {
        check();
        final range = total == 0
            ? null
            : 'bytes=$offset-${offset + 4 * mib - 1}';
        final response = await binary.download(
          route,
          range: range,
          ifRange: tag,
        );
        final match = RegExp(
          r'^bytes (\d+)-(\d+)/(\d+)$',
        ).firstMatch(response.contentRange);
        final body = response.data;
        var received = 0;
        final validTag = RegExp(
          r'^"(?:sha256-)?[a-f0-9]{64}"$',
        ).hasMatch(response.etag);
        final length = response.length;
        final end = offset + length;
        final bound = match == null ? 0 : int.tryParse(match[3]!) ?? 0;
        if (!validTag ||
            tag != null && response.etag != tag ||
            (range == null
                ? response.status != 200 || length != 0
                : response.status != 206 ||
                      length <= 0 ||
                      length > 4 * mib ||
                      match == null ||
                      match[1] != '$offset' ||
                      match[2] != '${end - 1}' ||
                      bound < end ||
                      bound > 1073741824 ||
                      total != null && total != bound)) {
          await body.listen(null).cancel();
          await cache?.clear();
          throw StateError('下载版本、大小或范围已变化，已清除续传记录');
        }
        tag = response.etag;
        total ??= bound;
        final keep =
            cache != null &&
            length == 4 * mib &&
            end < total &&
            offset % (4 * mib) == 0;
        final chunk = keep ? BytesBuilder(copy: false) : null;
        if (!restored) {
          try {
            await for (final part in cache!.restore(tag, offset, check)) {
              hash.input.add(part);
              await output.writeFrom(part);
            }
            restored = true;
          } catch (_) {
            await body.listen(null).cancel();
            await cache?.clear();
            rethrow;
          }
        }
        await for (final bytes in body) {
          check();
          received += bytes.length;
          _require(received <= length);
          chunk?.add(bytes);
          hash.input.add(bytes);
          await output.writeFrom(bytes);
        }
        _require(received == length);
        if (chunk != null) {
          check();
          await cache!.save(tag, offset, chunk.takeBytes(), total, check);
        }
        offset = end;
        progress?.call(offset, total);
      } while (offset < total);
      final digest = hash.finish();
      await cache?.clear();
      _require(tag == '"sha256-$digest"' || tag == '"$digest"', '文件完整性核对失败');
      onVerified?.call(digest);
    } finally {
      await output.close();
    }
    check();
    return await consume(file);
  } finally {
    await temp.delete(recursive: true);
  }
}
