import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_js/extensions/fetch.dart';
import 'package:get/get.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart';
import 'package:miru_app/data/services/browser_web_view_service.dart';
import 'package:miru_app/data/services/extension_jscore_plugin.dart';
import 'package:miru_app/data/services/js_env_service.dart';
import 'package:miru_app/utils/log.dart';
import 'package:miru_app/utils/miru_storage.dart';
import 'package:miru_app/utils/node_bridge.dart';
import 'package:miru_app/utils/request.dart';
import 'package:xpath_selector_html_parser/xpath_selector_html_parser.dart';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_js/flutter_js.dart';
import 'package:miru_app/models/index.dart';
import 'package:miru_app/data/services/database_service.dart';
import 'package:miru_app/utils/extension.dart';
import 'package:miru_app/utils/json_safe.dart';
import 'package:miru_app/views/pages/auth_webview_page.dart';
import 'package:miru_app/views/dialogs/captcha_challenge_dialog.dart';
import 'package:flutter_js/javascriptcore/jscore_runtime.dart';

class ExtensionService {
  late JavascriptRuntime runtime;
  late Extension extension;
  String _cuurentRequestUrl = '';
  String evalString = '';
  late JsBridge jsBridge;
  static Map<dynamic, dynamic> evalMap = {};
  String className = '';
  bool isinit = false;
  initRuntime(Extension ext) async {
    extension = ext;
    className = extension.package.replaceAll('.', '');
    // example: if the package name is com.example.extension the class name will be comexampleextension
    // but if  the package name is 9anime.to the class name will be animetoRenamed

    if (!className.isAlphabetOnly) {
      className = "${className.replaceAll(RegExp(r'[^a-zA-z]'), '')}Renamed";
    }
    // 读取文件
    final file =
        File('${ExtensionUtils.extensionsDir}/${extension.package}.js');
    final content = file.readAsStringSync();

    // 初始化runtime
    if (Platform.isAndroid) {
      runtime = QuickJsRuntime2(stackSize: 1024 * 1024);
    } else if (Platform.isWindows) {
      runtime = QuickJsRuntime2();
    } else if (Platform.isLinux) {
      runtime = JavascriptCoreRuntime();
    } else {
      runtime = JavascriptCoreRuntime();
    }
    runtime.enableFetch();
    runtime.enableHandlePromises();

    jsLog(dynamic args) {
      logger.info(args[0]);
      ExtensionUtils.addLog(
        extension,
        ExtensionLogLevel.info,
        args[0],
      );
    }

    jsRequest(dynamic args) async {
      _cuurentRequestUrl = args[0];
      final headers = args[1]['headers'] ?? {};
      final url = args[0];
      if (headers['User-Agent'] == null) {
        headers['User-Agent'] = MiruStorage.getUASetting();
      }
      if (headers['Cookie'] == null) {
        var cookie = await MiruRequest.getCookie(url);
        if (cookie.isEmpty) {
          cookie = await MiruRequest.getCookie(extension.webSite);
        }
        if (cookie.isNotEmpty) {
          headers['Cookie'] = cookie;
        }
      }

      final method = args[1]['method'] ?? 'get';
      final requestBody = args[1]['data'];

      final log = ExtensionNetworkLog(
        extension: extension,
        url: args[0],
        method: method,
        requestHeaders: headers,
      );
      final key = UniqueKey().toString();
      ExtensionUtils.addNetworkLog(
        key,
        log,
      );

      try {
        final res = await dio.request<String>(
          url,
          data: requestBody,
          queryParameters: args[1]['queryParameters'] ?? {},
          options: Options(
            headers: headers,
            method: method,
          ),
        );
        log.requestHeaders = res.requestOptions.headers;
        log.responseBody = res.data;
        log.responseHeaders = res.headers.map.map(
          (key, value) => MapEntry(
            key,
            value.join(';'),
          ),
        );
        log.statusCode = res.statusCode;

        ExtensionUtils.addNetworkLog(
          key,
          log,
        );
        return res.data;
      } on DioException catch (e) {
        log.url = e.requestOptions.uri.toString();
        log.requestHeaders = e.requestOptions.headers;
        log.responseBody = e.response?.data;
        log.responseHeaders = e.response?.headers.map.map(
          (key, value) => MapEntry(
            key,
            value.join(';'),
          ),
        );
        log.statusCode = e.response?.statusCode;
        ExtensionUtils.addNetworkLog(
          key,
          log,
        );
        rethrow;
      }
    }

    jsRegisterSetting(dynamic args) async {
      args[0]['package'] = extension.package;

      return DatabaseService.registerExtensionSetting(
        ExtensionSetting()
          ..package = extension.package
          ..title = args[0]['title']
          ..key = args[0]['key']
          ..value = args[0]['value']
          ..type = ExtensionSetting.stringToType(args[0]['type'])
          ..description = args[0]['description']
          ..defaultValue = args[0]['defaultValue']
          ..options = jsonEncode(args[0]['options']),
      );
    }

    jsGetMessage(dynamic args) async {
      final setting =
          await DatabaseService.getExtensionSetting(extension.package, args[0]);
      return setting!.value ?? setting.defaultValue;
    }

    jsCleanSettings(dynamic args) async {
      // debugPrint('cleanSettings: ${args[0]}');
      return DatabaseService.cleanExtensionSettings(
          extension.package, List<String>.from(args[0]));
    }

    jsQuerySelector(dynamic args) {
      final content = args[0];
      final selector = args[1];
      final fun = args[2];

      final doc = parse(content).querySelector(selector);
      String result = '';
      switch (fun) {
        case 'text':
          result = doc?.text ?? '';
        case 'outerHTML':
          result = doc?.outerHtml ?? '';
        case 'innerHTML':
          result = doc?.innerHtml ?? '';
        default:
          result = doc?.outerHtml ?? '';
      }
      return result;
    }

    jsQueryXPath(args) {
      final content = args[0];
      final selector = args[1];
      final fun = args[2];

      final xpath = HtmlXPath.html(content);
      final result = xpath.queryXPath(selector);
      String returnVal = '';
      switch (fun) {
        case 'attr':
          returnVal = result.attr ?? '';
        case 'attrs':
          returnVal = jsonEncode(result.attrs);
        case 'text':
          returnVal = result.node?.text ?? '';
        case 'allHTML':
          returnVal = result.nodes
              .map((e) => (e.node as Element).outerHtml)
              .toList()
              .toString();
        case 'outerHTML':
          returnVal = (result.node?.node as Element).outerHtml;
        default:
          returnVal = result.node?.text ?? "";
      }
      return returnVal;
    }

    jsRemoveSelector(dynamic args) {
      final content = args[0];
      final selector = args[1];
      final doc = parse(content);
      doc.querySelectorAll(selector).forEach((element) {
        element.remove();
      });
      return doc.outerHtml;
    }

    jsGetAttributeText(args) {
      final content = args[0];
      final selector = args[1];
      final attr = args[2];
      final doc = parse(content).querySelector(selector);
      return doc?.attributes[attr];
    }

    jsQuerySelectorAll(dynamic args) async {
      final content = args["content"];
      final selector = args["selector"];
      final doc = parse(content).querySelectorAll(selector);
      final elements = jsonEncode(doc.map((e) {
        return e.outerHtml;
      }).toList());
      return elements;
    }

    Future<String> jsOpenLogin(dynamic args) async {
      final pathOrUrl = args[0]?.toString() ?? '';
      final targetUrl = ExtensionUtils.resolveUrl(extension.webSite, pathOrUrl);

      final cookie = await Get.to<String>(
        () => AuthWebViewPage(
          initialUrl: targetUrl,
          title: 'Login - ${extension.name}',
          package: extension.package,
          baseSite: extension.webSite,
        ),
      );
      final result = cookie ?? '';
      if (result.isNotEmpty) {
        await setCookie(result);
      }
      return result;
    }

    Future<String> jsOpenBrowser(dynamic args) async {
      dynamic parsed = args;
      if (args is String) {
        try {
          parsed = jsonDecode(args);
        } catch (_) {}
      }
      String targetUrl = '';
      bool isExternal = false;
      if (parsed is List && parsed.isNotEmpty) {
        targetUrl = parsed[0]?.toString() ?? '';
        if (parsed.length > 1 && parsed[1] is Map) {
          isExternal = (parsed[1] as Map)['external'] == true;
        }
      } else if (parsed is String) {
        targetUrl = parsed;
      }
      targetUrl = ExtensionUtils.resolveUrl(extension.webSite, targetUrl);

      final opened = await BrowserWebViewService.instance.openBrowser(
        Get.context,
        url: targetUrl,
        title: extension.name,
        package: extension.package,
        baseSite: extension.webSite,
        external: isExternal,
      );
      return opened ? 'opened' : '';
    }

    jsBrowserRender(dynamic args) async {
      final argList = args is List ? args : <dynamic>[];
      final rawUrl = argList.isNotEmpty ? argList[0]?.toString() ?? '' : '';
      final url = ExtensionUtils.resolveUrl(extension.webSite, rawUrl);
      final rawOptions =
          argList.length > 1 ? argList[1] : const <String, dynamic>{};
      final options = rawOptions is Map
          ? rawOptions.map(
              (key, value) => MapEntry(key.toString(), value),
            )
          : <String, dynamic>{};

      String? stringOption(String key) {
        final value = options[key];
        return value?.toString();
      }

      Duration timeout = const Duration(seconds: 15);
      final timeoutMs = options['timeoutMs'];
      if (timeoutMs is num) {
        timeout = Duration(milliseconds: timeoutMs.toInt());
      }

      Map<String, String>? headers;
      final rawHeaders = options['headers'];
      if (rawHeaders is Map) {
        headers = rawHeaders.map(
          (key, value) => MapEntry(key.toString(), value?.toString() ?? ''),
        );
      }

      final result = await BrowserWebViewService.instance.renderPage(
        url,
        timeout: timeout,
        waitForSelector: stringOption('waitForSelector'),
        evaluateJs: stringOption('evaluateJs'),
        headers: headers,
      );
      return jsonEncode(result.toJson());
    }

    jsSolveCaptcha(dynamic args) async {
      final argList = args is List ? args : <dynamic>[];
      final rawUrl = argList.isNotEmpty ? argList[0]?.toString() ?? '' : '';
      final url = ExtensionUtils.resolveUrl(extension.webSite, rawUrl);
      final rawOptions =
          argList.length > 1 ? argList[1] : const <String, dynamic>{};
      final options = rawOptions is Map
          ? rawOptions.map(
              (key, value) => MapEntry(key.toString(), value),
            )
          : <String, dynamic>{};

      final context = Get.context;
      if (context == null && !Platform.isWindows) {
        MiruLog.e('solveCaptcha requires an active Flutter context');
        return jsonEncode(<String, dynamic>{
          'success': false,
          'cookies': '',
          'finalUrl': '',
          'error': 'No active Flutter context',
        });
      }

      final title = options['title']?.toString() ?? 'Captcha Verification';
      final finishUrlKeyword = options['finishUrlKeyword']?.toString();
      final baseSite = options['baseSite']?.toString() ?? extension.webSite;

      final CaptchaChallengeResult? res =
          await BrowserWebViewService.instance.solveCaptcha(
        context,
        url: url,
        title: title,
        finishUrlKeyword: finishUrlKeyword,
        baseSite: baseSite,
      );

      if (res == null) {
        return jsonEncode(<String, dynamic>{
          'success': false,
          'cookies': '',
          'finalUrl': '',
        });
      }
      return jsonEncode(<String, dynamic>{
        'success': res.success,
        'cookies': res.cookies,
        'finalUrl': res.finalUrl,
      });
    }

    /// Forwards `Extension.nodeCall(action, payload)` (and its `execJs` /
    /// `evalNode` helpers) to the authenticated Node sidecar. The resolved
    /// JSON-RPC result is converted back into a JS promise by flutter_js.
    Future<dynamic> jsNodeCall(dynamic args) async {
      final list = args is List ? args : const <dynamic>[];
      final action = list.isNotEmpty ? list[0]?.toString() ?? '' : '';
      final payload = list.length > 1 && list[1] is Map
          ? Map<String, dynamic>.from(list[1] as Map)
          : <String, dynamic>{};
      return await NodeBridge.instance.call(action, payload);
    }

    runtime.onMessage('getSetting', (dynamic args) => jsGetMessage(args));
    // 日志
    runtime.onMessage('log', (args) => jsLog(args));
    // 请求
    runtime.onMessage('request', (args) => jsRequest(args));
    runtime.onMessage('openLogin', (args) => jsOpenLogin(args));
    runtime.onMessage('openBrowser', (args) => jsOpenBrowser(args));
    runtime.onMessage('browserRender', (args) => jsBrowserRender(args));
    runtime.onMessage('solveCaptcha', (args) => jsSolveCaptcha(args));
    // Node.js sidecar RPC bridge (vm.exec / vm.eval / tlsFetch / ...)
    runtime.onMessage('nodeCall', (args) => jsNodeCall(args));
    // 设置
    runtime.onMessage('registerSetting', (args) => jsRegisterSetting(args));
    // 清理扩展设置
    runtime.onMessage('cleanSettings', (dynamic args) => jsCleanSettings(args));
    // xpath 选择器
    runtime.onMessage('queryXPath', (arg) => jsQueryXPath(arg));
    runtime.onMessage('removeSelector', (args) => jsRemoveSelector(args));
    // 获取标签属性
    runtime.onMessage('getAttributeText', (args) => jsGetAttributeText(args));
    runtime.onMessage(
        'querySelectorAll', (dynamic args) => jsQuerySelectorAll(args));
    // css 选择器
    runtime.onMessage('querySelector', (arg) => jsQuerySelector(arg));
    if (Platform.isLinux) {
      handleDartBridge(String channelName, Function fn) {
        jsBridge.setHandler(channelName, (message) async {
          final args = jsonDecode(message);
          final result = await fn(args);
          await jsBridge.sendMessage(channelName, result);
        });
      }

      jsBridge = JsBridge(jsRuntime: runtime);
      handleDartBridge('cleanSettings$className', jsCleanSettings);
      handleDartBridge('request$className', jsRequest);
      handleDartBridge('log$className', jsLog);
      handleDartBridge('queryXPath$className', jsQueryXPath);
      handleDartBridge('removeSelector$className', jsRemoveSelector);
      handleDartBridge("getAttributeText$className", jsGetAttributeText);
      handleDartBridge('querySelectorAll$className', jsQuerySelectorAll);
      handleDartBridge('querySelector$className', jsQuerySelector);
      handleDartBridge('registerSetting$className', jsRegisterSetting);
      handleDartBridge('getSetting$className', jsGetMessage);
      handleDartBridge('openLogin', jsOpenLogin);
      handleDartBridge('openBrowser$className', jsOpenBrowser);
      handleDartBridge('browserRender$className', jsBrowserRender);
      handleDartBridge('solveCaptcha$className', jsSolveCaptcha);
      handleDartBridge('nodeCall$className', jsNodeCall);
    }
    // 初始化运行扩展
    await _initRunExtension(content);
    return this;
  }

