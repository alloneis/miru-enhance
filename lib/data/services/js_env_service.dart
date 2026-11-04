import 'dart:io';

import 'package:dio/dio.dart';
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

  Directory? _envDir;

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
    return content.replaceFirstMapped(
      pattern,
      (_) => '// @$tag $value',
    );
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
}
