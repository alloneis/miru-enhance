import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:miru_app/data/services/npm_bundler.dart';
import 'package:miru_app/data/services/npm_registry_installer.dart';
import 'package:miru_app/utils/log.dart';
import 'package:miru_app/utils/request.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

/// 一个已安装的 JS 环境包。
class JsEnvPackage {
  const JsEnvPackage({
    required this.name,
    required this.version,
    required this.filePath,
    required this.priority,
    this.description,
  });

  final String name;
  final String version;
  final String filePath;
  final int priority;
  final String? description;

  @override
  String toString() =>
      'JsEnvPackage(name: $name, version: $version, priority: $priority, '
      'filePath: $filePath, description: $description)';
}

/// 负责 JS 执行环境脚本的存储、安装、导入与删除。
///
/// 环境目录固定为 `{appSupportDir}/js_environments`，文件名开头的
/// 数字前缀（如 `00_`、`01_`）决定脚本的加载顺序，`00_base_env.js`
/// 是初始化时自动写入的基础环境脚本。
class JsEnvService {
  JsEnvService._internal();

  /// 全局单例。
  static final JsEnvService instance = JsEnvService._internal();

  /// 环境目录相对 appSupportDir 的名称。
  static const String envDirName = 'js_environments';

  /// 默认基础环境脚本文件名，前缀 `00_` 保证其最先执行。
  static const String defaultEnvFileName = '00_base_env.js';

  /// 文件缺少 `// @version` 元数据时使用的默认版本号。
  static const String defaultVersion = '1.0.0';

  /// 文件名没有数字前缀时使用的默认 priority。
  static const int defaultPriority = 1000;

  /// 初始化环境时写入的默认基础脚本。
  static const String defaultEnvScript = r"""
globalThis.window = globalThis;
globalThis.document = globalThis.document || { cookie: '' };
globalThis.navigator = globalThis.navigator || { userAgent: 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36' };
globalThis.screen = globalThis.screen || { width: 1920, height: 1080 };
globalThis.location = globalThis.location || { href: '', protocol: 'https:' };
""";

  /// NPM dependency workspace directory inside the JS environment directory.
  static const String npmWorkspaceDirName = 'npm_workspace';

  /// Name of the bundle produced from the NPM workspace. The `05_` prefix
  /// keeps it loaded after the default base environment script.
  static const String npmBundleFileName = '05_npm_bundle.js';

  /// Default package.json seeded into the NPM workspace.
  static const String defaultNpmPackageJson = '''
{
  "name": "miru-js-env",
  "version": "1.0.0",
  "description": "Miru extension JS environment dependencies",
  "main": "index.js",
  "dependencies": {
    "crypto-js": "^4.2.0"
  }
}
''';

  /// Default entry script seeded into the NPM workspace.
  static const String defaultNpmIndexJs = '''
// Exports for QuickJS extension runtime
try {
  if (typeof require !== 'undefined') {
    try { globalThis.CryptoJS = require('crypto-js'); } catch (e) {}
  }
} catch (err) {}
''';

