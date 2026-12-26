import 'dart:convert';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'documents.dart';
import 'gateway.dart';
import 'transport.dart';
import 'project.dart';

const maxAttachment = 20 * mib;
final _uuid = RegExp(r'^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$');
final _digest = RegExp(r'^[a-f0-9]{64}$');
final _version = RegExp(r'^[a-f0-9]{24}$');
bool canReferenceProject(Snapshot s) =>
    !s.deep &&
    s.writable &&
    s.caps['workspace'] != false &&
    s.access['canReadWorkspace'] != false &&
    str(s.meta['cwd'] ?? s.chat.row['cwd']).isNotEmpty &&
    rows(s.meta['requests']).isEmpty;

bool canUpload(Snapshot s) =>
    s.writable &&
    (s.deep
        ? s.caps['attachments'] == true
        : _version.hasMatch(str(s.meta['uploadVersion']))) &&
    rows(s.meta['requests']).isEmpty;

const _images = {'image/png', 'image/jpeg', 'image/gif', 'image/webp'};

String? imageType(Uint8List data) {
  final header = latin1.decode(data.take(12).toList());
  if (header.startsWith('\x89PNG\r\n\x1a\n')) return 'image/png';
  if (header.startsWith('\xff\xd8\xff')) return 'image/jpeg';
  if (header.startsWith('GIF87a') || header.startsWith('GIF89a')) {
    return 'image/gif';
  }
  if (header.length == 12 &&
      header.startsWith('RIFF') &&
      header.startsWith('WEBP', 8)) {
    return 'image/webp';
  }
  return null;
}

bool attachmentsReady(Snapshot s, List<DraftAttachment> files) => files.every(
  (f) =>
      !f.checking &&
      (s.deep
          ? canUpload(s) &&
                f.reference == null &&
                _images.contains(f.row['image']) &&
                f.row['expectedImage'] == f.row['image']
          : f.row['expectedImage'] == null &&
                (f.reference != null ? canReferenceProject(s) : canUpload(s))),
);

// Keep the gateway spelling for its exact reference check. A drive-relative
// path, UNC share or alternate stream cannot stand in for a project file.
bool _projectAbsolute(String absolute, String relative) {
  if (absolute.startsWith('/')) return true;
  if (!RegExp(r'^[A-Za-z]:\\').hasMatch(absolute)) return false;
  final path = absolute.substring(3).replaceAll('\\', '/');
  return projectPath(path) && (path == relative || path.endsWith('/$relative'));
}

class DraftAttachment {
  DraftAttachment(this.row) {
    if (!_uuid.hasMatch(id) ||
        !validFileName(name) ||
        !['checking', 'ready'].contains(row['status'])) {
      throw StateError('附件记录无效');
    }
    if (reference != null) {
      final ref = reference!, absolute = str(ref['absolutePath']);
      if (checking ||
          !projectPath(path) ||
          path.split('/').last != name ||
          !_projectAbsolute(absolute, path) ||
          RegExp(r'[\x00-\x1f\x7f]').hasMatch(absolute) ||
          ref.length != 2 ||
          !['directory', 'file'].contains(row['kind'])) {
        throw StateError('无效项目引用');
      }
    } else if (size < 1 ||
        size > maxAttachment ||
        !_digest.hasMatch(str(row['sha256']))) {
      throw StateError('附件大小或校验值无效');
    }
  }
  final Json row;
  String get id => row['id'];
  String get name => row['name'];
  int get size => reference == null ? row['size'] : 0;
  bool get checking => row['status'] == 'checking';
  Json? get reference => row['reference'];
  String get path => str(reference?['path']);
  String get label => checking
      ? '待核对'
      : reference != null
      ? (row['kind'] == 'directory' ? '项目文件夹' : '项目文件')
      : row['image'] != null
      ? '图片'
      : '附件';
  factory DraftAttachment.pending(
    String name,
    Uint8List data, {
    String? expectedImage,
  }) => DraftAttachment({
    'id': uuid.v4(),
    'name': name,
    'size': data.length,
    'expectedImage': ?expectedImage,
    'status': 'checking',
    'sha256': sha256.convert(data).toString(),
  });
  factory DraftAttachment.project(String path, bool directory, Json info) {
    if (info['scope'] == 'host' ||
        info['path'] != path ||
        info['kind'] != (directory ? 'directory' : 'file')) {
      throw StateError('项目内容已变化');
    }
    return DraftAttachment({
      'id': uuid.v4(),
      'name': info['name'],
      'kind': info['kind'],
      'status': 'ready',
      'reference': {'path': path, 'absolutePath': info['absolutePath']},
    });
  }
  String route(Snapshot s, {required bool post}) {
    if (!checking || !canUpload(s)) throw StateError('无法确认附件目标');
    if (s.deep) {
      if (!_images.contains(row['expectedImage'])) throw StateError('图片类型无效');
      final lock = s.requiresVersion
          ? '&webVersion=${s.stateVersion}&account=${s.account}'
          : '';
      return post
          ? "${s.chat.route('uploads')}&id=$id&name=${encode(name)}$lock"
          : "${s.chat.route('uploads/$id/preview')}&download=1$lock";
    }
    return "${s.chat.route('draft-upload')}&version=${s.meta['uploadVersion']}&id=$id${post ? '&name=${encode(name)}' : ''}";
  }

  DraftAttachment confirmed(Json result) {
    if (!checking ||
        result['id'] != id ||
        result['name'] != name ||
        result['size'] != size ||
        (row['expectedImage'] == null
            ? result['sha256'] != row['sha256']
            : result['image'] != row['expectedImage'] ||
                  result.containsKey('sha256') &&
                      result['sha256'] != row['sha256']) ||
        result['image'] != null && !_images.contains(result['image'])) {
      throw StateError('附件回执不匹配');
    }
    return DraftAttachment({
      ...row,
      'image': result['image'],
      'status': 'ready',
    });
  }

  // Desktop uploads have no status GET. Reconcile only the original bytes
  // under the same session and upload UUID. Never retry a lost POST.
  Future<DraftAttachment> reconcile(
    BinaryResponse response,
    bool Function() current,
  ) async {
    if (!current() ||
        !checking ||
        !_images.contains(row['expectedImage']) ||
        response.status != 200 ||
        response.length != size ||
        response.etag != '"${row['sha256']}"') {
      await response.data.listen(null).cancel();
      throw StateError('原图信息不匹配');
    }
    var received = 0;
    final hash = await sha256
        .bind(
          response.data.map((chunk) {
            received += chunk.length;
            if (!current() || received > size) throw StateError('图片或会话已变化');
            return chunk;
          }),
        )
        .single;
    if (!current() || received != size || hash.toString() != row['sha256']) {
      throw StateError('原图校验失败');
    }
    return DraftAttachment({
      ...row,
      'image': row['expectedImage'],
      'status': 'ready',
    });
  }

  static List<DraftAttachment> restore(String? raw) {
    final data = jsonDecode(raw ?? '[]') as List;
    final files = data.map((r) => DraftAttachment(r as Json)).toList();
    validate(files);
    return files;
  }

  static void validate(List<DraftAttachment> files) {
    final ids = <String>{}, refs = <String>{};
    var bytes = 0;
    for (final file in files) {
      if (!ids.add(file.id) ||
          file.reference != null &&
              !refs.add(file.reference!['absolutePath'])) {
        throw StateError('已添加该附件');
      }
      bytes += file.size;
    }
    if (files.length > 10 || bytes > 100 * mib) {
      throw StateError('每条消息最多 10 个附件，合计不超过 100 MiB');
    }
  }
}
