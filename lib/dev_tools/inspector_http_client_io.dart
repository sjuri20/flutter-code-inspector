import 'dart:async';
import 'dart:convert';
import 'dart:io';

class InspectorHttpException implements Exception {
  const InspectorHttpException(this.message, {this.uri});

  final String message;
  final Uri? uri;

  @override
  String toString() => message;
}

Future<Map<String, dynamic>> requestInspectorJson(
  String serverUrl,
  String method,
  String path, [
  Map<String, dynamic>? body,
]) async {
  final uri = Uri.parse('$serverUrl$path');
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);

  try {
    final HttpClientRequest request = method == 'GET'
        ? await client.getUrl(uri)
        : await client.postUrl(uri);

    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    if (body != null) {
      request.headers.contentType = ContentType.json;
      request.add(utf8.encode(jsonEncode(body)));
    }

    final HttpClientResponse response = await request.close();
    final String raw = await utf8.decoder.bind(response).join();
    final Map<String, dynamic> decoded = raw.isEmpty
        ? <String, dynamic>{}
        : (jsonDecode(raw) as Map<String, dynamic>);

    if (response.statusCode < 200 || response.statusCode >= 300) {
      final errMsg =
          decoded['error']?.toString() ??
          'HTTP ${response.statusCode} 오류가 발생했습니다.';
      throw InspectorHttpException(errMsg, uri: uri);
    }
    return decoded;
  } on SocketException catch (e) {
    throw InspectorHttpException(
      '로컬 브릿지 서버($serverUrl)에 연결할 수 없습니다. '
      '브릿지 서버 실행 여부를 확인하세요. (${e.message})',
      uri: uri,
    );
  } finally {
    client.close(force: true);
  }
}
