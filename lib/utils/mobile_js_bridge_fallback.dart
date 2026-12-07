import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as dart_crypto;
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_js/extensions/fetch.dart';
import 'package:flutter_js/flutter_js.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:miru_app/data/services/browser_web_view_service.dart';
import 'package:miru_app/data/services/js_env_service.dart';
import 'package:miru_app/utils/log.dart';
import 'package:miru_app/utils/miru_storage.dart';
import 'package:miru_app/utils/node_bridge_exception.dart';
import 'package:miru_app/utils/request.dart';

/// Built-in cross-platform mobile fallback engine for [NodeBridge] on Android
/// (or any host where an external `node` sidecar process and remote RPC server
/// are not configured).
///
/// Implements the full `miru-node-bridge` JSON-RPC method surface in-process:
/// - `vm.exec` / `vm.eval` / `vm.cacheStats` / `vm.clearCache`
/// - `tlsFetch` (and `fetch.fetchUrl`)
/// - `browser.render`
/// - `system.ping` / `system.version`
class MobileJsBridgeFallback {
  MobileJsBridgeFallback._();

  static final MobileJsBridgeFallback instance = MobileJsBridgeFallback._();

  static const int _cacheCapacity = 64;
  static const int _defaultMaxBodyBytes = 8 * 1024 * 1024;

  final Map<String, _CachedMobileVmContext> _cache =
      <String, _CachedMobileVmContext>{};
  int _hits = 0;
  int _misses = 0;

  String? _bundledPreludeCache;

  /// Dispatches one JSON-RPC method locally inside the mobile app runtime.
  Future<dynamic> dispatch(
    String method,
    Map<String, dynamic> params, {
    Duration? timeout,
  }) async {
    switch (method) {
      case 'system.ping':
        return <String, dynamic>{
          'pong': true,
          'mode': 'mobile-builtin',
          'timestamp': DateTime.now().millisecondsSinceEpoch,
          'platform': Platform.operatingSystem,
        };
      case 'system.version':
        return <String, dynamic>{
          'version': 1,
          'mode': 'mobile-builtin',
          'bridge': 'miru-mobile-js-bridge',
        };
      case 'vm.exec':
        return await execJs(params, timeout: timeout);
      case 'vm.eval':
        return await evalNode(params, timeout: timeout);
      case 'vm.cacheStats':
        return getCacheStats();
      case 'vm.clearCache':
        clearCache();
        return <String, dynamic>{'ok': true};
      case 'tlsFetch':
      case 'fetch.fetchUrl':
        return await tlsFetch(params, timeout: timeout);
      case 'browser.render':
      case 'browser.renderPage':
        return await browserRender(params, timeout: timeout);
      case 'system.shutdown':
        clearCache();
        return <String, dynamic>{'ok': true};
      default:
        throw NodeBridgeException(
          -32601,
          'Method not found: $method',
          method: method,
        );
    }
  }

  Map<String, dynamic> getCacheStats() {
    return <String, dynamic>{
      'size': _cache.length,
      'capacity': _cacheCapacity,
      'hits': _hits,
      'misses': _misses,
    };
  }

  void clearCache() {
    for (final entry in _cache.values) {
      entry.dispose();
    }
    _cache.clear();
    _hits = 0;
    _misses = 0;
  }

  Future<dynamic> evalNode(
    Map<String, dynamic> payload, {
    Duration? timeout,
  }) async {
    final code = payload['code'];
    if (code is! String) {
      throw NodeBridgeException(
        -32602,
        'vm.eval: "code" must be a string',
        method: 'vm.eval',
      );
    }
    final params = payload['params'] is Map
        ? Map<String, dynamic>.from(payload['params'] as Map)
        : <String, dynamic>{};
    final options = payload['options'] is Map
        ? Map<String, dynamic>.from(payload['options'] as Map)
        : <String, dynamic>{};

    final wrapped = 'export default async function(params, args) {\n$code\n}';
    return execJs(
      <String, dynamic>{
        'code': wrapped,
        'fnName': 'default',
        'args': <dynamic>[params, params],
        'options': options,
      },
      timeout: timeout,
    );
  }

