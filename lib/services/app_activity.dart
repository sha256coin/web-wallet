import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// True while the browser tab is hidden. Set by AppRefresher.
final ValueNotifier<bool> appInBackground = ValueNotifier(false);

/// Runs a refresh that must not use the network while the tab is hidden: a
/// request that is on its way is dropped, and no new one is made. Never wrap a
/// payment in this. While [unless] says so, nothing is dropped: a refresh that
/// is cut off marks the history as unavailable, and a payment that is just
/// being signed would then not use a new address for its change.
Future<T> onlyOnScreen<T>(Future<T> Function() refresh, {bool Function()? unless}) =>
    http.runWithClient(refresh, () => _OnScreenClient(http.Client(), unless));

class _OnScreenClient extends http.BaseClient {
  _OnScreenClient(this._inner, this._unless);
  final http.Client _inner;
  final bool Function()? _unless;

  bool get _stopped => appInBackground.value && _unless?.call() != true;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (_stopped) throw http.ClientException('tab hidden', request.url);
    final stop = Completer<http.StreamedResponse>();
    void changed() {
      if (_stopped && !stop.isCompleted) {
        stop.completeError(http.ClientException('tab hidden', request.url));
      }
    }

    appInBackground.addListener(changed);
    try {
      return await Future.any([_whole(request), stop.future]);
    } finally {
      appInBackground.removeListener(changed);
    }
  }

  // With the body: an answer cut in half would hang after the browser froze the tab.
  Future<http.StreamedResponse> _whole(http.BaseRequest request) async {
    final r = await _inner.send(request);
    return http.StreamedResponse(http.ByteStream.fromBytes(await r.stream.toBytes()), r.statusCode,
        request: r.request, headers: r.headers, reasonPhrase: r.reasonPhrase);
  }

  @override
  void close() => _inner.close();
}
