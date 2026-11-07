// ==MiruExtension==
// @name         Node Sidecar & Dynamic VM Demo (Node 动态虚拟机演示)
// @version      v0.1.0
// @author       MiruDev
// @lang         all
// @license      MIT
// @icon         https://nodejs.org/static/images/favicons/favicon.png
// @package      demo.node.sidecar
// @type         fikushon
// @webSite      https://nodejs.org
// @description  演示 Node.js 副进程桥接：this.execJs 在 NPM + DOM 混合沙箱中执行 ESM/CJS 代码，this.evalNode 执行异步 Node 代码，输出在阅读器中展示
// ==/MiruExtension==

const DEMO_ICON = 'https://nodejs.org/static/images/favicons/favicon.png';

// Layer 1-4 演示：ESM import、window.navigator、CryptoJS 签名函数。
const EXEC_JS_CODE = `
import CryptoJS from 'crypto-js';

export function sign(payload, secret) {
  const ua = window.navigator.userAgent;
  const platform = window.navigator.platform;
  const hash = CryptoJS.HmacSHA256(String(payload), String(secret)).toString();
  return {
    userAgent: ua,
    platform: platform,
    webdriver: window.navigator.webdriver,
    signature: hash,
    cryptoJsVersion: CryptoJS.version || 'unknown',
  };
}
`;

// evalNode 演示：async 块内可使用 params、require、Node 原生 crypto 与 impit。
const EVAL_NODE_CODE = `
const crypto = require('crypto');
const os = require('os');

let impitKind = 'unavailable';
try {
  impitKind = typeof require('impit').Impit;
} catch (e) {
  impitKind = 'error: ' + (e && e.message ? e.message : e);
}

const seed = params && params.seed ? String(params.seed) : 'miru';
const digest = crypto
  .createHash('sha256')
  .update(seed)
  .digest('hex');

return {
  nodeVersion: process.version,
  platform: os.platform() + ' ' + os.arch(),
  hostname: os.hostname(),
  digest: digest,
  impitKind: impitKind,
  paramsEqualsArgs: params === args,
};
`;

export default class extends Extension {
  async load() {
    console.log('[NodeSidecarDemo] Node sidecar extension loaded');
  }

  async latest(page) {
    return [
      {
        title: 'Node Sidecar & Dynamic VM Demo',
        url: 'demo://node-sidecar',
        update: 'this.execJs + this.evalNode 实时演示',
        cover: DEMO_ICON,
      },
    ];
  }

  async detail(url) {
    return {
      title: 'Node Sidecar & Dynamic VM Demo',
      cover: DEMO_ICON,
      desc:
        '通过 this.execJs(...) 在 Node + DOM 混合沙箱中执行 ESM/CJS 代码，' +
        '并通过 this.evalNode(...) 运行异步 Node 代码块。' +
        '点击下方章节即可在阅读器中查看实时执行输出。',
      episodes: [
        {
          title: '实时执行输出',
          urls: [
            {
              name: '查看 Node VM 输出',
              url: url || 'demo://node-sidecar',
            },
          ],
        },
      ],
    };
  }

  async _runDemos() {
    const lines = [];
    const stamp = () => new Date().toLocaleString();

    lines.push('=== execJs: NPM + DOM 混合沙箱 ===');
    lines.push('执行时间: ' + stamp());
    try {
      const result = await this.execJs(
        EXEC_JS_CODE,
        'sign',
        ['miru-node-sidecar-demo', 'demo-secret-key'],
      );
      lines.push(
        'navigator.userAgent: ' +
          (result && result.userAgent ? result.userAgent : '(missing)'),
      );
      lines.push(
        'navigator.platform: ' +
          (result && result.platform ? result.platform : '(missing)'),
      );
      lines.push(
        'navigator.webdriver: ' +
          (result && typeof result.webdriver !== 'undefined'
            ? String(result.webdriver)
            : '(missing)'),
      );
      lines.push(
        'HMAC-SHA256 签名: ' +
          (result && result.signature ? result.signature : '(missing)'),
      );
      lines.push(
        'CryptoJS 版本: ' +
          (result && result.cryptoJsVersion ? result.cryptoJsVersion : '(missing)'),
      );
    } catch (e) {
      lines.push('execJs 失败: ' + (e && e.message ? e.message : e));
    }

    lines.push('');
    lines.push('=== evalNode: 异步 Node.js 代码块 ===');
    lines.push('执行时间: ' + stamp());
    try {
      const result = await this.evalNode(EVAL_NODE_CODE, {
        seed: 'node-sidecar-' + Date.now(),
      });
      lines.push(
        'node 版本: ' +
          (result && result.nodeVersion ? result.nodeVersion : '(missing)'),
      );
      lines.push(
        '平台: ' + (result && result.platform ? result.platform : '(missing)'),
      );
      lines.push(
        '主机名: ' +
          (result && result.hostname ? result.hostname : '(missing)'),
      );
      lines.push(
        'SHA-256 摘要: ' +
          (result && result.digest ? result.digest : '(missing)'),
      );
      lines.push(
        'impit 可加载: ' +
          (result && result.impitKind ? String(result.impitKind) : '(missing)'),
      );
      lines.push(
        'params === args: ' +
          (result && typeof result.paramsEqualsArgs !== 'undefined'
            ? String(result.paramsEqualsArgs)
            : '(missing)'),
      );
    } catch (e) {
      lines.push('evalNode 失败: ' + (e && e.message ? e.message : e));
    }

    return lines;
  }

  async watch(url) {
    const lines = await this._runDemos();
    return {
      title: 'Node Sidecar 执行输出',
      url: url || 'demo://node-sidecar',
      type: 'fikushon',
      content: lines,
    };
  }
}
