import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models.dart';
import '../paths.dart';

/// Persists recently opened Search & Explore items (songs, albums, playlists,
/// artists) with their artwork and metadata so the focused empty Search bar
/// displays rich thumbnail rows instead of plain text strings.
class RecentAccessItem {
  final String id;
  final String name;
  final String subtitle;
  final String imageUrl;
  final String itemType; // track | album | playlist | artist
  final String source;
  final int accessedAtMs;

  const RecentAccessItem({
    required this.id,
    required this.name,
    this.subtitle = '',
    this.imageUrl = '',
    required this.itemType,
    this.source = '',
    required this.accessedAtMs,
  });

  String get key => '$itemType:$id';

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'subtitle': subtitle,
        'imageUrl': imageUrl,
        'itemType': itemType,
        'source': source,
        'accessedAtMs': accessedAtMs,
      };

  factory RecentAccessItem.fromJson(Map<String, dynamic> json) =>
      RecentAccessItem(
        id: '${json['id'] ?? ''}',
        name: '${json['name'] ?? ''}',
        subtitle: '${json['subtitle'] ?? ''}',
        imageUrl: '${json['imageUrl'] ?? ''}',
        itemType: '${json['itemType'] ?? 'track'}',
        source: '${json['source'] ?? ''}',
        accessedAtMs: (json['accessedAtMs'] as num?)?.toInt() ?? 0,
      );

  SearchResult toSearchResult() => SearchResult(
        id: id,
        name: name,
        artists: subtitle,
        itemType: itemType,
        coverUrl: imageUrl,
        source: source,
      );
}

class RecentAccessStore extends ChangeNotifier {
  RecentAccessStore._();

  static final RecentAccessStore instance = RecentAccessStore._();
  static const int _maxItems = 10;

  /// Optional test override for the app-private data directory.
  static String? debugBaseDirectory;

  final List<RecentAccessItem> _items = [];
  bool _loaded = false;
  Future<void>? _loadFuture;
  Future<void> _saveTail = Future<void>.value();

  List<RecentAccessItem> get items => List.unmodifiable(_items);

  Future<String> _dataDir() async => debugBaseDirectory ?? await filesDir();

  Future<void> load() {
    if (_loaded) return Future<void>.value();
    final existing = _loadFuture;
    if (existing != null) return existing;
    final future = _readFromDisk().whenComplete(() => _loadFuture = null);
    _loadFuture = future;
    return future;
  }

  Future<void> _readFromDisk() async {
    try {
      final file = File('${await _dataDir()}/recent_access.json');
      if (!await file.exists()) {
        _loaded = true;
        return;
      }
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is List) {
        _items
          ..clear()
          ..addAll(
            decoded
                .whereType<Map>()
                .map((e) => RecentAccessItem.fromJson(Map<String, dynamic>.from(e)))
                .where((item) => item.id.isNotEmpty && item.name.isNotEmpty),
          );
        notifyListeners();
      }
    } catch (_) {}
    _loaded = true;
  }

  Future<void> record(SearchResult item) async {
    if (item.id.isEmpty || item.name.isEmpty) return;
    await load();
    final entry = RecentAccessItem(
      id: item.id,
      name: item.name,
      subtitle: item.artists,
      imageUrl: item.coverUrl,
      itemType: item.itemType,
      source: item.source,
      accessedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    _items.removeWhere((e) => e.key == entry.key);
    _items.insert(0, entry);
    if (_items.length > _maxItems) {
      _items.removeRange(_maxItems, _items.length);
    }
    notifyListeners();
    await _save();
  }

  Future<void> remove(RecentAccessItem item) async {
    await load();
    final before = _items.length;
    _items.removeWhere((e) => e.key == item.key);
    if (_items.length == before) return;
    notifyListeners();
    await _save();
  }

  Future<void> clear() async {
    await load();
    if (_items.isEmpty) return;
    _items.clear();
    notifyListeners();
    await _save();
  }

  Future<void> _save() {
    final snapshot = _items.map((e) => e.toJson()).toList(growable: false);
    _saveTail = _saveTail.then<void>((_) {}, onError: (_) {}).then((_) async {
      try {
        final base = await _dataDir();
        final tmp = File('$base/recent_access.json.tmp');
        final target = File('$base/recent_access.json');
        await tmp.writeAsString(jsonEncode(snapshot), flush: true);
        await tmp.rename(target.path);
      } catch (_) {}
    });
    return _saveTail;
  }
}
