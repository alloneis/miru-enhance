import 'package:flutter_test/flutter_test.dart';
import 'package:miru_app/data/services/browser_web_view_service.dart';
import 'package:miru_app/models/extension.dart';
import 'package:miru_app/utils/extension.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
  });

  test('Demo extension script metadata parsing test', () {
    const demoScript = '''
// ==MiruExtension==
// @name         Google Search Demo
// @version      v0.0.1
// @author       Dev
// @lang         all
// @license      MIT
// @package      demo.google.search
// @type         fikushon
// @webSite      https://www.google.com
// @description  Demo showing npm packages and browserRender on Google
// ==/MiruExtension==

export default class extends Extension {
  async search(kw, page, filter) {
    return [];
  }
}
''';

    final ext = ExtensionUtils.parseExtension(demoScript);
    expect(ext.name, 'Google Search Demo');
    expect(ext.package, 'demo.google.search');
    expect(ext.type, ExtensionType.fikushon);
    expect(ext.webSite, 'https://www.google.com');
  });

  test('BrowserWebViewService renderPage does not throw InAppWebViewPlatform assertion', () async {
    // Empty url test
    final emptyResult = await BrowserWebViewService.instance.renderPage('');
    expect(emptyResult.success, false);
    expect(emptyResult.error, 'Browser render URL is empty');
  });
}