  /// Default Node bundler seeded into the NPM workspace. It reads index.js,
  /// resolves the installed dependencies (public and private), and writes a
  /// self-contained UMD bundle to `../05_npm_bundle.js`.
  static const String defaultNpmBuildJs = r'''
// Simple Node bundler for the Miru QuickJS extension runtime.
//
// It reads index.js, resolves the dependencies declared in package.json
// (including scoped private packages), and writes a self-contained
// UMD-style bundle to ../05_npm_bundle.js.
'use strict';

const fs = require('fs');
const path = require('path');

const workspaceDir = __dirname;
const outFile = path.join(workspaceDir, '..', '05_npm_bundle.js');

function loadJson(file) {
  return JSON.parse(fs.readFileSync(file, 'utf8'));
}

function resolveEntry(filePath) {
  if (filePath.endsWith('.js') || filePath.endsWith('.json')) {
    return fs.existsSync(filePath) ? filePath : null;
  }
  const candidates = [
    filePath + '.js',
    filePath + '.json',
    path.join(filePath, 'index.js'),
  ];
  for (const candidate of candidates) {
    if (fs.existsSync(candidate)) {
      return candidate;
    }
  }
  return null;
}

function resolveMain(baseDir) {
  const packageJsonFile = path.join(baseDir, 'package.json');
  if (fs.existsSync(packageJsonFile)) {
    try {
      const packageJson = loadJson(packageJsonFile);
      const mainField = packageJson.main || packageJson.browser || 'index.js';
      const resolved = resolveEntry(path.resolve(baseDir, String(mainField)));
      if (resolved) {
        return resolved;
      }
    } catch (err) {
      // Fall through to the default index.js entry point.
    }
  }
  const fallback = resolveEntry(path.join(baseDir, 'index.js'));
  if (fallback) {
    return fallback;
  }
  throw new Error('No entry file found for ' + baseDir);
}

function resolveRequire(request, fromDir) {
  if (request.startsWith('.')) {
    const resolved = resolveEntry(path.resolve(fromDir, request));
    if (resolved) {
      return resolved;
    }
    throw new Error('Cannot resolve "' + request + '" from ' + fromDir);
  }

  const parts = request.split('/');
  const isScoped = request.startsWith('@');
  const packageName = isScoped ? parts.slice(0, 2).join('/') : parts[0];
  const subPath = isScoped
    ? parts.slice(2).join('/')
    : parts.slice(1).join('/');

  let dir = fromDir;
  while (true) {
    const packageRoot = path.join(dir, 'node_modules', packageName);
    if (fs.existsSync(packageRoot)) {
      if (subPath) {
        const resolved = resolveEntry(path.resolve(packageRoot, subPath));
        if (resolved) {
          return resolved;
        }
        throw new Error('Cannot resolve "' + request + '" from ' + fromDir);
      }
      return resolveMain(packageRoot);
    }
    const parent = path.dirname(dir);
    if (parent === dir) {
      break;
    }
    dir = parent;
  }
  throw new Error('Cannot resolve module "' + request + '"');
}

const registry = Object.create(null);
const moduleOrder = [];

function bundleModule(filePath) {
  if (registry[filePath]) {
    return registry[filePath];
  }

  const record = { id: filePath, source: '' };
  registry[filePath] = record;
  moduleOrder.push(record);

  let source = fs.readFileSync(filePath, 'utf8');
  if (filePath.toLowerCase().endsWith('.json')) {
    source = 'module.exports = ' + source + ';\n';
  } else {
    source = source.replace(
      /require\s*\(\s*["']([^"']+)["']\s*\)/g,
      function (match, request) {
        try {
          const target = resolveRequire(request, path.dirname(filePath));
          const targetRecord = bundleModule(target);
          return '__miruRequire(' + JSON.stringify(targetRecord.id) + ')';
        } catch (err) {
          // Keep unsupported require calls so they only fail at runtime.
          return match;
        }
      },
    );
  }
  record.source = source;
  return record;
}

const packageJson = loadJson(path.join(workspaceDir, 'package.json'));
const dependencyNames = Object.keys(packageJson.dependencies || {});

const entryFile = path.join(workspaceDir, 'index.js');
if (!fs.existsSync(entryFile)) {
  throw new Error('index.js not found in ' + workspaceDir);
}
const entry = bundleModule(entryFile);
const aliases = Object.create(null);
for (const depName of dependencyNames) {
  try {
    const depTarget = resolveRequire(depName, workspaceDir);
    const depRecord = bundleModule(depTarget);
    aliases[depName] = depRecord.id;
  } catch (err) {}
}

const lines = [];
lines.push('(function (root, factory) {');
lines.push('  if (typeof module === "object" && module && module.exports) {');
lines.push('    module.exports = factory(root);');
lines.push('  } else {');
lines.push('    factory(root);');
lines.push('  }');
lines.push(
  '})(typeof globalThis !== "undefined" ? globalThis : this, function (root) {',
);
lines.push('  var __miruAliases = ' + JSON.stringify(aliases) + ';');
lines.push('  var __miruNpmRegistry = {');
for (let i = 0; i < moduleOrder.length; i++) {
  const record = moduleOrder[i];
  const comma = i === moduleOrder.length - 1 ? '' : ',';
  lines.push('    ' + JSON.stringify(record.id) + ': {');
  lines.push('      exports: {},');
  lines.push('      loaded: false,');
  lines.push('      factory: function (module, exports, require) {');
  lines.push(record.source);
  lines.push('      }');
  lines.push('    }' + comma);
}
lines.push('  };');
lines.push('  function __miruRequire(id) {');
lines.push('    var resolvedId = __miruAliases[id] || id;');
lines.push('    var record = __miruNpmRegistry[resolvedId];');
lines.push('    if (!record) {');
lines.push('      throw new Error("Cannot find module: " + id);');
lines.push('    }');
lines.push('    if (!record.loaded) {');
lines.push('      record.loaded = true;');
lines.push('      var factory = record.factory;');
lines.push('      factory(record, record.exports, __miruRequire);');
lines.push('    }');
lines.push('    return record.exports;');
lines.push('  }');
lines.push('  if (typeof root.require !== "function") {');
lines.push('    root.require = __miruRequire;');
lines.push('  }');
lines.push('  __miruRequire(' + JSON.stringify(entry.id) + ');');
lines.push('  root.__miruNpm = {');
lines.push('    require: __miruRequire,');
lines.push('    aliases: __miruAliases,');
lines.push('    registry: __miruNpmRegistry');
lines.push('  };');
lines.push('});');

fs.writeFileSync(outFile, lines.join('\n') + '\n', 'utf8');
console.log(
  'Wrote ' + outFile + ' (' + moduleOrder.length + ' modules from ' +
  dependencyNames.length + ' dependencies)',
);
''';

