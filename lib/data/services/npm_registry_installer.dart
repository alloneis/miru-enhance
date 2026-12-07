import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:miru_app/utils/log.dart';
import 'package:miru_app/utils/request.dart';
import 'package:path/path.dart' as path;

/// Pure-Dart NPM registry installer used on Android (and on desktop hosts where
/// the `npm` CLI is not installed).
///
/// Fetches package metadata and `.tgz` tarballs directly over HTTPS from the
/// public npm registry (or a user-supplied private registry), extracts them into
/// `{npmWorkspace}/node_modules`, recursively resolves runtime dependencies, and
/// updates `package.json`.
class NpmRegistryInstaller {
  const NpmRegistryInstaller._();

  static const String defaultRegistry = 'https://registry.npmjs.org';
  static const int _maxRecursionDepth = 8;

  /// Installs [packageSpec] (or all dependencies listed in `package.json` when
  /// [packageSpec] is null/empty) into [npmDir].
  static Future<bool> install({
    required Directory npmDir,
    String? packageSpec,
    String? registry,
  }) async {
    try {
      if (!MiruRequest.isInitialized) {
        await MiruRequest.ensureInitialized();
      }
      final baseRegistry = _normalizeRegistry(registry);
      final packageJsonFile = File(path.join(npmDir.path, 'package.json'));
      Map<String, dynamic> pkgJson = <String, dynamic>{
        'name': 'miru-js-env',
        'version': '1.0.0',
        'main': 'index.js',
        'dependencies': <String, dynamic>{},
      };
      if (await packageJsonFile.exists()) {
        final decoded = jsonDecode(await packageJsonFile.readAsString());
        if (decoded is Map) {
          pkgJson = Map<String, dynamic>.from(decoded);
        }
      }

      final deps = pkgJson['dependencies'] is Map
          ? Map<String, String>.from(
              (pkgJson['dependencies'] as Map).map(
                (k, v) => MapEntry(k.toString(), v.toString()),
              ),
            )
          : <String, String>{};

      final targets = <String, String>{};
      final trimmedSpec = packageSpec?.trim() ?? '';
      if (trimmedSpec.isNotEmpty) {
        final parsed = parsePackageSpec(trimmedSpec);
        targets[parsed.name] = parsed.versionRange;
      } else {
        targets.addAll(deps);
      }

      if (targets.isEmpty) {
        return true;
      }

      final visited = <String, String>{};
      for (final entry in targets.entries) {
        final installedVersion = await _installRecursive(
          npmDir: npmDir,
          packageName: entry.key,
          versionRange: entry.value,
          registry: baseRegistry,
          visited: visited,
          depth: 0,
        );
        if (trimmedSpec.isNotEmpty) {
          deps[entry.key] = entry.value == 'latest' || entry.value.isEmpty
              ? '^$installedVersion'
              : entry.value;
        }
      }

      pkgJson['dependencies'] = deps;
      await packageJsonFile.writeAsString(
        const JsonEncoder.withIndent('  ').convert(pkgJson),
        flush: true,
      );
      return true;
    } catch (e, stackTrace) {
      MiruLog.e('Pure-Dart NPM installer failed: $e\n$stackTrace');
      return false;
    }
  }

  /// Parses specs like `crypto-js`, `crypto-js@^4.2.0`, `@scope/pkg`, or
  /// `@scope/pkg@1.2.3`.
  static ({String name, String versionRange}) parsePackageSpec(String raw) {
    final spec = raw.trim();
    if (spec.startsWith('@')) {
      final slashIdx = spec.indexOf('/');
      if (slashIdx > 0) {
        final atAfterSlash = spec.indexOf('@', slashIdx + 1);
        if (atAfterSlash > slashIdx) {
          return (
            name: spec.substring(0, atAfterSlash).trim(),
            versionRange: spec.substring(atAfterSlash + 1).trim(),
          );
        }
      }
      return (name: spec, versionRange: 'latest');
    }
    final atIdx = spec.indexOf('@');
    if (atIdx > 0) {
      return (
        name: spec.substring(0, atIdx).trim(),
        versionRange: spec.substring(atIdx + 1).trim(),
      );
    }
    return (name: spec, versionRange: 'latest');
  }

