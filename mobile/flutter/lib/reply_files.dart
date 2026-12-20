import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:markdown/markdown.dart' as md;
import 'package:flutter/foundation.dart' show compute;
import 'documents.dart';
import 'gateway.dart';
import 'project.dart';
import 'project_transfer.dart';
import 'reading.dart';
import 'passive_scope.dart';
import 'transport.dart';
import 'workbench.dart';

part 'reply_syntax.dart';

final _version = RegExp(r'^[a-f0-9]{24}$');
final _identifier = RegExp(r'^[a-f0-9]{64}$');
final _line = RegExp(r'(?:#L|:)([1-9][0-9]{0,6})(?:-L?[1-9][0-9]{0,6})?$');
bool _allowed(String path) {
  if (path.isEmpty ||
      path.length > 4096 ||
      path.trim() != path ||
      RegExp(
        r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]|^(?:[\\/]{2}|#|\?)',
      ).hasMatch(path)) {
    return false;
  }
  if (RegExp(
    r'^file://(?:localhost)?/[^/]',
    caseSensitive: false,
  ).hasMatch(path)) {
    return true;
  }
  return RegExp(r'^[a-zA-Z]:[\\/]').hasMatch(path) ||
      !RegExp(
        r'^[a-zA-Z][a-zA-Z0-9+.\-]*:',
      ).hasMatch(path.replaceFirst(_line, ''));
}

// Markdown destinations may be percent-encoded while the manifest carries
// literal Unicode. Escape only non-ASCII runs and decode exactly once, keeping
// reserved delimiters, malformed percent escapes and scheme checks intact.
final _unicode = RegExp(r'[^\x00-\x7f]+', unicode: true);
String _encoded(String raw) =>
    raw.replaceAllMapped(_unicode, (m) => Uri.encodeComponent(m[0]!));

String _normal(String raw) {
  final path = raw.replaceAll(RegExp(r'^[ \t]+|[ \t]+$'), '');
  if (!_allowed(path)) return '';
  try {
    final decoded = Uri.decodeFull(_encoded(path));
    if (!_allowed(decoded)) return '';
    return decoded;
  } catch (_) {
    return '';
  }
}

// A display-only path never enters the file index. Reject disguised
// schemes, direction overrides and encoded network locations as well.
String displayReference(String raw) {
  final path = _normal(
    raw.replaceFirstMapped(RegExp(r'^([A-Za-z]):%5[cC]'), (m) => '${m[1]}:\\'),
  );
  if (path.isEmpty) return '';
  try {
    final decoded = Uri.decodeComponent(_encoded(raw));
    if (!_allowed(decoded) ||
        RegExp(
          r'[\u0080-\u009f\u061c\u200e\u200f\u2028\u2029]',
        ).hasMatch(decoded)) {
      return '';
    }
    return path;
  } catch (_) {
    return '';
  }
}

ReplyFile? pageReference(Iterable<ReplyFile> files, String href) {
  final reference = _normal(href);
  return files.where((f) => f.reference == reference).singleOrNull;
}

class ReplyFile {
  ReplyFile(this.id, this.name, this.image, this.project, this.reference);
  final String id, name, project, reference;
  final bool image;
  bool get localProject => id.startsWith('host-');
  int get line => int.tryParse(_line.firstMatch(reference)?[1] ?? '') ?? 0;
  bool same(ReplyFile other) =>
      id == other.id &&
      name == other.name &&
      image == other.image &&
      project == other.project &&
      reference == other.reference;
}

class FileIndex {
  final _byReference = <String, ReplyFile?>{};
  FileIndex(Json wire, String cwd) {
    final list = wire['files'];
    if (list is! List || list.length > 512) return;
    var count = 0;
    for (final item in rows(list)) {
      final id = str(item['id']), name = str(item['name']);
      if (!validFileName(name) ||
          item['visualization'] != null ||
          item['image'] is! bool) {
        continue;
      }
      var project = '';
      if (item['scope'] == 'host' &&
          RegExp(r'^host-[a-f0-9]{64}$').hasMatch(id) &&
          item['image'] == false) {
        final root =
                '${cwd.replaceAll('\\', '/').replaceFirst(RegExp(r'/+$'), '')}/',
            path = str(item['path']);
        if (cwd.isEmpty ||
            !path.startsWith(root) ||
            !RegExp(r'^(?:/[^/]|[a-zA-Z]:/)').hasMatch(path)) {
          continue;
        }
        project = path.substring(root.length);
        if (!projectPath(project) || project.split('/').last != name) continue;
      } else if (item.containsKey('scope') || !_identifier.hasMatch(id)) {
        continue;
      } else if (name.toLowerCase().endsWith('.md') && item['image'] == false) {
        final base = str(item['projectPath']);
        if (projectPath(base) && base.split('/').last == name) project = base;
      }
      final aliases = item['references'] ?? [];
      if (aliases is! List || aliases.length > 512) continue;
      count += 1 + aliases.length;
      if (count > 2048) {
        _byReference.clear();
        return;
      }
      for (final raw in [item['reference'], ...aliases]) {
        final ref = _normal(str(raw));
        if (ref.isEmpty) continue;
        final file = ReplyFile(id, name, item['image'], project, ref);
        if (_byReference.containsKey(ref) &&
            _byReference[ref]?.same(file) != true) {
          _byReference[ref] = null;
        } else {
          _byReference[ref] = file;
        }
      }
    }
  }

