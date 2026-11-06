import 'package:flutter_test/flutter_test.dart';
import 'package:miru_app/models/extension.dart';
import 'package:miru_app/utils/extension.dart';

void main() {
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
}
