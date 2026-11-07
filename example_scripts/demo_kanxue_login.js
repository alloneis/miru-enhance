// ==MiruExtension==
// @name         Kanxue Login & Search Demo (看雪论坛免登搜索)
// @version      v0.1.0
// @author       MiruDev
// @lang         all
// @license      MIT
// @icon         https://bbs.kanxue.com/view/img/favicon.ico
// @package      demo.kanxue.login
// @type         fikushon
// @webSite      https://bbs.kanxue.com
// @description  演示首次使用内置浏览器登录看雪(https://www.kanxue.com/)获取Token/Cookie，后续免登执行搜索(search-{kw}.htm)并在watch中免登录渲染完整帖子
// ==/MiruExtension==

const KANXUE_LOGIN_URL = 'https://www.kanxue.com/';
const KANXUE_SITE_BASE = 'https://bbs.kanxue.com/';
const KANXUE_FAVICON = 'https://bbs.kanxue.com/view/img/favicon.ico';
const KANXUE_LOGIN_FLAG_KEY = 'kanxue_login_cookie_saved';

function buildSearchUrl(kw) {
  const keyword = String(kw == null ? '' : kw);
  return `https://bbs.kanxue.com/search-${encodeURIComponent(keyword)}.htm`;
}

function normalizeThreadUrl(value) {
  const trimmed = String(value == null ? '' : value).trim();
  if (!trimmed) {
    return '';
  }
  if (/^https?:\/\//i.test(trimmed)) {
    return trimmed;
  }
  return KANXUE_SITE_BASE + trimmed.replace(/^\/+/, '');
}