  _initRunExtension(String extScript) async {
    final cryptoJs = await rootBundle.loadString('assets/js/CryptoJS.min.js');
    final jsencrypt = await rootBundle.loadString('assets/js/jsencrypt.min.js');
    final md5 = await rootBundle.loadString('assets/js/md5.min.js');
    runtime.evaluate(Platform.isLinux
        ? '''
$cryptoJs
$jsencrypt
$md5
class Element {
  constructor(content, selector) {
    this.content = content;
    this.selector = selector || "";
  }
  async querySelector(selector) {
    return new Element(await this.execute(), selector);
  }

  async execute(fun) {
    return await handlePromise("querySelector$className",JSON.stringify([this.content, this.selector, fun]));
  }

  async removeSelector(selector) {
    this.content = await handlePromise("removeSelector$className",JSON.stringify([await this.outerHTML, selector]));
    return this;
  }

  async getAttributeText(attr) {
    return await handlePromise("getAttributeText$className",JSON.stringify([await this.outerHTML, this.selector, attr]));
  }

  get text() {
    return this.execute("text");
  }

  get outerHTML() {
    return this.execute("outerHTML");
  }

  get innerHTML() {
    return this.execute("innerHTML");
  }
}
class XPathNode {
  constructor(content, selector) {
    this.content = content;
    this.selector = selector;
  }

  async excute(fun) {
    return await handlePromise("queryXPath$className",JSON.stringify([this.content, this.selector, fun]));
  }

  get attr() {
    return this.excute("attr");
  }

  get attrs() {
    return this.excute("attrs");
  }

  get text() {
    return this.excute("text");
  }
  
  get allHTML() {
    return this.excute("allHTML");
  }

  get outerHTML() {
    return this.excute("outerHTML");
  }
}

// 重写 console.log
console.log = function (message) {
  if (typeof message === "object") {
    message = JSON.stringify(message);
  }
  DartBridge.sendMessage("log$className", JSON.stringify([message.toString()]));
};
async function callNode(action, payload) {
  const raw = await handlePromise(
    "nodeCall$className",
    JSON.stringify([action, payload || null])
  );
  try {
    return JSON.parse(raw);
  } catch (e) {
    return raw;
  }
}
function miruResolveUrl(base, url) {
  const target = url == null ? "" : String(url);
  if (!target) {
    return base == null ? "" : String(base);
  }
  if (/^https?:\\/\\//i.test(target)) {
    return target;
  }
  const root = (base == null ? "" : String(base)).replace(/\\/+\$/, "");
  return target.charAt(0) === "/" ? root + target : root + "/" + target;
}
class Extension {
  package = "${extension.package}";
  name = "${extension.name}";
  // 在 load 中注册的 keys
  settingKeys = [];
  
  querySelector(content, selector) {
    return new Element(content, selector);
  }
   async request(url, options) {
    options = options || {};
    options.headers = options.headers || {};
    const miruUrl = options.headers["Miru-Url"] || "${extension.webSite}";
    const targetUrl = miruResolveUrl(miruUrl, url);
    options.method = options.method || "get";
    const message = await handlePromise("request$className",JSON.stringify([targetUrl, options,"${extension.package}"]));
    try {
      return JSON.parse(message);
    }catch(e){
      return message;
    }
  }
  queryXPath(content, selector) {
    return new XPathNode(content, selector);
  }
  async querySelectorAll(content, selector) {
    const arg = await handlePromise("querySelectorAll$className",JSON.stringify({content:content, selector:selector}));
    const message = JSON.parse(arg);
    const elements = [];
    for(const e of message){
      elements.push(new Element(e, selector));
    }
    return elements;
  }
  async getAttributeText(content, selector, attr) {
    const waitForChange  = new Promise(resolve=>{DartBridge.setHandler("getAttributeText$className", async (arg) => {
      resolve(arg);
    })});
    DartBridge.sendMessage("getAttributeText$className",  JSON.stringify([content, selector, attr]));
    const elements = await waitForChange;
    return elements;
  }
  latest(page) {
    throw new Error("not implement latest");
  }
  search(kw, page, filter) {
    throw new Error("not implement search");
  }
  createFilter(filter){
    throw new Error("not implement createFilter");
  }
  detail(url) {
    throw new Error("not implement detail");
  }
  watch(url) {
    throw new Error("not implement watch");
  }
  checkUpdate(url) {
    throw new Error("not implement checkUpdate");
  }
  async getSetting(key) {
    return await handlePromise("getSetting$className",JSON.stringify([key]));
  }
  async registerSetting(settings) {
    console.log(JSON.stringify([settings]));
    this.settingKeys.push(settings.key);
    return await handlePromise("registerSetting$className",JSON.stringify([settings]));
  }
  async openLogin(url) {
    return await handlePromise("openLogin", JSON.stringify([url || ""]));
  }
  async openBrowser(url, options) {
    options = options || {};
    return await handlePromise("openBrowser$className", JSON.stringify([url || "", options]));
  }
  async browserRender(url, options) {
    options = options || {};
    options.headers = options.headers || {};
    const miruUrl = options.headers["Miru-Url"] || "${extension.webSite}";
    const targetUrl = miruResolveUrl(miruUrl, url);
    const message = await handlePromise("browserRender$className", JSON.stringify([targetUrl, options]));
    try {
      return JSON.parse(message);
    } catch (e) {
      return message;
    }
  }
  async solveCaptcha(url, options) {
    options = options || {};
    options.headers = options.headers || {};
    const miruUrl = options.headers["Miru-Url"] || "${extension.webSite}";
    const targetUrl = miruResolveUrl(miruUrl, url);
    const message = await handlePromise("solveCaptcha$className", JSON.stringify([targetUrl, options]));
    try {
      return JSON.parse(message);
    } catch (e) {
      return message;
    }
  }
  async nodeCall(action, payload) {
    return await callNode(action, payload);
  }
  async execJs(code, fnName, args, options) {
    return await callNode("vm.exec", {
      code: code,
      fnName: fnName,
      args: args || [],
      options: options || {}
    });
  }
  async evalNode(code, params, options) {
    return await callNode("vm.eval", {
      code: code,
      params: params || {},
      options: options || {}
    });
  }
  async load() {}
}
async function handlePromise(channelName,message){
  const waitForChange  = new Promise(resolve=>{DartBridge.setHandler(channelName, async (arg) => {
    resolve(arg);
  })});
  DartBridge.sendMessage(channelName,  message);
  return await waitForChange
}
async function stringify(callback) {
  const data = await callback();
  return typeof data === "object" ? JSON.stringify(data,0,2) : data;
}



            '''
        : '''
          // 重写 console.log
          var window = (global = globalThis);
          $cryptoJs
          $jsencrypt
          $md5
          class Element {
            constructor(content, selector) {
              this.content = content;
              this.selector = selector || "";
            }

            async querySelector(selector) {
              return new Element(await this.excute(), selector);
            }

            async excute(fun) {
              return await sendMessage(
                "querySelector",
                JSON.stringify([this.content, this.selector, fun])
              );
            }

            async removeSelector(selector) {
              this.content = await sendMessage(
                "removeSelector",
                JSON.stringify([await this.outerHTML, selector])
              );
              return this;
            }

            async getAttributeText(attr) {
              return await sendMessage(
                "getAttributeText",
                JSON.stringify([await this.outerHTML, this.selector, attr])
              );
            }

            get text() {
              return this.excute("text");
            }

            get outerHTML() {
              return this.excute("outerHTML");
            }

            get innerHTML() {
              return this.excute("innerHTML");
            }
          }
          class XPathNode {
            constructor(content, selector) {
              this.content = content;
              this.selector = selector;
            }

            async excute(fun) {
              return await sendMessage(
                "queryXPath",
                JSON.stringify([this.content, this.selector, fun])
              );
            }

            get attr() {
              return this.excute("attr");
            }

            get attrs() {
              return this.excute("attrs");
            }

            get text() {
              return this.excute("text");
            }
            
            get allHTML() {
              return this.excute("allHTML");
            }

            get outerHTML() {
              return this.excute("outerHTML");
            }
          }

          
          console.log = function (message) {
            if (typeof message === "object") {
              message = JSON.stringify(message);
            }
            sendMessage("log", JSON.stringify([message.toString()]));
          };
          async function callNode(action, payload) {
            const res = await sendMessage(
              "nodeCall",
              JSON.stringify([action, payload || null])
            );
            try {
              return JSON.parse(res);
            } catch (e) {
              return res;
            }
          }
          function miruResolveUrl(base, url) {
            const target = url == null ? "" : String(url);
            if (!target) {
              return base == null ? "" : String(base);
            }
            if (/^https?:\\/\\//i.test(target)) {
              return target;
            }
            const root = (base == null ? "" : String(base)).replace(/\\/+\$/, "");
            return target.charAt(0) === "/" ? root + target : root + "/" + target;
          }
          class Extension {
            package = "${extension.package}";
            name = "${extension.name}";
            // 在 load 中注册的 keys
            settingKeys = [];
            async request(url, options) {
              options = options || {};
              options.headers = options.headers || {};
              const miruUrl = options.headers["Miru-Url"] || "${extension.webSite}";
              const targetUrl = miruResolveUrl(miruUrl, url);
              options.method = options.method || "get";
              const res = await sendMessage(
                "request",
                JSON.stringify([targetUrl, options])
              );
              try {
                return JSON.parse(res);
              } catch (e) {
                return res;
              }
            }
            querySelector(content, selector) {
              return new Element(content, selector);
            }
            queryXPath(content, selector) {
              return new XPathNode(content, selector);
            }
            async querySelectorAll(content, selector) {
              let elements = [];
              JSON.parse(
                await sendMessage("querySelectorAll", JSON.stringify({content:content,selector:selector}))
              ).forEach((e) => {
                elements.push(new Element(e, selector));
              });
              return elements;
            }
            async getAttributeText(content, selector, attr) {
              return await sendMessage(
                "getAttributeText",
                JSON.stringify([content, selector, attr])
              );
            }
            popular(page) {
              throw new Error("not implement popular");
            }
            latest(page) {
              throw new Error("not implement latest");
            }
            search(kw, page, filter) {
              throw new Error("not implement search");
            }
            createFilter(filter){
              throw new Error("not implement createFilter");
            }
            detail(url) {
              throw new Error("not implement detail");
            }
            watch(url) {
              throw new Error("not implement watch");
            }
            checkUpdate(url) {
              throw new Error("not implement checkUpdate");
            }
            async getSetting(key) {
              return sendMessage("getSetting", JSON.stringify([key]));
            }
            async registerSetting(settings) {
              console.log(JSON.stringify([settings]));
              this.settingKeys.push(settings.key);
              return sendMessage("registerSetting", JSON.stringify([settings]));
            }
            async openLogin(url) {
              return await sendMessage("openLogin", JSON.stringify([url || ""]));
            }
            async openBrowser(url, options) {
              options = options || {};
              return await sendMessage("openBrowser", JSON.stringify([url || "", options]));
            }
            async browserRender(url, options) {
              options = options || {};
              options.headers = options.headers || {};
              const miruUrl = options.headers["Miru-Url"] || "${extension.webSite}";
              const targetUrl = miruResolveUrl(miruUrl, url);
              const res = await sendMessage(
                "browserRender",
                JSON.stringify([targetUrl, options])
              );
              try {
                return JSON.parse(res);
              } catch (e) {
                return res;
              }
            }
            async solveCaptcha(url, options) {
              options = options || {};
              options.headers = options.headers || {};
              const miruUrl = options.headers["Miru-Url"] || "${extension.webSite}";
              const targetUrl = miruResolveUrl(miruUrl, url);
              const res = await sendMessage(
                "solveCaptcha",
                JSON.stringify([targetUrl, options])
              );
              try {
                return JSON.parse(res);
              } catch (e) {
                return res;
              }
            }
            async nodeCall(action, payload) {
              return await callNode(action, payload);
            }
            async execJs(code, fnName, args, options) {
              return await callNode("vm.exec", {
                code: code,
                fnName: fnName,
                args: args || [],
                options: options || {}
              });
            }
            async evalNode(code, params, options) {
              return await callNode("vm.eval", {
                code: code,
                params: params || {},
                options: options || {}
              });
            }
            async load() {}
          }

          async function stringify(callback) {
            const data = await callback();
            return typeof data === "object" ? JSON.stringify(data,0,2) : data;
          }
    ''');

    try {
      final envFiles = await JsEnvService.instance.getOrderedEnvFiles();
      for (final file in envFiles) {
        try {
          final envContent = await file.readAsString();
          if (envContent.isNotEmpty) {
            runtime.evaluate(envContent);
          }
        } catch (e) {
          MiruLog.e('Failed to evaluate JS env package ${file.path}: $e');
        }
      }
    } catch (e) {
      MiruLog.e('Failed to initialize JS env packages: $e');
    }

    final ext = extScript.replaceAll(RegExp(r'export default class.*'),
        'class $className extends Extension {');

    runtime.evaluate('''
      $ext
      if(typeof ${className}Instance !== 'undefined'){
        delete ${className}Instance;
      }
      var ${className}Instance = new $className();
      ${className}Instance.load().then(()=>{
        if(${Platform.isLinux}){
           DartBridge.sendMessage("cleanSettings$className",JSON.stringify([${className}Instance.settingKeys]));
        } else {
          sendMessage("cleanSettings", JSON.stringify([${className}Instance.settingKeys]));
        }
      });
    ''');
    isinit = true;
  }

