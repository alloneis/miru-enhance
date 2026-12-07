import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;

/// Pure Dart fallback bundler for the seeded `build.js` Node script.
///
/// It reads the workspace `index.js`, recursively resolves the installed npm
/// dependencies (including scoped private packages), and writes a
/// self-contained UMD-style bundle that can be evaluated by the QuickJS
/// extension runtime without a Node `require` implementation.
class NpmBundler {
  const NpmBundler._();

  /// Builds the bundle at [bundleFile] from the [npmDir] workspace and
  /// returns the written file.
  static File buildBundle(Directory npmDir, File bundleFile) {
    final indexFile = File(path.join(npmDir.path, 'index.js'));
    if (!indexFile.existsSync()) {
      throw FileSystemException('NPM entry file not found', indexFile.path);
    }

    final registry = <String, _BundleModule>{};
    final modules = <_BundleModule>[];

    _BundleModule bundleModule(String rawFilePath) {
      final filePath = path.normalize(rawFilePath);
      final cached = registry[filePath];
      if (cached != null) {
        return cached;
      }

      final module = _BundleModule(filePath);
      registry[filePath] = module;
      modules.add(module);

      var source = File(filePath).readAsStringSync();
      if (filePath.toLowerCase().endsWith('.json')) {
        source = 'module.exports = $source;\n';
      } else {
        source = source.replaceAllMapped(
          RegExp(r'''require\s*\(\s*["']([^"']+)["']\s*\)'''),
          (match) {
            final request = match.group(1)!;
            try {
              final target = resolveRequire(request, path.dirname(filePath));
              return '__miruRequire(${jsonEncode(bundleModule(target).id)})';
            } catch (_) {
              // Keep unsupported require calls so they only fail at runtime.
              return match.group(0)!;
            }
          },
        );
      }
      module.source = source;
      return module;
    }

    final entry = bundleModule(indexFile.path);
    final aliases = <String, String>{};
    final pkgJsonFile = File(path.join(npmDir.path, 'package.json'));
    if (pkgJsonFile.existsSync()) {
      try {
        final pkgDecoded = jsonDecode(pkgJsonFile.readAsStringSync());
        if (pkgDecoded is Map && pkgDecoded['dependencies'] is Map) {
          final deps = pkgDecoded['dependencies'] as Map;
          for (final depName in deps.keys.map((k) => k.toString())) {
            try {
              final resolved = resolveRequire(depName, npmDir.path);
              final bundled = bundleModule(resolved);
              aliases[depName] = bundled.id;
            } catch (_) {
              // Dependency not installed in node_modules yet; skip gracefully.
            }
          }
        }
      } catch (_) {}
    }

    final buffer = StringBuffer()
      ..writeln('(function (root, factory) {')
      ..writeln(
          '  if (typeof module === "object" && module && module.exports) {')
      ..writeln('    module.exports = factory(root);')
      ..writeln('  } else {')
      ..writeln('    factory(root);')
      ..writeln('  }')
      ..writeln(
        '})(typeof globalThis !== "undefined" ? globalThis : this, function (root) {',
      )
      ..writeln('  var __miruAliases = ${jsonEncode(aliases)};')
      ..writeln('  var __miruNpmRegistry = {');
    for (var i = 0; i < modules.length; i++) {
      final module = modules[i];
      final separator = i == modules.length - 1 ? '' : ',';
      buffer
        ..writeln('    ${jsonEncode(module.id)}: {')
        ..writeln('      exports: {},')
        ..writeln('      loaded: false,')
        ..writeln('      factory: function (module, exports, require) {')
        ..writeln(module.source)
        ..writeln('      }')
        ..writeln('    }$separator');
    }
    buffer
      ..writeln('  };')
      ..writeln('  function __miruRequire(id) {')
      ..writeln('    var resolvedId = __miruAliases[id] || id;')
      ..writeln('    var record = __miruNpmRegistry[resolvedId];')
      ..writeln('    if (!record) {')
      ..writeln('      throw new Error("Cannot find module: " + id);')
      ..writeln('    }')
      ..writeln('    if (!record.loaded) {')
      ..writeln('      record.loaded = true;')
      ..writeln('      var factory = record.factory;')
      ..writeln('      factory(record, record.exports, __miruRequire);')
      ..writeln('    }')
      ..writeln('    return record.exports;')
      ..writeln('  }')
      ..writeln('  if (typeof root.require !== "function") {')
      ..writeln('    root.require = __miruRequire;')
      ..writeln('  }')
      ..writeln('  __miruRequire(${jsonEncode(entry.id)});')
      ..writeln('  root.__miruNpm = {')
      ..writeln('    require: __miruRequire,')
      ..writeln('    aliases: __miruAliases,')
      ..writeln('    registry: __miruNpmRegistry')
      ..writeln('  };')
      ..writeln('});');

    bundleFile.writeAsStringSync(buffer.toString(), flush: true);
    return bundleFile;
  }

  /// Resolves a `require(request)` call originating from [fromDir].
  static String resolveRequire(String request, String fromDir) {
    if (request.startsWith('.')) {
      final resolved = resolveEntry(path.join(fromDir, request));
      if (resolved != null) {
        return resolved;
      }
      throw FormatException('Cannot resolve "$request" from $fromDir');
    }

    final parts = request.split('/');
    final isScoped = request.startsWith('@');
    final packageName = isScoped ? parts.take(2).join('/') : parts.first;
    final subPath =
        isScoped ? parts.skip(2).join('/') : parts.skip(1).join('/');

    var dir = fromDir;
    while (true) {
      final packageRoot = path.join(dir, 'node_modules', packageName);
      if (Directory(packageRoot).existsSync()) {
        if (subPath.isNotEmpty) {
          final resolved = resolveEntry(path.join(packageRoot, subPath));
          if (resolved != null) {
            return resolved;
          }
          throw FormatException('Cannot resolve "$request" from $fromDir');
        }
        return resolveMain(packageRoot);
      }
      final parent = path.dirname(dir);
      if (parent == dir) {
        break;
      }
      dir = parent;
    }
    throw FormatException('Cannot resolve module "$request"');
  }

  /// Returns the main entry file of a package rooted at [baseDir].
  static String resolveMain(String baseDir) {
    final packageJsonFile = File(path.join(baseDir, 'package.json'));
    if (packageJsonFile.existsSync()) {
      try {
        final decoded = jsonDecode(packageJsonFile.readAsStringSync());
        if (decoded is Map) {
          final main = decoded['main'] ?? decoded['browser'] ?? 'index.js';
          final resolved = resolveEntry(path.join(baseDir, main.toString()));
          if (resolved != null) {
            return resolved;
          }
        }
      } catch (_) {
        // Fall through to the default index.js entry point.
      }
    }
    final fallback = resolveEntry(path.join(baseDir, 'index.js'));
    if (fallback != null) {
      return fallback;
    }
    throw FormatException('No entry file found for $baseDir');
  }

  /// Resolves a file path to an existing `.js`, `.json`, or `index.js` file.
  static String? resolveEntry(String filePath) {
    if (filePath.endsWith('.js') || filePath.endsWith('.json')) {
      return File(filePath).existsSync() ? filePath : null;
    }
    for (final candidate in <String>[
      '$filePath.js',
      '$filePath.json',
      path.join(filePath, 'index.js'),
    ]) {
      if (File(candidate).existsSync()) {
        return candidate;
      }
    }
    return null;
  }
}

class _BundleModule {
  _BundleModule(this.id);

  final String id;
  String source = '';
}