function decodeHtmlEntities(value) {
  return String(value == null ? '' : value)
    .replace(/<br\s*\/?>/gi, ' ')
    .replace(/<[^>]*>/g, '')
    .replace(/&nbsp;/gi, ' ')
    .replace(/&amp;/gi, '&')
    .replace(/&lt;/gi, '<')
    .replace(/&gt;/gi, '>')
    .replace(/&quot;/gi, '"')
    .replace(/&apos;|&#0*39;/gi, "'")
    .replace(/&#x([0-9a-f]+);/gi, (match, hex) => String.fromCharCode(parseInt(hex, 16)))
    .replace(/&#(\d+);/g, (match, dec) => String.fromCharCode(parseInt(dec, 10)))
    .replace(/\s+/g, ' ')
    .trim();
}

function extractThreadItems(html, maxItems) {
  const items = [];
  const seen = new Set();
  const source = typeof html === 'string' ? html : '';
  const limit = typeof maxItems === 'number' && maxItems > 0 ? maxItems : 20;
  const anchorRegex =
    /<a\b[^>]*href\s*=\s*["']([^"']*thread-\d+[^"']*)["'][^>]*>([\s\S]*?)<\/a>/gi;

  let match;
  while ((match = anchorRegex.exec(source)) !== null && items.length < limit) {
    const url = normalizeThreadUrl(match[1]);
    const title = decodeHtmlEntities(match[2]);
    if (!url || !title || seen.has(url)) {
      continue;
    }
    seen.add(url);

    const contextEnd = Math.min(source.length, anchorRegex.lastIndex + 640);
    const context = source.slice(match.index, contextEnd);
    const replyMatch =
      /(?:回复|回帖|repl(?:y|ies))\s*[:：]?\s*(\d+)|(\d+)\s*(?:回复|回帖|repl(?:y|ies))/i.exec(
        context,
      );
    const replies = replyMatch ? replyMatch[1] || replyMatch[2] : '';

    items.push({
      title: title,
      url: url,
      update: replies ? `${replies} 回复` : '看雪论坛搜索结果',
      cover: KANXUE_FAVICON,
    });
  }
  return items;
}

export default class extends Extension {
  async load() {
    console.log('[KanxueDemo] 看雪论坛免登搜索扩展已加载');
  }

  async latest(page) {
    return [
      {
        title: '移动与设备安全',
        url: 'https://bbs.kanxue.com/forum-205.htm',
        update: '看雪论坛热门板块 · 移动与设备安全',
        cover: KANXUE_FAVICON,
      },
      {
        title: '软件逆向与分析',
        url: 'https://bbs.kanxue.com/forum-198.htm',
        update: '看雪论坛热门板块 · 软件逆向与分析',
        cover: KANXUE_FAVICON,
      },
      {
        title: '漏洞挖掘与防御',
        url: 'https://bbs.kanxue.com/forum-177.htm',
        update: '看雪论坛热门板块 · 漏洞挖掘与防御',
        cover: KANXUE_FAVICON,
      },
      {
        title: '精华主题',
        url: 'https://bbs.kanxue.com/digest.htm',
        update: '看雪论坛精华主题集合',
        cover: KANXUE_FAVICON,
      },
    ];
  }

  async ensureLogin() {
    let saved = '';
    try {
      saved = await this.getSetting(KANXUE_LOGIN_FLAG_KEY);
    } catch (e) {
      console.log(`[KanxueDemo] 读取登录状态设置失败: ${e}`);
    }

    const normalized = String(saved == null ? '' : saved).trim().toLowerCase();
    if (normalized === 'true' || normalized === '1' || normalized === 'yes') {
      return true;
    }

    console.log(
      '[KanxueDemo] 未检测到已保存的登录 Cookie，正在打开内置浏览器登录容器...',
    );
    let cookie = '';
    try {
      if (typeof this.openLogin === 'function') {
        cookie = await this.openLogin(KANXUE_LOGIN_URL);
      }
    } catch (e) {
      console.log(`[KanxueDemo] 内置登录容器调用失败: ${e}`);
    }

    const loggedIn = Boolean(cookie && String(cookie).trim().length > 0);
    if (loggedIn) {
      try {
        if (typeof this.registerSetting === 'function') {
          await this.registerSetting({
            title: '看雪登录 Cookie 已保存',
            key: KANXUE_LOGIN_FLAG_KEY,
            value: 'true',
            type: 'toggle',
            description: '是否已通过内置浏览器完成看雪登录并保存 Token/Cookie',
            defaultValue: 'false',
            options: [],
          });
        }
      } catch (e) {
        console.log(`[KanxueDemo] 保存登录状态设置失败: ${e}`);
      }
    }
    return loggedIn;
  }

  async search(kw, page, filter) {
    const keyword = String(kw == null ? '' : kw).trim() || '看雪论坛';
    const searchUrl = buildSearchUrl(keyword);
    console.log(`[KanxueDemo] 搜索请求: "${keyword}" -> ${searchUrl}`);

    // 首次使用没有登录 Cookie 时，调用内置浏览器登录容器捕获并保存登录 Cookie。
    await this.ensureLogin();

    let html = '';
    try {
      try {
        html = await this.request(searchUrl, {
          headers: {
            'User-Agent':
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
            Accept:
              'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
          },
        });
      } catch (reqErr) {
        console.log(
          `[KanxueDemo] 直接请求失败，回退到内置浏览器渲染: ${reqErr}`,
        );
        const rendered = await this.browserRender(searchUrl, {
          waitForSelector: 'a[href*="thread-"]',
          timeoutMs: 12000,
        });
        html = rendered && rendered.html ? rendered.html : '';
      }
    } catch (e) {
      console.log(`[KanxueDemo] 搜索页面抓取异常: ${e}`);
    }

    const items = extractThreadItems(html, 20);

    // 兜底：无论网络或解析结果如何，都返回非空有效列表，保证 UI 不崩溃。
    if (items.length === 0) {
      items.push({
        title: `看雪搜索: ${keyword}`,
        url: searchUrl,
        update: '点击在阅读器中查看搜索结果',
        cover: KANXUE_FAVICON,
      });
      items.push({
        title: `在内置 Chromium 窗口中查看完整搜索结果: ${keyword}`,
        url: `${searchUrl}#popup_builtin`,
        update: '完整执行 JS/CSS 与登录态渲染',
        cover: KANXUE_FAVICON,
      });
    }

    return items;
  }

  async detail(url) {
    const targetUrl = String(url == null ? '' : url) || KANXUE_SITE_BASE;
    return {
      title: '看雪论坛主题帖',
      cover: KANXUE_FAVICON,
      desc: `目标帖子地址: ${targetUrl}\n\n支持在应用内阅读器中直接渲染正文，也支持在内置 Chromium 窗口中免登录打开完整网页。`,
      episodes: [
        {
          title: '在阅读器中查看帖子正文 (Read in App Reader)',
          urls: [
            {
              name: '在阅读器中查看帖子正文',
              url: targetUrl,
            },
          ],
        },
        {
          title:
            '在内置 Chromium 窗口中免登录打开完整网页 (Open in Browser without Login)',
          urls: [
            {
              name: '在内置 Chromium 窗口中免登录打开',
              url: `${targetUrl}#popup_builtin`,
            },
          ],
        },
      ],
    };
  }

  async watch(targetUrl) {
    const rawTarget = String(targetUrl == null ? '' : targetUrl);
    const hashIndex = rawTarget.lastIndexOf('#');
    const marker = hashIndex >= 0 ? rawTarget.substring(hashIndex + 1) : '';
    const realUrl =
      hashIndex >= 0 ? rawTarget.substring(0, hashIndex) : rawTarget;

    console.log(`[KanxueDemo] watch 请求: ${realUrl}`);

    // 打开内置 Chromium 窗口前，宿主会预先同步已保存的登录 Cookie，
    // 因此这里可以直接免登录打开完整网页。
    if (marker === 'popup_builtin') {
      try {
        if (typeof this.openBrowser === 'function') {
          await this.openBrowser(realUrl, { external: false });
          console.log('[KanxueDemo] 已在内置 Chromium 窗口免登录打开帖子页面');
        }
      } catch (e) {
        console.log(`[KanxueDemo] 打开内置浏览器失败: ${e}`);
      }
    }

    const contentList = [];
    let threadTitle = '';

    // 真实请求帖子页面，提取标题与主帖段落。
    let html = '';
    try {
      try {
        html = await this.request(realUrl, {
          headers: {
            'User-Agent':
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
            Accept:
              'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
          },
        });
      } catch (reqErr) {
        console.log(
          `[KanxueDemo] 直接请求失败，回退到内置浏览器渲染: ${reqErr}`,
        );
        const rendered = await this.browserRender(realUrl, {
          timeoutMs: 12000,
        });
        html = rendered && rendered.html ? rendered.html : '';
      }
    } catch (e) {
      console.log(`[KanxueDemo] 帖子抓取异常: ${e}`);
    }

    if (typeof html === 'string' && html.length > 0) {
      const titleMatch = /<title[^>]*>([\s\S]*?)<\/title>/i.exec(html);
      if (titleMatch && titleMatch[1]) {
        threadTitle = decodeHtmlEntities(titleMatch[1]);
      }
      if (!threadTitle) {
        const h1Match = /<h1[^>]*>([\s\S]*?)<\/h1>/i.exec(html);
        if (h1Match && h1Match[1]) {
          threadTitle = decodeHtmlEntities(h1Match[1]);
        }
      }

      contentList.push(`目标地址: ${realUrl}`);
      contentList.push(`抓取时间: ${new Date().toLocaleString()}`);
      contentList.push('---');

      const paragraphRegex = /<p\b[^>]*>([\s\S]*?)<\/p>/gi;
      let pMatch;
      let paragraphCount = 0;
      while (
        (pMatch = paragraphRegex.exec(html)) !== null &&
        paragraphCount < 40
      ) {
        const text = decodeHtmlEntities(pMatch[1]);
        if (text.length > 1) {
          paragraphCount += 1;
          contentList.push(text);
        }
      }

      if (paragraphCount === 0) {
        contentList.push('未能从页面提取到段落，请在内置 Chromium 窗口中查看完整网页。');
      }
    } else {
      contentList.push('未能获取帖子正文（网络异常或触发拦截），请稍后重试。');
      contentList.push(`目标地址: ${realUrl}`);
    }

    // 永远保证返回的 title 非空。
    if (!threadTitle) {
      threadTitle = '看雪论坛帖子';
    }

    return {
      title: threadTitle,
      url: realUrl,
      type: 'fikushon',
      content: contentList,
    };
  }
}
