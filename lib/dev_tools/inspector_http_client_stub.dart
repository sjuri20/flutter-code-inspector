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
]) {
  throw UnsupportedError('HTTP client is not available on this platform.');
}