  Map<String, ReplyFile> bind(Json row, {int limit = 262144}) {
    return _bind(row, row, str(row['text']), limit);
  }

  Map<String, ReplyFile> _bind(
    Json row,
    Json syntaxKey,
    String text,
    int limit,
  ) {
    if (_byReference.isEmpty ||
        !['assistant', 'user'].contains(row['role']) ||
        row['interaction'] == 'response' ||
        str(row['turnId']).isEmpty ||
        !_version.hasMatch(str(row['version'])) ||
        str(row['key']).isEmpty ||
        text.length > limit) {
      return const {};
    }
    return {
      for (final ref in _syntaxFor(syntaxKey, text).grants)
        ref: ?_byReference[ref],
    };
  }
}

class ReplyFiles {
  ReplyFiles({this.restrictToSession = false});
  final bool restrictToSession;
  final _bound = Map<Json, Map<String, ReplyFile>>.identity();
  void reset() => _bound.clear();
  void update(Snapshot s, Json wire, List<Json> page, List<Json> merged) {
    // An identical refresh can replace the Map object. Transfer syntax
    // across that single revision, never a grant or a previous reader.
    final previous = {for (final row in _bound.keys) row['key']: row};
    final live = Set<Json>.identity()..addAll(merged);
    _bound.removeWhere((k, v) => !live.contains(k));
    if (s.deep || !_version.hasMatch(str(s.wire['sourceVersion']))) {
      // An unchanged row can survive a delta, but its grant cannot.
      page.forEach(_bound.remove);
      return;
    }
    final index = FileIndex(wire, str(s.meta['cwd']));
    for (final row in page) {
      if (!live.contains(row)) continue;
      final old = previous[row['key']];
      if (old != null && !identical(old, row)) {
        if (row['version'] == old['version'] && row['text'] == old['text']) {
          _syntax[row] ??= _syntax[old];
          _expanded[row] ??= _expanded[old];
        }
      }
      final files = index.bind(row);
      if ((restrictToSession || s.meta['attachedParent'] != null) &&
          files.isNotEmpty) {
        files.removeWhere((_, file) => file.localProject);
      }
      if (files.isEmpty) {
        _bound.remove(row);
      } else {
        _bound[row] = files;
      }
    }
  }

  Iterable<ReplyFile> files(Json row) => _bound[row]?.values ?? const [];
  ReplyFile? lookup(Json row, String href) => _bound[row]?[_normal(href)];
}

void _require(bool ok) {
  if (!ok) throw StateError('文件或答复来源已变化，请刷新后重试');
}

class ReplyInfo {
  ReplyInfo(this.file, Json data)
    : size = data['size'],
      path = str(data['path']),
      project = str(data['projectPath']) {
    final limit = data['clickDownloadMiB'];
    _require(
      data['name'] == file.name &&
          data['kind'] == 'file' &&
          data['scope'] == null &&
          data['locatable'] == true &&
          path.isNotEmpty &&
          path == str(data['absolutePath']).replaceAll('\\', '/') &&
          path.split('/').last == file.name &&
          (project.isEmpty ||
              projectPath(project) && project.split('/').last == file.name) &&
          (file.project.isEmpty || file.project == project) &&
          limit is int &&
          limit > 0 &&
          limit <= 1048576 &&
          size >= 0 &&
          size <= 1073741824 &&
          size <= (file.image ? 50 : limit) * mib,
    );
  }
  final int size;
  final String path, project;
  final ReplyFile file;
}