  Future<dynamic> execJs(
    Map<String, dynamic> payload, {
    Duration? timeout,
  }) async {
    final code = payload['code'];
    final fnName = payload['fnName'];
    final args = payload['args'] is List
        ? List<dynamic>.from(payload['args'] as List)
        : const <dynamic>[];
    final options = payload['options'] is Map
        ? Map<String, dynamic>.from(payload['options'] as Map)
        : <String, dynamic>{};

    if (code is! String || code.isEmpty) {
      throw NodeBridgeException(
        -32602,
        'vm.exec: "code" must be a non-empty string',
        method: 'vm.exec',
      );
    }
    if (fnName is! String || fnName.isEmpty) {
      throw NodeBridgeException(
        -32602,
        'vm.exec: "fnName" must be a non-empty string',
        method: 'vm.exec',
      );
    }

    final url = options['url']?.toString() ?? 'https://localhost/';
    final cacheKey = dart_crypto.sha256
        .convert(utf8.encode('$code\u0000$url'))
        .toString();

    final resetCache = options['resetCache'] == true;
    _CachedMobileVmContext? ctx;
    if (resetCache) {
      _misses += 1;
      _cache.remove(cacheKey)?.dispose();
    } else {
      ctx = _cache.remove(cacheKey);
      if (ctx != null) {
        _hits += 1;
        _cache[cacheKey] = ctx;
      } else {
        _misses += 1;
      }
    }

    if (ctx == null) {
      ctx = await _compileContext(code, options);
      _cache[cacheKey] = ctx;
      while (_cache.length > _cacheCapacity) {
        final oldestKey = _cache.keys.first;
        _cache.remove(oldestKey)?.dispose();
      }
    }

    final timeoutMs = options['timeout'] is num
        ? (options['timeout'] as num).toInt()
        : (timeout?.inMilliseconds ?? 15000);
    return await ctx.invoke(
      fnName,
      args,
      Duration(milliseconds: timeoutMs > 0 ? timeoutMs : 15000),
    );
  }

  Future<_CachedMobileVmContext> _compileContext(
    String rawCode,
    Map<String, dynamic> options,
  ) async {
    final rt = Platform.isAndroid
        ? QuickJsRuntime2(stackSize: 1024 * 1024)
        : QuickJsRuntime2();
    rt.enableFetch();
    rt.enableHandlePromises();

    // Bridge DOM querying & network fetch helpers into QuickJS.
    rt.onMessage('__miruDomQuery', (dynamic rawArgs) {
      try {
        final list = rawArgs is List ? rawArgs : jsonDecode(rawArgs.toString());
        final html = (list[0]?.toString() ?? '');
        final op = (list[1]?.toString() ?? '');
        final arg = (list[2]?.toString() ?? '');
        final doc = html_parser.parse(html);
        if (op == 'getElementById') {
          final el = doc.getElementById(arg);
          if (el == null) return null;
          return <String, dynamic>{
            'tagName': el.localName?.toUpperCase() ?? '',
            'id': el.id,
            'value': el.attributes['value'] ?? '',
            'textContent': el.text,
            'innerHTML': el.innerHtml,
            'outerHTML': el.outerHtml,
            'attributes': el.attributes.map(
              (k, v) => MapEntry(k.toString(), v),
            ),
          };
        }
        if (op == 'querySelector') {
          final el = doc.querySelector(arg);
          if (el == null) return null;
          return <String, dynamic>{
            'tagName': el.localName?.toUpperCase() ?? '',
            'id': el.id,
            'value': el.attributes['value'] ?? '',
            'textContent': el.text,
            'innerHTML': el.innerHtml,
            'outerHTML': el.outerHtml,
            'attributes': el.attributes.map(
              (k, v) => MapEntry(k.toString(), v),
            ),
          };
        }
        if (op == 'querySelectorAll') {
          final els = doc.querySelectorAll(arg);
          return els
              .map(
                (el) => <String, dynamic>{
                  'tagName': el.localName?.toUpperCase() ?? '',
                  'id': el.id,
                  'value': el.attributes['value'] ?? '',
                  'textContent': el.text,
                  'innerHTML': el.innerHtml,
                  'outerHTML': el.outerHtml,
                  'attributes': el.attributes.map(
                    (k, v) => MapEntry(k.toString(), v),
                  ),
                },
              )
              .toList();
        }
      } catch (_) {}
      return null;
    });

    rt.onMessage('__miruTlsFetch', (dynamic rawArgs) async {
      final map = rawArgs is Map
          ? Map<String, dynamic>.from(rawArgs)
          : (rawArgs is List && rawArgs.isNotEmpty && rawArgs.first is Map
              ? Map<String, dynamic>.from(rawArgs.first as Map)
              : <String, dynamic>{});
      final res = await tlsFetch(map);
      return jsonEncode(res);
    });

    final prelude = await _loadPrelude();
    final preludeRes = rt.evaluate(prelude);
    if (preludeRes.isError) {
      final errMsg = preludeRes.stringResult;
      rt.dispose();
      throw NodeBridgeException(
        -32000,
        'vm.exec prelude init error: $errMsg',
        method: 'vm.exec',
      );
    }

    // Load user JS environment scripts (including 00_base_env.js & 05_npm_bundle.js).
    try {
      final envFiles = await JsEnvService.instance.getOrderedEnvFiles();
      for (final file in envFiles) {
        try {
          final content = await file.readAsString();
          if (content.isNotEmpty) {
            rt.evaluate(content);
          }
        } catch (e) {
          MiruLog.w('MobileJsBridgeFallback: failed to load ${file.path}: $e');
        }
      }
    } catch (_) {}

    final targetUrl = options['url']?.toString() ?? 'https://localhost/';
    final initialHtml = options['html']?.toString() ?? '';
    final ua = options['userAgent']?.toString() ?? _safeGetUa();

    rt.evaluate('''
      __miruInitSandbox(${jsonEncode(targetUrl)}, ${jsonEncode(initialHtml)}, ${jsonEncode(ua)});
    ''');

    final transformed = transpileEsmToCjs(rawCode);
    final wrapped = _buildTrampolineScript(transformed);
    final evalRes = rt.evaluate(wrapped);
    if (evalRes.isError) {
      rt.dispose();
      throw NodeBridgeException(
        -32000,
        'vm.exec compile error: ${evalRes.stringResult}',
        method: 'vm.exec',
      );
    }

    return _CachedMobileVmContext(rt);
  }