  // 清理 cookie
  cleanCookie() async {
    await MiruRequest.cleanCookie(extension.webSite);
  }

  /// 添加 cookie
  /// key=value; key=value
  setCookie(String cookies) async {
    await MiruRequest.setCookie(cookies, extension.webSite);
  }

  // 列出所有的 cookie
  Future<String> listCookie() async {
    return await MiruRequest.getCookie(extension.webSite);
  }

  Future<T> runExtension<T>(Future<T> Function() fun) async {
    try {
      return await fun();
    } catch (e) {
      ExtensionUtils.addLog(
        extension,
        ExtensionLogLevel.error,
        e.toString(),
      );
      rethrow;
    }
  }

  Future<Map<String, String>> get _defaultHeaders async {
    final cookie = await MiruRequest.getCookie(extension.webSite);
    final headers = <String, String>{
      "Referer": _cuurentRequestUrl,
      "User-Agent": MiruStorage.getUASetting(),
    };
    if (cookie.isNotEmpty) {
      headers["Cookie"] = cookie;
    }
    return headers;
  }

  List<ExtensionListItem> _parseExtensionListItems(dynamic decoded) {
    final items = <ExtensionListItem>[];
    for (final raw in safeJsonList(decoded)) {
      if (raw is! Map) {
        continue;
      }
      final item = safeJsonObject(raw);
      final title = safeJsonString(item['title']);
      final url = safeJsonString(item['url']);
      if (title.isEmpty && url.isEmpty) {
        continue;
      }
      item['title'] = title;
      item['url'] = url;
      item['cover'] = item['cover']?.toString();
      item['update'] = item['update']?.toString();
      if (item.containsKey('headers')) {
        item['headers'] = safeJsonStringMap(item['headers']);
      }
      items.add(ExtensionListItem.fromJson(item));
    }
    return items;
  }

