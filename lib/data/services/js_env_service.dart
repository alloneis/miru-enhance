import 'dart:io';

import 'package:dio/dio.dart';
import 'package:miru_app/utils/request.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

class JsEnvPackage {
  final String name;
  final String version;
  final String filePath;
  final int priority;
  final String? description;

  JsEnvPackage({
    required this.name,
    required this.version,
    required this.filePath,
    this.priority = 100,
    this.description,
  });
}

class JsEnvService {
  JsEnvService._();

  static final JsEnvService instance = JsEnvService._();

  static const String _defaultBaseEnvFileName = '00_base_env.js';

  static const String _defaultBaseEnvContent = '''
// ==JsEnvPackage==
// @name base_env
// @version 1.0.0
// @priority 0
// @description Default polyfills for browser environment
// ==/JsEnvPackage==
globalThis.window = globalThis;
globalThis.document = globalThis.document || { cookie: '' };
globalThis.navigator = globalThis.navigator || {
  userAgent: 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
};
globalThis.screen = globalThis.screen || { width: 1920, height: 1080 };
globalThis.location = globalThis.location || { href: '', protocol: 'https:' };
''';

  Future<Directory> getEnvDir() async {
    final appSupportDir = await getApplicationSupportDirectory();
    final envDir = Directory(path.join(appSupportDir.path, 'js_environments'));

    final existed = await envDir.exists();
    if (!existed) {
      await envDir.create(recursive: true);
    }

    final envFiles = await getOrderedEnvFiles();
    if (!existed || envFiles.isEmpty) {
      await _writeDefaultBaseEnvironment(envDir);
    }

    return envDir;
  }

  Future<List<File>> getOrderedEnvFiles() async {
    final envDir = await getEnvDir();
    final files = envDir
        .listSync()
        .whereType<File>()
        .where((file) => file.path.toLowerCase().endsWith('.js'))
        .toList();
    files.sort((a, b) => a.path.compareTo(b.path));
    return files;
  }

  Future<List<JsEnvPackage>> listInstalledPackages() async {
    final packages = <JsEnvPackage>[];
    for (final file in await getOrderedEnvFiles()) {
      try {
        final package = _parsePackage(file);
        if (package != null) {
          packages.add(package);
        }
      } catch (_) {
        // Skip files with an unreadable or malformed package header.
      }
    }
    return packages;
  }

  Future<bool> saveOrUpdateEnvPackage(
    String name,
    String content, {
    String? version,
  }) async {
    if (name.trim().isEmpty || content.trim().isEmpty) {
      return false;
    }

    try {
      final envDir = await getEnvDir();
      final fileName = _jsFileName(name);
      final file = File(path.join(envDir.path, fileName));
      await file.writeAsString(content);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> downloadAndInstallPackage(
    String name,
    String url, {
    String? version,
  }) async {
    try {
      final client = MiruRequest.isInitialized ? dio : Dio();
      final response = await client.get<String>(url);
      final content = response.data;
      if (content == null || content.trim().isEmpty) {
        return false;
      }
      return await saveOrUpdateEnvPackage(
        name,
        content,
        version: version,
      );
    } catch (_) {
      return false;
    }
  }

  Future<bool> importPackageFromFile(String sourcePath) async {
    if (sourcePath.trim().isEmpty ||
        !sourcePath.toLowerCase().endsWith('.js')) {
      return false;
    }

    try {
      final sourceFile = File(sourcePath);
      if (!await sourceFile.exists()) {
        return false;
      }

      final envDir = await getEnvDir();
      final fileName = path.basename(sourcePath);
      await sourceFile.copy(path.join(envDir.path, fileName));
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> deletePackage(String name) async {
    if (name.trim().isEmpty) {
      return false;
    }

    try {
      final envDir = await getEnvDir();
      final candidateNames = <String>{name, _jsFileName(name)};
      final candidates = candidateNames
          .map((candidate) => File(path.join(envDir.path, candidate)))
          .toList();

      var deleted = false;
      for (final candidate in candidates) {
        if (await candidate.exists()) {
          await candidate.delete();
          deleted = true;
        }
      }
      return deleted;
    } catch (_) {
      return false;
    }
  }

  Future<void> _writeDefaultBaseEnvironment(Directory envDir) async {
    final baseEnvFile =
        File(path.join(envDir.path, _defaultBaseEnvFileName));
    if (!await baseEnvFile.exists()) {
      await baseEnvFile.writeAsString(_defaultBaseEnvContent);
    }
  }

  String _jsFileName(String name) =>
      name.toLowerCase().endsWith('.js') ? name : '$name.js';

  JsEnvPackage? _parsePackage(File file) {
    final content = file.readAsStringSync();
    final match = RegExp(
      r'// ==JsEnvPackage==\s*([\s\S]*?)// ==/JsEnvPackage==',
    ).firstMatch(content);
    if (match == null) {
      return null;
    }

    final header = match.group(1)!;
    final name = _headerValue(header, 'name');
    if (name == null) {
      return null;
    }

    return JsEnvPackage(
      name: name,
      version: _headerValue(header, 'version') ?? '0.0.0',
      filePath: file.path,
      priority: int.tryParse(_headerValue(header, 'priority') ?? '') ?? 100,
      description: _headerValue(header, 'description'),
    );
  }

  String? _headerValue(String header, String key) {
    final match = RegExp(r'@' + RegExp.escape(key) + r'\s+([^\n]*)')
        .firstMatch(header);
    final value = match?.group(1)?.trim();
    return (value == null || value.isEmpty) ? null : value;
  }
}
