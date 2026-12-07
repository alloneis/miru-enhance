import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:miru_app/models/extension.dart';
import 'package:miru_app/utils/extension.dart';
import 'package:miru_app/utils/i18n.dart';

/// In-app Extension Debug Console & Network Inspector for Android (and mobile
/// platforms where `desktop_multi_window` is unavailable).
///
/// Provides full parity with Desktop's `ExtensionDebugWindow`:
/// 1. Console logs filtered by extension
/// 2. Live HTTP request/response inspector (headers, status, body)
/// 3. Interactive extension method runner (`latest`, `search`, `detail`, `watch`)
class AndroidExtensionDebugPage extends StatefulWidget {
  const AndroidExtensionDebugPage({super.key, this.initialPackage});

  final String? initialPackage;

  @override
  State<AndroidExtensionDebugPage> createState() =>
      _AndroidExtensionDebugPageState();
}

class _AndroidExtensionDebugPageState extends State<AndroidExtensionDebugPage> {
  String? _selectedPackage;
  String _debugMethod = 'latest';
  final TextEditingController _arg1Controller = TextEditingController();
  final TextEditingController _pageController =
      TextEditingController(text: '1');
  String _debugOutput = '';
  bool _runningDebug = false;

  @override
  void initState() {
    super.initState();
    _selectedPackage = widget.initialPackage;
  }

  @override
  void dispose() {
    _arg1Controller.dispose();
    _pageController.dispose();
    super.dispose();
  }

  List<Extension> get _installedExtensions =>
      ExtensionUtils.runtimes.values.map((e) => e.extension).toList();

