// ==MiruExtension==
// @name         Captcha & Human Verification Demo (人机验证交互演示)
// @version      v0.1.0
// @author       MiruDev
// @lang         all
// @license      MIT
// @icon         https://www.cloudflare.com/favicon.ico
// @package      demo.captcha.challenge
// @type         fikushon
// @webSite      https://nowsecure.nl
// @description  演示当遇到Cloudflare/WAF人机验证时，脚本将验证任务交给客户端弹窗由用户交互完成，并捕获最新Cookie继续请求
// ==/MiruExtension==

const CHALLENGE_SITE_BASE = 'https://nowsecure.nl/';
const CHALLENGE_ICON = 'https://www.cloudflare.com/favicon.ico';
const SOLVE_CAPTCHA_MARKER = 'solve_captcha';
const BUILTIN_BROWSER_MARKER = 'popup_builtin';
const SOLVE_CAPTCHA_TITLE = '请在弹出的窗口中完成人机验证';

const REQUEST_HEADERS = {
  'User-Agent':
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 ' +
    '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
  Accept: 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
};

function normalizeUrl(value) {
  const trimmed = String(value == null ? '' : value).trim();
  if (!trimmed) {
    return '';
  }
  if (/^https?:\/\//i.test(trimmed)) {
    return trimmed;
  }
  return CHALLENGE_SITE_BASE + trimmed.replace(/^\/+/, '');
}

function stripMarker(value) {
  const raw = String(value == null ? '' : value);
  const hashIndex = raw.lastIndexOf('#');
  return hashIndex >= 0 ? raw.substring(0, hashIndex) : raw;
}

function getMarker(value) {
  const raw = String(value == null ? '' : value);
  const hashIndex = raw.lastIndexOf('#');
  return hashIndex >= 0 ? raw.substring(hashIndex + 1) : '';
}

function looksChallengedByUrl(value) {
  const raw = String(value == null ? '' : value).toLowerCase();
  if (!raw) {
    return false;
  }
  return /cdn-cgi|challenge-platform|turnstile|__cf_chl|cf_chl_|geetest|recaptcha|challenge[=?#/]|slider/i.test(
    raw,
  );
}

function looksChallengedByHtml(value) {
  const source = typeof value === 'string' ? value.toLowerCase() : '';
  if (!source) {
    return false;
  }
  const markers = [
    'just a moment',
    'attention required',
    'verify you are human',
    'checking your browser',
    'enable javascript and cookies',
    'cf-browser-verification',
    'challenge-platform',
    'cf-chl-',
    '__cf_chl_',
    'g-recaptcha',
    'turnstile',
    'geetest',
    'nc-container',
    'slider captcha',
    '拖动滑块',
    '请完成验证',
  ];
  for (let i = 0; i < markers.length; i += 1) {
    if (source.indexOf(markers[i]) >= 0) {
      return true;
    }
  }
  return false;
}