  String _safeGetUa() {
    try {
      return MiruStorage.getUASetting()?.toString() ??
          'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/124.0.0.0 Mobile Safari/537.36';
    } catch (_) {
      return 'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/124.0.0.0 Mobile Safari/537.36';
    }
  }

  Future<String> _loadAssetOrFile(String assetPath) async {
    try {
      final loaded = await rootBundle.loadString(assetPath);
      if (loaded.isNotEmpty) {
        return loaded;
      }
    } catch (_) {}
    final f = File(assetPath);
    if (f.existsSync()) {
      return f.readAsStringSync();
    }
    return '';
  }

  Future<String> _loadPrelude() async {
    final cached = _bundledPreludeCache;
    if (cached != null) {
      return cached;
    }
    final cryptoJs = await _loadAssetOrFile('assets/js/CryptoJS.min.js');
    final jsEncrypt = await _loadAssetOrFile('assets/js/jsencrypt.min.js');
    final md5Js = await _loadAssetOrFile('assets/js/md5.min.js');

    const shimBody = r'''
(function(g) {
  g.global = g;
  g.self = g;
  g.window = g;
  g.module = { exports: {} };
  g.exports = g.module.exports;

  var _b64chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=';
  if (typeof g.btoa !== 'function') {
    g.btoa = function(input) {
      var str = String(input);
      var output = '';
      for (var block = 0, charCode, i = 0, map = _b64chars;
           str.charAt(i | 0) || (map = '=', i % 1);
           output += map.charAt(63 & block >> 8 - i % 1 * 8)) {
        charCode = str.charCodeAt(i += 3/4);
        if (charCode > 0xFF) {
          throw new Error('btoa: invalid Latin1 character');
        }
        block = block << 8 | charCode;
      }
      return output;
    };
  }
  if (typeof g.atob !== 'function') {
    g.atob = function(input) {
      var str = String(input).replace(/=+$/, '');
      var output = '';
      for (var bc = 0, bs = 0, buffer, i = 0;
           buffer = str.charAt(i++);
           ~buffer && (bs = bc % 4 ? bs * 64 + buffer : buffer, bc++ % 4)
             ? output += String.fromCharCode(255 & bs >> (-2 * bc & 6))
             : 0) {
        buffer = _b64chars.indexOf(buffer);
      }
      return output;
    };
  }

  function utf8ToBytes(str) {
    var utf8 = unescape(encodeURIComponent(String(str)));
    var arr = new Uint8Array(utf8.length);
    for (var i = 0; i < utf8.length; i++) arr[i] = utf8.charCodeAt(i);
    return arr;
  }
  function bytesToUtf8(bytes) {
    var bin = '';
    for (var i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
    try { return decodeURIComponent(escape(bin)); } catch (_) { return bin; }
  }
  function hexToBytes(hex) {
    var clean = String(hex).replace(/[^0-9a-fA-F]/g, '');
    var arr = new Uint8Array(Math.floor(clean.length / 2));
    for (var i = 0; i < arr.length; i++) {
      arr[i] = parseInt(clean.substr(i * 2, 2), 16);
    }
    return arr;
  }
  function bytesToHex(bytes) {
    var out = '';
    for (var i = 0; i < bytes.length; i++) {
      out += bytes[i].toString(16).padStart(2, '0');
    }
    return out;
  }
  function bytesToBase64(bytes) {
    var bin = '';
    for (var i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
    return g.btoa(bin);
  }
  function base64ToBytes(b64) {
    var bin = g.atob(b64);
    var arr = new Uint8Array(bin.length);
    for (var i = 0; i < bin.length; i++) arr[i] = bin.charCodeAt(i);
    return arr;
  }

  if (typeof g.TextEncoder === 'undefined') {
    g.TextEncoder = function() {};
    g.TextEncoder.prototype.encode = function(s) { return utf8ToBytes(s || ''); };
  }
  if (typeof g.TextDecoder === 'undefined') {
    g.TextDecoder = function() {};
    g.TextDecoder.prototype.decode = function(b) {
      return bytesToUtf8(b instanceof Uint8Array ? b : new Uint8Array(b || []));
    };
  }

  function MiruBuffer(bytes) {
    this._bytes = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes || []);
    this.length = this._bytes.length;
    for (var i = 0; i < this._bytes.length; i++) this[i] = this._bytes[i];
  }
  MiruBuffer.isBuffer = function(v) { return v instanceof MiruBuffer; };
  MiruBuffer.from = function(input, encoding) {
    if (input instanceof MiruBuffer) return new MiruBuffer(input._bytes);
    if (input instanceof Uint8Array) return new MiruBuffer(input);
    if (Array.isArray(input)) return new MiruBuffer(new Uint8Array(input));
    var enc = String(encoding || 'utf8').toLowerCase();
    if (enc === 'hex') return new MiruBuffer(hexToBytes(input));
    if (enc === 'base64' || enc === 'base64url') return new MiruBuffer(base64ToBytes(input));
    return new MiruBuffer(utf8ToBytes(input));
  };
  MiruBuffer.alloc = function(size) { return new MiruBuffer(new Uint8Array(size || 0)); };
  MiruBuffer.concat = function(list) {
    var total = 0;
    for (var i = 0; i < list.length; i++) total += list[i].length;
    var out = new Uint8Array(total);
    var pos = 0;
    for (var j = 0; j < list.length; j++) {
      var b = list[j] instanceof MiruBuffer ? list[j]._bytes : list[j];
      out.set(b, pos);
      pos += b.length;
    }
    return new MiruBuffer(out);
  };
  MiruBuffer.prototype.toString = function(encoding) {
    var enc = String(encoding || 'utf8').toLowerCase();
    if (enc === 'hex') return bytesToHex(this._bytes);
    if (enc === 'base64') return bytesToBase64(this._bytes);
    return bytesToUtf8(this._bytes);
  };
  MiruBuffer.prototype.toJSON = function() {
    return { type: 'Buffer', encoding: 'base64', data: bytesToBase64(this._bytes) };
  };
  g.Buffer = g.Buffer || MiruBuffer;

  function makeNodeCryptoShim() {
    function wordArrayToOutput(wa, encoding) {
      var hex = g.CryptoJS.enc.Hex.stringify(wa);
      var buf = MiruBuffer.from(hex, 'hex');
      if (!encoding) return buf;
      var enc = String(encoding).toLowerCase();
      if (enc === 'hex') return hex;
      if (enc === 'base64') return g.CryptoJS.enc.Base64.stringify(wa);
      return buf.toString(enc);
    }
    function pickHasher(alg) {
      var a = String(alg || 'sha256').toLowerCase().replace('-', '');
      if (a === 'md5') return g.CryptoJS.MD5;
      if (a === 'sha1') return g.CryptoJS.SHA1;
      if (a === 'sha256') return g.CryptoJS.SHA256;
      if (a === 'sha512') return g.CryptoJS.SHA512;
      if (a === 'sha384') return g.CryptoJS.SHA384;
      throw new Error('Unsupported hash algorithm: ' + alg);
    }
    function pickHmac(alg) {
      var a = String(alg || 'sha256').toLowerCase().replace('-', '');
      if (a === 'md5') return g.CryptoJS.HmacMD5;
      if (a === 'sha1') return g.CryptoJS.HmacSHA1;
      if (a === 'sha256') return g.CryptoJS.HmacSHA256;
      if (a === 'sha512') return g.CryptoJS.HmacSHA512;
      if (a === 'sha384') return g.CryptoJS.HmacSHA384;
      throw new Error('Unsupported hmac algorithm: ' + alg);
    }
    return {
      createHash: function(alg) {
        var chunks = '';
        return {
          update: function(data) { chunks += String(data); return this; },
          digest: function(enc) {
            if (!g.CryptoJS) throw new Error('CryptoJS unavailable');
            return wordArrayToOutput(pickHasher(alg)(chunks), enc);
          }
        };
      },
      createHmac: function(alg, key) {
        var chunks = '';
        return {
          update: function(data) { chunks += String(data); return this; },
          digest: function(enc) {
            if (!g.CryptoJS) throw new Error('CryptoJS unavailable');
            return wordArrayToOutput(pickHmac(alg)(chunks, String(key)), enc);
          }
        };
      },
      randomBytes: function(size) {
        var arr = new Uint8Array(size || 16);
        for (var i = 0; i < arr.length; i++) arr[i] = Math.floor(Math.random() * 256);
        return new MiruBuffer(arr);
      }
    };
  }

  function createDocumentFromHtml(htmlString) {
    var src = String(htmlString || '');
    return {
      cookie: '',
      documentElement: { outerHTML: src, innerHTML: src },
      body: { innerHTML: src },
      getElementById: function(id) {
        var m = new RegExp('<([a-zA-Z0-9]+)\\b[^>]*\\bid=["\']' + id + '["\'][^>]*>', 'i').exec(src);
        if (!m) return null;
        var tag = m[0];
        var valM = /\bvalue=["']([^"']*)["']/i.exec(tag);
        return {
          tagName: m[1].toUpperCase(),
          id: id,
          value: valM ? valM[1] : '',
          outerHTML: tag,
          getAttribute: function(a) {
            var am = new RegExp('\\b' + a + '=["\']([^"\']*)["\']', 'i').exec(tag);
            return am ? am[1] : null;
          }
        };
      },
      querySelector: function(sel) {
        if (sel && sel.charAt(0) === '#' && /^[#][a-zA-Z0-9_-]+$/.test(sel)) {
          return this.getElementById(sel.slice(1));
        }
        return null;
      },
      querySelectorAll: function() { return []; }
    };
  }

  g.parseHTML = function(html) {
    var doc = createDocumentFromHtml(html);
    return { document: doc, window: { document: doc } };
  };

  g.fetch = async function(url, init) {
    var opts = init || {};
    var raw = await sendMessage('__miruTlsFetch', JSON.stringify([{
      url: String(url),
      method: opts.method || 'GET',
      headers: opts.headers || {},
      body: opts.body
    }]));
    var parsed = typeof raw === 'string' ? JSON.parse(raw) : raw;
    return {
      ok: parsed.status >= 200 && parsed.status < 300,
      status: parsed.status,
      statusText: parsed.statusText || '',
      url: parsed.url || String(url),
      headers: {
        get: function(k) {
          var lower = String(k || '').toLowerCase();
          return parsed.headers ? (parsed.headers[lower] || null) : null;
        }
      },
      text: async function() { return parsed.body || ''; },
      json: async function() { return JSON.parse(parsed.body || 'null'); }
    };
  };

  var _nodeCrypto = makeNodeCryptoShim();
  var _builtinModules = {
    'crypto': _nodeCrypto,
    'node:crypto': _nodeCrypto,
    'buffer': { Buffer: g.Buffer },
    'node:buffer': { Buffer: g.Buffer },
    'crypto-js': g.CryptoJS,
    'linkedom': { parseHTML: g.parseHTML }
  };

  var prevRequire = g.require;
  g.require = function(name) {
    if (_builtinModules[name]) return _builtinModules[name];
    if (g.__miruNpm && typeof g.__miruNpm.require === 'function') {
      try { return g.__miruNpm.require(name); } catch (_) {}
    }
    if (typeof prevRequire === 'function') {
      return prevRequire(name);
    }
    throw new Error('Cannot find module "' + name + '" in mobile JS runtime');
  };

  g.__miruInitSandbox = function(targetUrl, html, ua) {
    g.navigator = { userAgent: ua, language: 'zh-CN', languages: ['zh-CN', 'en-US'], webdriver: false };
    g.screen = { width: 1920, height: 1080, colorDepth: 24 };
    var a = /^((https?:)\/\/([^/?#]+))([^?#]*)(\?[^#]*)?(#.*)?/i.exec(targetUrl || 'https://localhost/');
    g.location = {
      href: targetUrl,
      origin: a ? a[1] : 'https://localhost',
      protocol: a ? a[2] : 'https:',
      host: a ? a[3] : 'localhost',
      hostname: a ? a[3].split(':')[0] : 'localhost',
      pathname: (a && a[4]) ? a[4] : '/',
      search: (a && a[5]) ? a[5] : '',
      hash: (a && a[6]) ? a[6] : '',
      toString: function() { return targetUrl; }
    };
    g.document = createDocumentFromHtml(html || '');
  };
})(globalThis);
''';
    const preGlobals =
        'globalThis.global = globalThis; globalThis.self = globalThis; '
        'globalThis.window = globalThis; '
        'globalThis.navigator = globalThis.navigator || { appName: "Netscape", userAgent: "Mozilla/5.0" };';
    final prelude = '$preGlobals\n$cryptoJs\n$jsEncrypt\n$md5Js\n$shimBody';
    _bundledPreludeCache = prelude;
    return prelude;
  }

