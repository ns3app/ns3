// End-to-end smoke test for the pure-Dart multi-extension manager.
//
// Run from tools/ffi_smoke:
//   dart run bin/extension_manager_smoke.dart <libPath> <assetsDir> [basePath]
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

import '../../../app/lib/backend.dart';

typedef _EnvelopeNative = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _EnvelopeDart = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _FreeNative = Void Function(Pointer<Utf8>);
typedef _FreeDart = void Function(Pointer<Utf8>);

void expect(bool condition, String message) {
  if (!condition) throw StateError('ASSERTION FAILED: $message');
}

String _inspectSha256(String libraryPath, String packagePath) {
  final library = DynamicLibrary.open(libraryPath);
  final inspect = library.lookupFunction<_EnvelopeNative, _EnvelopeDart>(
    'ns3_pkg_inspect',
  );
  final free = library.lookupFunction<_FreeNative, _FreeDart>(
    'ns3_free_string',
  );
  return using<String>((Arena arena) {
    final input = jsonEncode({
      'path': packagePath,
    }).toNativeUtf8(allocator: arena);
    final output = inspect(input);
    if (output == nullptr) throw StateError('ns3_pkg_inspect returned null');
    final text = output.toDartString();
    free(output);
    final envelope = jsonDecode(text) as Map<String, dynamic>;
    if (envelope['ok'] != true) throw StateError('inspect failed: $text');
    final data = envelope['data'] as Map;
    return data['sha256'] as String;
  });
}

