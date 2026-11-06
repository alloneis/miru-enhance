// ==MiruExtension==
// @name         Browser Live Web Demo (Chromium WebViewController)
// @version      v0.1.3
// @author       MiruDev
// @lang         all
// @license      MIT
// @icon         https://www.google.com/favicon.ico
// @package      demo.browser.live
// @type         fikushon
// @webSite      https://www.google.com
// @description  Demonstrates full built-in Chromium browser rendering, live web fetching, and content rendering
// @envPackage   crypto-js@4.2.0
// ==/MiruExtension==

export default class extends Extension {
  async load() {
    console.log('[BrowserLiveDemo] Extension loaded successfully!');
  }

  async latest(page) {
    return [
      {
        title: 'GitHub Trending (开发者趋势榜)',
        url: 'https://github.com/trending',
        update: '点击实时抓取并渲染热门开源项目与指标',
        cover: 'https://github.githubassets.com/favicons/favicon.png',
      },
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
        title: '维基百科 Wikipedia (自由百科全书)',
        url: 'https://en.m.wikipedia.org/wiki/Main_Page',
        update: '点击实时抓取并渲染维基今日推荐与条目内容',
        cover: 'https://en.wikipedia.org/static/favicon/wikipedia.ico',
      },
    ];
  }

  async search(kw, page, filter) {
    console.log(`[BrowserLiveDemo] Real search query: "${kw}"`);

    let md5Summary = '';
    if (typeof CryptoJS !== 'undefined') {
      try {
        md5Summary = CryptoJS.MD5(kw).toString().substring(0, 8);
      } catch (e) {}
    }

    const encodedKw = encodeURIComponent(kw);
    const ddgUrl = `https://html.duckduckgo.com/html/?q=${encodedKw}`;
    const googleUrl = `https://www.google.com/search?q=${encodedKw}`;
    const bingUrl = `https://www.bing.com/search?q=${encodedKw}`;

    return [
      {
        title: `DuckDuckGo 实时搜索: "${kw}"`,
        url: ddgUrl,
        update: md5Summary ? `NPM MD5: ${md5Summary} | 实时抓取并渲染完整搜索结果` : '实时抓取并渲染完整搜索结果',
        cover: 'https://duckduckgo.com/assets/logo_homepage.alt.v108.svg',
      },
      {
        title: `Google 搜索入口: "${kw}"`,
        url: googleUrl,
        update: '点击可在 Chromium 容器中渲染 Google 结果',
        cover: 'https://www.google.com/images/branding/googlelogo/2x/googlelogo_color_272x92dp.png',
      },
      {
        title: `Bing 必应搜索入口: "${kw}"`,
        url: bingUrl,
        update: '点击可在 Chromium 容器中渲染 Bing 结果',
        cover: 'https://www.bing.com/sa/simg/favicon-2x.ico',
      },
    ];
  }

  async detail(url) {
    const isGithub = url.includes('github.com');
    const isSearch = url.includes('duckduckgo') || url.includes('google') || url.includes('bing');

    return {
      title: isGithub ? 'GitHub Trending 实时热榜' : (isSearch ? '实时网页搜索与提取' : '网页浏览器渲染容器'),
      cover: isGithub ? 'https://github.githubassets.com/favicons/favicon.png' : 'https://www.google.com/images/branding/googlelogo/2x/googlelogo_color_272x92dp.png',
      desc: `目标网址: ${url}\n\n该模块真正向目标站点发起网络请求，实时抓取真实网页 HTML 并提取关键信息渲染到当前阅读器中；同时支持一键呼起真实 Chromium 容器以桌面浏览器标准交互。`,
      episodes: [
        {
          title: '内容提取与实时渲染',
          urls: [
            {
              name: '查看真实抓取与排版内容 (Real Content Render)',
              url: url,
            },
            {
              name: '在内置 Chromium 窗口中浏览完整网页 (Open in Built-in Chromium)',
              url: `${url}#popup_builtin`,
            },
            {
              name: '唤起外部系统已安装浏览器 (External Browser Driven, Telegram 模式)',
              url: `${url}#popup_external`,
            },
          ],
        },
      ],
    };
  }

  async watch(targetUrl) {
    // 通过 URL 片段标记区分三种“选集”行为，并兼容带查询参数的地址。
    const hashIndex = targetUrl.lastIndexOf('#');
    const marker = hashIndex >= 0 ? targetUrl.substring(hashIndex + 1) : '';
    const isPopupBuiltin = marker === 'popup_builtin';
    const isPopupExternal = marker === 'popup_external';
    const realUrl = hashIndex >= 0 ? targetUrl.substring(0, hashIndex) : targetUrl;

    console.log(`[BrowserLiveDemo] watch called for: ${realUrl}`);

    // 若用户点击了呼起内置窗口或外部浏览器
    let launchStatus = '';
    if (isPopupBuiltin || isPopupExternal) {
      const external = isPopupExternal;
      try {
        if (typeof this.openBrowser === 'function') {
          const result = await this.openBrowser(realUrl, { external });
          launchStatus = result === 'opened' ? 'opened' : 'failed';
        } else {
          launchStatus = 'unavailable';
        }
      } catch (launchErr) {
        console.log(
          `[BrowserLiveDemo] openBrowser(${external ? 'external' : 'builtin'}) error: ${launchErr}`,
        );
        launchStatus = 'failed';
      }
    }

    // 真正的网络请求与内容抓取
    const contentList = [];
    contentList.push(`【真实网络抓取就绪】目标网址: ${realUrl}`);
    contentList.push(`请求时间: ${new Date().toLocaleString()}`);
    if (launchStatus === 'opened') {
      contentList.push(
        isPopupExternal
          ? '🌐 已唤起外部系统浏览器 (Telegram 模式)'
          : '🪟 已打开内置 Chromium 窗口',
      );
    } else if (launchStatus === 'failed') {
      contentList.push(
        isPopupExternal
          ? '⚠️ 外部浏览器唤起失败，请检查 Chrome 安装路径'
          : '⚠️ 内置 Chromium 窗口打开失败',
      );
    }

    try {
      console.log(`[BrowserLiveDemo] Making real HTTP request to: ${realUrl}`);
      let html = '';

      // 优先尝试真实网络请求
      try {
        html = await this.request(realUrl, {
          headers: {
            'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
            'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
          },
        });
      } catch (reqErr) {
        console.log(`[BrowserLiveDemo] Direct request warning: ${reqErr}, trying browserRender`);
        const renderRes = await this.browserRender(realUrl, { timeoutMs: 6000 });
        html = renderRes.html || '';
      }

      if (typeof html === 'string' && html.length > 0) {
        contentList.push(`✅ 成功获取目标页面源码（体积: ${(html.length / 1024).toFixed(1)} KB）\n---`);

        // 1. 若是 GitHub Trending，真正提取仓库列表
        if (realUrl.includes('github.com/trending')) {
          const repoRegex = /<article[^>]*class="[^"]*Box-row[^"]*"[^>]*>([\s\S]*?)<\/article>/gi;
          let match;
          let count = 0;
          while ((match = repoRegex.exec(html)) !== null && count < 15) {
            count++;
            const articleHtml = match[1];

            // 提取仓库名
            const titleMatch = /<h2[^>]*>[\s\S]*?<a[^>]*href="([^"]+)"[^>]*>([\s\S]*?)<\/a>/i.exec(articleHtml);
            const repoPath = titleMatch ? titleMatch[1].trim() : '';
            const repoName = titleMatch ? titleMatch[2].replace(/[\s\r\n]+/g, ' ').trim() : 'Unknown';

            // 提取简介
            const descMatch = /<p[^>]*class="[^"]*col-9[^"]*"[^>]*>([\s\S]*?)<\/p>/i.exec(articleHtml);
            const repoDesc = descMatch ? descMatch[1].replace(/<[^>]+>/g, '').trim() : '暂无描述';

            // 提取语言
            const langMatch = /itemprop="programmingLanguage">([^<]+)<\/span>/i.exec(articleHtml);
            const repoLang = langMatch ? langMatch[1].trim() : '通用';

            // 提取 Star 数量
            const starMatch = /href="[^"]*stargazers"[^>]*>[\s\S]*?([\d,]+)[\s\S]*?<\/a>/i.exec(articleHtml);
            const repoStar = starMatch ? starMatch[1].trim() : '热点';

            contentList.push(`📦 [${count}] ${repoName}\n📝 简介: ${repoDesc}\n⭐ Stars: ${repoStar} | 💻 语言: ${repoLang}\n🔗 链接: https://github.com${repoPath}\n`);
          }
          if (count === 0) {
            contentList.push('未匹配到标准 Article 节点，已提取页面文本摘要：');
            const cleanText = html.replace(/<script[\s\S]*?<\/script>/gi, '').replace(/<style[\s\S]*?<\/style>/gi, '').replace(/<[^>]+>/g, ' ').replace(/\s+/g, ' ').substring(0, 800);
            contentList.push(cleanText);
          }
        } 
        // 2. 若是 DuckDuckGo 搜索，真正提取搜索条目
        else if (realUrl.includes('duckduckgo.com')) {
          const resultRegex = /<a[^>]*class="[^"]*result__url[^"]*"[^>]*href="([^"]+)"[^>]*>[\s\S]*?<\/a>[\s\S]*?<a[^>]*class="[^"]*result__snippet[^"]*"[^>]*>([\s\S]*?)<\/a>/gi;
          let match;
          let count = 0;
          while ((match = resultRegex.exec(html)) !== null && count < 10) {
            count++;
            const link = match[1].trim();
            const snippet = match[2].replace(/<[^>]+>/g, '').trim();
            contentList.push(`🔍 搜索结果 [${count}]\n🔗 目标链接: ${link}\n📄 摘要内容: ${snippet}\n`);
          }
          if (count === 0) {
            // 兜底提取标题
            const h2Regex = /<h2[^>]*class="[^"]*result__title[^"]*"[^>]*>([\s\S]*?)<\/h2>/gi;
            while ((match = h2Regex.exec(html)) !== null && count < 8) {
              count++;
              const titleText = match[1].replace(/<[^>]+>/g, '').trim();
              contentList.push(`🔍 搜索条目 [${count}]: ${titleText}`);
            }
          }
        }
        // 3. 通用网页提取：提取 title、h1、h2、段落
        else {
          const titleMatch = /<title[^>]*>([^<]+)<\/title>/i.exec(html);
          if (titleMatch) {
            contentList.push(`📌 网页标题: ${titleMatch[1].trim()}\n`);
          }
          const pRegex = /<p[^>]*>([\s\S]*?)<\/p>/gi;
          let pMatch;
          let pCount = 0;
          while ((pMatch = pRegex.exec(html)) !== null && pCount < 12) {
            const pText = pMatch[1].replace(/<[^>]+>/g, '').trim();
            if (pText.length > 25) {
              pCount++;
              contentList.push(`段落 ${pCount}: ${pText}`);
            }
          }
        }
      } else {
        contentList.push('⚠️ 网络请求未能返回有效 HTML（可能触发了防爬拦截或网络超时）。');
      }
    } catch (err) {
      console.log(`[BrowserLiveDemo] Fetch error: ${err}`);
      contentList.push(`⚠️ 网络抓取异常: ${err}`);
    }

    contentList.push(`---\n💡 提示: 若需体验完整的 CSS3 排版、JS 动态交互与人机验证，请在上一页选择“在内置 Chromium 窗口中浏览”或“唤起外部系统浏览器”。`);

    return {
      title: '真实网页内容呈现',
      url: realUrl,
      type: 'fikushon',
      content: contentList,
    };
  }
}