  /// Lightweight ESM-to-CommonJS transpiler supporting the ES module export
  /// patterns used in Miru extensions and dynamic `execJs` / `evalNode` blocks:
  /// - `export default async function ...` / `export default function ...`
  /// - `export default <expr>`
  /// - `export async function name(...)` / `export function name(...)`
  /// - `export const|let|var name = ...`
  /// - `export { a, b as c }`
  static String transpileEsmToCjs(String source) {
    var code = source;

    // 1. `export default async function foo(...)` or `export default function(...)`
    code = code.replaceAllMapped(
      RegExp(
        r'(^|\n)\s*export\s+default\s+(async\s+)?function(?:\s+([A-Za-z_$][\w$]*))?\s*\(',
      ),
      (m) {
        final prefix = m.group(1) ?? '';
        final asyncKw = m.group(2) ?? '';
        final fnName = m.group(3);
        if (fnName != null && fnName.isNotEmpty) {
          return '${prefix}module.exports.default = ${asyncKw}function $fnName(';
        }
        return '${prefix}module.exports.default = ${asyncKw}function(';
      },
    );

    // 2. `export default ...`
    code = code.replaceAllMapped(
      RegExp(r'(^|\n)\s*export\s+default\s+'),
      (m) => '${m.group(1) ?? ''}module.exports.default = ',
    );

    // 3. `export async function foo(...)` / `export function foo(...)`
    final exportedNames = <String>[];
    code = code.replaceAllMapped(
      RegExp(
        r'(^|\n)\s*export\s+(async\s+)?function\s+([A-Za-z_$][\w$]*)\s*\(',
      ),
      (m) {
        final prefix = m.group(1) ?? '';
        final asyncKw = m.group(2) ?? '';
        final name = m.group(3)!;
        exportedNames.add(name);
        return '$prefix${asyncKw}function $name(';
      },
    );

    // 4. `export const|let|var foo = ...`
    code = code.replaceAllMapped(
      RegExp(
        r'(^|\n)\s*export\s+(const|let|var)\s+([A-Za-z_$][\w$]*)\b',
      ),
      (m) {
        final prefix = m.group(1) ?? '';
        final decl = m.group(2)!;
        final name = m.group(3)!;
        exportedNames.add(name);
        return '$prefix$decl $name';
      },
    );

    // 5. `export { a, b as c };`
    final namedClauseAssignments = <String>[];
    code = code.replaceAllMapped(
      RegExp(r'(^|\n)\s*export\s*\{([^}]*)\}\s*;?'),
      (m) {
        final body = m.group(2) ?? '';
        for (final item in body.split(',')) {
          final trimmed = item.trim();
          if (trimmed.isEmpty) continue;
          final asMatch =
              RegExp(r'^([A-Za-z_$][\w$]*)\s+as\s+([A-Za-z_$][\w$]*)$')
                  .firstMatch(trimmed);
          if (asMatch != null) {
            namedClauseAssignments.add(
              'module.exports.${asMatch.group(2)} = ${asMatch.group(1)};',
            );
          } else {
            namedClauseAssignments.add('module.exports.$trimmed = $trimmed;');
          }
        }
        return m.group(1) ?? '';
      },
    );

    final footer = StringBuffer();
    for (final name in exportedNames) {
      footer.writeln('module.exports.$name = $name;');
    }
    for (final line in namedClauseAssignments) {
      footer.writeln(line);
    }
    return footer.isEmpty ? code : '$code\n$footer';
  }