  Directory? _envDir;
  Directory? _npmDir;

  /// 供启动流程调用的静态入口。
  static Future<void> ensureInitialized() => instance.initialize();

  /// 返回 `{appSupportDir}/js_environments`，目录不存在时自动创建。
  Future<Directory> getEnvDir() async {
    final cached = _envDir;
    if (cached != null) {
      return cached;
    }
    try {
      final supportDir = await getApplicationSupportDirectory();
      final envDir = Directory(path.join(supportDir.path, envDirName));
      await envDir.create(recursive: true);
      _envDir = envDir;
      return envDir;
    } catch (e, stackTrace) {
      logger.severe('获取 JS 环境目录失败', e, stackTrace);
      rethrow;
    }
  }

  /// 初始化环境：创建目录，并在缺失时写入默认基础环境脚本。
  Future<void> initialize() async {
    try {
      final envDir = await getEnvDir();
      await _ensureBaseEnvFile(envDir);
    } catch (e, stackTrace) {
      logger.severe('初始化 JS 环境失败', e, stackTrace);
      rethrow;
    }
  }

  /// 按文件名前缀（`00_`、`01_` …）排序返回所有 .js 环境文件。
  Future<List<File>> getOrderedEnvFiles() async {
    try {
      final envDir = await getEnvDir();
      await _ensureBaseEnvFile(envDir);

      final files = <File>[];
      await for (final entity in envDir.list()) {
        if (entity is File &&
            path.extension(entity.path).toLowerCase() == '.js') {
          files.add(entity);
        }
      }

      files.sort((a, b) {
        final nameA = path.basename(a.path);
        final nameB = path.basename(b.path);
        final priorityCompare =
            _extractPriority(nameA).compareTo(_extractPriority(nameB));
        if (priorityCompare != 0) {
          return priorityCompare;
        }
        return nameA.compareTo(nameB);
      });
      return files;
    } catch (e, stackTrace) {
      logger.severe('获取 JS 环境文件列表失败', e, stackTrace);
      return [];
    }
  }

  /// 列出所有 .js 包，解析 `// @name`、`// @version`、`// @description`
  /// 元数据，没有版本号时回退到 [defaultVersion]。
  Future<List<JsEnvPackage>> listInstalledPackages() async {
    try {
      final files = await getOrderedEnvFiles();
      final packages = <JsEnvPackage>[];
      for (final file in files) {
        packages.add(await _parsePackage(file));
      }
      return packages;
    } catch (e, stackTrace) {
      logger.severe('获取已安装的 JS 环境包失败', e, stackTrace);
      return [];
    }
  }

