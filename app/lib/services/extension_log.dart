/// Logging hook used by the pure-Dart extension manager/session layer.
///
/// The values are forwarded to `AppLog` by `backend.dart`; keeping this
/// dependency as a function type lets the manager run in plain Dart tests
/// without Flutter imports.
typedef ExtensionLogger = void Function(
  String level,
  String tag,
  String message, [
  Object? error,
  StackTrace? stack,
]);

void noopExtensionLogger(
  String level,
  String tag,
  String message, [
  Object? error,
  StackTrace? stack,
]) {}