  static String _buildTrampolineScript(String transformedCode) {
    return '''
$transformedCode
;(function () {
  globalThis.__miru_resolve_fn__ = function (name) {
    var candidates = [];
    if (typeof module !== 'undefined' && module && module.exports) {
      var mod = module.exports;
      if (typeof mod === 'function') {
        candidates.push(mod);
      } else if (typeof mod === 'object' && mod !== null) {
        if (name && typeof mod[name] === 'function') {
          candidates.push(mod[name]);
        }
        if (typeof mod.default === 'function') {
          candidates.push(mod.default);
        }
      }
    }
    if (typeof exports !== 'undefined' && exports && name &&
        typeof exports[name] === 'function') {
      candidates.push(exports[name]);
    }
    if (name && typeof globalThis[name] === 'function') {
      candidates.push(globalThis[name]);
    }
    try {
      var local = eval(name);
      if (typeof local === 'function') {
        candidates.push(local);
      }
    } catch (_) {}
    for (var i = 0; i < candidates.length; i++) {
      if (typeof candidates[i] === 'function') {
        return candidates[i];
      }
    }
    return null;
  };
})();
''';
  }

  /// Mobile implementation of `tlsFetch` returning the exact schema produced by
  /// `node_bridge/src/tls_fetch.js`.
  Future<Map<String, dynamic>> tlsFetch(
    Map<String, dynamic> params, {
    Duration? timeout,
  }) async {
    final url = params['url']?.toString() ?? '';
    if (url.isEmpty) {
      throw NodeBridgeException(
        -32602,
        'tlsFetch: "url" must be a non-empty string',
        method: 'tlsFetch',
      );
    }
    if (!MiruRequest.isInitialized) {
      await MiruRequest.ensureInitialized();
    }

    final startedAt = DateTime.now().millisecondsSinceEpoch;
    final method = (params['method']?.toString() ?? 'GET').toUpperCase();
    final binary = params['binary'] == true;
    final followRedirects = params['followRedirects'] != false;
    final maxBytes = params['maxBodyBytes'] is num
        ? (params['maxBodyBytes'] as num).toInt()
        : _defaultMaxBodyBytes;
    final effectiveTimeout = params['timeoutMs'] is num
        ? Duration(milliseconds: (params['timeoutMs'] as num).toInt())
        : (timeout ?? const Duration(seconds: 20));

    final reqHeaders = <String, dynamic>{
      'User-Agent': _safeGetUa(),
      'Accept':
          'text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8',
      'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
    };
    if (params['headers'] is Map) {
      (params['headers'] as Map).forEach((k, v) {
        if (k != null && v != null) {
          reqHeaders[k.toString()] = v.toString();
        }
      });
    }
    final storedCookie = await MiruRequest.getCookie(url);
    if (storedCookie.isNotEmpty && !reqHeaders.containsKey('Cookie')) {
      reqHeaders['Cookie'] = storedCookie;
    }

    final res = await dio.request<List<int>>(
      url,
      data: params['body'],
      options: Options(
        method: method,
        headers: reqHeaders,
        responseType: ResponseType.bytes,
        followRedirects: followRedirects,
        validateStatus: (_) => true,
        sendTimeout: effectiveTimeout,
        receiveTimeout: effectiveTimeout,
      ),
    );

    final rawBytes = res.data ?? const <int>[];
    final truncated = rawBytes.length > maxBytes;
    final limited =
        truncated ? rawBytes.sublist(0, maxBytes) : rawBytes;
    final bodyText = binary
        ? base64Encode(limited)
        : utf8.decode(limited, allowMalformed: true);

    final flatHeaders = <String, String>{};
    final setCookies = <String>[];
    res.headers.map.forEach((k, values) {
      final lower = k.toLowerCase();
      if (lower == 'set-cookie') {
        setCookies.addAll(values);
      }
      flatHeaders[lower] = values.join(', ');
    });

    if (setCookies.isNotEmpty) {
      for (final sc in setCookies) {
        await MiruRequest.setCookie(sc, res.realUri.toString());
      }
    }

    return <String, dynamic>{
      'status': res.statusCode ?? 0,
      'statusText': res.statusMessage ?? '',
      'url': res.realUri.toString(),
      'headers': flatHeaders,
      'cookies': setCookies,
      'body': bodyText,
      'bodyEncoding': binary ? 'base64' : 'utf8',
      'truncated': truncated,
      'elapsedMs': DateTime.now().millisecondsSinceEpoch - startedAt,
    };
  }