  /// 将 JS 内容保存（或覆盖）为 `{name}.js`。
  ///
  /// 传入 [version] 时会写入 `// @version` 元数据，否则保留内容里已有的版本。
  Future<bool> saveOrUpdateEnvPackage(
    String name,
    String content, {
    String? version,
  }) async {
    try {
      final safeName = _validateName(name);
      final trimmedContent = content.trim();
      if (trimmedContent.isEmpty) {
        throw const FormatException('包内容不能为空');
      }

      final envDir = await getEnvDir();
      final file = File(path.join(envDir.path, '$safeName.js'));
      final finalContent = _applyMetadata(trimmedContent, safeName, version);
      await file.writeAsString(finalContent, flush: true);
      logger.info('已保存 JS 环境包 "$safeName" -> ${file.path}');
      return true;
    } catch (e, stackTrace) {
      logger.severe('保存 JS 环境包 "$name" 失败', e, stackTrace);
      return false;
    }
  }

  /// 通过 Dio 下载远端脚本并安装为 JS 环境包。
  Future<bool> downloadAndInstallPackage(
    String name,
    String url, {
    String? version,
  }) async {
    try {
      final uri = Uri.parse(url);
      if (!uri.hasScheme ||
          (uri.scheme.toLowerCase() != 'http' &&
              uri.scheme.toLowerCase() != 'https')) {
        throw FormatException('仅支持 http/https 链接: $url');
      }

      logger.info('正在下载 JS 环境包 "$name": $url');
      final response = await dio.get<String>(
        url,
        options: Options(responseType: ResponseType.plain),
      );
      final content = response.data;
      if (content == null || content.trim().isEmpty) {
        throw const FormatException('下载到的脚本内容为空');
      }

      return await saveOrUpdateEnvPackage(
        name,
        content,
        version: version,
      );
    } on DioException catch (e, stackTrace) {
      logger.severe('下载 JS 环境包 "$name" 失败: $url', e, stackTrace);
      return false;
    } catch (e, stackTrace) {
      logger.severe('安装 JS 环境包 "$name" 失败: $url', e, stackTrace);
      return false;
    }
  }

  /// 从本地文件导入 JS 环境包，优先使用 `// @name` 作为包名。
  Future<bool> importPackageFromFile(String filePath) async {
    try {
      final source = File(filePath);
      if (!await source.exists()) {
        throw FileSystemException('源文件不存在', filePath);
      }

      final content = await source.readAsString();
      final name = _readMetaValue(content, 'name') ??
          path.basenameWithoutExtension(filePath);
      return await saveOrUpdateEnvPackage(
        name,
        content,
        version: _readMetaValue(content, 'version'),
      );
    } catch (e, stackTrace) {
      logger.severe('从文件导入 JS 环境包失败: $filePath', e, stackTrace);
      return false;
    }
  }

  /// 删除名为 `{name}.js` 的环境包，兼容带数字优先级前缀的文件名。
  Future<bool> deletePackage(String name) async {
    try {
      final safeName = _validateName(name);
      final envDir = await getEnvDir();
      var target = File(path.join(envDir.path, '$safeName.js'));

      if (!await target.exists()) {
        File? match;
        for (final file in await getOrderedEnvFiles()) {
          if (_stripPriorityPrefix(path.basenameWithoutExtension(file.path)) ==
              safeName) {
            match = file;
            break;
          }
        }
        if (match == null) {
          logger.warning('JS 环境包 "$safeName" 不存在，无需删除');
          return false;
        }
        target = match;
      }

      await target.delete();
      logger.info('已删除 JS 环境包 "$safeName" -> ${target.path}');
      return true;
    } catch (e, stackTrace) {
      logger.severe('删除 JS 环境包 "$name" 失败', e, stackTrace);
      return false;
    }
  }

