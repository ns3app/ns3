import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../paths.dart';

@immutable
class UserProfile {
  final String name;
  final String? photoPath;
  final int? updatedMs;

  const UserProfile({
    this.name = '',
    this.photoPath,
    this.updatedMs,
  });

  bool get hasName => name.trim().isNotEmpty;
  bool get hasPhoto => photoPath != null && photoPath!.isNotEmpty;
  bool get isConfigured => hasName || hasPhoto;
}

/// Local listener identity store persisted atomically inside app-private
/// storage (`<filesDir>/user_profile.json` + bounded PNG avatar under
/// `<filesDir>/profile/`).
class UserProfileStore extends ChangeNotifier {
  UserProfileStore._();

  static final UserProfileStore instance = UserProfileStore._();

  UserProfile _profile = const UserProfile();
  bool _loaded = false;
  Future<void>? _loadFuture;
  Future<void> _saveTail = Future<void>.value();

  UserProfile get profile => _profile;
  bool get loaded => _loaded;

  Future<String> _basePath() => filesDir();

  Future<Directory> _avatarDir() async =>
      Directory('${await _basePath()}/profile');

  Future<File> _metaFile() async => File('${await _basePath()}/user_profile.json');

  Future<void> load({bool force = false}) {
    if (_loaded && !force) return Future<void>.value();
    if (_loadFuture != null && !force) return _loadFuture!;
    final future = _readFromDisk().whenComplete(() {
      _loadFuture = null;
    });
    _loadFuture = future;
    return future;
  }

  Future<void> _readFromDisk() async {
    try {
      final meta = await _metaFile();
      if (!await meta.exists()) {
        _profile = const UserProfile();
        _loaded = true;
        notifyListeners();
        return;
      }
      final raw = await meta.readAsString();
      final data = jsonDecode(raw);
      if (data is! Map) {
        _profile = const UserProfile();
        _loaded = true;
        notifyListeners();
        return;
      }
      final name = (data['name'] as String? ?? '').trim();
      final photoFileName = data['photo'] as String? ?? '';
      final updatedRaw = data['updatedMs'];
      final updatedMs =
          updatedRaw is num && updatedRaw.isFinite && updatedRaw > 0
              ? updatedRaw.toInt()
              : null;

      String? resolvedPath;
      if (RegExp(r'^avatar-\d+\.png$').hasMatch(photoFileName)) {
        final dir = await _avatarDir();
        final file = File('${dir.path}/$photoFileName');
        if (await file.exists()) {
          resolvedPath = file.path;
        }
      }
      _profile = UserProfile(
        name: name,
        photoPath: resolvedPath,
        updatedMs: updatedMs,
      );
    } catch (_) {
      _profile = const UserProfile();
    }
    _loaded = true;
    notifyListeners();
  }

  Future<UserProfile> save({
    required String name,
    Uint8List? photo,
    bool removePhoto = false,
  }) {
    final op = _saveTail.then<void>((_) {}, onError: (_) {}).then(
          (_) => _saveInternal(
            name: name,
            photo: photo,
            removePhoto: removePhoto,
          ),
        );
    _saveTail = op.then<void>((_) {}, onError: (_) {});
    return op;
  }

  Future<UserProfile> _saveInternal({
    required String name,
    Uint8List? photo,
    bool removePhoto = false,
  }) async {
    await load();
    final previous = _profile;
    File? created;
    var nextPath = removePhoto ? null : previous.photoPath;
    try {
      final now = DateTime.now();
      if (photo != null) {
        final dir = await _avatarDir();
        await dir.create(recursive: true);
        final fileName = 'avatar-${now.microsecondsSinceEpoch}.png';
        created = File('${dir.path}/$fileName');
        await created.writeAsBytes(photo, flush: true);
        nextPath = created.path;
      }

      final trimmedName = name.trim();
      final fileName = nextPath == null
          ? ''
          : nextPath.split(Platform.pathSeparator).last;
      final updated = UserProfile(
        name: trimmedName,
        photoPath: nextPath,
        updatedMs: now.millisecondsSinceEpoch,
      );

      final meta = await _metaFile();
      await meta.parent.create(recursive: true);
      final tmp = File('${meta.path}.tmp');
      await tmp.writeAsString(
        jsonEncode({
          'name': updated.name,
          'photo': fileName,
          'updatedMs': updated.updatedMs,
        }),
        flush: true,
      );
      await tmp.rename(meta.path);

      if (previous.photoPath != null && previous.photoPath != nextPath) {
        try {
          final old = File(previous.photoPath!);
          if (await old.exists()) await old.delete();
        } on FileSystemException {
          // New profile is already committed; ignore stale cleanup errors.
        }
      }
      _profile = updated;
      _loaded = true;
      notifyListeners();
      return updated;
    } catch (_) {
      if (created != null && await created.exists()) {
        try {
          await created.delete();
        } catch (_) {}
      }
      rethrow;
    }
  }
}

/// Decodes one frame and scales it down to a bounded PNG (`<= 512px` longest
/// edge) so profile storage stays compact and rendering stays crisp.
Future<Uint8List> prepareProfilePhoto(Uint8List bytes) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? image;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final longest =
        descriptor.width > descriptor.height ? descriptor.width : descriptor.height;
    final scale = longest > 512 ? 512.0 / longest : 1.0;
    codec = await descriptor.instantiateCodec(
      targetWidth: (descriptor.width * scale).round().clamp(1, 512),
      targetHeight: (descriptor.height * scale).round().clamp(1, 512),
    );
    image = (await codec.getNextFrame()).image;
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    if (png == null) throw const FormatException('Unsupported profile photo');
    return png.buffer.asUint8List();
  } finally {
    image?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer.dispose();
  }
}
