import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// Browser storage for the web app, which has no files.
String? webRead(String key) => web.window.localStorage.getItem(key);

void webWrite(String key, String value) =>
    web.window.localStorage.setItem(key, value);

void webRemove(String key) => web.window.localStorage.removeItem(key);

List<String> webKeys() => [
      for (var i = 0; i < web.window.localStorage.length; i++)
        web.window.localStorage.key(i)!,
    ];

/// Runs [run] while no other tab of this app is running it. Browsers only
/// offer this over HTTPS; elsewhere it just runs.
Future<T> withTabLock<T>(String name, Future<T> Function() run) async {
  if (!web.window.isSecureContext) return run();
  final done = Completer<T>();
  await web.window.navigator.locks
      .request(
        name,
        ((JSAny? lock) => run()
            .then(done.complete, onError: done.completeError)
            .toJS).toJS,
      )
      .toDart;
  return done.future;
}
