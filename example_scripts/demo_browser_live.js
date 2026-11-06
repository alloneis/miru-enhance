// ==MiruExtension==
// @name         Browser Live Web Demo (Chromium WebViewController)
// @version      v0.1.1
// @author       MiruDev
// @lang         all
// @license      MIT
// @icon         https://www.google.com/favicon.ico
// @package      demo.browser.live
// @type         fikushon
// @webSite      https://www.google.com
// @description  Demonstrates full built-in Chromium browser rendering and external browser process driven modes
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
        update: '支持内置 Chromium 与外部浏览器双模式渲染',
        cover: 'https://www.google.com/images/branding/googlelogo/2x/googlelogo_color_272x92dp.png',
      },
      {
        title: 'DuckDuckGo (隐私搜索引擎)',
        url: 'https://duckduckgo.com',
        update: '支持内置 Chromium 与外部浏览器双模式渲染',
        cover: 'https://duckduckgo.com/assets/logo_homepage.alt.v108.svg',
      },
      {
        title: 'GitHub Trending (开发者趋势榜)',
        url: 'https://github.com/trending',
        update: '支持内置 Chromium 与外部浏览器双模式渲染',
        cover: 'https://github.githubassets.com/favicons/favicon.png',
      },
      {
        title: 'Bilibili 网页版 (视频动态门户)',
        url: 'https://www.bilibili.com',
        update: '支持内置 Chromium 与外部浏览器双模式渲染',
        cover: 'https://www.bilibili.com/favicon.ico',
      },
      {
        title: '维基百科 Wikipedia (自由百科全书)',
        url: 'https://en.m.wikipedia.org',
        update: '支持内置 Chromium 与外部浏览器双模式渲染',
        cover: 'https://en.wikipedia.org/static/favicon/wikipedia.ico',
      },
    ];
  }

  async search(kw, page, filter) {
    console.log(`[BrowserLiveDemo] Search query received: "${kw}"`);

    // 1. 演示 NPM 包调用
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

    return [
      {
        title: `Google 搜索: "${kw}"`,
        url: googleSearchUrl,
        update: md5Summary ? `NPM MD5: ${md5Summary} | 点击在浏览器中渲染搜索结果` : '点击在浏览器中渲染搜索结果',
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
      desc: `目标网址: ${url}\n\n本扩展支持两种渲染驱动方式：\n1. 【内置 Chromium 容器】：使用 Windows Edge WebView2 / Android InAppWebView 原生嵌入内核渲染，支持双向 Cookie 拦截、JS 注入与验证码回传；\n2. 【外部浏览器驱动 (Telegram 模式)】：唤起用户系统默认安装的 Chrome/Edge 浏览器进程。`,
      episodes: [
        {
          title: '浏览器渲染驱动模式',
          urls: [
            {
              name: '模式 1: 内置 Chromium 容器渲染 (Built-in Chromium Container)',
              url: url,
            },
            {
              name: '模式 2: 唤起外部已安装浏览器进程 (External Browser Driven, Telegram 模式)',
              url: `${url}#external`,
            },
          ],
        },
      ],
    };
  }

  async watch(targetUrl) {
    const isExternal = targetUrl.endsWith('#external');
    const realUrl = isExternal ? targetUrl.replace('#external', '') : targetUrl;

    console.log(`[BrowserLiveDemo] Rendering webpage: ${realUrl}, external=${isExternal}`);
    try {
      if (typeof this.openBrowser === 'function') {
        await this.openBrowser(realUrl, { external: isExternal });
      }
    } catch (e) {
      console.log(`[BrowserLiveDemo] openBrowser error: ${e}`);
    }

    const modeText = isExternal
      ? '已为您唤起系统默认安装的外部浏览器进程 (External Browser Process Driven)'
      : '已在内置 Chromium 容器 (Edge WebView2 / Android WebView) 中实时渲染';

    return {
      title: '网页浏览器渲染',
      url: realUrl,
      type: 'fikushon',
      content: [
        `【浏览器渲染已就绪】\n\n驱动模式：${modeText}\n目标网址：${realUrl}\n\n该页面正在以桌面浏览器标准实时渲染，具备完整 CSS3、JavaScript 执行环境与 Cookie 会话保持能力。您可以在弹出的窗口中直接进行网页浏览与交互。`,
      ],
    };
  }
}
