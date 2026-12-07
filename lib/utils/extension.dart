import 'dart:convert';
import 'dart:io';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:miru_app/models/extension.dart';
import 'package:miru_app/controllers/extension/extension_controller.dart';
import 'package:miru_app/controllers/search_controller.dart';
import 'package:miru_app/controllers/settings_controller.dart';
import 'package:miru_app/data/services/extension_service.dart';
import 'package:miru_app/data/services/js_env_service.dart';
import 'package:miru_app/utils/i18n.dart';
import 'package:miru_app/utils/log.dart';
import 'package:miru_app/utils/miru_directory.dart';
import 'package:miru_app/utils/request.dart';
import 'package:miru_app/utils/router.dart';
import 'package:miru_app/views/widgets/button.dart';
import 'package:miru_app/views/widgets/messenger.dart';
import 'package:path/path.dart' as path;

class ExtensionUtils {
  static Map<String, ExtensionService> runtimes = {};
  static Map<String, String> extensionErrorMap = {};
  static const int _maxInMemoryLogs = 500;
  static const int _maxInMemoryNetworkLogs = 200;
  static final RxList<ExtensionLog> logs = <ExtensionLog>[].obs;
  static final RxMap<String, ExtensionNetworkLog> networkLogs =
      <String, ExtensionNetworkLog>{}.obs;

  static String get extensionsDir => path.join(
        MiruDirectory.getDirectory,
        'extensions',
      );

  // 初始化扩展
  static ensureInitialized() async {
    // 创建目录
    Directory(extensionsDir).createSync(recursive: true);
    await _loadExtensions();
    // 监听目录变化
    Directory(extensionsDir).watch().listen((event) async {
      if (path.extension(event.path) == '.js') {
        final package = path.basenameWithoutExtension(event.path);
        debugPrint('extension event: ${event.path} ${event.type}');
        runtimes.remove(package);
        extensionErrorMap.remove(event.path);
        switch (event.type) {
          case FileSystemEvent.delete:
            break;
          case FileSystemEvent.create:
          case FileSystemEvent.modify:
            await installByPath(event.path);
            break;
        }
        _reloadPage();
      }
    });
  }

  static _loadExtensions() async {
    // 获取扩展列表
    final extensionsList = Directory(extensionsDir).listSync();
    // 遍历扩展列表
    for (final extension in extensionsList) {
      await installByPath(extension.path);
    }

    _reloadPage();
  }

  static uninstall(String package) async {
    final file = File(path.join(extensionsDir, '$package.js'));
    if (file.existsSync()) {
      file.deleteSync();
    }
  }

  static install(String url, BuildContext context) async {
    try {
      final res = await dio.get<String>(url);
      if (res.data == null) {
        throw Exception("Does not seem to be an extension");
      }
      final ext = ExtensionUtils.parseExtension(res.data!);
      final savePath = path.join(extensionsDir, '${ext.package}.js');
      // 保存文件
      File(savePath).writeAsStringSync(res.data!);
      //reload
      _loadExtensions();
    } catch (e) {
      if (context.mounted) {
        showPlatformDialog(
          context: context,
          title: 'extension-install-error'.i18n,
          content: Text(e.toString()),
          actions: [
            PlatformButton(
              child: Text('common.close'.i18n),
              onPressed: () {
                RouterUtils.pop();
              },
            )
          ],
        );
      }
      rethrow;
    }
  }

  static installByScript(String script, BuildContext context) async {
    try {
      final ext = ExtensionUtils.parseExtension(script);
      final savePath = path.join(extensionsDir, '${ext.package}.js');
      // 保存文件
      File(savePath).writeAsStringSync(script);
      await checkAndEnsureEnvPackage(ext);
      runtimes[ext.package] = await ExtensionService().initRuntime(ext);
      _reloadPage();
    } catch (e) {
      if (context.mounted) {
        showPlatformDialog(
          context: context,
          title: 'extension-install-error'.i18n,
          content: Text(e.toString()),
          actions: [
            PlatformButton(
              child: Text('common.close'.i18n),
              onPressed: () {
                RouterUtils.pop();
              },
            )
          ],
        );
      }
      rethrow;
    }
  }

