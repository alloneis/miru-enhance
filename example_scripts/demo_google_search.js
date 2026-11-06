// ==MiruExtension==
// @name         Google Search Demo (BrowserRender & NPM)
// @version      v0.0.2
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
    return [
      {
        title: 'Google 搜索引擎 (基于真实 Chromium WebViewController)',
        url: 'https://www.google.com',
        update: '点击即可在内置浏览器容器中实时渲染网页',
        cover: 'https://www.google.com/images/branding/googlelogo/2x/googlelogo_color_272x92dp.png',
      },
      {
        title: 'GitHub 趋势浏览 (浏览器渲染演示)',
        url: 'https://github.com/trending',
        update: '演示直接以浏览器模式渲染现代 SPA 网页',
        cover: 'https://github.githubassets.com/favicons/favicon.png',
      },
    ];
  }

  async search(kw, page, filter) {
    console.log(`[Demo] Search request received for: "${kw}"`);

    // 1. 使用预置与同步的 NPM 库 (如 crypto-js)
    let hash = '';
    if (typeof CryptoJS !== 'undefined') {
      try {
        hash = CryptoJS.MD5(kw).toString();
        console.log(`[NPM Demo: crypto-js] MD5 hash of "${kw}" is: ${hash}`);
      } catch (e) {
        console.log(`[NPM Error] ${e}`);
      }
    }

    const searchUrl = `https://www.google.com/search?q=${encodeURIComponent(kw)}`;
    console.log(`[BrowserRender Demo] Loading through browser engine: ${searchUrl}`);

    const items = [];

    // 2. 调用基于 Chromium 内核的 browserRender 浏览器渲染容器
    try {
      const result = await this.browserRender(searchUrl, {
        waitForSelector: 'h3',
        timeoutMs: 8000,
      });

      console.log(`[BrowserRender Demo] Render completed: success=${result.success}`);
      const html = result.html || '';

      if (html.length > 0) {
        // 使用正则提取搜索结果标题，安全容错
        const h3Regex = /<h3[^>]*>(.*?)<\/h3>/gi;
        let match;
        while ((match = h3Regex.exec(html)) !== null && items.length < 8) {
          const rawText = match[1].replace(/<[^>]+>/g, '').trim();
          if (rawText.length > 0) {
            items.push({
              title: rawText,
              url: searchUrl,
              update: 'Google Web Search Result',
              cover: 'https://www.google.com/favicon.ico',
            });
          }
        }
      }
    } catch (err) {
      console.log(`[BrowserRender Warning] ${err}`);
    }

    // 3. 兜底保证 100% 返回有效列表，杜绝 null 类型转换异常
    if (items.length === 0) {
      items.push({
        title: `Google 搜索结果: ${kw}`,
        url: searchUrl,
        update: hash ? `crypto-js 签名: ${hash.substring(0, 8)}...` : '点击直接在浏览器容器中打开渲染',
        cover: 'https://www.google.com/favicon.ico',
      });
      items.push({
        title: `在 Chromium 窗口中查看完整网页: ${kw}`,
        url: searchUrl,
        update: '完整执行 JS、CSS 与图片渲染',
        cover: 'https://www.google.com/images/branding/googlelogo/2x/googlelogo_color_272x92dp.png',
      });
    }

    return items;
  }

  async detail(url) {
    return {
      title: 'Google 网页浏览器渲染结果',
      cover: 'https://www.google.com/images/branding/googlelogo/2x/googlelogo_color_272x92dp.png',
      desc: `目标搜索网页地址: ${url}\n\n该页面支持直接拉起真实 Chromium 容器渲染，呈现与桌面浏览器完全一致的网页排版、交互与脚本执行效果。`,
      episodes: [
        {
          title: '浏览器渲染操作',
          urls: [
            {
              name: '在内置 Chromium 浏览器中渲染完整网页',
              url: url,
            },
          ],
        },
      ],
    };
  }

  async watch(url) {
    // 唤起原生 Chromium 浏览器窗口直接渲染
    try {
      if (typeof this.openBrowser === 'function') {
        await this.openBrowser(url);
      }
    } catch (e) {
      console.log(`[openBrowser Error] ${e}`);
    }

    return {
      title: 'Google 搜索结果',
      url: url,
      type: 'fikushon',
      content: [
        `已在独立 Chromium 窗口中为您渲染目标网页：\n${url}\n\n您可以在弹出的浏览器窗口中直接查看完整图文排版、滑动浏览、点击任意链接并完成人机检验。`,
      ],
    };
  }
}
