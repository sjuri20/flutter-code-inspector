import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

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
  final headers = <String, String>{'Accept': 'application/json'};
  final init = <String, Object?>{
    'method': method,
    'headers': headers,
    if (body != null) ...<String, Object?>{
      'body': jsonEncode(body),
    },
  };
  if (body != null) {
    headers['Content-Type'] = 'application/json';
  }

  try {
    final promise = globalContext.callMethod<JSPromise<JSObject>>(
      'fetch'.toJS,
      uri.toString().toJS,
      init.jsify(),
    );
    final response = await promise.toDart.timeout(const Duration(seconds: 5));
    final status = (response.getProperty<JSNumber>('status'.toJS)).toDartInt;
    final textPromise = response.callMethod<JSPromise<JSString>>('text'.toJS);
    final raw = (await textPromise.toDart).toDart;
    final Map<String, dynamic> decoded = raw.isEmpty
        ? <String, dynamic>{}
        : (jsonDecode(raw) as Map<String, dynamic>);

    if (status < 200 || status >= 300) {
      final errMsg =
          decoded['error']?.toString() ?? 'HTTP $status 오류가 발생했습니다.';
      throw InspectorHttpException(errMsg, uri: uri);
    }
    return decoded;
  } on InspectorHttpException {
    rethrow;
  } catch (e) {
    throw InspectorHttpException(
      '로컬 브릿지 서버($serverUrl)에 연결할 수 없습니다. '
      '브릿지 서버 실행 여부를 확인하세요. ($e)',
      uri: uri,
    );
  }
}
