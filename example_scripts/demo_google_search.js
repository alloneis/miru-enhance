// ==MiruExtension==
// @name         Google Search Demo (BrowserRender & NPM)
// @version      v0.0.1
// @author       MiruDev
// @lang         all
// @license      MIT
// @icon         https://www.google.com/favicon.ico
// @package      demo.google.search
// @type         fikushon
// @webSite      https://www.google.com
// @description  Demo demonstrating NPM package usage and Chromium browserRender web search
// @envPackage   crypto-js@4.2.0
// ==/MiruExtension==

export default class extends Extension {
  async load() {
    console.log('[Demo] Extension loaded successfully!');
  }

  async latest(page) {
    // 首页默认展示演示卡片
    return [
      {
        title: 'Google 搜索引擎 (基于 Chromium WebViewController)',
        url: 'https://www.google.com',
        update: '点击搜索即可体验浏览器级动态渲染',
        cover: 'https://www.google.com/images/branding/googlelogo/2x/googlelogo_color_272x92dp.png',
      },
    ];
  }

  async search(kw, page, filter) {
    console.log(`[Demo] Search request received for: "${kw}"`);

    // ==========================================
    // 1. 如何在 Miru 脚本中使用第三方依赖包 (NPM / JS 包)
    // ==========================================
    // 在应用设置 -> 扩展设置 -> "NPM 依赖管理" 中安装并同步后，
    // 所有 NPM 导出的模块会被自动挂载到 globalThis 上，直接调用即可：
    if (typeof CryptoJS !== 'undefined') {
      const hash = CryptoJS.MD5(kw).toString();
      console.log(`[NPM Demo: crypto-js] MD5 hash of "${kw}" is: ${hash}`);
    }

    // ==========================================
    // 2. 如何调用基于 Chromium 的浏览器级引擎渲染 (browserRender)
    // ==========================================
    // 调用底层 flutter_inappwebview Chromium 容器：
    // - 自动注入反反爬虫指纹抹除（去除 navigator.webdriver，伪装真实 Chrome）
    // - 支持等待特定选择器渲染完成，自动提取最终渲染后的 HTML DOM 与 Cookie
    const searchUrl = `https://www.google.com/search?q=${encodeURIComponent(kw)}`;
    console.log(`[BrowserRender Demo] Loading through browser engine: ${searchUrl}`);

    const result = await this.browserRender(searchUrl, {
      waitForSelector: 'h3', // 等待搜索结果标题加载
      timeoutMs: 15000,
    });

    console.log(`[BrowserRender Demo] Render completed: success=${result.success}`);

    const items = [];
    const html = result.html || '';

    if (html.length > 0) {
      try {
        // 使用内置 querySelectorAll 解析渲染完成的 DOM 元素
        const titles = await this.querySelectorAll(html, 'h3');
        for (const titleNode of titles) {
          const text = await titleNode.text;
          if (text && text.trim().length > 0) {
            items.push({
              title: text.trim(),
              url: searchUrl,
              update: 'Google Web Search Result',
              cover: 'https://www.google.com/favicon.ico',
            });
          }
        }
      } catch (err) {
        console.log(`[DOM Parse Warning] ${err}`);
      }
    }

    // 兜底保证条目展示
    if (items.length === 0) {
      items.push({
        title: `Google 搜索: ${kw}`,
        url: searchUrl,
        update: result.success ? '浏览器动态渲染完成' : '已发送渲染请求',
        cover: 'https://www.google.com/favicon.ico',
      });
    }

    return items;
  }

  async detail(url) {
    return {
      title: 'Google 网页搜索详情',
      cover: 'https://www.google.com/images/branding/googlelogo/2x/googlelogo_color_272x92dp.png',
      desc: `当前访问地址: ${url}\n支持直接调用内置浏览器级会话渲染与 Cookie 提取。`,
      episodes: [
        {
          title: '搜索结果',
          urls: [
            {
              name: '打开页面',
              url: url,
            },
          ],
        },
      ],
    };
  }

  async watch(url) {
    return {
      url: url,
      type: 'fikushon',
    };
  }
}