  Future<void> _executeMethod() async {
    final pkg = _selectedPackage ??
        (_installedExtensions.isNotEmpty
            ? _installedExtensions.first.package
            : null);
    if (pkg == null) {
      setState(() {
        _debugOutput = 'No extension installed';
      });
      return;
    }
    final service = ExtensionUtils.runtimes[pkg];
    if (service == null) {
      setState(() {
        _debugOutput = 'Extension runtime "$pkg" is not loaded';
      });
      return;
    }

    setState(() {
      _runningDebug = true;
      _debugOutput = 'Running $pkg.$_debugMethod(...) ...';
    });

    try {
      final page = int.tryParse(_pageController.text.trim()) ?? 1;
      final arg = _arg1Controller.text.trim();
      dynamic res;
      switch (_debugMethod) {
        case 'latest':
          res = await service.latest(page);
          break;
        case 'search':
          res = await service.search(arg, page);
          break;
        case 'detail':
          res = await service.detail(arg);
          break;
        case 'watch':
          res = await service.watch(arg);
          break;
        default:
          res = 'Unsupported method: $_debugMethod';
      }
      const encoder = JsonEncoder.withIndent('  ');
      String formatted;
      try {
        formatted = encoder.convert(res);
      } catch (_) {
        formatted = res.toString();
      }
      if (!mounted) return;
      setState(() {
        _debugOutput = formatted;
      });
    } catch (e, st) {
      if (!mounted) return;
      setState(() {
        _debugOutput = 'Error: $e\n\n$st';
      });
    } finally {
      if (mounted) {
        setState(() {
          _runningDebug = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final extensions = _installedExtensions;
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: Text('settings.extension-log'.i18n),
          actions: [
            IconButton(
              tooltip: 'common.clear'.i18n,
              icon: const Icon(Icons.delete_sweep_outlined),
              onPressed: () {
                ExtensionUtils.logs.clear();
                ExtensionUtils.networkLogs.clear();
              },
            ),
          ],
          bottom: const TabBar(
            tabs: [
              Tab(text: 'Log'),
              Tab(text: 'Network'),
              Tab(text: 'Debug'),
            ],
          ),
        ),
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
              child: DropdownButtonFormField<String?>(
                value: extensions.any((e) => e.package == _selectedPackage)
                    ? _selectedPackage
                    : null,
                isExpanded: true,
                decoration: const InputDecoration(
                  isDense: true,
                  border: OutlineInputBorder(),
                  labelText: 'Extension Filter',
                ),
                items: [
                  const DropdownMenuItem<String?>(
                    value: null,
                    child: Text('All Extensions'),
                  ),
                  for (final ext in extensions)
                    DropdownMenuItem<String?>(
                      value: ext.package,
                      child: Text(
                        '${ext.name} (${ext.package})',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (val) {
                  setState(() {
                    _selectedPackage = val;
                  });
                },
              ),
            ),
            Expanded(
              child: TabBarView(
                children: [
                  _buildLogsTab(),
                  _buildNetworkTab(),
                  _buildDebugRunnerTab(extensions),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLogsTab() {
    return Obx(() {
      final filtered = ExtensionUtils.logs.where((item) {
        if (_selectedPackage == null) return true;
        return item.extension.package == _selectedPackage;
      }).toList();

      if (filtered.isEmpty) {
        return Center(child: Text('common.no-result'.i18n));
      }
      return ListView.separated(
        padding: const EdgeInsets.all(12),
        itemCount: filtered.length,
        separatorBuilder: (_, __) => const Divider(height: 12),
        itemBuilder: (context, index) {
          final log = filtered[filtered.length - 1 - index];
          final isError = log.level == ExtensionLogLevel.error;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: isError
                          ? Colors.red.withValues(alpha: 0.2)
                          : Colors.blue.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      isError ? 'ERROR' : 'INFO',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: isError ? Colors.redAccent : Colors.lightBlue,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      log.extension.name,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Text(
                    '${log.time.hour.toString().padLeft(2, '0')}:'
                    '${log.time.minute.toString().padLeft(2, '0')}:'
                    '${log.time.second.toString().padLeft(2, '0')}',
                    style: const TextStyle(fontSize: 11, color: Colors.grey),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              SelectableText(
                log.content,
                style: const TextStyle(fontSize: 12.5, fontFamily: 'monospace'),
              ),
            ],
          );
        },
      );
    });
  }

  Widget _buildNetworkTab() {
    return Obx(() {
      final entries = ExtensionUtils.networkLogs.values.where((item) {
        if (_selectedPackage == null) return true;
        return item.extension.package == _selectedPackage;
      }).toList();

      if (entries.isEmpty) {
        return Center(child: Text('common.no-result'.i18n));
      }
      return ListView.builder(
        padding: const EdgeInsets.all(8),
        itemCount: entries.length,
        itemBuilder: (context, index) {
          final net = entries[entries.length - 1 - index];
          final status = net.statusCode;
          final ok = status != null && status >= 200 && status < 400;
          return Card(
            child: ListTile(
              dense: true,
              leading: Text(
                '${net.method.toUpperCase()}\n${status ?? "..."}',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  color: status == null
                      ? Colors.orange
                      : (ok ? Colors.green : Colors.redAccent),
                ),
              ),
              title: Text(
                net.url,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12.5),
              ),
              subtitle: Text(net.extension.name),
              onTap: () => _showNetworkDetail(context, net),
            ),
          );
        },
      );
    });
  }

  void _showNetworkDetail(BuildContext context, ExtensionNetworkLog net) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) {
        const encoder = JsonEncoder.withIndent('  ');
        final reqHeaders = encoder.convert(net.requestHeaders);
        final resHeaders = encoder.convert(net.responseHeaders ?? const {});
        final body = net.responseBody ?? '';
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.75,
          maxChildSize: 0.95,
          builder: (context, scrollController) {
            return ListView(
              controller: scrollController,
              padding: const EdgeInsets.all(16),
              children: [
                Text(
                  '${net.method.toUpperCase()} [${net.statusCode ?? "pending"}]',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 4),
                SelectableText(net.url),
                const Divider(height: 24),
                const Text(
                  'Request Headers',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 4),
                SelectableText(reqHeaders),
                const Divider(height: 24),
                const Text(
                  'Response Headers',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 4),
                SelectableText(resHeaders),
                const Divider(height: 24),
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Response Body',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: body));
                      },
                      icon: const Icon(Icons.copy, size: 16),
                      label: Text('video.copy'.i18n),
                    ),
                  ],
                ),
                SelectableText(
                  body.length > 12000
                      ? '${body.substring(0, 12000)}\n... [truncated]'
                      : body,
                  style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildDebugRunnerTab(List<Extension> extensions) {
    final needsArg = _debugMethod != 'latest';
    final needsPage = _debugMethod == 'latest' || _debugMethod == 'search';
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        DropdownButtonFormField<String>(
          value: _debugMethod,
          decoration: const InputDecoration(
            isDense: true,
            border: OutlineInputBorder(),
            labelText: 'Method',
          ),
          items: const [
            DropdownMenuItem(value: 'latest', child: Text('latest(page)')),
            DropdownMenuItem(value: 'search', child: Text('search(kw, page)')),
            DropdownMenuItem(value: 'detail', child: Text('detail(url)')),
            DropdownMenuItem(value: 'watch', child: Text('watch(url)')),
          ],
          onChanged: (v) {
            if (v != null) {
              setState(() {
                _debugMethod = v;
              });
            }
          },
        ),
        if (needsArg) ...[
          const SizedBox(height: 10),
          TextField(
            controller: _arg1Controller,
            decoration: InputDecoration(
              isDense: true,
              border: const OutlineInputBorder(),
              labelText: _debugMethod == 'search' ? 'Keyword' : 'URL',
            ),
          ),
        ],
        if (needsPage) ...[
          const SizedBox(height: 10),
          TextField(
            controller: _pageController,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              isDense: true,
              border: OutlineInputBorder(),
              labelText: 'Page',
            ),
          ),
        ],
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: _runningDebug ? null : _executeMethod,
          icon: const Icon(Icons.play_arrow),
          label: Text(_runningDebug ? 'Running...' : 'Execute'),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.black12,
            borderRadius: BorderRadius.circular(8),
          ),
          child: SelectableText(
            _debugOutput.isEmpty ? 'Result output will appear here.' : _debugOutput,
            style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
          ),
        ),
      ],
    );
  }
}
