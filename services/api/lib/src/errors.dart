import 'dart:convert';

/// API error rendered as problem-details style JSON (§5).
class ApiException implements Exception {
  final int status;
  final String code;
  final String message;
  final Map<String, Object?> details;

  const ApiException(this.status, this.code, this.message, [this.details = const {}]);

  factory ApiException.badRequest(String msg, [Map<String, Object?> d = const {}]) =>
      ApiException(400, 'bad_request', msg, d);
  factory ApiException.unauthorized([String msg = 'unauthorized']) =>
      ApiException(401, 'unauthorized', msg);
  factory ApiException.forbidden([String msg = 'forbidden']) =>
      ApiException(403, 'forbidden', msg);
  factory ApiException.notFound([String msg = 'not found']) =>
      ApiException(404, 'not_found', msg);
  factory ApiException.conflict(String msg) => ApiException(409, 'conflict', msg);
  factory ApiException.gone(String msg) => ApiException(410, 'gone', msg);
  factory ApiException.unprocessable(String msg, [Map<String, Object?> d = const {}]) =>
      ApiException(422, 'validation_failed', msg, d);
  factory ApiException.tooManyRequests() =>
      const ApiException(429, 'rate_limited', 'too many attempts, try again later');
  factory ApiException.internal(String msg) => ApiException(500, 'internal', msg);

  Map<String, Object?> toJson() => {
        'code': code,
        'message': message,
        if (details.isNotEmpty) 'details': details,
      };

  String encode() => jsonEncode(toJson());
}
