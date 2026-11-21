import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

/// The longest line the protocol sends, and a little more.
const maxLine = 4 * 1024 * 1024 + 1024;

/// A line was longer than [maxLine].
class LineTooLong implements Exception {
  @override
  String toString() => 'a line from the connector was longer than 4 MB';
}

/// Splits bytes into UTF-8 lines, without their newline, and fails with
/// [LineTooLong] for one longer than [maxLength].
StreamTransformer<List<int>, String> lineSplitter({int maxLength = maxLine}) {
  return StreamTransformer<List<int>, String>((input, cancelOnError) {
    final builder = BytesBuilder(copy: false);
    late StreamSubscription<List<int>> sub;
    final out = StreamController<String>(sync: true);
    out.onListen = () {
      sub = input.listen(
        (chunk) {
          var start = 0;
          for (var i = 0; i < chunk.length; i++) {
            if (chunk[i] != 10) continue;
            builder.add(chunk.sublist(start, i));
            start = i + 1;
            var line = builder.takeBytes();
            if (line.isNotEmpty && line.last == 13) {
              line = line.sublist(0, line.length - 1);
            }
            out.add(utf8.decode(line, allowMalformed: true));
          }
          if (start < chunk.length) builder.add(chunk.sublist(start));
          if (builder.length > maxLength) {
            builder.clear();
            out.addError(LineTooLong());
            sub.cancel();
            out.close();
          }
        },
        onError: out.addError,
        onDone: () {
          if (builder.isNotEmpty) {
            out.add(utf8.decode(builder.takeBytes(), allowMalformed: true));
          }
          out.close();
        },
        cancelOnError: cancelOnError,
      );
    };
    out.onPause = () => sub.pause();
    out.onResume = () => sub.resume();
    out.onCancel = () => sub.cancel();
    return out.stream.listen(null);
  });
}
