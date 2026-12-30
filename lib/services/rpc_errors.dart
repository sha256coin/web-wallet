import 'dart:async';

/// The server answered with an HTTP error instead of a node reply.
class RpcHttpException implements Exception {
  final int status;
  const RpcHttpException(this.status);

  /// Refused before the node saw the request, so nothing can have been sent.
  bool get neverReachedNode =>
      const {400, 401, 403, 404, 405, 413, 415, 429}.contains(status);

  @override
  String toString() => friendlyError(this);
}

/// The node refused a request, or its answer is incomplete.
class RpcReplyException implements Exception {
  final String detail;
  const RpcReplyException(this.detail);

  @override
  String toString() => friendlyError(this);
}

/// A short text for the user. Technical details stay out of it.
String friendlyError(Object error) {
  if (error is RpcHttpException) {
    return switch (error.status) {
      429 => 'Too many requests. Please wait a minute and try again.',
      502 || 503 || 504 => 'Server is busy, please try again in a moment.',
      _ => 'The server could not answer. Please try again in a moment.',
    };
  }
  if (error is RpcReplyException || error is FormatException || error is TypeError) {
    return 'The server sent an incomplete answer. Please try again in a moment.';
  }
  if (error is TimeoutException) {
    return 'The server did not answer in time. Please try again in a moment.';
  }
  return 'Could not reach the server. Check your internet connection and try again.';
}

/// The result of a node reply. Throws when the node reported an error or left
/// the result out, so that a failure is never read as "nothing there".
dynamic rpcResult(Map<String, dynamic>? reply) {
  if (reply == null) throw const RpcReplyException('no reply');
  if (reply['error'] != null) throw RpcReplyException('${reply['error']}');
  if (reply['result'] == null) throw const RpcReplyException('no result');
  return reply['result'];
}