// Only expose links supported by a specific body response and by the
// complete Markdown document. A code fence may span several body pages.
Map<ReplyFile, Json> bodyFiles(Reading reading, List<Json> pieces) {
  final root = reading.root, s = reading.snapshot;
  if (!reading.current ||
      s.deep ||
      root['truncated'] != true ||
      !_version.hasMatch(str(s.wire['sourceVersion'])) ||
      pieces.isEmpty ||
      pieces.last['next'] != null ||
      pieces.first['bodyLength'] is! int ||
      pieces.first['bodyLength'] > 2000000) {
    return {};
  }
  final total = pieces.first['bodyLength'];
  var offset = 0;
  final candidates = <String, (ReplyFile, Json)>{};
  final descriptors = <Json>[];
  final buffer = StringBuffer();
  for (final piece in pieces) {
    if (piece['key'] != root['key'] ||
        piece['version'] != root['version'] ||
        piece['offset'] != offset ||
        piece['bodyLength'] != total ||
        piece['text'] is! String) {
      return {};
    }
    final text = str(piece['text']);
    offset += text.runes.length;
    if (text.isEmpty ||
        offset > total ||
        piece['next'] != (offset == total ? null : offset)) {
      return {};
    }
    buffer.write(text);
    final list = rows(piece['files']);
    if (list.isEmpty) continue;
    final index = FileIndex(piece, str(s.meta['cwd']));
    final found = index._bind(root, piece, text, 262144);
    for (final entry in found.entries) {
      if (!reading.mainChat && entry.value.localProject) continue;
      candidates[entry.key] = (entry.value, piece);
    }
    descriptors.addAll(list);
    if (descriptors.length > 4096) return {};
  }
  if (offset != total || candidates.isEmpty) return {};
  final seen = <String>{};
  final index = FileIndex({
    'files': [
      for (final d in descriptors)
        if (seen.add(jsonEncode(d))) d,
    ],
  }, str(s.meta['cwd']));
  final all = index._bind(root, root, buffer.toString(), 4000000);
  return {
    for (final entry in candidates.entries)
      if (all[entry.key]?.same(entry.value.$1) == true)
        entry.value.$1: entry.value.$2,
  };
}

class ThumbnailTooLarge extends StateError {
  ThumbnailTooLarge() : super('图片超过 5 MiB，点按查看原图');
}

class ReplySource {
  ReplySource(this.reading, this.file, {this.body})
    : stamp = str(reading.snapshot.wire['sourceVersion']);
  final Reading reading;
  final Json? body;
  final ReplyFile file;
  final String stamp;
  Workbench get w => reading.w;
  Snapshot get s => reading.snapshot;
  bool cancelled = false;
  // Complete image rows have an independent range proof and live file grant.
  // Paged bodies and separate reading windows still require the original stamp.
  bool get _exactImage =>
      file.image && body == null && reading.auxiliary == null;
  String? _verifiedDigest;
  bool get current =>
      !cancelled &&
      reading.current &&
      !w.suspended &&
      !w.pickerPaused &&
      reading.liveSnapshot?.meta['readable'] != false &&
      reading.liveSnapshot?.access['readable'] != false &&
      reading.liveSnapshot?.wire['readable'] != false &&
      !s.deep &&
      _version.hasMatch(stamp) &&
      (reading.mainChat || !file.localProject) &&
      (reading.liveSnapshot?.wire['sourceVersion'] == stamp ||
          _exactImage &&
              _version.hasMatch(
                str(reading.liveSnapshot?.wire['sourceVersion']),
              )) &&
      reading.messages.any(
        (row) =>
            row['key'] == reading.root['key'] &&
            row['version'] == reading.root['version'] &&
            row['turnId'] == reading.root['turnId'] &&
            row['text'] == reading.root['text'] &&
            (body == null
                ? reading.replyFiles.lookup(row, file.reference)?.same(file) ==
                      true
                : row['truncated'] == true &&
                      body!['key'] == row['key'] &&
                      body!['version'] == row['version']),
      );
  void check() => _require(current);
  String get route {
    _require(!file.localProject && _identifier.hasMatch(file.id) && !s.deep);
    return s.chat.route('files/${file.id}');
  }

