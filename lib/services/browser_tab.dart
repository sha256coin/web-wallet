import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

bool get tabHidden => web.document.visibilityState == 'hidden';

/// Calls [changed] when the tab is hidden or shown. The result stops it.
void Function() onTabVisibility(void Function(bool hidden) changed) =>
    _listen(web.document, 'visibilitychange', (_) => changed(tabHidden));

/// Calls [changed] when another tab has written [key]. The result stops it.
void Function() onStoredElsewhere(String key, void Function() changed) =>
    _listen(web.window, 'storage', (e) {
      final written = (e as web.StorageEvent).key;
      if (written == key || written == null) changed(); // null: all was cleared
    });

void Function() _listen(web.EventTarget target, String type, void Function(web.Event) job) {
  final listener = job.toJS;
  target.addEventListener(type, listener);
  return () => target.removeEventListener(type, listener);
}

/// Runs [job] unless another tab of this browser is just doing one with the
/// same [name]; then the answer is [busy]. A closed tab gives its place free.
/// Browsers without the Web Locks API run it straight away.
Future<T> inOneTabOnly<T>(String name, Future<T> Function() job, {required T busy}) async {
  if (!web.window.navigator.has('locks')) return job();
  final result = Completer<T>();
  void Function()? answer; // given once the place is free again
  Future<JSAny?> granted(web.Lock? lock) async {
    answer = () => result.complete(busy);
    if (lock == null) return null;
    try {
      final value = await job();
      answer = () => result.complete(value);
    } catch (e, s) {
      answer = () => result.completeError(e, s);
    }
    return null;
  }

  // The browser calls back outside of this zone.
  final inZone = Zone.current.bindUnaryCallback(granted);
  final JSPromise<JSAny?> held;
  try {
    held = web.window.navigator.locks.request(
        name, web.LockOptions(ifAvailable: true), ((web.Lock? l) => inZone(l).toJS).toJS);
  } catch (_) {
    return job();
  }
  void done(Object? _) => answer == null
      ? result.complete(job()) // locks are not allowed here
      : answer!();
  held.toDart.then(done, onError: done);
  return result.future;
}
