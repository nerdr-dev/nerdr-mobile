import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// A failed transcription. Its message never holds the API key.
class TranscriptionException implements Exception {
  TranscriptionException(this.message, {this.status});

  final String message;
  final int? status;

  @override
  String toString() =>
      status == null ? message : 'The transcription failed ($status): $message';
}

/// A client for an OpenAI-compatible transcription endpoint
/// (POST …/audio/transcriptions, multipart with file and model), as
/// OpenAI, Groq and others have.
class TranscriptionClient {
  TranscriptionClient({
    required String url,
    required this.model,
    required this.apiKey,
    HttpClient? http,
    this.timeout = const Duration(seconds: 60),
  }) : endpoint = endpointFor(url),
       _http = http ?? HttpClient();

  final Uri endpoint;
  final String model;
  final String apiKey;
  final Duration timeout;
  final HttpClient _http;

  /// The endpoint for a base such as https://api.openai.com/v1, or the
  /// URL as it is if it names the endpoint already.
  static Uri endpointFor(String url) {
    var u = url.trim();
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    if (!u.endsWith('/audio/transcriptions')) u = '$u/audio/transcriptions';
    final uri = Uri.tryParse(u);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      throw TranscriptionException('The URL is not one: $url');
    }
    return uri;
  }

  /// The text spoken in audio, a file named filename (its extension says
  /// the format, as m4a). language is ISO 639-1, or null to let the model
  /// find it.
  Future<String> transcribe(
    Uint8List audio, {
    String filename = 'speech.m4a',
    String? language,
    String? prompt,
  }) async {
    final boundary =
        'nerdr-${Random.secure().nextInt(1 << 32).toRadixString(16)}'
        '${DateTime.now().microsecondsSinceEpoch}';
    final body = BytesBuilder(copy: false);
    void field(String name, String value) {
      body.add(
        utf8.encode(
          '--$boundary\r\n'
          'Content-Disposition: form-data; name="$name"\r\n\r\n'
          '$value\r\n',
        ),
      );
    }

    field('model', model);
    field('response_format', 'json');
    if (language != null && language.isNotEmpty) field('language', language);
    if (prompt != null && prompt.trim().isNotEmpty) field('prompt', prompt);
    body.add(
      utf8.encode(
        '--$boundary\r\n'
        'Content-Disposition: form-data; name="file"; filename="$filename"\r\n'
        'Content-Type: ${_mime(filename)}\r\n\r\n',
      ),
    );
    body.add(audio);
    body.add(utf8.encode('\r\n--$boundary--\r\n'));
    final bytes = body.takeBytes();

    try {
      final req = await _http.postUrl(endpoint).timeout(timeout);
      req.headers
        ..set(HttpHeaders.authorizationHeader, 'Bearer $apiKey')
        ..set(
          HttpHeaders.contentTypeHeader,
          'multipart/form-data; boundary=$boundary',
        )
        ..contentLength = bytes.length;
      req.add(bytes);
      final res = await req.close().timeout(timeout);
      final text = await res.transform(utf8.decoder).join().timeout(timeout);
      if (res.statusCode != 200) {
        throw TranscriptionException(
          _errorMessage(text),
          status: res.statusCode,
        );
      }
      final j = jsonDecode(text);
      if (j is Map && j['text'] is String) return (j['text'] as String).trim();
      throw TranscriptionException('The answer had no text.');
    } on TranscriptionException {
      rethrow;
    } on FormatException {
      throw TranscriptionException('The answer was not JSON.');
    } on Exception catch (e) {
      throw TranscriptionException(
        'Could not reach ${endpoint.host}: ${_safe('$e')}',
      );
    }
  }

  void close() => _http.close(force: true);

  String _errorMessage(String body) {
    try {
      final j = jsonDecode(body);
      if (j is Map) {
        final e = j['error'];
        if (e is Map && e['message'] is String) {
          return _safe(e['message'] as String);
        }
        if (e is String) return _safe(e);
      }
    } on FormatException {
      // Not JSON: say what it was, shortly.
    }
    // The key is taken out before cutting, or a cut key would stay.
    final b = _safe(body.trim());
    return b.length > 200 ? '${b.substring(0, 200)}…' : b;
  }

  /// s, with the key taken out should a service echo it.
  String _safe(String s) => apiKey.isEmpty ? s : s.replaceAll(apiKey, '[key]');

  static String _mime(String filename) =>
      switch (filename.split('.').last.toLowerCase()) {
        'm4a' || 'mp4' => 'audio/mp4',
        'wav' => 'audio/wav',
        'ogg' || 'opus' => 'audio/ogg',
        'webm' => 'audio/webm',
        'mp3' => 'audio/mpeg',
        'flac' => 'audio/flac',
        _ => 'application/octet-stream',
      };
}