  static installByPath(String p) async {
    if (path.extension(p) == '.js') {
      try {
        final file = File(p);
        final content = await file.readAsString();
        // 如果文件名和包名不一致，抛出异常
        final ext = ExtensionUtils.parseExtension(content);
        if (path.basenameWithoutExtension(p) != ext.package) {
          throw Exception("Inconsistency between file name and package name");
        }
        await checkAndEnsureEnvPackage(ext);
        runtimes[ext.package] = await ExtensionService().initRuntime(ext);
      } catch (e) {
        extensionErrorMap[p] = e.toString();
      }
    }
  }

  /// Checks the extension's declared JS environment package dependency before
  /// its runtime starts. Missing packages are downloaded from the extension's
  /// own web site when possible; otherwise a warning is logged.
  static Future<void> checkAndEnsureEnvPackage(Extension extension) async {
    final envPackage = extension.envPackage;
    if (envPackage == null || envPackage.trim().isEmpty) {
      return;
    }

    // The declaration follows the "package-name@required-version" format,
    // e.g. "jsencrypt@3.3.2". The version part is optional.
    final parts = envPackage.split('@');
    final packageName = parts.first.trim();
    final requiredVersion = parts.length > 1 ? parts[1].trim() : null;

    if (packageName.isEmpty) {
      MiruLog.w(
        'Extension "${extension.package}" declares an invalid env package: '
        '"$envPackage"',
      );
      return;
    }

    try {
      final installedPackages =
          await JsEnvService.instance.listInstalledPackages();
      final hasValidPackage = installedPackages.any((package) {
        if (package.name != packageName) {
          return false;
        }
        if (requiredVersion == null || requiredVersion.isEmpty) {
          return true;
        }
        return _envVersionSatisfies(package.version, requiredVersion);
      });
      if (hasValidPackage) {
        return;
      }

      final installed = await _tryDownloadEnvPackage(
        extension,
        packageName,
        requiredVersion,
      );
      if (!installed) {
        MiruLog.w(
          'Extension "${extension.package}" requires env package: '
          '"$envPackage"',
        );
      }
    } catch (e) {
      MiruLog.w(
        'Failed to check env package "$envPackage" for extension '
        '"${extension.package}": $e',
      );
    }
  }

  static Future<bool> _tryDownloadEnvPackage(
    Extension extension,
    String packageName,
    String? requiredVersion,
  ) async {
    for (final url in _envPackageCandidateUrls(extension, packageName)) {
      try {
        final installed = await JsEnvService.instance
            .downloadAndInstallPackage(
              packageName,
              url,
              version: requiredVersion,
            )
            .timeout(const Duration(seconds: 15));
        if (installed) {
          return true;
        }
      } catch (_) {
        // Try the next candidate source.
      }
    }
    return false;
  }

  static List<String> _envPackageCandidateUrls(
    Extension extension,
    String packageName,
  ) {
    final webSite = extension.webSite.trim();
    if (webSite.isEmpty) {
      return const [];
    }
    final base = webSite.endsWith('/') ? webSite : '$webSite/';
    return [
      '${base}env/$packageName.js',
      '$base$packageName.js',
    ];
  }

  /// Compares an installed package version against a required version such as
  /// "1.2.3", "^1.0.0", ">=2.0.0", or "*".
  static bool _envVersionSatisfies(String installed, String required) {
    final actual = _cleanVersion(installed);
    final expected = _cleanVersion(required);

    if (expected.isEmpty || expected == '*') {
      return true;
    }
    if (expected.startsWith('^')) {
      return _compareVersions(actual, expected.substring(1).trim()) >= 0;
    }
    if (expected.startsWith('>=')) {
      return _compareVersions(actual, expected.substring(2).trim()) >= 0;
    }
    return actual == expected;
  }

  static String _cleanVersion(String version) =>
      version.trim().replaceFirst(RegExp(r'^v', caseSensitive: false), '');

  static int _compareVersions(String a, String b) {
    final aParts = a.split('.').map((part) => int.tryParse(part) ?? 0).toList();
    final bParts = b.split('.').map((part) => int.tryParse(part) ?? 0).toList();
    final length =
        aParts.length > bParts.length ? aParts.length : bParts.length;
    for (var i = 0; i < length; i++) {
      final aPart = i < aParts.length ? aParts[i] : 0;
      final bPart = i < bParts.length ? bParts[i] : 0;
      final comparison = aPart.compareTo(bPart);
      if (comparison != 0) {
        return comparison;
      }
    }
    return 0;
  }

