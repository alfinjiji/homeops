/// Stands in for web_store.dart outside the browser, where none of this is
/// reached.
String? webRead(String key) => null;

void webWrite(String key, String value) {}

void webRemove(String key) {}

List<String> webKeys() => const [];

Future<T> withTabLock<T>(String name, Future<T> Function() run) => run();
