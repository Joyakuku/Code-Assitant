import 'dart:typed_data';
import 'image_digest.dart';
import 'documents.dart';
import 'offline.dart';
import 'transport.dart';

typedef _Resource = (Object, String);
typedef _Image = ({
  Uint8List bytes,
  String tag,
  String digest,
  String mime,
  bool reusable,
});

// Readers may independently leave the viewport during a shared download.
class _Transfer {
  final readers = <bool Function()>{};
  late final Future<_Image> result;
  bool get active => readers.any((check) => check());
}

/// Only encoded image bytes live here. Each consumer still verifies access
/// before joining the transfer and again before receiving an immutable view.
class PreviewCache {
  final _saved = <_Resource, _Image>{};
  final _pending = <_Resource, _Transfer>{};
  int _epoch = 0;
  static const _budget = 8 * mib;
  void clear() {
    _epoch++;
    _pending.clear();
    _saved.clear();
  }

  Future<Uint8List> read(
    PreviewTransport io,
    Object scope,
    String path, {
    required bool Function() current,
    required Future<void> Function() verify,
    PreviewStore? store,
    String? digest,
    int? size,
  }) async {
    final result = await verified(
      io,
      scope,
      path,
      current: current,
      verify: verify,
      store: store,
      digest: digest,
      size: size,
    );
    return Uint8List.fromList(result.bytes);
  }

  Future<({Uint8List bytes, String digest})> verified(
    PreviewTransport io,
    Object scope,
    String path, {
    required bool Function() current,
    required Future<void> Function() verify,
    PreviewStore? store,
    String? digest,
    int? size,
  }) async {
    final key = (scope, path);
    final epoch = _epoch;
    void check() {
      if (_epoch != epoch || !current()) throw StateError('图片来源已切换');
    }

    check();
    bool active() => epoch == _epoch && current();
    final previous = _pending[key];
    final pending = previous != null && previous.active ? previous : null;
    final transfer = pending ?? _Transfer();
    transfer.readers.add(active);
    var old = _saved[key];
    int? diskId;

    Future<_Image> load() async {
      if (old == null && store != null) {
        final disk = await store.read(path, () => transfer.active);
        if (!transfer.active) throw StateError('图片来源已切换');
        if (disk != null) {
          diskId = disk.uid;
          final prefix = Uri.parse(path).path.contains('/files/')
              ? 'sha256-'
              : '';
          old = (
            bytes: disk.bytes,
            tag: '"$prefix${disk.digest}"',
            digest: disk.digest,
            mime: disk.mime,
            reusable: true,
          );
        }
      }
      return _fetch(io, path, old, () => transfer.active);
    }

    if (pending == null) {
      _pending[key] = transfer;
      transfer.result = load();
    }
    try {
      var image = await transfer.result;
      check();
      if (!image.reusable && pending != null) {
        // A no-store response is for the original request alone.
        image = await _fetch(io, path, null, active);
        check();
      }
      if (size != null && size != image.bytes.length ||
          digest != null && digest != image.digest) {
        throw StateError('图片内容已变化');
      }
      await verify();
      check();
      if (_pending[key] == transfer && pending == null) {
        _saved.remove(key);
        if (store != null) {
          if (!image.reusable) {
            await store.drop(path, active);
          } else if (!identical(image.bytes, old?.bytes)) {
            await store.put(
              path,
              active,
              image.bytes,
              image.mime,
              image.digest,
            );
          } else if (diskId != null) {
            await store.touch(path, active, diskId!);
          }
          check();
        }
        if (image.reusable) {
          _saved[key] = image;
          while (_saved.length > 12 ||
              _saved.values.fold<int>(0, (n, v) => n + v.bytes.length) >
                  _budget) {
            _saved.remove(_saved.keys.first);
          }
        }
      }
      return (bytes: image.bytes.asUnmodifiableView(), digest: image.digest);
    } catch (_) {
      // Leaving the viewport is not a rejection by the server. Preserve
      // cached bytes for the next independent conditional verification.
      if (_pending[key] == transfer && active()) {
        _saved.remove(key);
        await store?.drop(path, active);
      }
      rethrow;
    } finally {
      transfer.readers.remove(active);
      if (_pending[key] == transfer && transfer.readers.isEmpty) {
        _pending.remove(key);
      }
    }
  }

  Future<_Image> _fetch(
    PreviewTransport io,
    String path,
    _Image? old,
    bool Function() active,
  ) async {
    if (!active()) throw StateError('图片来源已切换');
    final response = await io.previewImage(path, old?.tag);
    final policy = response.cacheControl
        .toLowerCase()
        .split(',')
        .map((v) => v.trim())
        .toSet();
    final private =
        policy.contains('private') &&
        !policy.contains('public') &&
        !policy.any((v) => v.startsWith('no-store'));
    final unchanged = response.status == 304;
    final file = Uri.parse(path).path.contains('/files/');
    final prefix = file ? 'sha256-' : '';
    final tag = response.etag;
    if (!active() ||
        response.contentRange.isNotEmpty ||
        (unchanged
            ? old == null || !private || old.tag != tag || response.length > 0
            : response.status != 200 ||
                  response.length < 1 ||
                  response.length > 20 * mib ||
                  !RegExp('^"$prefix[a-f0-9]{64}"\$').hasMatch(tag))) {
      await response.data.listen(null).cancel();
      throw StateError('图片预览版本或大小无效');
    }
    final bytes = Uint8List(unchanged ? 0 : response.length);
    var received = 0;
    await for (final chunk in response.data) {
      if (!active() || received + chunk.length > bytes.length) {
        throw StateError('图片传输已变化');
      }
      bytes.setRange(received, received + chunk.length, chunk);
      received += chunk.length;
    }
    if (unchanged) return old!;
    if (received != bytes.length) throw StateError('图片传输已变化');
    final hash = await imageDigest(bytes);
    if (!active()) throw StateError('图片来源已切换');
    if (tag != '"$prefix$hash"') {
      throw StateError('图片摘要与内容不符');
    }
    return (
      bytes: bytes,
      tag: tag,
      digest: hash,
      mime: response.mime.toLowerCase(),
      reusable:
          private &&
          bytes.length <= _budget &&
          const [
            'image/jpeg',
            'image/webp',
            'image/png',
          ].contains(response.mime.toLowerCase()),
    );
  }
}