  static String _normalizeRegistry(String? registry) {
    final trimmed = (registry ?? '').trim();
    final target = trimmed.isEmpty ? defaultRegistry : trimmed;
    return target.endsWith('/')
        ? target.substring(0, target.length - 1)
        : target;
  }

  static Future<String> _installRecursive({
    required Directory npmDir,
    required String packageName,
    required String versionRange,
    required String registry,
    required Map<String, String> visited,
    required int depth,
  }) async {
    if (depth > _maxRecursionDepth) {
      return visited[packageName] ?? '0.0.0';
    }
    final existing = visited[packageName];
    if (existing != null && _satisfies(existing, versionRange)) {
      return existing;
    }

    // Check if already extracted on disk with a compatible version.
    final pkgDir = Directory(
      path.joinAll([
        npmDir.path,
        'node_modules',
        ...packageName.split('/'),
      ]),
    );
    final localPkgJsonFile = File(path.join(pkgDir.path, 'package.json'));
    if (await localPkgJsonFile.exists()) {
      try {
        final localMeta = jsonDecode(await localPkgJsonFile.readAsString());
        if (localMeta is Map && localMeta['version'] is String) {
          final localVersion = localMeta['version'] as String;
          if (_satisfies(localVersion, versionRange)) {
            visited[packageName] = localVersion;
            return localVersion;
          }
        }
      } catch (_) {}
    }

    final encodedName = packageName.startsWith('@')
        ? '@${Uri.encodeComponent(packageName.substring(1))}'
        : Uri.encodeComponent(packageName);
    final metaUrl = '$registry/$encodedName';
    MiruLog.i('NPM fetch metadata: $metaUrl ($versionRange)');

    final metaRes = await dio.get<String>(
      metaUrl,
      options: Options(
        responseType: ResponseType.plain,
        headers: const {
          'Accept':
              'application/vnd.npm.install-v1+json; q=1.0, application/json; q=0.8',
        },
      ),
    );
    final metaRaw = metaRes.data;
    if (metaRaw == null || metaRaw.isEmpty) {
      throw FormatException('Empty registry metadata for $packageName');
    }
    final meta = jsonDecode(metaRaw);
    if (meta is! Map) {
      throw FormatException('Invalid registry metadata for $packageName');
    }

    final versionsMap = meta['versions'];
    if (versionsMap is! Map || versionsMap.isEmpty) {
      throw FormatException('No versions published for $packageName');
    }
    final distTags = meta['dist-tags'] is Map
        ? Map<String, dynamic>.from(meta['dist-tags'] as Map)
        : const <String, dynamic>{};

    final resolvedVersion = _resolveVersion(
      versionsMap.keys.map((k) => k.toString()).toList(),
      distTags,
      versionRange,
    );
    final versionMeta = versionsMap[resolvedVersion];
    if (versionMeta is! Map) {
      throw FormatException(
        'Missing version entry $resolvedVersion for $packageName',
      );
    }

    final dist = versionMeta['dist'];
    final tarballUrl = dist is Map ? dist['tarball']?.toString() : null;
    if (tarballUrl == null || tarballUrl.isEmpty) {
      throw FormatException(
        'Missing tarball URL for $packageName@$resolvedVersion',
      );
    }

    visited[packageName] = resolvedVersion;
    MiruLog.i('NPM downloading tarball: $tarballUrl');

    final tarRes = await dio.get<List<int>>(
      tarballUrl,
      options: Options(responseType: ResponseType.bytes),
    );
    final gzBytes = tarRes.data;
    if (gzBytes == null || gzBytes.isEmpty) {
      throw FormatException('Empty tarball downloaded for $packageName');
    }

    final tarBytes = gzip.decode(gzBytes);
    if (await pkgDir.exists()) {
      await pkgDir.delete(recursive: true);
    }
    await pkgDir.create(recursive: true);
    await extractTarToDirectory(Uint8List.fromList(tarBytes), pkgDir);

    final childDeps = versionMeta['dependencies'];
    if (childDeps is Map) {
      for (final child in childDeps.entries) {
        await _installRecursive(
          npmDir: npmDir,
          packageName: child.key.toString(),
          versionRange: child.value.toString(),
          registry: registry,
          visited: visited,
          depth: depth + 1,
        );
      }
    }

    return resolvedVersion;
  }