  Future<void> _ensureBaseEnvFile(Directory envDir) async {
    final baseFile = File(path.join(envDir.path, defaultEnvFileName));
    if (await baseFile.exists()) {
      return;
    }
    await baseFile.writeAsString(defaultEnvScript, flush: true);
    logger.info('已写入默认 JS 环境脚本: ${baseFile.path}');
  }

  Future<JsEnvPackage> _parsePackage(File file) async {
    final fileName = path.basename(file.path);
    final fallbackName =
        _stripPriorityPrefix(path.basenameWithoutExtension(fileName));
    try {
      final content = await file.readAsString();
      return JsEnvPackage(
        name: _readMetaValue(content, 'name') ?? fallbackName,
        version: _readMetaValue(content, 'version') ?? defaultVersion,
        filePath: file.path,
        priority: _extractPriority(fileName),
        description: _readMetaValue(content, 'description'),
      );
    } catch (e, stackTrace) {
      logger.warning('解析 JS 环境包 "$fileName" 失败，使用默认元数据', e, stackTrace);
      return JsEnvPackage(
        name: fallbackName,
        version: defaultVersion,
        filePath: file.path,
        priority: _extractPriority(fileName),
      );
    }
  }

  /// 补齐/更新 `// @name`；仅在传入 [version] 时写入 `// @version`。
  String _applyMetadata(String content, String name, String? version) {
    var result = _upsertMetaLine(content, 'name', name);
    final resolvedVersion = version?.trim();
    if (resolvedVersion != null && resolvedVersion.isNotEmpty) {
      result = _upsertMetaLine(result, 'version', resolvedVersion);
    }
    return result;
  }

  String _upsertMetaLine(String content, String tag, String value) {
    final pattern = RegExp(
      '^[ \\t]*//[ \\t]*@${RegExp.escape(tag)}\\b.*\$',
      multiLine: true,
      caseSensitive: false,
    );
    final metaLine = '// @$tag $value';
    if (pattern.hasMatch(content)) {
      return content.replaceFirstMapped(pattern, (_) => metaLine);
    }

    // The script has no `// @tag` metadata line yet. Insert the new line
    // right below the `// ==MiruExtension==` marker when one exists,
    // otherwise at the very top of the file.
    final markerPattern = RegExp(
      '^[ \\t]*//[ \\t]*==MiruExtension==[ \\t\\r]*\$',
      multiLine: true,
    );
    final marker = markerPattern.firstMatch(content);
    if (marker != null) {
      final insertAt = marker.end;
      return '${content.substring(0, insertAt)}\n$metaLine'
          '${content.substring(insertAt)}';
    }
    return '$metaLine\n$content';
  }

  String? _readMetaValue(String content, String tag) {
    final pattern = RegExp(
      '^[ \\t]*//[ \\t]*@${RegExp.escape(tag)}\\b[ \\t]*(.*)\$',
      multiLine: true,
      caseSensitive: false,
    );
    final value = pattern.firstMatch(content)?.group(1)?.trim();
    return (value == null || value.isEmpty) ? null : value;
  }

  /// 从 `00_name.js` 这类文件名中解析数字前缀，没有前缀时使用默认值。
  int _extractPriority(String fileName) {
    final match = RegExp(r'^(\d+)_').firstMatch(fileName);
    final value = match == null ? null : int.tryParse(match.group(1)!);
    return value ?? defaultPriority;
  }

  /// 去掉文件名开头的数字 priority 前缀，如 `00_base_env` -> `base_env`。
  String _stripPriorityPrefix(String fileName) {
    final match = RegExp(r'^\d+_(.+)$').firstMatch(fileName);
    return match?.group(1) ?? fileName;
  }

