// ==MiruExtension==
// @name         Browser Live Web Demo (Chromium WebViewController)
// @version      v0.1.0
// @author       MiruDev
// @lang         all
// @license      MIT
// @icon         https://www.google.com/favicon.ico
// @package      demo.browser.live
// @type         fikushon
// @webSite      https://www.google.com
// @description  Demonstrates browser-grade full webpage rendering without needing HTML scraping or DOM parsing
// @envPackage   crypto-js@4.2.0
// ==/MiruExtension==

export default class extends Extension {
  async load() {
    console.log('[BrowserLiveDemo] Extension loaded successfully!');
  }

  async latest(page) {
    return [
      {
        title: 'Google (全球搜索引擎)',
        url: 'https://www.google.com',
        update: '点击直接以浏览器模式渲染 Google 首页',
        cover: 'https://www.google.com/images/branding/googlelogo/2x/googlelogo_color_272x92dp.png',
      },
      {
        title: 'DuckDuckGo (隐私搜索引擎)',
        url: 'https://duckduckgo.com',
        update: '点击直接以浏览器模式渲染 DuckDuckGo 首页',
        cover: 'https://duckduckgo.com/assets/logo_homepage.alt.v108.svg',
      },
      {
        title: 'GitHub Trending (开发者趋势榜)',
        url: 'https://github.com/trending',
        update: '点击直接以浏览器模式渲染 GitHub 热门项目',
        cover: 'https://github.githubassets.com/favicons/favicon.png',
      },
      {
        title: 'Bilibili 网页版 (视频动态门户)',
        url: 'https://www.bilibili.com',
        update: '点击直接以浏览器模式渲染 Bilibili 完整网页',
        cover: 'https://www.bilibili.com/favicon.ico',
      },
      {
        title: '维基百科 Wikipedia (自由百科全书)',
        url: 'https://en.m.wikipedia.org',
        update: '点击直接以浏览器模式渲染维基百科网页',
        cover: 'https://en.wikipedia.org/static/favicon/wikipedia.ico',
      },
    ];
  }

  async search(kw, page, filter) {
    console.log(`[BrowserLiveDemo] Search query received: "${kw}"`);

    // 1. 演示 NPM 包调用 (若已同步 npm 包，则计算 md5)
    let md5Summary = '';
    if (typeof CryptoJS !== 'undefined') {
      try {
        md5Summary = CryptoJS.MD5(kw).toString().substring(0, 8);
      } catch (e) {
        console.log(`[BrowserLiveDemo] CryptoJS error: ${e}`);
      }
    }

    const encodedKw = encodeURIComponent(kw);
    const googleSearchUrl = `https://www.google.com/search?q=${encodedKw}`;
    const bingSearchUrl = `https://www.bing.com/search?q=${encodedKw}`;
    const duckSearchUrl = `https://duckduckgo.com/?q=${encodedKw}`;

    // 2. 演示后台调用 browserRender 进行无头浏览器网络嗅探 (带容错兜底)
    try {
      const probeResult = await this.browserRender(googleSearchUrl, {
        timeoutMs: 5000,
      });
      console.log(`[BrowserLiveDemo] Probe google search result: success=${probeResult.success}`);
    } catch (e) {
      console.log(`[BrowserLiveDemo] Probe note: ${e}`);
    }

    // 3. 直接返回可渲染的搜索引擎入口，无需任何复杂脆弱的 DOM 解析过滤
    return [
      {
        title: `Google 搜索: "${kw}"`,
        url: googleSearchUrl,
        update: md5Summary ? `NPM MD5签名: ${md5Summary} | 点击在浏览器中渲染搜索结果` : '点击在浏览器中渲染搜索结果',
        cover: 'https://www.google.com/images/branding/googlelogo/2x/googlelogo_color_272x92dp.png',
      },
      {
        title: `Bing 必应搜索: "${kw}"`,
        url: bingSearchUrl,
        update: '点击在浏览器中渲染微软 Bing 搜索结果',
        cover: 'https://www.bing.com/sa/simg/favicon-2x.ico',
      },
      {
        title: `DuckDuckGo 搜索: "${kw}"`,
        url: duckSearchUrl,
        update: '点击在浏览器中渲染 DuckDuckGo 搜索结果',
        cover: 'https://duckduckgo.com/assets/logo_homepage.alt.v108.svg',
      },
    ];
  }

  async detail(url) {
    return {
      title: '网页浏览器渲染容器',
      cover: 'https://www.google.com/images/branding/googlelogo/2x/googlelogo_color_272x92dp.png',
      desc: `目标网页地址: ${url}\n\n当前应用已集成真实 Chromium 内核容器（Windows 平台采用 Edge WebView2，Android 平台采用 InAppWebView）。\n\n点击下方选集即可直接拉起原生浏览器容器，以完整浏览器渲染标准呈现图文、样式、交互及人机验证。`,
      episodes: [
        {
          title: '浏览器渲染模式',
          urls: [
            {
              name: '在原生 Chromium 浏览器容器中渲染并浏览网页',
              url: url,
            },
          ],
        },
      ],
    };
  }

  async watch(url) {
    // 核心证明：直接拉起真实 Chromium 容器渲染网页
    console.log(`[BrowserLiveDemo] Opening real browser renderer for: ${url}`);
    try {
      if (typeof this.openBrowser === 'function') {
        await this.openBrowser(url);
      }
    } catch (e) {
      console.log(`[BrowserLiveDemo] openBrowser error: ${e}`);
    }

    return {
      url: url,
      type: 'fikushon',
      content: [
        `【Chromium 浏览器容器已唤起】\n\n目标网址：${url}\n\n该页面正在以桌面浏览器标准实时渲染，具备完整 CSS3、JavaScript 执行环境与 Cookie 会话保持能力。您可以在弹出的窗口中直接进行网页浏览与交互。`,
      ],
    };
  }
}