  /// Extracts a POSIX / USTAR / PAX / GNU LongLink tar archive into [targetDir],
  /// stripping the top-level archive folder (typically `package/`).
  static Future<void> extractTarToDirectory(
    Uint8List tarBytes,
    Directory targetDir,
  ) async {
    final rootCanonical = path.canonicalize(targetDir.path);
    var offset = 0;
    String? pendingLongPath;

    while (offset + 512 <= tarBytes.length) {
      final header = Uint8List.sublistView(tarBytes, offset, offset + 512);
      offset += 512;

      var allZero = true;
      for (var i = 0; i < 512; i++) {
        if (header[i] != 0) {
          allZero = false;
          break;
        }
      }
      if (allZero) {
        continue;
      }

      final name = _readNullTerminatedString(header, 0, 100);
      final sizeOctal = _readNullTerminatedString(header, 124, 12).trim();
      final typeFlag = header[156];
      final prefix = _readNullTerminatedString(header, 345, 155);

      final size = sizeOctal.isEmpty ? 0 : (int.tryParse(sizeOctal, radix: 8) ?? 0);
      final contentEnd = offset + size;
      if (contentEnd > tarBytes.length) {
        break;
      }
      final content = Uint8List.sublistView(tarBytes, offset, contentEnd);
      final paddedBlocks = ((size + 511) ~/ 512) * 512;
      offset += paddedBlocks;

      // GNU LongLink ('L' == 76)
      if (typeFlag == 76) {
        pendingLongPath = _readNullTerminatedString(content, 0, content.length);
        continue;
      }
      // PAX extended header ('x' == 120, 'g' == 103)
      if (typeFlag == 120 || typeFlag == 103) {
        final paxPath = _parsePaxPath(content);
        if (paxPath != null && paxPath.isNotEmpty) {
          pendingLongPath = paxPath;
        }
        continue;
      }

      var fullName = pendingLongPath ??
          (prefix.isNotEmpty ? '$prefix/$name' : name);
      pendingLongPath = null;

      fullName = fullName.replaceAll('\\', '/');
      while (fullName.startsWith('./')) {
        fullName = fullName.substring(2);
      }
      final firstSlash = fullName.indexOf('/');
      final relativePath =
          firstSlash >= 0 ? fullName.substring(firstSlash + 1) : fullName;
      if (relativePath.isEmpty) {
        continue;
      }

      final destPath = path.normalize(
        path.joinAll([targetDir.path, ...relativePath.split('/')]),
      );
      final destCanonical = path.canonicalize(destPath);
      if (!path.isWithin(rootCanonical, destCanonical) &&
          destCanonical != rootCanonical) {
        // Guard against zip-slip / tar path traversal.
        continue;
      }

      // Directory ('5' == 53)
      if (typeFlag == 53 || fullName.endsWith('/')) {
        await Directory(destPath).create(recursive: true);
        continue;
      }

      // Regular file (0 or '0' == 48)
      if (typeFlag == 0 || typeFlag == 48) {
        final outFile = File(destPath);
        await outFile.parent.create(recursive: true);
        await outFile.writeAsBytes(content, flush: true);
      }
    }
  }

  static String _readNullTerminatedString(
    Uint8List bytes,
    int start,
    int maxLength,
  ) {
    final end = (start + maxLength) > bytes.length
        ? bytes.length
        : (start + maxLength);
    var actualEnd = start;
    while (actualEnd < end && bytes[actualEnd] != 0) {
      actualEnd++;
    }
    return utf8.decode(
      Uint8List.sublistView(bytes, start, actualEnd),
      allowMalformed: true,
    );
  }