  String _validateName(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('包名不能为空');
    }
    return _sanitizeName(trimmed);
  }

  /// 去掉可能破坏路径或与平台文件名冲突的字符。
  String _sanitizeName(String name) =>
      name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');

  /// Returns `{appSupportDir}/js_environments/npm_workspace`, creating the
  /// directory when needed. Public and private npm packages are installed
  /// here before being bundled into the QuickJS runtime.
  Future<Directory> getNpmWorkspaceDir() async {
    final cached = _npmDir;
    if (cached != null) {
      return cached;
    }
    try {
      final envDir = await getEnvDir();
      final npmDir = Directory(path.join(envDir.path, npmWorkspaceDirName));
      await npmDir.create(recursive: true);
      _npmDir = npmDir;
      return npmDir;
    } catch (e, stackTrace) {
      logger.severe('Failed to get the NPM workspace directory', e, stackTrace);
      rethrow;
    }
  }

  /// Ensures the NPM workspace exists and contains the default package.json,
  /// index.js, and build.js seed files.
  Future<void> ensureNpmWorkspace() async {
    try {
      final npmDir = await getNpmWorkspaceDir();
      await _ensureNpmFile(npmDir, 'package.json', defaultNpmPackageJson);
      await _ensureNpmFile(npmDir, 'index.js', defaultNpmIndexJs);
      await _ensureNpmFile(npmDir, 'build.js', defaultNpmBuildJs);
    } catch (e, stackTrace) {
      logger.severe('Failed to initialize the NPM workspace', e, stackTrace);
      rethrow;
    }
  }

  /// Opens a terminal in the NPM workspace so the user can install packages
  /// manually (for example private packages that require authentication).
  Future<void> openNpmTerminal() async {
    try {
      final npmDir = await getNpmWorkspaceDir();
      if (Platform.isWindows) {
        final banner = 'echo === Miru JS NPM Environment === && '
            'echo Directory: ${npmDir.path} && '
            'echo Run npm install ^<package^> to install public/private '
            'packages, then click Sync in Miru.';
        await Process.start(
          'cmd.exe',
          ['/c', 'start', 'cmd.exe', '/k', banner],
          workingDirectory: npmDir.path,
        );
        return;
      }
      if (Platform.isMacOS) {
        await Process.start('open', ['-a', 'Terminal', npmDir.path]);
        return;
      }
      if (Platform.isLinux) {
        for (final terminal in const [
          'x-terminal-emulator',
          'gnome-terminal',
          'konsole',
          'xfce4-terminal',
          'xterm',
        ]) {
          try {
            await Process.start(
              terminal,
              const [],
              workingDirectory: npmDir.path,
            );
            return;
          } catch (_) {
            // Try the next available terminal emulator.
          }
        }
        try {
          await Process.start('xdg-open', [npmDir.path]);
        } catch (_) {
          // Opening a terminal is best-effort on Linux.
        }
        return;
      }
      logger.warning(
        'NPM terminal is not supported on ${Platform.operatingSystem}',
      );
    } catch (e, stackTrace) {
      logger.severe('Failed to open the NPM terminal', e, stackTrace);
      rethrow;
    }
  }

  /// Runs `npm install [packageName]` in the NPM workspace. When [registry]
  /// is provided it is forwarded to npm as `--registry`, which allows
  /// installing private packages. On Android (or when the `npm` CLI is absent),
  /// falls back automatically to [NpmRegistryInstaller] over HTTPS.
  Future<bool> runNpmInstall({String? packageName, String? registry}) async {
    try {
      await ensureNpmWorkspace();
      final npmDir = await getNpmWorkspaceDir();
      final package = packageName?.trim();
      final registryUrl = registry?.trim();

      if (!Platform.isAndroid && !Platform.isIOS) {
        try {
          final args = <String>['install'];
          if (package != null && package.isNotEmpty) {
            args.add(package);
          }
          if (registryUrl != null && registryUrl.isNotEmpty) {
            args.addAll(['--registry', registryUrl]);
          }

          MiruLog.i('Running npm ${args.join(' ')} in ${npmDir.path}');
          final result = await Process.run(
            'npm',
            args,
            runInShell: true,
            workingDirectory: npmDir.path,
          );
          final stdout = result.stdout.toString().trim();
          final stderr = result.stderr.toString().trim();
          if (stdout.isNotEmpty) {
            MiruLog.i('npm install stdout:\n$stdout');
          }
          if (stderr.isNotEmpty) {
            MiruLog.w('npm install stderr:\n$stderr');
          }
          if (result.exitCode == 0) {
            return true;
          }
          MiruLog.w(
            'npm CLI exited with ${result.exitCode}; trying pure-Dart registry installer',
          );
        } catch (cliErr) {
          MiruLog.w(
            'npm CLI unavailable ($cliErr); falling back to pure-Dart registry installer',
          );
        }
      }

      return await NpmRegistryInstaller.install(
        npmDir: npmDir,
        packageSpec: package,
        registry: registryUrl,
      );
    } catch (e, stackTrace) {
      logger.severe('npm install failed', e, stackTrace);
      return false;
    }
  }

  /// Builds the NPM bundle into `{appSupportDir}/js_environments/
  /// 05_npm_bundle.js`. It prefers the seeded Node bundler (`node build.js`)
  /// on desktop and falls back to the pure-Dart [NpmBundler] on Android or when
  /// Node is unavailable.
  Future<bool> buildAndSyncNpmBundle() async {
    try {
      final envDir = await getEnvDir();
      await ensureNpmWorkspace();
      final npmDir = await getNpmWorkspaceDir();
      final bundleFile = File(path.join(envDir.path, npmBundleFileName));
      final buildScript = File(path.join(npmDir.path, 'build.js'));

      // Ensure declared dependencies are unpacked in node_modules if missing.
      final nodeModulesDir = Directory(path.join(npmDir.path, 'node_modules'));
      if (!await nodeModulesDir.exists()) {
        final deps = await getInstalledNpmPackages();
        if (deps.isNotEmpty) {
          await NpmRegistryInstaller.install(npmDir: npmDir);
        }
      }

      var built = false;
      if (!Platform.isAndroid && !Platform.isIOS) {
        try {
          final result = await Process.run(
            'node',
            [buildScript.path],
            runInShell: true,
            workingDirectory: npmDir.path,
          );
          final stdout = result.stdout.toString().trim();
          final stderr = result.stderr.toString().trim();
          if (stdout.isNotEmpty) {
            MiruLog.i('npm bundle stdout:\n$stdout');
          }
          if (stderr.isNotEmpty) {
            MiruLog.w('npm bundle stderr:\n$stderr');
          }
          built = result.exitCode == 0 && bundleFile.existsSync();
        } catch (e) {
          logger.warning('Node bundler unavailable, using Dart fallback', e);
        }
      }

      if (!built) {
        built = await _buildNpmBundleDirectly(npmDir, bundleFile);
      }
      if (built) {
        logger.info('Synced NPM bundle -> ${bundleFile.path}');
      }
      return built;
    } catch (e, stackTrace) {
      logger.severe('Failed to build the NPM bundle', e, stackTrace);
      return false;
    }
  }

  /// Reads the `dependencies` map from the workspace package.json and returns
  /// the installed package names.
  Future<List<String>> getInstalledNpmPackages() async {
    try {
      await ensureNpmWorkspace();
      final npmDir = await getNpmWorkspaceDir();
      final packageJsonFile = File(path.join(npmDir.path, 'package.json'));
      if (!await packageJsonFile.exists()) {
        return const [];
      }
      final decoded = jsonDecode(await packageJsonFile.readAsString());
      if (decoded is! Map) {
        return const [];
      }
      final dependencies = decoded['dependencies'];
      if (dependencies is! Map) {
        return const [];
      }
      return dependencies.keys.map((key) => key.toString()).toList()..sort();
    } catch (e, stackTrace) {
      logger.severe('Failed to read NPM dependencies', e, stackTrace);
      return const [];
    }
  }

  Future<void> _ensureNpmFile(
    Directory npmDir,
    String fileName,
    String content,
  ) async {
    final file = File(path.join(npmDir.path, fileName));
    if (await file.exists()) {
      return;
    }
    await file.writeAsString(content, flush: true);
    logger.info('Seeded NPM workspace file: ${file.path}');
  }

  Future<bool> _buildNpmBundleDirectly(
    Directory npmDir,
    File bundleFile,
  ) async {
    try {
      NpmBundler.buildBundle(npmDir, bundleFile);
      return true;
    } catch (e, stackTrace) {
      logger.severe('Dart NPM bundler failed', e, stackTrace);
      return false;
    }
  }
}