  Future<void> verify() async {
    check();
    final fresh = await reading.verifyBinding();
    check();
    final latest = str(fresh.wire['sourceVersion']);
    _require(
      (_exactImage ? _version.hasMatch(latest) : latest == stamp) &&
          fresh.meta['readable'] != false &&
          fresh.access['readable'] != false &&
          fresh.wire['readable'] != false,
    );
    final row = reading.root, key = encode(row['key']);
    final page = await w.api.page(
      s.chat,
      'mode=range&start=$key&end=$key&limit=1',
    );
    check();
    if (reading.side != null) reading.side!.thread.validate(obj(page['meta']));
    if (reading.auxiliary != null) {
      _require(
        safeDetail(s, page) &&
            page['gaps'] != true &&
            (page['sourceVersion'] == null || page['sourceVersion'] == latest),
      );
    }
    final exact = rows(page['rows']).singleOrNull;
    final range = obj(page['range']);
    _require(
      page['reset'] != true &&
          page['pending'] != true &&
          page['readable'] != false &&
          obj(page['meta'])['readable'] != false &&
          obj(obj(page['meta'])['access'])['readable'] != false &&
          (page['sourceVersion'] == null || page['sourceVersion'] == latest) &&
          obj(page['meta'])['loadingHistory'] != true &&
          range['complete'] == true &&
          range['start'] == row['key'] &&
          range['end'] == row['key'] &&
          exact != null &&
          exact['key'] == row['key'] &&
          exact['version'] == row['version'] &&
          exact['turnId'] == row['turnId'] &&
          exact['role'] == row['role'] &&
          exact['text'] == row['text'] &&
          Snapshot(s.chat, page).binding == s.binding,
    );
    final piece = body;
    if (piece == null) {
      _require(
        FileIndex(
              page,
              str(s.meta['cwd']),
            ).bind(exact!)[file.reference]?.same(file) ==
            true,
      );
    } else {
      _require(
        exact!['truncated'] == true &&
            piece['offset'] is int &&
            piece['bodyLength'] is int,
      );
      final again = await reading.body(
        row,
        piece['offset'],
        piece['bodyLength'],
      );
      check();
      _require(
        again['text'] == piece['text'] &&
            again['next'] == piece['next'] &&
            FileIndex(again, str(s.meta['cwd']))
                    .bind({...row, 'text': again['text']})[file.reference]
                    ?.same(file) ==
                true,
      );
    }
  }

  Future<ReplyInfo> info() async {
    await verify();
    check();
    final result = ReplyInfo(file, await w.io.request('$route&info=1'));
    check();
    return result;
  }

  Future<ReplyInfo> checkedInfo(ReplyInfo expected) async {
    final now = await info();
    _require(
      expected.file.same(file) &&
          expected.size == now.size &&
          expected.path == now.path &&
          expected.project == now.project,
    );
    return now;
  }

  Future<T> read<T>(
    ReplyInfo expected,
    Future<T> Function(File) consume, {
    void Function(int, int)? progress,
  }) async {
    final now = await checkedInfo(expected);
    return _download(now, consume, progress);
  }

  Future<T> _download<T>(
    ReplyInfo now,
    Future<T> Function(File) consume,
    void Function(int, int)? progress,
  ) {
    check();
    return verifiedDownload(
      w.io as BinaryTransport,
      route,
      now.size,
      check: check,
      progress: progress,
      onVerified: (digest) {
        _require(_verifiedDigest == null || _verifiedDigest == digest);
        _verifiedDigest = digest;
      },
      consume: (verified) async {
        await verify();
        check();
        return consume(verified);
      },
    );
  }

  Future<Uint8List> thumbnail(bool Function() visible) async {
    _require(file.image);
    final now = await info();
    _require(visible());
    if (now.size > 5 * mib && now.size <= 20 * mib) throw ThumbnailTooLarge();
    return _preview(now);
  }

  Future<Uint8List> preview(ReplyInfo info) async {
    _require(info.size <= (file.image ? 20 * mib : 2 * mib));
    return _preview(await checkedInfo(info));
  }

  Future<Uint8List> _preview(ReplyInfo now) async {
    check();
    _require(now.size <= (file.image ? 20 * mib : 2 * mib));
    if (file.image && reading.reusablePreview) {
      final image = await w.previews.verified(
        w.io as PreviewTransport,
        reading.previewScope,
        route,
        store: reading.previewStore,
        size: now.size,
        digest: _verifiedDigest,
        current: () => current && !w.suspended && !w.pickerPaused,
        verify: verify,
      );
      check();
      final hash = image.digest;
      _require(_verifiedDigest == null || _verifiedDigest == hash);
      _verifiedDigest = hash;
      return image.bytes;
    }
    return _download(now, (f) => f.readAsBytes(), null);
  }
}
