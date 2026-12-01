import 'dart:convert';
import 'dart:typed_data';

import 'protocol/client.dart';

/// How much of a file goes in one `upload` request: well under the
/// protocol's 4 MB line once in base64.
const uploadPart = 1 << 20;

/// How big a file the connector takes.
const uploadMax = 50 << 20;

/// Sends a file to the connector's machine with request, as a folder's
/// requests go, in parts, for an agent there to read, and gives where it
/// is kept there. [progress] is told the share sent so far, from 0 to 1.
Future<String> uploadFile(
  Future<dynamic> Function(String op, Map<String, dynamic> params) request,
  String name,
  Uint8List bytes, {
  void Function(double sent)? progress,
}) async {
  if (bytes.length > uploadMax) {
    throw RequestError(
      'upload',
      '$name is too big: a file may be ${uploadMax >> 20} MB at most.',
    );
  }
  String? id;
  var at = 0;
  do {
    final end = (at + uploadPart).clamp(0, bytes.length);
    final last = end == bytes.length;
    final Object? res;
    try {
      res = await request('upload', {
        'upload': ?id,
        if (id == null) 'name': name,
        'data': base64.encode(Uint8List.sublistView(bytes, at, end)),
        'last': last,
      });
    } on RequestError catch (e) {
      // An older connector passes it to nerdr, which has no such op.
      if (e.message.contains('no op')) {
        throw RequestError(
          'upload',
          'The connector on the machine takes no files yet: update it.',
        );
      }
      rethrow;
    }
    final m = res is Map ? res : null;
    final next = m?['upload'];
    // Without it, the next part would begin another file.
    if (next is! String || next.isEmpty) {
      throw RequestError(
        'upload',
        'The connector did not say which upload $name is.',
      );
    }
    id = next;
    at = end;
    progress?.call(bytes.isEmpty ? 1 : at / bytes.length);
    if (last) {
      final path = m?['path'];
      if (path is! String || path.isEmpty) {
        throw RequestError(
          'upload',
          'The connector did not say where it kept $name.',
        );
      }
      return path;
    }
  } while (true);
}
