import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'transport.dart';

const mib = 1 << 20;

bool validFileName(String name) =>
    name.trim().isNotEmpty &&
    !['.', '..'].contains(name) &&
    utf8.encode(name).length <= 200 &&
    !RegExp(r'[\\/\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]').hasMatch(name);

abstract interface class Document {
  String get name;
  int get size;
  Future<Uint8List> read(int count);
  Future<void> close();
}

class AndroidDocument implements Document {
  AndroidDocument(this._id, this.name, this.size);
  final String _id;
  @override
  final String name;
  @override
  final int size;
  static const _channel = PrivateTransport.channel;
  static Future<AndroidDocument?> pick({bool image = false}) async {
    final selected = await _channel.invokeMapMethod<String, dynamic>(
      'pickDocument',
      {'image': image},
    );
    if (selected == null) return null;
    return AndroidDocument(selected['id'], selected['name'], selected['size']);
  }

  static Future<Directory> staging() async {
    final root = Platform.isAndroid
        ? Directory((await _channel.invokeMethod<String>('transferCache'))!)
        : Directory.systemTemp;
    return root.createTemp('assistant-transfer-');
  }

  static Future<bool> export(File file, String name) async =>
      await _channel.invokeMethod<bool>('exportDocument', {
        'file': file.path,
        'name': name,
      }) ==
      true;
  @override
  Future<Uint8List> read(int count) async => (await _channel
      .invokeMethod<Uint8List>('documentRead', {'id': _id, 'count': count}))!;
  @override
  Future<void> close() async {
    await _channel.invokeMethod('documentClose', {'id': _id});
  }
}

Stream<Uint8List> blocks(Document file) async* {
  for (int n = 0; n < file.size; n += mib) {
    final count = (file.size - n).clamp(1, mib);
    final bytes = await file.read(count);
    if (bytes.length != count) throw StateError('文件长度已变化，请重新选择');
    yield bytes;
  }
  if ((await file.read(1)).isNotEmpty) throw StateError('文件长度已变化，请重新选择');
}