Future<void> main(List<String> args) async {
  final libPath =
      args.isNotEmpty ? args[0] : '../../backend/target/debug/libns3_core.so';
  final assetsDir =
      args.length > 1 ? args[1] : '../../../app/assets/extensions';
  final base = Directory(
    args.length > 2
        ? args[2]
        : '${Directory.systemTemp.path}/ns3-manager-smoke-${pid}',
  );
  if (await base.exists()) await base.delete(recursive: true);
  await base.create(recursive: true);

  final bundled = <BundledExtension>[
    for (final name in ['ns3-stream', 'ns3-amazon-music', 'ns3-source'])
      BundledExtension(
        name: name,
        path: '$assetsDir/$name.ns3ext',
      ),
  ];

  final manager = ExtensionManager(
    basePath: base.path,
    libraryPath: libPath,
    log: (level, tag, message, [error, stack]) {
      stderr.writeln('[$level][$tag] $message');
    },
  );

  try {
    await manager.initialize(bundled: bundled);
    expect(manager.extensions.length == 3, '3 extensions installed');
    expect(
      manager.extensions.every((info) => info.loaded && info.enabled),
      'all bundled extensions loaded and enabled',
    );
    expect(
      manager.legacyPrimaryName == 'ns3-stream',
      'ns3-stream is legacy primary',
    );
    expect(
      manager.startupErrors.isEmpty,
      'no startup errors: ${manager.startupErrors}',
    );

    // Setting ownership routes keys to the extension whose manifest declares
    // them.
    expect(
      manager.extensionNameWithSetting('region') == 'ns3-stream',
      'region owned by ns3-stream',
    );
    expect(
      manager.extensionNameWithSetting('accessToken') == 'ns3-amazon-music',
      'accessToken owned by ns3-amazon-music',
    );
    expect(
      manager.extensionNameWithSetting('quality') == 'ns3-amazon-music',
      'quality owned by ns3-amazon-music',
    );
    expect(
      manager.extensionNameWithSetting('apiBase') == 'ns3-source',
      'apiBase owned by ns3-source',
    );
    expect(
      manager.extensionNameWithSetting('doesNotExist') == null,
      'unknown setting has no owner',
    );

    final streamSettings = await manager.settingsPayloadFor('ns3-stream');
    expect(
      streamSettings['settings']['region'] == 'IN',
      'stream region default',
    );
    final streamManifest = await manager.settingsPayloadFor('ns3-stream');
    expect(streamManifest['secretsSet'] is List, 'secretsSet is a list');
    expect(streamManifest['missingRequired'] is List, 'missingRequired list');

    final amazonSettings = await manager.settingsPayloadFor(
      'ns3-amazon-music',
    );
    expect(
      amazonSettings['settings']['apiBaseUrl'] == 'https://amz.dezalty.com',
      'amazon api base default',
    );
    expect(
      amazonSettings['settings']['quality'] == 'Normal',
      'amazon quality default',
    );

    final sourceSettings = await manager.settingsPayloadFor('ns3-source');
    expect(
      sourceSettings['settings']['apiBase'] ==
          'https://api.example.myservice.com',
      'source apiBase default',
    );
    expect(
      sourceSettings['missingRequired'].isEmpty == true,
      'source required apiBase satisfied by default',
    );

    // BackendClient keeps the legacy surface compatible while routing
    // setting keys to their declaring extension.
    final client = BackendClient.fromManager(manager);
    expect(
      (await client.manifest())['name'] == 'ns3-stream',
      'legacy manifest returns primary extension',
    );
    expect(
      (await client.settings())['region'] == 'IN',
      'legacy settings returns primary public settings',
    );
    expect(
      client.extensionNameWithSetting('apiBaseUrl') == 'ns3-amazon-music',
      'facade routes apiBaseUrl to amazon extension',
    );
    await client.initialize({
      'region': 'US',
      'apiBaseUrl': 'https://music.example.test',
      'accessToken': 'routed-token',
      'quality': 'High',
    });
    final routedStream = await client.settingsForExtension('ns3-stream');
    expect(routedStream['region'] == 'US', 'facade routes region to stream');
    final routedAmazon = await client.settingsPayloadFor('ns3-amazon-music');
    expect(
      routedAmazon['settings']['apiBaseUrl'] == 'https://music.example.test',
      'facade routes apiBaseUrl to amazon',
    );
    expect(
      routedAmazon['settings']['quality'] == 'High',
      'facade routes quality to amazon',
    );
    expect(
      !(routedAmazon['settings'] as Map).containsKey('accessToken'),
      'facade redacts secret in returned settings',
    );
    expect(
      (routedAmazon['secretsSet'] as List).contains('accessToken'),
      'facade stores routed secret',
    );
    expect(
      (await client.settingsForExtension('ns3-source'))['apiBase'] ==
          'https://api.example.myservice.com',
      'unrelated extension settings untouched',
    );
    var unknownRejected = false;
    try {
      await client.initialize({'notARealSetting': 1});
    } catch (_) {
      unknownRejected = true;
    }
    expect(unknownRejected, 'facade rejects unknown setting key');

    // Settings updates validate against the target manifest.
    final updated = await manager.updateSettings('ns3-amazon-music', {
      'quality': 'Normal',
      'accessToken': 'secret-token-value',
    });
    expect(
      updated['settings']['quality'] == 'Normal',
      'quality updated in settings payload',
    );
    expect(
      !(updated['settings'] as Map).containsKey('accessToken'),
      'secret omitted from public payload',
    );
    expect(
      (updated['secretsSet'] as List).contains('accessToken'),
      'secret marked set',
    );
    final secretsFile = File(
      '${base.path}/extension-data/ns3-amazon-music/secrets.json',
    );
    final publicFile = File(
      '${base.path}/extension-data/ns3-amazon-music/settings.json',
    );
    expect(
      await secretsFile.readAsString().then(
            (text) => text.contains('secret-token-value'),
          ),
      'secret persisted separately',
    );
    expect(
      await publicFile.readAsString().then(
            (text) => !text.contains('secret-token-value'),
          ),
      'public settings file has no secret',
    );

    var rejected = false;
    try {
      await manager.updateSettings('ns3-amazon-music', {'bogus': 1});
    } catch (_) {
      rejected = true;
    }
    expect(rejected, 'unknown setting rejected');

    rejected = false;
    try {
      await manager.updateSettings('ns3-amazon-music', {'quality': 'Bogus'});
    } catch (_) {
      rejected = true;
    }
    expect(rejected, 'invalid select option rejected');

    // Extension calls reach the selected isolate.
    final clearStream = await manager.callExtension(
      'ns3-stream',
      'clearCache',
    );
    expect(clearStream['success'] == true, 'stream clearCache works');
    final legacyClear = await manager.legacyCall('clearCache');
    expect(legacyClear['success'] == true, 'legacy clearCache works');
    final providerClear = await manager.callProvider(
      'metadata_provider',
      'clearCache',
      source: 'ns3-source',
    );
    expect(providerClear['success'] == true, 'provider clearCache works');

    // Disabled extensions keep their settings readable/writable through the
    // stateless Rust helpers and reload when re-enabled.
    await manager.setEnabled('ns3-amazon-music', false);
    var amazon = manager.extensionInfo('ns3-amazon-music')!;
    expect(!amazon.enabled && !amazon.loaded, 'amazon disabled/unloaded');
    final disabledUpdate = await manager.updateSettings('ns3-amazon-music', {
      'quality': 'Low',
    });
    expect(
      disabledUpdate['settings']['quality'] == 'Low',
      'disabled extension settings writable',
    );
    await manager.setEnabled('ns3-amazon-music', true);
    amazon = manager.extensionInfo('ns3-amazon-music')!;
    expect(amazon.enabled && amazon.loaded, 'amazon re-enabled and loaded');
    final reloaded = await manager.settingsPayloadFor('ns3-amazon-music');
    expect(
      reloaded['settings']['quality'] == 'Low',
      're-enabled extension sees persisted quality',
    );
    expect(
      (reloaded['secretsSet'] as List).contains('accessToken'),
      're-enabled extension sees persisted secret flag',
    );

    // Uninstall removes the installed package but leaves data by default.
    final removed = await manager.uninstallExtension('ns3-source');
    expect(removed, 'source uninstalled');
    expect(
      manager.extensionInfo('ns3-source') == null,
      'source gone from installed list',
    );
    expect(
      Directory('${base.path}/extension-data/ns3-source').existsSync(),
      'uninstall keeps extension data by default',
    );

    // Local package install validates checksum/trust before touching the
    // installed set, then loads the reinstalled extension.
    var checksumRejected = false;
    try {
      await client.installPackage(
        '$assetsDir/ns3-source.ns3ext',
        expectedSha256: List.filled(64, '0').join(),
        minTrust: 'checksum',
        source: 'local',
      );
    } catch (_) {
      checksumRejected = true;
    }
    expect(checksumRejected, 'bad local checksum rejected');
    expect(
      manager.extensionInfo('ns3-source') == null,
      'rejected checksum leaves extension uninstalled',
    );

    final localInstall = await client.installPackage(
      '$assetsDir/ns3-source.ns3ext',
      minTrust: 'unverified',
      source: 'local',
      enabled: true,
    );
    expect(
      localInstall != null &&
          localInstall.name == 'ns3-source' &&
          localInstall.enabled &&
          localInstall.loaded &&
          localInstall.source == 'local',
      'local package install loads source extension',
    );
    expect(
      Directory('${base.path}/extension-data/ns3-source').existsSync(),
      'reinstall reuses retained data directory',
    );
    await client.updateExtensionSettings('ns3-source', {
      'apiBase': 'https://changed.example.test',
    });
    final reinstalledSettings = await manager.settingsPayloadFor(
      'ns3-source',
    );
    expect(
      reinstalledSettings['settings']['apiBase'] ==
          'https://changed.example.test',
      'reinstalled extension settings are writable',
    );

    // Uninstall with deleteData removes settings/secrets/cache data too.
    final removedWithData = await manager.uninstallExtension(
      'ns3-source',
      deleteData: true,
    );
    expect(removedWithData, 'source uninstall with data succeeds');
    expect(
      !Directory('${base.path}/extension-data/ns3-source').existsSync(),
      'deleteData removes extension data directory',
    );
    final cleanInstall = await client.installPackage(
      '$assetsDir/ns3-source.ns3ext',
      minTrust: 'unverified',
      source: 'local',
    );
    expect(cleanInstall?.loaded == true, 'clean local reinstall loads');
    final cleanSettings = await manager.settingsPayloadFor('ns3-source');
    expect(
      cleanSettings['settings']['apiBase'] ==
          'https://api.example.myservice.com',
      'clean reinstall starts from manifest defaults',
    );

    // Registry flow against a localhost HTTPS-exempt development server:
    // redirect refresh, cache, checksum validation, provenance, update
    // detection and signed-trust enforcement.
    final sourcePath = '$assetsDir/ns3-source.ns3ext';
    final sourceBytes = await File(sourcePath).readAsBytes();
    final sourceSha = _inspectSha256(libPath, sourcePath);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final port = server.port;
    final registryUrl = 'http://127.0.0.1:$port/registry.json';
    final redirectUrl = 'http://127.0.0.1:$port/redirect';
    final packageUrl = 'http://127.0.0.1:$port/ns3-source.ns3ext';
    var advertisedVersion = '1.0.0';
    final serverSub = server.listen((request) async {
      final path = request.uri.path;
      try {
        if (path == '/redirect') {
          request.response.statusCode = HttpStatus.found;
          request.response.headers.set(
            HttpHeaders.locationHeader,
            '/registry.json',
          );
          await request.response.close();
          return;
        }
        if (path == '/registry.json' || path == '/ns3-source.ns3ext') {
          if (path == '/registry.json') {
            request.response.headers.contentType = ContentType.json;
            request.response.write(
              jsonEncode({
                'schemaVersion': 1,
                'extensions': [
                  {
                    'id': 'ns3-source',
                    'displayName': 'ns3 Source (registry)',
                    'description': 'Registry smoke package',
                    'version': advertisedVersion,
                    'url': packageUrl,
                    'sha256': sourceSha,
                  },
                ],
              }),
            );
          } else {
            request.response.headers.contentType = ContentType.binary;
            request.response.add(sourceBytes);
          }
          await request.response.close();
          return;
        }
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      } catch (_) {
        // Client disconnects are reflected in manager errors below.
      }
    });
    try {
      var insecureRejected = false;
      try {
        await manager.refreshRegistry('http://example.com/registry.json');
      } catch (_) {
        insecureRejected = true;
      }
      expect(insecureRejected, 'non-localhost HTTP registry rejected');

      final redirected = await manager.refreshRegistry(redirectUrl);
      expect(
        redirected.url == redirectUrl,
        'registry cache keeps requested URL after redirect',
      );
      expect(
        redirected.entries.length == 1 &&
            redirected.entries.first.id == 'ns3-source' &&
            redirected.entries.first.version == '1.0.0',
        'registry fetch parses entry',
      );
      expect(
        File('${base.path}/extensions/registry.json').existsSync(),
        'registry index cached to disk',
      );
      final cachedRegistry = await manager.loadCachedRegistry();
      expect(
        cachedRegistry != null &&
            cachedRegistry.entries.length == 1 &&
            cachedRegistry.entries.first.id == 'ns3-source',
        'cached registry loads',
      );

      final entry = redirected.entries.first;
      final badEntry = RegistryEntryInfo(<String, dynamic>{
        ...entry.raw,
        'sha256': List.filled(64, '0').join(),
      });
      var badRegistryChecksum = false;
      try {
        await manager.installFromRegistry(
          registryUrl: redirectUrl,
          entry: badEntry,
          minTrust: 'checksum',
        );
      } catch (error) {
        badRegistryChecksum = '$error'.contains('checksum mismatch');
      }
      expect(
        badRegistryChecksum,
        'registry checksum mismatch rejected before install',
      );
      expect(
        manager.extensionInfo('ns3-source')?.loaded == true,
        'failed registry install keeps local extension intact',
      );

      final registryRemoved = await manager.uninstallExtension('ns3-source');
      expect(registryRemoved, 'source uninstalled before registry install');
      final registryInstalled = await manager.installFromRegistry(
        registryUrl: redirectUrl,
        entry: entry,
        minTrust: 'checksum',
      );
      expect(
        registryInstalled != null &&
            registryInstalled.loaded &&
            registryInstalled.source == 'registry' &&
            registryInstalled.trust == ExtensionTrustTier.checksum &&
            registryInstalled.registryUrl == redirectUrl,
        'registry package installs with checksum trust and provenance',
      );
      expect(
        (await manager.settingsPayloadFor('ns3-source'))['settings']
                ['apiBase'] ==
            'https://api.example.myservice.com',
        'registry install uses manifest defaults',
      );

      var signedRequiredRejected = false;
      try {
        await manager.installFromRegistry(
          registryUrl: redirectUrl,
          entry: entry,
          minTrust: 'signed',
        );
      } catch (error) {
        signedRequiredRejected = '$error'.contains('below required minimum');
      }
      expect(
        signedRequiredRejected,
        'unsigned registry package rejected at signed minTrust',
      );

      advertisedVersion = '2.0.0';
      final refreshed = await manager.refreshRegistry(redirectUrl);
      expect(
        refreshed.entries.first.version == '2.0.0',
        'registry refresh picks up new advertised version',
      );
      final updates = manager.availableUpdates(redirectUrl);
      expect(
        updates.length == 1 && updates.first.version == '2.0.0',
        'availableUpdates detects newer registry version',
      );
      var versionMismatchRejected = false;
      try {
        await manager.installFromRegistry(
          registryUrl: redirectUrl,
          entry: refreshed.entries.first,
          minTrust: 'checksum',
        );
      } catch (error) {
        versionMismatchRejected = '$error'.contains(
          'does not match expected',
        );
      }
      expect(
        versionMismatchRejected,
        'registry entry/manifest version mismatch rejected',
      );
      final afterMismatch = manager.extensionInfo('ns3-source');
      expect(
        afterMismatch?.version == '1.0.0' && afterMismatch?.loaded == true,
        'failed registry update keeps installed version',
      );
    } finally {
      await serverSub.cancel();
      await server.close(force: true);
    }

    print(
        'extension manager smoke OK: ${manager.extensions.map((e) => e.name).join(', ')}');
  } finally {
    manager.dispose();
    await base.delete(recursive: true);
  }
}
