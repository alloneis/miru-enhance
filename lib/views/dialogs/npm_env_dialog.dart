import 'dart:io';

import 'package:fluent_ui/fluent_ui.dart' as fluent;
import 'package:flutter/material.dart';
import 'package:miru_app/data/services/js_env_service.dart';
import 'package:miru_app/utils/i18n.dart';
import 'package:miru_app/views/widgets/messenger.dart';
import 'package:miru_app/views/widgets/platform_widget.dart';
import 'package:miru_app/views/widgets/progress.dart';

class NpmEnvDialog extends StatefulWidget {
  const NpmEnvDialog({super.key});

  static Future<void> show(BuildContext context) async {
    if (Platform.isAndroid) {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (context) => const NpmEnvDialog(),
      );
      return;
    }
    await fluent.showDialog(
      context: context,
      builder: (context) => const NpmEnvDialog(),
    );
  }

  @override
  State<NpmEnvDialog> createState() => _NpmEnvDialogState();
}

class _NpmEnvDialogState extends State<NpmEnvDialog> {
  late final TextEditingController _packageNameController =
      TextEditingController();
  late final TextEditingController _registryController =
      TextEditingController();

  String? _workspacePath;
  List<String> _packages = const [];
  bool _installing = false;
  bool _syncing = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    _packageNameController.dispose();
    _registryController.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      await JsEnvService.instance.ensureNpmWorkspace();
      final npmDir = await JsEnvService.instance.getNpmWorkspaceDir();
      final packages = await JsEnvService.instance.getInstalledNpmPackages();
      if (!mounted) {
        return;
      }
      setState(() {
        _workspacePath = npmDir.path;
        _packages = packages;
      });
    } catch (_) {
      if (!mounted) {
        return;
      }
      setState(() {
        _workspacePath = null;
        _packages = const [];
      });
    }
  }

  Future<void> _install() async {
    final packageName = _packageNameController.text.trim();
    if (packageName.isEmpty || _installing) {
      return;
    }
    setState(() {
      _installing = true;
    });

    final registry = _registryController.text.trim();
    final success = await JsEnvService.instance.runNpmInstall(
      packageName: packageName,
      registry: registry.isEmpty ? null : registry,
    );
    if (!mounted) {
      return;
    }
    setState(() {
      _installing = false;
    });
    showPlatformSnackbar(
      context: context,
      content: success
          ? 'extension-npm.install-success'.i18n
          : 'extension-npm.install-failed'.i18n,
      severity: success
          ? fluent.InfoBarSeverity.success
          : fluent.InfoBarSeverity.error,
    );
    if (success) {
      _packageNameController.clear();
      await _refresh();
    }
  }

  Future<void> _openTerminal() async {
    if (Platform.isAndroid) {
      showPlatformSnackbar(
        context: context,
        content: 'extension-npm.terminal-desktop-only'.i18n,
      );
      return;
    }
    await JsEnvService.instance.openNpmTerminal();
  }

  Future<void> _syncBundle() async {
    if (_syncing) {
      return;
    }
    setState(() {
      _syncing = true;
    });
    final success = await JsEnvService.instance.buildAndSyncNpmBundle();
    if (!mounted) {
      return;
    }
    setState(() {
      _syncing = false;
    });
    showPlatformSnackbar(
      context: context,
      content: success
          ? 'extension-npm.sync-success'.i18n
          : 'extension-npm.sync-failed'.i18n,
      severity: success
          ? fluent.InfoBarSeverity.success
          : fluent.InfoBarSeverity.error,
    );
  }

  Widget _buildWorkspaceInfo(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'extension-npm.workspace'.i18n,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 4),
        SelectableText(_workspacePath ?? '-'),
        const SizedBox(height: 12),
        Text(
          'extension-npm.installed'.i18n,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 4),
        if (_packages.isEmpty)
          Text('extension-npm.none'.i18n)
        else
          SelectableText(_packages.map((package) => '• $package').join('\n')),
      ],
    );
  }

  Widget _buildAndroid(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        left: 16,
        right: 16,
        top: 8,
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'extension-npm.title'.i18n,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 16),
            _buildWorkspaceInfo(context),
            const SizedBox(height: 16),
            TextField(
              controller: _packageNameController,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: 'extension-npm.package-name'.i18n,
                hintText: 'extension-npm.package-name-hint'.i18n,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _registryController,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: 'extension-npm.registry'.i18n,
                hintText: 'extension-npm.registry-hint'.i18n,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _installing ? null : _install,
                    icon: _installing
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: ProgressRing(),
                          )
                        : const Icon(Icons.download),
                    label: Text(
                      _installing
                          ? 'extension-npm.installing'.i18n
                          : 'extension-npm.install'.i18n,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _syncing ? null : _syncBundle,
                    icon: _syncing
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: ProgressRing(),
                          )
                        : const Icon(Icons.sync),
                    label: Text(
                      _syncing
                          ? 'extension-npm.syncing'.i18n
                          : 'extension-npm.sync-bundle'.i18n,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _openTerminal,
                    icon: const Icon(Icons.terminal),
                    label: Text('extension-npm.open-terminal'.i18n),
                  ),
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text('common.close'.i18n),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDesktop(BuildContext context) {
    return fluent.ContentDialog(
      title: Text('extension-npm.title'.i18n),
      constraints: const BoxConstraints(maxWidth: 520),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildWorkspaceInfo(context),
              const SizedBox(height: 16),
              fluent.TextBox(
                controller: _packageNameController,
                placeholder: 'extension-npm.package-name'.i18n,
                prefix: const Icon(fluent.FluentIcons.package),
              ),
              const SizedBox(height: 12),
              fluent.TextBox(
                controller: _registryController,
                placeholder: 'extension-npm.registry'.i18n,
                prefix: const Icon(fluent.FluentIcons.globe),
              ),
            ],
          ),
        ),
      ),
      actions: [
        fluent.Button(
          onPressed: () => Navigator.of(context).pop(),
          child: Text('common.close'.i18n),
        ),
        fluent.Button(
          onPressed: _syncing ? null : _syncBundle,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_syncing)
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: ProgressRing(),
                ),
              if (_syncing) const SizedBox(width: 8),
              Text(
                _syncing
                    ? 'extension-npm.syncing'.i18n
                    : 'extension-npm.sync-bundle'.i18n,
              ),
            ],
          ),
        ),
        fluent.Button(
          onPressed: _openTerminal,
          child: Text('extension-npm.open-terminal'.i18n),
        ),
        fluent.FilledButton(
          onPressed: _installing ? null : _install,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_installing)
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: ProgressRing(),
                ),
              if (_installing) const SizedBox(width: 8),
              Text(
                _installing
                    ? 'extension-npm.installing'.i18n
                    : 'extension-npm.install'.i18n,
              ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return PlatformBuildWidget(
      androidBuilder: _buildAndroid,
      desktopBuilder: _buildDesktop,
    );
  }
}