  List<Map<String, dynamic>> _parseSubtitles(dynamic raw) {
    final subtitles = <Map<String, dynamic>>[];
    for (final rawSubtitle in safeJsonList(raw)) {
      if (rawSubtitle is! Map) {
        continue;
      }
      final subtitle = safeJsonObject(rawSubtitle);
      subtitle['title'] = safeJsonString(subtitle['title']);
      subtitle['url'] = safeJsonString(subtitle['url']);
      subtitle['language'] = subtitle['language']?.toString();
      subtitles.add(subtitle);
    }
    return subtitles;
  }

  List<Map<String, dynamic>> _parseRawNodes(dynamic raw) {
    final nodes = <Map<String, dynamic>>[];
    for (final rawNode in safeJsonList(raw)) {
      if (rawNode is! Map) {
        continue;
      }
      final node = safeJsonObject(rawNode);
      node['type'] = safeJsonString(node['type']);
      node['content'] = safeJsonString(node['content']);
      if (node.containsKey('headers')) {
        node['headers'] = safeJsonStringMap(node['headers']);
      }
      nodes.add(node);
    }
    return nodes;
  }

  Future<List<ExtensionListItem>> latest(int page) async {
    return runExtension(() async {
      final jsResult = await runtime.handlePromise(
        await runtime.evaluateAsync(Platform.isLinux
            ? '${className}Instance.latest($page)'
            : 'stringify(()=>${className}Instance.latest($page))'),
      );

      dynamic decoded;
      try {
        decoded = jsonDecode(jsResult.stringResult);
      } catch (e) {
        MiruLog.w('Failed to parse latest JSON: ${jsResult.stringResult} - $e');
        return <ExtensionListItem>[];
      }
      final result = _parseExtensionListItems(decoded);
      for (var element in result) {
        element.headers ??= await _defaultHeaders;
      }
      return result;
    });
  }

