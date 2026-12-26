import 'dart:typed_data';
import 'package:uuid/uuid.dart';
import 'image_digest.dart';
import 'transport.dart';

final _grant = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
);

/// Only the matching approval proof may offer a canvas. A matching label or a
/// sketch-shaped request payload in conversation text grants no authority.
Json? projectSketch(
  Json request,
  Json proof,
  List<Json> questions, {
  required bool web,
  required bool eligible,
}) {
  if (proof['sketchRequest'] != true ||
      questions.length != 1 ||
      proof['id'] != request['id'] ||
      request['supported'] != true ||
      !RegExp(r'^[0-9a-f]{24}$').hasMatch(str(proof['version']))) {
    return null;
  }
  final q = questions.single, options = rows(q['options']);
  if (q['allowCustom'] == false ||
      q['multiSelect'] == true ||
      q['multiple'] == true ||
      str(q['question']).trim().isEmpty ||
      str(q['question']).length > 4000 ||
      options.length != 3 ||
      options[1]['label'] != '文字说明' ||
      options[2]['label'] != '暂不提供') {
    return null;
  }
  final annotate = options.first['label'] == '绘制回答（标注上图 v1）';
  if (!annotate && options.first['label'] != '绘制回答（草图 v1）') return null;
  final expires = proof['expires'];
  final allowed =
      eligible &&
      request['method'] ==
          (web ? 'tool/requestUserInput' : 'bridge/requestUserInputAsync') &&
      proof['imageMessage'] == true &&
      proof['directImageResult'] == false &&
      proof['baseImage'] == (annotate ? 'last-user-image' : '') &&
      expires is int &&
      expires > 0 &&
      expires < 100000000000 &&
      _grant.hasMatch(str(proof['sketch']));
  return {
    'version': proof['version'],
    if (allowed) 'grant': proof['sketch'],
    'annotate': annotate,
    if (expires is int) 'expires': expires,
  };
}

bool sketchExpired(Json proof) {
  final expiry = proof['expires'];
  return expiry is int &&
      expiry <= DateTime.now().millisecondsSinceEpoch ~/ 1000;
}

bool sketchAvailable(Json proof) =>
    _grant.hasMatch(str(proof['grant'])) &&
    proof['expires'] is int &&
    !sketchExpired(proof);

/// The digest and upload ID are scoped to this immutable preview only.
/// Once a POST may have reached the gateway, subsequent checks are GET only.
class SketchSubmission {
  SketchSubmission(Json proof, Uint8List image)
    : grant = str(proof['grant']),
      version = str(proof['version']),
      expires = proof['expires'] as int,
      png = Uint8List.fromList(image).asUnmodifiableView() {
    if (!matches(proof) ||
        png.length < 45 ||
        png.length > 20 * 1024 * 1024 ||
        ByteData.sublistView(png).getUint32(0) != 0x89504e47) {
      throw StateError('请核对草图与原问题');
    }
  }
  final String grant, version;
  final int expires;
  final Uint8List png;
  final String submission = const Uuid().v4();
  bool _attempted = false;
  bool _verified = false;
  bool get pending => _attempted && !_verified;
  bool get verified => _verified;

  bool matches(Json proof) =>
      sketchAvailable(proof) &&
      proof['grant'] == grant &&
      proof['version'] == version &&
      proof['expires'] == expires;

  String get prefix => '请根据关联草图 $grant 继续原任务。';

  Future<void> stage(
    Transport io, {
    required String account,
    required String session,
    required String client,
    required String host,
    required bool checkOnly,
    required bool Function() current,
  }) async {
    if (_verified ||
        _attempted != checkOnly ||
        io is! BinaryTransport ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(account) ||
        !['codex', 'deepseek'].contains(client) ||
        session.isEmpty ||
        !(host == 'local' ||
            client == 'codex' &&
                RegExp(r'^codex:[a-f0-9]{32}$').hasMatch(host))) {
      throw StateError('请核对原问题和上传记录');
    }
    final path =
        '/api/sketch-upload?grant=$grant&account=$account&submission=$submission'
        '&client=$client&sid=${encode(session)}&host=${encode(host)}';
    final digest = await imageDigest(png);
    if (!current() || _attempted != checkOnly || _verified) {
      throw StateError('原问题已变化');
    }
    _attempted = true;
    final result = checkOnly
        ? await io.request(path)
        : await (io as BinaryTransport).upload(path, png);
    if (!current() ||
        result['image'] != 'image/png' ||
        result['size'] != png.length ||
        result['sha256'] != digest) {
      throw StateError('草图回执未确认');
    }
    _verified = true;
  }
}
