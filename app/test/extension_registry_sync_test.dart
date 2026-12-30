import 'package:flutter_test/flutter_test.dart';
import 'package:ns3/services/extension_manager.dart';

void main() {
  RegistryEntryInfo entry(String id, String version) => RegistryEntryInfo({
        'id': id,
        'displayName': id,
        'version': version,
        'url': 'https://raw.githubusercontent.com/ns3app/ns3-extensions/main/packages/$id.ns3ext',
        'sha256': '0' * 64,
      });

  test('default registry URL points to ns3app/ns3-extensions', () {
    expect(
      kDefaultExtensionRegistryUrl,
      'https://raw.githubusercontent.com/ns3app/ns3-extensions/main/registry.json',
    );
  });

  test('compareExtensionVersions handles semver core and prereleases', () {
    expect(compareExtensionVersions('1.3.3', '1.3.2'), greaterThan(0));
    expect(compareExtensionVersions('v2.0.0', '1.9.9'), greaterThan(0));
    expect(compareExtensionVersions('1.0.0', '1.0.0+1'), 0);
    expect(compareExtensionVersions('1.0.0-alpha.1', '1.0.0'), lessThan(0));
    expect(compareExtensionVersions('1.0.0-beta.2', '1.0.0-beta.10'), lessThan(0));
  });

  test('planRegistrySync installs missing non-dismissed and updates outdated', () {
    final plan = planRegistrySync(
      entries: [
        entry('ns3-stream', '1.3.3'),
        entry('ns3-amazon-music', '1.0.0'),
        entry('ns3-apple-music', '1.0.0'),
        entry('ns3-new', '1.0.0'),
      ],
      installedVersions: {
        'ns3-stream': '1.3.2',
        'ns3-amazon-music': '1.0.0',
      },
      dismissedIds: {'ns3-apple-music'},
    );

    expect(plan.toInstall.map((e) => e.id).toList(), ['ns3-new']);
    expect(plan.toUpdate.map((e) => e.id).toList(), ['ns3-stream']);
  });

  test('planRegistrySync skips missing when autoInstallMissing is false', () {
    final plan = planRegistrySync(
      entries: [
        entry('ns3-stream', '1.4.0'),
        entry('ns3-new', '1.0.0'),
      ],
      installedVersions: {'ns3-stream': '1.3.2'},
      dismissedIds: const {},
      autoInstallMissing: false,
    );

    expect(plan.toInstall, isEmpty);
    expect(plan.toUpdate.map((e) => e.id).toList(), ['ns3-stream']);
  });
}