  Future<List<ExtensionListItem>> search(
    String kw,
    int page, {
    Map<String, List<String>>? filter,
  }) async {
    return runExtension(() async {
      final jsResult = await runtime.handlePromise(
        await runtime.evaluateAsync(Platform.isLinux
            ? '${className}Instance.search(${jsonEncode(kw)},$page,${filter == null ? null : jsonEncode(filter)})'
            : 'stringify(()=>${className}Instance.search(${jsonEncode(kw)},$page,${filter == null ? null : jsonEncode(filter)}))'),
      );
      dynamic decoded;
      try {
        decoded = jsonDecode(jsResult.stringResult);
      } catch (e) {
        MiruLog.w('Failed to parse search JSON: ${jsResult.stringResult} - $e');
        return <ExtensionListItem>[];
      }
      final result = _parseExtensionListItems(decoded);
      for (var element in result) {
        element.headers ??= await _defaultHeaders;
      }
      return result;
    });
  }

  Future<Map<String, ExtensionFilter>> createFilter({
    Map<String, List<String>>? filter,
  }) async {
    late String eval;
    if (filter == null) {
      eval = Platform.isLinux
          ? '${className}Instance.createFilter()'
          : 'stringify(()=>${className}Instance.createFilter())';
    } else {
      eval = Platform.isLinux
          ? '${className}Instance.createFilter(JSON.parse(\'${jsonEncode(filter)}\'))'
          : 'stringify(()=>${className}Instance.createFilter(JSON.parse(\'${jsonEncode(filter)}\')))';
    }
    return runExtension(() async {
      final jsResult = await runtime.handlePromise(
        await runtime.evaluateAsync(eval),
      );
      dynamic decoded;
      try {
        decoded = jsonDecode(jsResult.stringResult);
      } catch (e) {
        MiruLog.w(
          'Failed to parse createFilter JSON: ${jsResult.stringResult} - $e',
        );
        return <String, ExtensionFilter>{};
      }
      final result = <String, ExtensionFilter>{};
      if (decoded is! Map) {
        return result;
      }
      decoded.forEach((key, value) {
        if (value is! Map) {
          return;
        }
        final item = safeJsonObject(value);
        item['title'] = safeJsonString(item['title']);
        item['min'] = safeJsonInt(item['min'], fallback: 0);
        item['max'] = safeJsonInt(item['max'], fallback: 1);
        item['default'] = safeJsonString(item['default']);
        final rawOptions = item['options'];
        item['options'] = rawOptions is Map
            ? rawOptions.map<String, String>(
                (optionKey, optionValue) => MapEntry(
                  optionKey.toString(),
                  optionValue?.toString() ?? '',
                ),
              )
            : <String, String>{};
        result[key.toString()] = ExtensionFilter.fromJson(item);
      });
      return result;
    });
  }

