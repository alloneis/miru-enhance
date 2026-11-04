import 'dart:io';

import 'package:fluent_ui/fluent_ui.dart' as fluent;
import 'package:flutter/material.dart';
import 'package:miru_app/models/extension.dart';
import 'package:miru_app/utils/i18n.dart';
import 'package:miru_app/utils/network_test.dart';
import 'package:miru_app/views/widgets/platform_widget.dart';
import 'package:miru_app/views/widgets/progress.dart';

class NetworkTestDialog extends StatefulWidget {
  const NetworkTestDialog({super.key, required this.extension});

  final Extension extension;

  static Future<void> show(
    BuildContext context, {
    required Extension extension,
  }) async {
    if (Platform.isAndroid) {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (context) => NetworkTestDialog(extension: extension),
      );
      return;
    }
    await fluent.showDialog(
      context: context,
      builder: (context) => NetworkTestDialog(extension: extension),
    );
  }

  @override
  State<NetworkTestDialog> createState() => _NetworkTestDialogState();
}

class _NetworkTestDialogState extends State<NetworkTestDialog> {
  late final TextEditingController _urlController =
      TextEditingController(text: widget.extension.webSite);

  NetworkTestResult? _result;
  bool _isTesting = false;

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }

  Future<void> _test() async {
    final url = _urlController.text.trim();
    if (url.isEmpty || _isTesting) {
      return;
    }
    setState(() {
      _isTesting = true;
      _result = null;
    });
    final result = await NetworkTestService.testUrl(url);
    if (!mounted) {
      return;
    }
    setState(() {
      _isTesting = false;
      _result = result;
    });
  }

  Color _latencyColor(NetworkTestResult result) {
    if (!result.success || result.latencyMs >= 1500) {
      return Colors.red;
    }
    if (result.latencyMs < 500) {
      return Colors.green;
    }
    return Colors.orange;
  }

  Widget _buildStatusPill(NetworkTestResult result) {
    final color = _latencyColor(result);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.circle, size: 10, color: color),
          const SizedBox(width: 6),
          Text(
            result.success
                ? '${result.latencyMs} ms'
                : 'network-test.failed'.i18n,
            style: TextStyle(color: color, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }

  Widget _buildResult(BuildContext context) {
    if (_isTesting) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const ProgressRing(),
            const SizedBox(width: 12),
            Text('network-test.testing'.i18n),
          ],
        ),
      );
    }
    final result = _result;
    if (result == null) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _buildStatusPill(result),
            Text(
              '${'network-test.status-code'.i18n}: '
              '${result.statusCode ?? '-'}',
            ),
          ],
        ),
        if (!result.success && result.errorMessage != null) ...[
          const SizedBox(height: 8),
          Text(
            result.errorMessage!,
            style: const TextStyle(color: Colors.red, fontSize: 12),
          ),
        ],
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
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.extension.name,
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _urlController,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: 'network-test.url'.i18n,
              hintText: 'https://example.com',
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _isTesting ? null : _test,
                  icon: const Icon(Icons.network_check),
                  label: Text(
                    _isTesting
                        ? 'network-test.testing'.i18n
                        : 'network-test.test'.i18n,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text('common.close'.i18n),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _buildResult(context),
        ],
      ),
    );
  }

  Widget _buildDesktop(BuildContext context) {
    return fluent.ContentDialog(
      title: Text(widget.extension.name),
      constraints: const BoxConstraints(maxWidth: 420),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          fluent.TextBox(
            controller: _urlController,
            placeholder: 'network-test.url'.i18n,
            prefix: const Icon(fluent.FluentIcons.link),
          ),
          const SizedBox(height: 16),
          _buildResult(context),
        ],
      ),
      actions: [
        fluent.Button(
          onPressed: () => Navigator.of(context).pop(),
          child: Text('common.close'.i18n),
        ),
        fluent.FilledButton(
          onPressed: _isTesting ? null : _test,
          child: Text(
            _isTesting ? 'network-test.testing'.i18n : 'network-test.test'.i18n,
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
