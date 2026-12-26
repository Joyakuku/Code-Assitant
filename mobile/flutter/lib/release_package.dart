import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart' show compute;
import 'transport.dart';

const _trustedKey = 'kErkXJSNnqbPSO30gFpBhWiJTowzxqcLc91OcTLq8QI=';
const _officialPackage = 'io.github.try2love.code_assistant.preview';
const _previousPackage = 'io.github.try2love.code_assistant';
const _officialSigner =
    'bfc9633b56bdca566bab462b73e265eabe7fa919195329da0f350c819d8eef44';
const _publicSigner =
    '673fe0b48847a15c9d20fb6d4fd442a9f7f191e09af6decf1f106e5fcab991df';
const _maxApk = 512 * 1024 * 1024;
final _digest = RegExp(r'^[0-9a-f]{64}$');

class InstalledApp {
  const InstalledApp(
    this.version,
    this.build,
    this.signer,
    this.cache, {
    this.package = _previousPackage,
  });
  final String package;
  final String version, signer, cache;
  final int build;
  bool get official => package == _officialPackage && signer == _officialSigner;
  String get channel =>
      official || (package == _previousPackage && signer == _publicSigner)
      ? 'public'
      : 'local';
  static Future<InstalledApp> read() async {
    final info = (await PrivateTransport.channel
        .invokeMapMethod<String, dynamic>('releaseInfo'))!;
    if (!const {_officialPackage, _previousPackage}.contains(info['package']) ||
        !_digest.hasMatch(str(info['signer'])) ||
        str(info['cache']).isEmpty) {
      throw const FormatException();
    }
    return InstalledApp(
      info['version'],
      info['build'],
      info['signer'],
      info['cache'],
      package: info['package'],
    );
  }
}

// The public key never comes from the response. Run CPU-bound verification
// outside the UI isolate, once per distinct signed payload.
Future<Json> _verify((String, String) pair) async =>
    verifyManifest(pair.$1, pair.$2, _trustedKey);

Future<Json> verifyManifest(
  String manifest,
  String signature,
  String key,
) async {
  if (manifest.length > 174764 || signature.length != 88) {
    throw const FormatException();
  }
  final bytes = base64Decode(manifest);
  final sig = Signature(
    base64Decode(signature),
    publicKey: SimplePublicKey(base64Decode(key), type: KeyPairType.ed25519),
  );
  if (!await Ed25519().verify(bytes, signature: sig)) {
    throw const FormatException();
  }
  final raw = utf8.decode(bytes);
  final data = obj(jsonDecode(raw));
  // The producer emits compact UTF-8 JSON. A parse/encode mismatch also
  // rejects duplicate keys, which otherwise silently select the last value.
  if (bytes.length > 131072 ||
      jsonEncode(data) != raw ||
      data['keyId'] != 'v1' ||
      data['schema'] is! int ||
      data['schema'] != 1 ||
      data['seq'] is! int ||
      data['seq'] <= 0 ||
      data['notes'] is! String ||
      data['assets'] is! List) {
    throw const FormatException();
  }
  return data;
}

class ReleaseVerifier {
  (String, String)? _signed;
  Json? _verified;
  Future<Release> verify(
    Json data,
    String channel, {
    String platform = 'android',
  }) async {
    final pair = (str(data['manifest']), str(data['signature']));
    if (_signed != pair) {
      _verified = await compute(_verify, pair);
      _signed = pair;
    }
    return Release.checked(data, _verified!, channel, platform: platform);
  }
}