  /// Mobile implementation of `browser.render` backed by
  /// [BrowserWebViewService.renderPage] (`HeadlessInAppWebView` on Android).
  Future<Map<String, dynamic>> browserRender(
    Map<String, dynamic> params, {
    Duration? timeout,
  }) async {
    final url = params['url']?.toString() ?? '';
    final timeoutMs = params['timeoutMs'] is num
        ? (params['timeoutMs'] as num).toInt()
        : (timeout?.inMilliseconds ?? 15000);
    Map<String, String>? headers;
    if (params['headers'] is Map) {
      headers = (params['headers'] as Map).map(
        (k, v) => MapEntry(k.toString(), v?.toString() ?? ''),
      );
    }

    final result = await BrowserWebViewService.instance.renderPage(
      url,
      timeout: Duration(milliseconds: timeoutMs > 0 ? timeoutMs : 15000),
      waitForSelector: params['waitForSelector']?.toString(),
      evaluateJs: params['evaluateJs']?.toString(),
      headers: headers,
      useNodeBridge: false,
    );
    return result.toJson();
  }
}

class _CachedMobileVmContext {
  _CachedMobileVmContext(this._runtime);

  final QuickJsRuntime2 _runtime;
  int _callSeq = 0;

  void dispose() {
    try {
      _runtime.dispose();
    } catch (_) {}
  }

