class AppException implements Exception {
  const AppException(this.code, this.message, {this.cause});

  final String code;
  final String message;
  final Object? cause;

  @override
  String toString() => '[$code] $message';
}

String userMessage(Object error) {
  if (error is AppException) return error.message;
  return '操作失败：${error.toString().replaceFirst(RegExp(r'^Exception: '), '')}';
}
