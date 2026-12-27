// Smoke test for the NS3 Rust FFI layer without Flutter.
//
// dart run bin/main.dart [libPath] [extensionPath] [dataDir]
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

typedef _LoadNative = Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _LoadDart = Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _CallNative = Pointer<Utf8> Function(
    Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _CallDart = Pointer<Utf8> Function(
    Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _ManifestNative = Pointer<Utf8> Function(Pointer<Void>);
typedef _ManifestDart = Pointer<Utf8> Function(Pointer<Void>);
typedef _FreeNative = Void Function(Pointer<Utf8>);
typedef _FreeDart = void Function(Pointer<Utf8>);
typedef _DestroyNative = Void Function(Pointer<Void>);
typedef _DestroyDart = void Function(Pointer<Void>);
typedef _LastErrorNative = Pointer<Utf8> Function();
typedef _LastErrorDart = Pointer<Utf8> Function();

void main(List<String> args) async {
  final libPath =
      args.isNotEmpty ? args[0] : '../../backend/target/debug/libns3_core.so';
  final extensionPath =
      args.length > 1 ? args[1] : '../../../ns3-stream/ns3-stream.ns3ext';
  final dataDir = args.length > 2
      ? args[2]
      : '${Platform.environment['TMPDIR'] ?? '/tmp'}/ns3-dart-data';

  final lib = DynamicLibrary.open(libPath);
  final load = lib.lookupFunction<_LoadNative, _LoadDart>('ns3_load');
  final call = lib.lookupFunction<_CallNative, _CallDart>('ns3_call');
  final manifest =
      lib.lookupFunction<_ManifestNative, _ManifestDart>('ns3_manifest_json');
  final free = lib.lookupFunction<_FreeNative, _FreeDart>('ns3_free_string');
  final destroy =
      lib.lookupFunction<_DestroyNative, _DestroyDart>('ns3_destroy');
  final lastError =
      lib.lookupFunction<_LastErrorNative, _LastErrorDart>('ns3_last_error');

  final handle = using((Arena arena) {
    return load(
      extensionPath.toNativeUtf8(allocator: arena),
      dataDir.toNativeUtf8(allocator: arena),
    );
  });
  if (handle == nullptr) {
    final errorPtr = lastError();
    final message =
        errorPtr == nullptr ? 'unknown error' : errorPtr.toDartString();
    if (errorPtr != nullptr) free(errorPtr);
    stderr.writeln('load failed: $message');
    exit(1);
  }

  final manifestPtr = manifest(handle);
  final manifestJson = jsonDecode(manifestPtr.toDartString()) as Map;
  free(manifestPtr);
  print(
      'manifest: ${manifestJson['displayName']} by ${manifestJson['author']}');

  dynamic invoke(String method, List<dynamic> callArgs) {
    return using((Arena arena) {
      final resultPtr = call(
        handle,
        method.toNativeUtf8(allocator: arena),
        jsonEncode(callArgs).toNativeUtf8(allocator: arena),
      );
      final text = resultPtr.toDartString();
      free(resultPtr);
      final envelope = jsonDecode(text) as Map;
      if (envelope['ok'] != true) {
        throw Exception(envelope['error']);
      }
      return envelope['data'];
    });
  }

  final items =
      invoke('customSearch', ['arijit singh', <String, dynamic>{}]) as List;
  print('customSearch: ${items.length} items');

  final tracks = invoke('searchTracks', ['tum hi ho', 2]) as List;
  for (final track in tracks) {
    print('track: ${track['name']} - ${track['artists']}');
  }

  final track = invoke('getTrack', ['FOA9iyxsW_A']) as Map;
  print('getTrack: ${track['name']} (${track['duration_ms']} ms)');

  final stream = invoke('getDownloadUrl', ['FOA9iyxsW_A', 'BEST']) as Map;
  if (stream['success'] == true) {
    final url = '${stream['url']}';
    print(
        'getDownloadUrl: ${stream['format']} ${stream['bitrate']} bps -> ${url.substring(0, url.length > 70 ? 70 : url.length)}...');
  } else {
    print('getDownloadUrl failed: ${stream['error']}');
  }

  destroy(handle);
  print('FFI smoke test OK');
}
