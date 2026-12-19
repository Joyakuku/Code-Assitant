import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show compute;

String _hash(Uint8List bytes) => sha256.convert(bytes).toString();

Future<String> imageDigest(Uint8List bytes) => bytes.length >= 256 * 1024
    ? compute(_hash, bytes, debugLabel: 'image-sha256')
    : Future.value(_hash(bytes));