function decodeHtmlEntities(value) {
  return String(value == null ? '' : value)
    .replace(/<br\s*\/?>/gi, '\n')
    .replace(/<[^>]*>/g, '')
    .replace(/&nbsp;/gi, ' ')
    .replace(/&amp;/gi, '&')
    .replace(/&lt;/gi, '<')
    .replace(/&gt;/gi, '>')
    .replace(/&quot;/gi, '"')
    .replace(/&apos;|&#0*39;/gi, "'")
    .replace(/&#x([0-9a-f]+);/gi, (match, hex) =>
      String.fromCharCode(parseInt(hex, 16)),
    )
    .replace(/&#(\d+);/g, (match, dec) => String.fromCharCode(parseInt(dec, 10)))
    .replace(/\s+/g, ' ')
    .trim();
}

function truncate(value, maxLength) {
  const source = String(value == null ? '' : value);
  const limit =
    typeof maxLength === 'number' && maxLength > 0 ? maxLength : 80;
  return source.length > limit
    ? source.substring(0, limit) + '…'
    : source;
}

function buildSearchUrl(kw) {
  const keyword =
    String(kw == null ? '' : kw).trim() || 'cloudflare challenge';
  return `https://nowsecure.nl/search?q=${encodeURIComponent(keyword)}`;
}

function extractSearchItems(html, keyword, searchUrl, verified, cookies) {
  const items = [];
  const source = typeof html === 'string' ? html : '';
  const anchorRegex =
    /<a\b[^>]*href\s*=\s*["']([^"']+)["'][^>]*>([\s\S]*?)<\/a>/gi;

  let match;
  while ((match = anchorRegex.exec(source)) !== null && items.length < 12) {
    const url = normalizeUrl(match[1]);
    const title = decodeHtmlEntities(match[2]);
    if (!url || !title) {
      continue;
    }
    items.push({
      title: title,
      url: url,
      update: verified
        ? '已验证通过 · 使用最新 Cookie 抓取'
        : '挑战检测结果',
      cover: CHALLENGE_ICON,
    });
  }

  if (items.length === 0) {
    items.push({
      title: `人机验证搜索: ${keyword}`,
      url: searchUrl,
      update: verified
        ? `验证成功，捕获 Cookie: ${truncate(cookies, 48)}`
        : '若被 WAF 拦截将自动唤起客户端验证',
      cover: CHALLENGE_ICON,
    });
  }
  return items;
}

export default class extends Extension {
  async load() {
    console.log('[CaptchaDemo] 人机验证挑战演示扩展已加载');
  }

  async latest(page) {
    return [
      {
        title: 'Cloudflare Challenge Test (Cloudflare 人机验证挑战)',
        url: CHALLENGE_SITE_BASE,
        update: '直接请求触发 5 秒盾 / WAF 拦截，自动唤起客户端验证弹窗',
        cover: CHALLENGE_ICON,
      },
      {
        title: 'Slider Captcha Test (滑块验证挑战)',
        url: 'https://nowsecure.nl/?challenge=slider',
        update: '滑块 / 行为式验证 (Geetest 等) 示例',
        cover: CHALLENGE_ICON,
      },
      {
        title: 'Turnstile Challenge Test (Turnstile 无感验证)',
        url: 'https://nowsecure.nl/?challenge=turnstile',
        update: 'Cloudflare Turnstile 无感人机验证示例',
        cover: CHALLENGE_ICON,
      },
    ];
  }

  async search(kw, page, filter) {
    const keyword = String(kw == null ? '' : kw).trim() || 'cloudflare challenge';
    const searchUrl = buildSearchUrl(keyword);
    console.log(`[CaptchaDemo] 搜索请求: "${keyword}" -> ${searchUrl}`);

    let html = '';
    try {
      html = await this.request(searchUrl, { headers: REQUEST_HEADERS });
    } catch (e) {
      console.log(`[CaptchaDemo] 搜索请求失败: ${e}`);
    }

    let verified = false;
    let cookies = '';
    if (looksChallengedByUrl(searchUrl) || looksChallengedByHtml(html)) {
      console.log('[CaptchaDemo] 检测到人机验证拦截，正在委托客户端交互验证...');
      try {
        const result = await this.solveCaptcha(searchUrl, {
          title: SOLVE_CAPTCHA_TITLE,
          finishUrlKeyword: '',
        });
        const success = Boolean(result && result.success);
        verified = success;
        cookies = success && result.cookies ? String(result.cookies) : '';
        if (verified) {
          console.log(
            `[CaptchaDemo] 验证成功，已同步 Cookie: ${cookies || '(空)'}`,
          );
          try {
            html = await this.request(searchUrl, { headers: REQUEST_HEADERS });
          } catch (e) {
            console.log(`[CaptchaDemo] 验证后重试搜索失败: ${e}`);
            html = '';
          }
        }
      } catch (e) {
        console.log(`[CaptchaDemo] 客户端验证调用失败: ${e}`);
      }
    }

    return extractSearchItems(html, keyword, searchUrl, verified, cookies);
  }

  async detail(url) {
    const targetUrl =
      normalizeUrl(stripMarker(String(url == null ? '' : url))) ||
      CHALLENGE_SITE_BASE;
    return {
      title: '人机验证挑战演示',
      cover: CHALLENGE_ICON,
      desc:
        `目标地址: ${targetUrl}\n\n` +
        '当直接请求遭遇 Cloudflare / WAF 拦截时，本扩展会自动把验证任务委托给客户端：' +
        'Windows 上弹出 WebView2 窗口，其他平台弹出 InAppWebView 对话框；' +
        '用户完成验证后，客户端捕获并同步最新 Cookie，脚本随即使用新 Cookie 继续抓取内容。',
      episodes: [
        {
          title: '直接请求 (带人机探测)',
          urls: [
            {
              name: '直接请求 (带人机探测)',
              url: targetUrl,
            },
          ],
        },
        {
          title: '客户端交互验证 (Solve Captcha)',
          urls: [
            {
              name: '客户端交互验证 (Solve Captcha)',
              url: `${targetUrl}#${SOLVE_CAPTCHA_MARKER}`,
            },
          ],
        },
        {
          title: '内置浏览器免登完整渲染',
          urls: [
            {
              name: '内置浏览器免登完整渲染',
              url: `${targetUrl}#${BUILTIN_BROWSER_MARKER}`,
            },
          ],
        },
      ],
    };
  }

  async watch(targetUrl) {
    const rawTarget = String(targetUrl == null ? '' : targetUrl);
    const marker = getMarker(rawTarget);
    const realUrl =
      normalizeUrl(stripMarker(rawTarget)) || CHALLENGE_SITE_BASE;
    const forceSolve = marker === SOLVE_CAPTCHA_MARKER;
    const openBuiltin = marker === BUILTIN_BROWSER_MARKER;

    console.log(
      `[CaptchaDemo] watch 请求: ${realUrl}${marker ? '#' + marker : ''}`,
    );

    if (openBuiltin) {
      try {
        if (typeof this.openBrowser === 'function') {
          await this.openBrowser(realUrl, { external: false });
          console.log('[CaptchaDemo] 已在内置 Chromium 窗口打开完整页面');
        }
      } catch (e) {
        console.log(`[CaptchaDemo] 打开内置浏览器失败: ${e}`);
      }
    }

    const contentList = [];
    contentList.push(`目标地址: ${realUrl}`);
    contentList.push(`请求时间: ${new Date().toLocaleString()}`);

    let html = '';
    let verified = false;
    let cookies = '';

    // 1. 先直接请求目标页面。
    try {
      html = await this.request(realUrl, { headers: REQUEST_HEADERS });
    } catch (e) {
      console.log(`[CaptchaDemo] 直接请求失败: ${e}`);
      html = '';
    }

    // 2. 根据 URL 标记或页面内容特征检测是否触发人机验证。
    const challenged =
      forceSolve ||
      looksChallengedByUrl(realUrl) ||
      looksChallengedByHtml(html);

    if (challenged) {
      console.log('[CaptchaDemo] 检测到人机验证，正在委托客户端交互验证...');
      try {
        const result = await this.solveCaptcha(realUrl, {
          title: SOLVE_CAPTCHA_TITLE,
          finishUrlKeyword: '',
        });
        const success = Boolean(result && result.success);
        verified = success;
        cookies = success && result.cookies ? String(result.cookies) : '';
        if (verified) {
          contentList.push('✅ 客户端交互验证完成，最新 Cookie 已同步');
          if (cookies) {
            contentList.push(`捕获 Cookie: ${cookies}`);
          }
          // 3. 使用同步后的最新 Cookie 重新抓取内容。
          try {
            html = await this.request(realUrl, { headers: REQUEST_HEADERS });
          } catch (e) {
            console.log(`[CaptchaDemo] 验证后重试请求失败: ${e}`);
            html = '';
          }
        } else {
          contentList.push('❌ 验证未完成或失败，返回占位内容');
        }
      } catch (e) {
        console.log(`[CaptchaDemo] 客户端验证调用失败: ${e}`);
        contentList.push(`⚠️ 客户端验证调用失败: ${e}`);
      }
    }

    // 4. 从最终 HTML 提取标题与段落。
    let pageTitle = '';
    if (typeof html === 'string' && html.length > 0) {
      const titleMatch = /<title[^>]*>([\s\S]*?)<\/title>/i.exec(html);
      if (titleMatch && titleMatch[1]) {
        pageTitle = decodeHtmlEntities(titleMatch[1]);
      }
      if (!pageTitle) {
        const h1Match = /<h1[^>]*>([\s\S]*?)<\/h1>/i.exec(html);
        if (h1Match && h1Match[1]) {
          pageTitle = decodeHtmlEntities(h1Match[1]);
        }
      }

      contentList.push('---');
      const paragraphRegex = /<p\b[^>]*>([\s\S]*?)<\/p>/gi;
      let pMatch;
      let paragraphCount = 0;
      while (
        (pMatch = paragraphRegex.exec(html)) !== null &&
        paragraphCount < 30
      ) {
        const text = decodeHtmlEntities(pMatch[1]);
        if (text.length > 1) {
          paragraphCount += 1;
          contentList.push(text);
        }
      }
      if (paragraphCount === 0) {
        contentList.push(
          '未从页面提取到段落内容，请在弹窗或内置浏览器中查看完整页面。',
        );
      }
    } else {
      contentList.push('---');
      contentList.push(
        '未能获取目标页面内容（网络异常或仍被拦截），请稍后重试。',
      );
    }

    // 永远保证返回的 title 非空。
    if (!pageTitle) {
      pageTitle = verified ? '人机验证挑战演示 (已通过验证)' : '人机验证挑战演示';
    }

    return {
      title: pageTitle,
      url: realUrl,
      type: 'fikushon',
      content: contentList,
    };
  }
}