  Future<dynamic> invoke(
    String fnName,
    List<dynamic> args,
    Duration timeout,
  ) async {
    final id = ++_callSeq;
    final resVar = '__miruVmRes_$id';
    final errVar = '__miruVmErr_$id';
    final doneVar = '__miruVmDone_$id';

    _runtime.evaluate('''
      globalThis.$resVar = null;
      globalThis.$errVar = null;
      globalThis.$doneVar = false;
      (async function() {
        try {
          var fn = globalThis.__miru_resolve_fn__(${jsonEncode(fnName)});
          if (typeof fn !== 'function') {
            throw new Error('vm.exec: function "' + ${jsonEncode(fnName)} + '" was not found');
          }
          var out = await fn.apply(globalThis, ${jsonEncode(args)});
          if (out === undefined) {
            globalThis.$resVar = 'null';
          } else if (typeof out === 'bigint') {
            globalThis.$resVar = JSON.stringify(out.toString());
          } else if (typeof out === 'function') {
            globalThis.$resVar = JSON.stringify({ type: 'Function', name: out.name || 'anonymous' });
          } else {
            globalThis.$resVar = JSON.stringify(out);
          }
        } catch (e) {
          globalThis.$errVar = (e && e.message) ? String(e.message) : String(e);
        } finally {
          globalThis.$doneVar = true;
        }
      })();
    ''');

    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      _runtime.executePendingJob();
      final isDone = _runtime.evaluate('globalThis.$doneVar').rawResult == true;
      if (isDone) {
        final err = _runtime.evaluate('globalThis.$errVar').rawResult;
        final rawJson = _runtime.evaluate('globalThis.$resVar').rawResult;
        _runtime.evaluate(
          'delete globalThis.$resVar; delete globalThis.$errVar; delete globalThis.$doneVar;',
        );
        if (err != null) {
          throw NodeBridgeException(
            -32000,
            err.toString(),
            method: 'vm.exec',
          );
        }
        if (rawJson == null || rawJson.toString() == 'undefined') {
          return null;
        }
        return jsonDecode(rawJson.toString());
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }

    _runtime.evaluate(
      'delete globalThis.$resVar; delete globalThis.$errVar; delete globalThis.$doneVar;',
    );
    throw NodeBridgeException(
      -32001,
      'vm.exec: function "$fnName" timed out after ${timeout.inMilliseconds}ms',
      method: 'vm.exec',
    );
  }
}