  static String? _parsePaxPath(Uint8List bytes) {
    final text = utf8.decode(bytes, allowMalformed: true);
    for (final line in text.split('\n')) {
      final spaceIdx = line.indexOf(' ');
      if (spaceIdx <= 0) continue;
      final kv = line.substring(spaceIdx + 1);
      if (kv.startsWith('path=')) {
        return kv.substring(5);
      }
    }
    return null;
  }

  static String _resolveVersion(
    List<String> versions,
    Map<String, dynamic> distTags,
    String range,
  ) {
    final spec = range.trim();
    if (spec.isEmpty || spec == '*' || spec == 'latest') {
      final latest = distTags['latest']?.toString();
      if (latest != null && versions.contains(latest)) {
        return latest;
      }
    }
    if (distTags.containsKey(spec)) {
      final tagged = distTags[spec]?.toString();
      if (tagged != null && versions.contains(tagged)) {
        return tagged;
      }
    }
    if (versions.contains(spec)) {
      return spec;
    }

    final matching = versions.where((v) => _satisfies(v, spec)).toList()
      ..sort(_compareSemver);
    if (matching.isNotEmpty) {
      return matching.last;
    }

    final latest = distTags['latest']?.toString();
    if (latest != null && versions.contains(latest)) {
      return latest;
    }
    final sortedAll = [...versions]..sort(_compareSemver);
    return sortedAll.last;
  }

  static bool _satisfies(String version, String rawRange) {
    final range = rawRange.trim();
    if (range.isEmpty || range == '*' || range == 'latest') {
      return true;
    }
    if (range.contains('||')) {
      return range
          .split('||')
          .any((alt) => _satisfies(version, alt.trim()));
    }
    final ver = _parseSemver(version);
    if (ver == null) {
      return version == range;
    }

    if (range.startsWith('^')) {
      final base = _parseSemver(range.substring(1).trim());
      if (base == null) return true;
      if (_compareParsed(ver, base) < 0) return false;
      if (base.$1 > 0) return ver.$1 == base.$1;
      if (base.$2 > 0) return ver.$1 == 0 && ver.$2 == base.$2;
      return ver.$1 == 0 && ver.$2 == 0 && ver.$3 == base.$3;
    }
    if (range.startsWith('~')) {
      final base = _parseSemver(range.substring(1).trim());
      if (base == null) return true;
      if (_compareParsed(ver, base) < 0) return false;
      return ver.$1 == base.$1 && ver.$2 == base.$2;
    }
    if (range.startsWith('>=')) {
      final base = _parseSemver(range.substring(2).trim().split(' ').first);
      if (base == null) return true;
      return _compareParsed(ver, base) >= 0;
    }
    final exact = _parseSemver(range);
    if (exact != null) {
      return _compareParsed(ver, exact) == 0;
    }
    return version == range;
  }

  static (int, int, int, bool)? _parseSemver(String raw) {
    final cleaned = raw.trim().replaceFirst(RegExp(r'^[vV=]'), '');
    final match =
        RegExp(r'^(\d+)(?:\.(\d+))?(?:\.(\d+))?(?:-(.+))?$').firstMatch(cleaned);
    if (match == null) return null;
    return (
      int.tryParse(match.group(1) ?? '0') ?? 0,
      int.tryParse(match.group(2) ?? '0') ?? 0,
      int.tryParse(match.group(3) ?? '0') ?? 0,
      match.group(4) != null,
    );
  }

  static int _compareParsed(
    (int, int, int, bool) a,
    (int, int, int, bool) b,
  ) {
    final c1 = a.$1.compareTo(b.$1);
    if (c1 != 0) return c1;
    final c2 = a.$2.compareTo(b.$2);
    if (c2 != 0) return c2;
    final c3 = a.$3.compareTo(b.$3);
    if (c3 != 0) return c3;
    if (a.$4 != b.$4) {
      // Stable release > prerelease.
      return a.$4 ? -1 : 1;
    }
    return 0;
  }

  static int _compareSemver(String a, String b) {
    final pa = _parseSemver(a);
    final pb = _parseSemver(b);
    if (pa == null && pb == null) return a.compareTo(b);
    if (pa == null) return -1;
    if (pb == null) return 1;
    return _compareParsed(pa, pb);
  }
}