  static _reloadPage() {
    // 重载扩展页面
    if (Get.isRegistered<ExtensionPageController>()) {
      Get.find<ExtensionPageController>().callRefresh();
    }
    // 重载搜索页面
    if (Get.isRegistered<SearchPageController>()) {
      Get.find<SearchPageController>().callRefresh();
    }
  }

  static String typeToString(ExtensionType type) {
    switch (type) {
      case ExtensionType.bangumi:
        return 'extension-type.video'.i18n;
      case ExtensionType.fikushon:
        return 'extension-type.novel'.i18n;
      case ExtensionType.manga:
        return 'extension-type.comic'.i18n;
    }
  }

  /// Resolves [url] against [baseUrl] without corrupting absolute URLs.
  ///
  /// Absolute http(s) URLs are returned unchanged. Relative URLs are resolved
  /// against the base using [Uri.resolve], which inserts the missing slash
  /// when the base has no trailing slash (for example
  /// `https://www.google.com` + `/search` -> `https://www.google.com/search`).
  static String resolveUrl(String baseUrl, String url) {
    final target = url.trim();
    if (target.isEmpty) {
      return baseUrl.trim();
    }
    if (target.startsWith('http://') || target.startsWith('https://')) {
      final parsed = Uri.tryParse(target);
      return parsed?.toString() ?? target;
    }

    final base = baseUrl.trim();
    final baseUri = Uri.tryParse(base);
    if (baseUri != null &&
        (baseUri.scheme == 'http' || baseUri.scheme == 'https')) {
      try {
        return baseUri.resolve(target).toString();
      } catch (_) {
        // Fall through to the manual join below for malformed targets.
      }
    }

    if (base.endsWith('/') || target.startsWith('/')) {
      return '$base$target';
    }
    return '$base/$target';
  }

  static addLog(
    Extension ext,
    ExtensionLogLevel level,
    String logContent,
  ) async {
    final entry = ExtensionLog(
      extension: ext,
      content: logContent,
      time: DateTime.now(),
      level: level,
    );
    if (logs.length >= _maxInMemoryLogs) {
      logs.removeAt(0);
    }
    logs.add(entry);

    if (Platform.isAndroid || !Get.isRegistered<SettingsController>()) {
      return;
    }
    final windowId = Get.find<SettingsController>().extensionLogWindowId.value;
    if (windowId == -1) {
      return;
    }
    try {
      DesktopMultiWindow.invokeMethod(
        windowId,
        "addLog",
        jsonEncode(entry.toJson()),
      );
    } catch (e) {
      debugPrint(e.toString());
    }
  }

  static addNetworkLog(
    String key,
    ExtensionNetworkLog log,
  ) {
    if (!networkLogs.containsKey(key) &&
        networkLogs.length >= _maxInMemoryNetworkLogs) {
      networkLogs.remove(networkLogs.keys.first);
    }
    networkLogs[key] = log;
    networkLogs.refresh();

    if (Platform.isAndroid || !Get.isRegistered<SettingsController>()) {
      return;
    }
    final windowId = Get.find<SettingsController>().extensionLogWindowId.value;
    if (windowId == -1) {
      return;
    }
    try {
      DesktopMultiWindow.invokeMethod(
        windowId,
        "addNetworkLog",
        jsonEncode({
          'key': key,
          'log': log.toJson(),
        }),
      );
    } catch (e) {
      debugPrint(e.toString());
    }
  }

  // ==MiruExtension==
  // @name         Enime
  // @version      v0.0.1
  // @author       MiaoMint
  // @lang         all
  // @license      MIT
  // @icon         https://avatars.githubusercontent.com/u/74993083?s=200&v=4
  // @package      moe.enime
  // @type         bangumi
  // @webSite      https://api.enime.moe/
  // @description  Enime API is an open source API service for developers to access anime info (as well as their video sources) https://github.com/Enime-Project/api.enime.moe
  // ==/MiruExtension==

  // 解析扩展为元数据
  static Extension parseExtension(String extension) {
    Map<String, dynamic> result = {};
    RegExp exp = RegExp(r'@(\w+)\s+(.*)');
    Iterable<RegExpMatch> matches = exp.allMatches(extension);
    for (RegExpMatch match in matches) {
      result[match.group(1)!] = match.group(2);
    }
    result['nsfw'] = result['nsfw'] == "true";
    return Extension.fromJson(result);
  }
}