class Release {
  Release.checked(
    this.data,
    Json manifest,
    this.channel, {
    this.platform = 'android',
  }) {
    final android = platform == 'android';
    final targets = android
        ? const ['arm64-v8a', 'x86_64']
        : const ['linux', 'darwin', 'win32'];
    final item = rows(manifest['assets'])
        .where((a) => a['platform'] == platform && a['channel'] == channel)
        .singleOrNull;
    if (item == null ||
        !android &&
            (platform != 'gateway' ||
                channel != 'public' ||
                data['gatewayBuild'] is! int ||
                data['gatewayBuild'] < 0) ||
        (android
            ? !const {
                _officialPackage,
                _previousPackage,
              }.contains(item['package'])
            : item['package'] != 'Code-Assitant') ||
        item['build'] is! int ||
        item['size'] is! int ||
        item['targets'] is! List ||
        !targets.every((item['targets'] as List).contains) ||
        manifest['seq'] != data['seq'] ||
        manifest['notes'] != data['notes'] ||
        ['sha256', 'build', 'version', 'size'].any((k) => item[k] != data[k]) ||
        data['seq'] is! int ||
        data['build'] is! int ||
        data['size'] is! int ||
        item['minProtocol'] is! int ||
        item['maxProtocol'] is! int ||
        build <= 0 ||
        size <= 0 ||
        size > _maxApk ||
        !_digest.hasMatch(sha) ||
        !RegExp(r'^\d+\.\d+\.\d+$').hasMatch(version) ||
        version.length > 80 ||
        !const {'public', 'local'}.contains(channel)) {
      throw const FormatException();
    }
    package = item['package'];
    compatible =
        data['compatible'] == true &&
        item['minProtocol'] <= 1 &&
        item['maxProtocol'] >= 1;
  }
  final Json data;
  final String channel, platform;
  late final String package;
  late final bool compatible;
  String get version => str(data['version']);
  int get seq => data['seq'];
  String get sha => str(data['sha256']);
  String get state => str(data['state']);
  int get build => data['build'];
  int get size => data['size'];
  String get id => '$platform:$channel:$build:$sha';
  bool get local => channel == 'local';
  bool get authorized => !local || data['authorized'] == true;
  bool get ready => state == 'ready' || state == 'installed';
  String get notes => str(data['notes']);
  String get device => str(data['device']);
  String get digest => local ? str(data['signedSha256']) : sha;
  int get length => local ? (data['signedSize'] as int?) ?? 0 : size;

  void checkWatermark(Json prior) {
    if (prior.isNotEmpty &&
        (prior['seq'] is! int ||
            prior['seq'] > seq ||
            prior['build'] is! int ||
            prior['build'] > build ||
            (prior['seq'] == seq || prior['build'] == build) &&
                prior['id'] != id)) {
      throw const FormatException();
    }
  }

  File file(String cache, String owner) {
    if (platform != 'android' ||
        !authorized ||
        local && state != 'installed' ||
        !_digest.hasMatch(digest) ||
        length <= 0 ||
        length > _maxApk) {
      throw const FormatException();
    }
    final key = sha256.convert(
      utf8.encode(jsonEncode([owner, seq, id, digest])),
    );
    return File('$cache${Platform.pathSeparator}$key.apk');
  }
}

Future<bool> _matches((String, String) file) async =>
    (await sha256.bind(File(file.$1).openRead()).first).toString() == file.$2;

Future<File> cacheApk({
  required BinaryTransport io,
  required Release release,
  required File file,
  required String? operation,
  required void Function() guard,
  required void Function(int) progress,
}) async {
  final size = release.length, hash = release.digest;
  if (release.local && !RegExp(r'^[0-9a-f-]{36}$').hasMatch(operation ?? '')) {
    throw const FormatException();
  }
  final path =
      '/api/releases/file?seq=${release.seq}&channel=${release.channel}'
      '${release.local ? '&operation=$operation' : ''}';
  await file.parent.create(recursive: true);
  final part = File('${file.path}.part');
  // Keep a single private staging slot across versions and computers.
  // A controller serializes writers, including the previous connection's tail.
  await for (final entry in file.parent.list(followLinks: false)) {
    if (entry is File &&
        entry.path != file.path &&
        entry.path != part.path &&
        RegExp(
          r'^[a-f0-9]{64}\.apk(?:\.part)?$',
        ).hasMatch(entry.uri.pathSegments.last)) {
      guard();
      await entry.delete();
    }
  }
  Future<bool> valid(File item) async =>
      await item.length() == size && await compute(_matches, (item.path, hash));
  if (await file.exists()) {
    if (await valid(file)) {
      guard();
      return file;
    }
    guard();
    await file.delete();
  }
  int offset = await part.exists() ? await part.length() : 0;
  if (offset > size) {
    guard();
    await part.delete();
    offset = 0;
  }
  if (offset < size) {
    guard();
    final etag = '"$hash"';
    final res = await io.download(
      path,
      range: offset == 0 ? null : 'bytes=$offset-',
      ifRange: offset == 0 ? null : etag,
    );
    if (res.status == 200) offset = 0;
    if (res.etag != etag ||
        res.length != size - offset ||
        (res.status != 200 &&
            (res.status != 206 ||
                res.contentRange != 'bytes $offset-${size - 1}/$size'))) {
      await res.data.listen(null).cancel();
      throw const FormatException();
    }
    final sink = await part.open(
      mode: offset == 0 ? FileMode.write : FileMode.append,
    );
    try {
      await for (final chunk in res.data) {
        guard();
        if (offset + chunk.length > size) throw const FormatException();
        await sink.writeFrom(chunk);
        offset += chunk.length;
        progress(offset);
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
    if (offset != size) throw const HttpException('下载中断');
  }
  guard();
  if (!await valid(part)) {
    guard();
    await part.delete();
    throw const FormatException();
  }
  guard();
  return part.rename(file.path);
}
