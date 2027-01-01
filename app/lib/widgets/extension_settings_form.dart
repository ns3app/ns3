import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../backend.dart';
import '../services/apple_music_auth.dart';
import '../services/extension_settings.dart';
import '../services/player_controller.dart';

/// Generic, manifest-driven settings renderer for one installed extension.
///
/// Supports `string`, `text`, `password`, `number`, `boolean`, `select` and
/// `button` manifest setting definitions. Secret values are never prefilled
/// from the backend; only whether they are set is shown.
class ExtensionSettingsForm extends StatefulWidget {
  final BackendClient backend;
  final ExtensionInfo extension;
  final VoidCallback? onChanged;

  const ExtensionSettingsForm({
    super.key,
    required this.backend,
    required this.extension,
    this.onChanged,
  });

  @override
  State<ExtensionSettingsForm> createState() => _ExtensionSettingsFormState();
}

class _ExtensionSettingsFormState extends State<ExtensionSettingsForm> {
  final Map<String, TextEditingController> _controllers = {};
  Map<String, dynamic> _settings = const {};
  List<String> _secretsSet = const [];
  List<String> _missingRequired = const [];
  bool _loading = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant ExtensionSettingsForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.extension.name != widget.extension.name ||
        oldWidget.extension.version != widget.extension.version) {
      _disposeControllers();
      _load();
    }
  }

  @override
  void dispose() {
    _disposeControllers();
    super.dispose();
  }

  void _disposeControllers() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    _controllers.clear();
  }

  List<Map<String, dynamic>> get _defs => widget.extension.settingDefs;

  bool _isSecret(Map<String, dynamic> def) =>
      def['secret'] == true || def['type'] == 'password';

  String _key(Map<String, dynamic> def) => '${def['key'] ?? ''}';

  String _label(Map<String, dynamic> def) {
    final label = '${def['label'] ?? ''}'.trim();
    return label.isEmpty ? _key(def) : label;
  }

  String _displayValue(Object? value) {
    if (value == null) return '';
    if (value is double && value == value.roundToDouble()) {
      return value.toInt().toString();
    }
    return '$value';
  }

  TextEditingController _controllerFor(String key) =>
      _controllers.putIfAbsent(key, TextEditingController.new);

  int _loadSeq = 0;

  Future<void> _load() async {
    final seq = ++_loadSeq;
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final payload = await widget.backend.settingsPayloadFor(
        widget.extension.name,
      );
      if (!mounted || seq != _loadSeq) return;
      _applyPayload(payload, syncControllers: true);
      setState(() => _loading = false);
    } catch (error, stack) {
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _loading = false;
        _error = '$error';
      });
      debugPrint('extension settings load failed: $error\n$stack');
    }
  }

  void _applyPayload(
    Map<String, dynamic> payload, {
    required bool syncControllers,
  }) {
    final rawSettings = payload['settings'];
    final settings = rawSettings is Map
        ? Map<String, dynamic>.from(rawSettings)
        : <String, dynamic>{};
    final rawSecrets = payload['secretsSet'];
    final rawMissing = payload['missingRequired'];
    final secrets = rawSecrets is List
        ? rawSecrets.map((entry) => '$entry').toList(growable: false)
        : const <String>[];
    final missing = rawMissing is List
        ? rawMissing.map((entry) => '$entry').toList(growable: false)
        : const <String>[];

    if (syncControllers) {
      for (final def in _defs) {
        final kind = '${def['type'] ?? 'string'}';
        if (kind == 'button' || kind == 'boolean' || kind == 'select') {
          continue;
        }
        final key = _key(def);
        if (key.isEmpty) continue;
        final controller = _controllerFor(key);
        if (_isSecret(def)) {
          controller.clear();
        } else {
          controller.text = _displayValue(settings[key] ?? def['default']);
        }
      }
    }

    _settings = settings;
    _secretsSet = secrets;
    _missingRequired = missing;
  }

  void _showMessage(String message, {bool error = false}) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          backgroundColor:
              error ? Theme.of(context).colorScheme.errorContainer : null,
        ),
      );
  }

  Future<void> _save(String key, Object? value) async {
    if (_saving || key.isEmpty) return;
    final secret = _defs.any((def) => _key(def) == key && _isSecret(def));
    setState(() => _saving = true);
    try {
      final payload = await widget.backend.updateExtensionSettings(
        widget.extension.name,
        {key: value},
      );
      if (!mounted) return;
      _applyPayload(payload, syncControllers: false);
      if (secret) _controllerFor(key).clear();
      try {
        await ExtensionSettings.instance.load(widget.backend);
      } catch (_) {
        // Derived app settings refresh is best-effort.
      }
      widget.onChanged?.call();
      _showMessage('Saved');
    } catch (error) {
      _showMessage('Save failed: $error', error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveText(Map<String, dynamic> def) async {
    final key = _key(def);
    final controller = _controllerFor(key);
    final text = controller.text;
    final kind = '${def['type'] ?? 'string'}';
    if (_isSecret(def)) {
      if (text.trim().isEmpty) {
        _showMessage('Enter a new value to update ${_label(def)}');
        return;
      }
      await _save(key, text);
      return;
    }
    if (kind == 'number') {
      final parsed = num.tryParse(text.trim());
      if (parsed == null || !parsed.isFinite) {
        _showMessage('${_label(def)} must be a finite number', error: true);
        return;
      }
      await _save(key, parsed);
      return;
    }
    if (def['required'] == true && text.trim().isEmpty) {
      _showMessage('${_label(def)} is required', error: true);
      return;
    }
    await _save(key, text);
  }

  Future<void> _runAction(Map<String, dynamic> def) async {
    final action = '${def['action'] ?? ''}'.trim();
    if (_saving || action.isEmpty) return;
    setState(() => _saving = true);
    try {
      if (action == 'connectAppleMusic' &&
          widget.extension.name == 'ns3-apple-music') {
        final payload = await AppleMusicAuthService.connect(widget.backend);
        PlayerController.instance.onAppleMusicAccountConnected();
        if (!mounted) return;
        if (payload != null) {
          _applyPayload(payload, syncControllers: false);
        }
        widget.onChanged?.call();
        _showMessage('Apple Music connected');
      } else if (action == 'exportAppleOwnerSession' &&
          widget.extension.name == 'ns3-apple-music') {
        final path = await AppleMusicAuthService.exportOwnerSession(
          widget.backend,
        );
        if (!mounted) return;
        _showMessage('Owner session exported to app-private file: $path');
        return;
      } else {
        await widget.backend.callExtension(widget.extension.name, action, []);
        if (!mounted) return;
        await _load();
        widget.onChanged?.call();
        _showMessage('${_label(def)} completed');
      }
    } on PlatformException catch (error) {
      final message = '${error.message ?? ''}'.trim();
      if (error.code == 'apple_music_auth' &&
          message.toLowerCase().contains('cancel')) {
        _showMessage('Apple Music connection cancelled');
      } else {
        _showMessage(
          '${_label(def)} failed: ${message.isNotEmpty ? message : error.code}',
          error: true,
        );
      }
    } catch (error) {
      _showMessage('${_label(def)} failed: $error', error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Could not load settings: $_error',
                style: TextStyle(color: scheme.error)),
            const SizedBox(height: 12),
            FilledButton.tonalIcon(
              onPressed: _load,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Retry'),
            ),
          ],
        ),
      );
    }

    final children = <Widget>[];
    if (_missingRequired.isNotEmpty) {
      children.add(
        Container(
          margin: const EdgeInsets.fromLTRB(16, 16, 16, 4),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: scheme.errorContainer,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.error_outline_rounded, color: scheme.onErrorContainer),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Required settings missing: ${_missingRequired.join(', ')}',
                  style: TextStyle(
                    color: scheme.onErrorContainer,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    for (final def in _defs) {
      final kind = '${def['type'] ?? 'string'}';
      final key = _key(def);
      if (key.isEmpty) continue;
      if (widget.extension.name == 'ns3-apple-music' &&
          (key == 'appleMediaUserToken' ||
              (key == 'appleDeveloperToken' &&
                  AppleMusicAuthService.hasSharedOwnerSession))) {
        // Managed by the in-app Connect flow or the bundled owner session.
        continue;
      }
      switch (kind) {
        case 'boolean':
          final value = _settings[key] == true;
          children.add(
            SwitchListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 16),
              title: Text(
                _label(def),
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: '${def['description'] ?? ''}'.isEmpty
                  ? null
                  : Text('${def['description']}'),
              value: value,
              onChanged: _saving ? null : (next) => _save(key, next),
            ),
          );
          break;
        case 'select':
          final options = (def['options'] as List? ?? const [])
              .map((entry) => '$entry')
              .toList(growable: false);
          final currentValue = _settings[key];
          final current =
              currentValue != null && options.contains('$currentValue')
                  ? '$currentValue'
                  : (options.isNotEmpty ? options.first : null);
          children.add(
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _label(def),
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  if ('${def['description'] ?? ''}'.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        '${def['description']}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        isExpanded: true,
                        value: current,
                        items: [
                          for (final option in options)
                            DropdownMenuItem(
                              value: option,
                              child: Text(option),
                            ),
                        ],
                        onChanged: _saving || current == null
                            ? null
                            : (next) {
                                if (next != null && next != current) {
                                  _save(key, next);
                                }
                              },
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
          break;
        case 'button':
          final action = '${def['action'] ?? ''}'.trim();
          if (action == 'connectAppleMusic' &&
              AppleMusicAuthService.hasSharedOwnerSession) {
            children.add(
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                leading:
                    Icon(Icons.verified_user_rounded, color: scheme.primary),
                title: const Text(
                  'Shared Apple Music account',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'Streaming uses the account bundled with this build. '
                  'No sign-in is needed.',
                ),
              ),
            );
            break;
          }
          if (action == 'exportAppleOwnerSession' &&
              (AppleMusicAuthService.hasSharedOwnerSession ||
                  !_secretsSet.contains('appleMediaUserToken'))) {
            break;
          }
          final actionAvailable =
              widget.extension.enabled && widget.extension.loaded;
          final description = '${def['description'] ?? ''}'.trim();
          final connected = action == 'connectAppleMusic' &&
              _secretsSet.contains('appleMediaUserToken');
          final helper = [
            if (connected) 'Connected',
            if (description.isNotEmpty) description,
            if (!actionAvailable) 'Enable the extension to run this action',
          ].join(' • ');
          children.add(
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 16),
              title: Text(
                _label(def),
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: helper.isEmpty ? null : Text(helper),
              trailing: OutlinedButton(
                onPressed: _saving || action.isEmpty || !actionAvailable
                    ? null
                    : () => _runAction(def),
                child: Text(
                  action == 'connectAppleMusic'
                      ? (_secretsSet.contains('appleMediaUserToken')
                          ? 'Reconnect'
                          : 'Connect')
                      : 'Run',
                ),
              ),
            ),
          );
          break;
        case 'string':
        case 'text':
        case 'password':
        case 'number':
          final secret = _isSecret(def);
          final controller = _controllerFor(key);
          final isSet = secret && _secretsSet.contains(key);
          final description = '${def['description'] ?? ''}'.trim();
          final missing = _missingRequired.contains(key);
          final helperParts = <String>[
            if (description.isNotEmpty) description,
            if (isSet) 'Secret is set — leave blank to keep the current value',
            if (missing) 'Required',
          ];
          children.add(
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: controller,
                    enabled: !_saving,
                    obscureText: secret,
                    keyboardType: kind == 'number'
                        ? const TextInputType.numberWithOptions(decimal: true)
                        : TextInputType.text,
                    maxLines: kind == 'text' ? 3 : 1,
                    onSubmitted: kind == 'text' ? null : (_) => _saveText(def),
                    decoration: InputDecoration(
                      labelText:
                          '${_label(def)}${def['required'] == true ? ' *' : ''}',
                      hintText: isSet ? '••••••••' : null,
                      helperText:
                          helperParts.isEmpty ? null : helperParts.join(' • '),
                      helperMaxLines: 3,
                      errorText: missing ? 'Required' : null,
                      suffixIcon: IconButton(
                        tooltip: 'Save',
                        onPressed: _saving ? null : () => _saveText(def),
                        icon: const Icon(Icons.check_rounded),
                      ),
                    ),
                  ),
                  if (isSet)
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        onPressed: _saving ? null : () => _save(key, ''),
                        child: const Text('Clear secret'),
                      ),
                    ),
                ],
              ),
            ),
          );
          break;
        default:
          children.add(
            ListTile(
              dense: true,
              title: Text('${_label(def)} (unsupported: $kind)'),
            ),
          );
      }
    }

    if (children.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(20),
        child: Text(
          'This extension does not declare any configurable settings.',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      );
    }
    if (_saving) {
      children.insert(
        0,
        const LinearProgressIndicator(minHeight: 2),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }
}
