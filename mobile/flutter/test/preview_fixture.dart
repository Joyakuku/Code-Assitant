import 'dart:async';
import 'dart:convert';
import 'package:code_assistant/transport.dart';
import 'package:crypto/crypto.dart';
import 'project_fixture.dart';
import 'reply_fixture.dart';
import 'fixture.dart';

class DevicePreviewFixture extends PreviewFixture {
  final native = PrivateTransport();
  @override
  Future<Object?> archiveRequest(Json request) =>
      native.archiveRequest(request);
}

class PreviewFixture extends ReplyFixture implements PreviewTransport {
  final reads = <(String, String?)>[];
  final statuses = <int>[];
  String cachePolicy = 'private, max-age=31536000, immutable',
      mime = 'image/png';
  Completer<void>? gate;
  String? tagOverride;
  int? statusOverride, lengthOverride;
  bool bodyOn304 = false;
  void sampleImage() {
    sample();
    content = base64Decode(samplePng);
    messages.first['attachments'] = [
      {'type': 'image', 'name': 'atlas.png', 'uploadId': second},
    ];
  }

  @override
  Future<BinaryResponse> previewImage(String path, String? validator) async {
    reads.add((path, validator));
    await gate?.future;
    final prefix = path.contains('/files/') ? 'sha256-' : '';
    final tag = tagOverride ?? '"$prefix${sha256.convert(content)}"';
    final status = statusOverride ?? (validator == tag ? 304 : 200);
    statuses.add(status);
    final empty = status == 304;
    return BinaryResponse(
      status,
      lengthOverride ?? (empty ? -1 : content.length),
      tag,
      '',
      empty && !bodyOn304 ? const Stream.empty() : Stream.value(content),
      cacheControl: cachePolicy,
      mime: empty ? '' : mime,
    );
  }
}