  Future<ExtensionDetail> detail(String url) async {
    return runExtension(() async {
      final jsResult = await runtime.handlePromise(
        await runtime.evaluateAsync(Platform.isLinux
            ? '${className}Instance.detail(${jsonEncode(url)})'
            : 'stringify(()=>${className}Instance.detail(${jsonEncode(url)}))'),
      );
      dynamic data;
      try {
        data = jsonDecode(jsResult.stringResult);
      } catch (e) {
        MiruLog.w('Failed to parse detail JSON: ${jsResult.stringResult} - $e');
        data = <String, dynamic>{};
      }
      final map = safeJsonObject(data);
      final title = safeJsonString(map['title']);
      map['title'] = title.isEmpty ? extension.name : title;
      map['cover'] = map['cover']?.toString();
      map['desc'] = map['desc']?.toString();
      map['episodes'] = safeJsonEpisodeGroups(map['episodes']);
      if (map.containsKey('headers')) {
        map['headers'] = safeJsonStringMap(map['headers']);
      }
      final result = ExtensionDetail.fromJson(map);
      result.headers ??= await _defaultHeaders;
      return result;
    });
  }

  Future<Object?> watch(String url) async {
    return runExtension(() async {
      final jsResult = await runtime.handlePromise(
        await runtime.evaluateAsync(Platform.isLinux
            ? '${className}Instance.watch(${jsonEncode(url)})'
            : 'stringify(()=>${className}Instance.watch(${jsonEncode(url)}))'),
      );
      dynamic data;
      try {
        data = jsonDecode(jsResult.stringResult);
      } catch (e) {
        MiruLog.w('Failed to parse watch JSON: ${jsResult.stringResult} - $e');
        data = <String, dynamic>{};
      }
      final map = safeJsonObject(data);
      if (map.containsKey('headers')) {
        map['headers'] = safeJsonStringMap(map['headers']);
      }

      switch (extension.type) {
        case ExtensionType.bangumi:
          final watchType = safeJsonString(map['type']);
          map['type'] =
              watchType == 'hls' || watchType == 'mp4' || watchType == 'torrent'
                  ? watchType
                  : 'hls';
          final watchUrl = safeJsonString(map['url']);
          map['url'] = watchUrl.isEmpty ? url : watchUrl;
          map['audioTrack'] = map['audioTrack']?.toString();
          map['subtitles'] = _parseSubtitles(map['subtitles']);
          final result = ExtensionBangumiWatch.fromJson(map);
          result.headers ??= await _defaultHeaders;
          return result;
        case ExtensionType.manga:
          map['urls'] = safeJsonList(map['urls'])
              .map((e) => e?.toString() ?? '')
              .where((e) => e.isNotEmpty)
              .toList();
          final result = ExtensionMangaWatch.fromJson(map);
          result.headers ??= await _defaultHeaders;
          return result;
        default:
          final title = safeJsonString(map['title']);
          map['title'] = title.isEmpty ? extension.name : title;
          map['subtitle'] = map['subtitle']?.toString();
          var content = map['content'];
          if (content == null) {
            map['content'] = <String>[];
          } else if (content is! List) {
            map['content'] = [content.toString()];
          } else {
            map['content'] = content.map((e) => e?.toString() ?? '').toList();
          }
          map['rawNodes'] = _parseRawNodes(map['rawNodes']);
          final result = ExtensionFikushonWatch.fromJson(map);
          result.headers ??= await _defaultHeaders;
          return result;
      }
    });
  }

  Future<String> checkUpdate(url) async {
    return runExtension(() async {
      final jsResult = await runtime.handlePromise(
        await runtime.evaluateAsync(
            'stringify(()=>${className}Instance.checkUpdate(${jsonEncode(url)}))'),
      );
      return jsResult.stringResult;
    });
  }
}
