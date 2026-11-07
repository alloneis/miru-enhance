// ==MiruExtension==
// @name         爱看机器人 (Ikanbot)
// @version      v0.1.1
// @author       MiruDev
// @lang         zh
// @license      MIT
// @icon         https://www.ikanbot.com/resources/logo.svg
// @package      com.ikanbot
// @type         bangumi
// @webSite      https://www.ikanbot.com
// @description  爱看机器人影视聚合检索与多线路在线播放源解析 (支持 Cloudflare 盾交互通关与多线路版本分集)
// ==/MiruExtension==

const BASE_URL = 'https://www.ikanbot.com';
const DEFAULT_UA =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';

function cleanText(text) {
  if (!text) return '';
  return String(text)
    .replace(/<[^>]*>/g, '')
    .replace(/&nbsp;/g, ' ')
    .replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&#0*39;/g, "'")
    .replace(/\s+/g, ' ')
    .trim();
}

/**
 * 判断 HTML 是否包含 Cloudflare Managed Challenge / Turnstile / WAF 拦截特征
 */
function looksChallenged(html) {
  if (!html || typeof html !== 'string') return true;
  const s = html.toLowerCase();
  return (
    s.includes('challenges.cloudflare.com') ||
    s.includes('just a moment') ||
    s.includes('attention required') ||
    s.includes('cf-browser-verification') ||
    s.includes('turnstile') ||
    s.includes('_cf_chl_opt')
  );
}

/**
 * 逆向还原自 ikanbot 前端混淆代码 get_tks()
 * 基于 current_id 后四位数字计算 1~3 的偏移量，依次在 e_token 中截取 8 位字符并拼接
 */
function getTks(currentId, eToken) {
  if (!currentId || !eToken) return '';
  const idStr = String(currentId).trim();
  let tokenStr = String(eToken).trim();
  if (idStr.length < 4) return '';

  const suffix = idStr.substring(idStr.length - 4);
  const result = [];

  for (let i = 0; i < suffix.length; i++) {
    const num = parseInt(suffix[i], 10);
    if (isNaN(num)) continue;
    // 偏移量 1~3
    const offset = (num % 3) + 1;
    // 跳过 offset 个字符，提取后面 8 个字符
    const part = tokenStr.substring(offset, offset + 8);
    result.push(part);
    // 移除已处理的前缀
    tokenStr = tokenStr.substring(offset + 8);
  }

  return result.join('');
}

/**
 * 鲁棒解析各线路 resData（支持标准 JSON、双重转义字符串与 JS 对象字面量）
 */
function parseResData(raw) {
  if (!raw) return [];
  if (Array.isArray(raw)) return raw;
  if (typeof raw === 'object' && raw !== null) return [raw];
  if (typeof raw === 'string') {
    const s = raw.trim();
    if (!s) return [];
    try {
      const parsed = JSON.parse(s);
      if (Array.isArray(parsed)) return parsed;
      if (typeof parsed === 'object' && parsed !== null) return [parsed];
      if (typeof parsed === 'string') return parseResData(parsed);
    } catch (_) {}
    try {
      const evaluated = Function('"use strict"; return (' + s + ');')();
      if (Array.isArray(evaluated)) return evaluated;
      if (typeof evaluated === 'object' && evaluated !== null) return [evaluated];
    } catch (_) {}
  }
  return [];
}

export default class extends Extension {
  async load() {
    console.log('[Ikanbot] 爱看机器人扩展已就绪');
  }

  /**
   * 统一网络请求封装：支持普通请求、Cloudflare 盾拦截自动调起人机验证窗口通关
   */
  async _fetchHtml(url, options = {}) {
    const targetUrl = (url.startsWith('http://') || url.startsWith('https://'))
      ? url
      : `${BASE_URL}${url.startsWith('/') ? '' : '/'}${url}`;

    let html = '';
    try {
      html = await this.request(targetUrl, {
        headers: {
          'User-Agent': DEFAULT_UA,
          Referer: options.referer || BASE_URL,
          Accept: 'text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8',
        },
      });
    } catch (e) {
      console.log(`[Ikanbot] request 请求异常: ${e}`);
    }

    // 检查是否遭遇 Cloudflare 挑战
    if (looksChallenged(html)) {
      console.log('[Ikanbot] 检测到 Cloudflare 盾拦截，尝试调起客户端人机验证...');
      try {
        if (typeof this.solveCaptcha === 'function') {
          const res = await this.solveCaptcha(targetUrl, {
            title: '爱看机器人 Cloudflare 安全验证',
            baseSite: BASE_URL,
          });
          console.log(`[Ikanbot] 人机验证结果: ${res && res.success ? '成功' : '完成'}`);
        }
      } catch (err) {
        console.log(`[Ikanbot] solveCaptcha 忽略错误: ${err}`);
      }

      // 验证后再次请求页面
      try {
        html = await this.request(targetUrl, {
          headers: {
            'User-Agent': DEFAULT_UA,
            Referer: options.referer || BASE_URL,
          },
        });
      } catch (err2) {
        console.log(`[Ikanbot] 验证后重试 request 异常: ${err2}`);
      }

      // 如果仍未通过，尝试使用 browserRender 补底
      if (looksChallenged(html)) {
        try {
          console.log('[Ikanbot] 尝试使用 browserRender 渲染页面...');
          const rendered = await this.browserRender(targetUrl, {
            waitForSelector: options.waitForSelector || 'body',
            timeoutMs: 15000,
          });
          if (rendered && rendered.html) {
            html = rendered.html;
          }
        } catch (renderErr) {
          console.log(`[Ikanbot] browserRender 渲染失败: ${renderErr}`);
        }
      }
    }

    return html || '';
  }

  async latest(page) {
    const p = page || 1;
    const url = `${BASE_URL}/hot/index-tv-热门.html`;
    const html = await this._fetchHtml(url, { referer: BASE_URL, waitForSelector: '.media' });

    const items = this._parseMediaList(html);
    if (items.length === 0) {
      return [
        {
          title: '热门推荐',
          url: '/hot/index-tv-热门.html',
          cover: 'https://www.ikanbot.com/resources/logo.svg',
          update: '前往爱看机器人查看热门内容',
        },
      ];
    }
    return items;
  }

  async search(kw, page, filter) {
    const keyword = String(kw == null ? '' : kw).trim();
    if (!keyword) return [];

    const p = page || 1;
    const searchUrl = `${BASE_URL}/search?q=${encodeURIComponent(keyword)}${p > 1 ? `&p=${p}` : ''}`;
    console.log(`[Ikanbot] 搜索请求: ${searchUrl}`);

    const html = await this._fetchHtml(searchUrl, { referer: BASE_URL, waitForSelector: '.media' });
    const items = this._parseMediaList(html);
    if (items.length === 0) {
      items.push({
        title: `搜索结果: ${keyword}`,
        url: searchUrl,
        cover: 'https://www.ikanbot.com/resources/logo.svg',
        update: '未检索到在线线路',
      });
    }
    return items;
  }

  _parseMediaList(html) {
    const items = [];
    if (!html || typeof html !== 'string') return items;

    const mediaRegex = /<div\b[^>]*class=["'][^"']*media\b[^"']*["'][\s\S]*?<\/div>\s*<\/div>/gi;
    let match;
    const seen = new Set();

    while ((match = mediaRegex.exec(html)) !== null) {
      const block = match[0];

      // 提取标题与详情链接
      const titleMatch = /class=["'][^"']*title-text[^"']*["'][^>]*>([\s\S]*?)<\/a>/i.exec(block);
      const urlMatch = /href=["']([^"']*\/play\/[^"']*)["']/i.exec(block) ||
        /href=["']([^"']+)["'][^>]*class=["'][^"']*title-text/i.exec(block) ||
        /class=["'][^"']*cover-link[^"']*["'][^>]*href=["']([^"']+)["']/i.exec(block);

      if (!titleMatch || !urlMatch) continue;

      const title = cleanText(titleMatch[1]);
      let relUrl = urlMatch[1].trim();
      if (!relUrl) continue;
      if (!relUrl.startsWith('http://') && !relUrl.startsWith('https://')) {
        if (!relUrl.startsWith('/')) relUrl = `/${relUrl}`;
      }

      if (seen.has(relUrl)) continue;
      seen.add(relUrl);

      // 提取封面
      let cover = '';
      const coverMatch = /data-src=["']([^"']+)["']/i.exec(block) ||
        /src=["']([^"']+)["'][^>]*class=["'][^"']*cover/i.exec(block);
      if (coverMatch && !coverMatch[1].startsWith('data:image')) {
        cover = coverMatch[1].trim();
      }

      // 提取线路信息与更新状态
      let update = '';
      const labelMatch = /<span\b[^>]*class=["'][^"']*label\b[^"']*["'][^>]*>([\s\S]*?)<\/span>/i.exec(block);
      if (labelMatch) {
        update = cleanText(labelMatch[1]);
      }

      items.push({
        title,
        url: relUrl,
        cover: cover || 'https://www.ikanbot.com/resources/logo.svg',
        update: update || '多线路可播放',
      });
    }

    return items;
  }

  async detail(url) {
    const rawUrl = String(url == null ? '' : url).trim();
    const targetUrl = (rawUrl.startsWith('http://') || rawUrl.startsWith('https://'))
      ? rawUrl
      : `${BASE_URL}${rawUrl.startsWith('/') ? '' : '/'}${rawUrl}`;

    console.log(`[Ikanbot] 获取详情与解析播放源: ${targetUrl}`);
    let html = await this._fetchHtml(targetUrl, { referer: BASE_URL, waitForSelector: '#current_id' });

    // 1. 提取视频 ID
    let currentId = '';
    const idMatch = /id=["']current_id["']\s+value=["']([^"']+)["']/i.exec(html) ||
      /value=["']([^"']+)["']\s+id=["']current_id["']/i.exec(html);
    if (idMatch) {
      currentId = idMatch[1].trim();
    } else {
      const urlIdMatch = /\/play\/(\d+)/i.exec(targetUrl);
      if (urlIdMatch) currentId = urlIdMatch[1];
    }

    // 2. 提取 e_token
    let eToken = '';
    const tokenMatch = /id=["']e_token["']\s+value=["']([^"']+)["']/i.exec(html) ||
      /value=["']([^"']+)["']\s+id=["']e_token["']/i.exec(html);
    if (tokenMatch) {
      eToken = tokenMatch[1].trim();
    }

    // 3. 提取 mtype（电影为 1，电视剧为 2，默认 2）
    let mtype = '2';
    const mtypeMatch = /id=["']mtype["']\s+value=["']([^"']+)["']/i.exec(html) ||
      /value=["']([^"']+)["']\s+id=["']mtype["']/i.exec(html);
    if (mtypeMatch && mtypeMatch[1]) {
      mtype = mtypeMatch[1].trim();
    }

    // 4. 提取标题与描述
    let title = '影视播放';
    const titleMatch = /id=["']video_title["'][^>]*>([\s\S]*?)<\/h1>/i.exec(html) ||
      /<title>([\s\S]*?)<\/title>/i.exec(html);
    if (titleMatch) {
      title = cleanText(titleMatch[1]).replace(/-免费在线观看.*$/i, '').trim();
    }

    let desc = '';
    const descMatches = [];
    const metaRegex = /<h[23]\b[^>]*class=["'][^"']*meta\b[^"']*["'][^>]*>([\s\S]*?)<\/h[23]>/gi;
    let m;
    while ((m = metaRegex.exec(html)) !== null) {
      const t = cleanText(m[1]);
      if (t) descMatches.push(t);
    }
    if (descMatches.length > 0) {
      desc = descMatches.join('\n');
    }

    // 提取封面
    let cover = '';
    const coverMatch = /<img[^>]*class=["'][^"']*cover[^"']*["'][^>]*data-src=["']([^"']+)["']/i.exec(html);
    if (coverMatch) {
      cover = coverMatch[1].trim();
    }

    const episodes = [];

    // 5. 调用逆向算法计算 v_tks 并请求播放源 API
    if (currentId && eToken) {
      const vTks = getTks(currentId, eToken);
      console.log(`[Ikanbot] 逆向计算 Token 成功: ${vTks}`);

      const apiUrl = `${BASE_URL}/api/getResN?videoId=${encodeURIComponent(currentId)}&mtype=${encodeURIComponent(mtype)}&token=${encodeURIComponent(vTks)}`;
      let apiJsonStr = '';

      try {
        apiJsonStr = await this.request(apiUrl, {
          headers: {
            'User-Agent': DEFAULT_UA,
            Referer: targetUrl,
            Accept: 'application/json, text/javascript, */*; q=0.01',
            'X-Requested-With': 'XMLHttpRequest',
          },
        });
      } catch (apiErr) {
        console.log(`[Ikanbot] 请求播放源 API 失败: ${apiErr}`);
      }

      if (apiJsonStr) {
        try {
          const apiJson = typeof apiJsonStr === 'string' ? JSON.parse(apiJsonStr) : apiJsonStr;
          const list = apiJson && apiJson.data && Array.isArray(apiJson.data.list) ? apiJson.data.list : [];
          console.log(`[Ikanbot] 获得播放线路数: ${list.length}`);

          for (let i = 0; i < list.length; i++) {
            const lineItem = list[i];
            const subList = parseResData(lineItem.resData);
            if (!subList || subList.length === 0) continue;

            for (let j = 0; j < subList.length; j++) {
              const sub = subList[j];
              const rawFlag = sub.flag ? String(sub.flag).trim().toUpperCase() : '';
              const newName = sub.newName ? String(sub.newName).trim() : '';
              const lineIndex = i + 1;

              // 组合清晰的线路标题，支持区分重复线路与多语言/清晰度版本（如：线路 1 - TYM3U8 [国语]）
              let lineTitle = `线路 ${lineIndex}`;
              if (rawFlag) lineTitle += ` - ${rawFlag}`;
              if (newName && isNaN(newName)) lineTitle += ` [${newName}]`;

              const rawUrlData = String(sub.url || '').trim();
              if (!rawUrlData) continue;

              const epSegments = rawUrlData.split('#').filter(Boolean);
              const urls = [];

              for (let k = 0; k < epSegments.length; k++) {
                const seg = epSegments[k].trim();
                if (!seg) continue;
                const parts = seg.split('$');
                let epName = '';
                let epPlayUrl = '';

                if (parts.length >= 2) {
                  epName = parts[0].trim();
                  epPlayUrl = parts.slice(1).join('$').trim();
                } else {
                  epPlayUrl = parts[0].trim();
                  epName = `第 ${k + 1} 集`;
                }

                if (!epPlayUrl) continue;

                // 如果存在 newName（如 "国语"），且原始名称为 "HD" 等泛指名称，优化为包含版本名称
                let displayName = epName;
                if (newName && isNaN(newName)) {
                  if (epName.toUpperCase() === 'HD' || epName.toUpperCase() === 'BD' || epName === '正片') {
                    displayName = `${newName} (${epName})`;
                  } else if (!epName.includes(newName)) {
                    displayName = `${epName} [${newName}]`;
                  }
                }

                urls.push({
                  name: displayName,
                  url: epPlayUrl,
                });
              }

              if (urls.length > 0) {
                episodes.push({
                  title: `${lineTitle} (${urls.length} 集)`,
                  urls,
                });
              }
            }
          }
        } catch (parseErr) {
          console.log(`[Ikanbot] 解析播放源 JSON 异常: ${parseErr}`);
        }
      }
    } else {
      console.log(`[Ikanbot] 未提取到 currentId (${currentId}) 或 eToken (${eToken})`);
    }

    // 兜底保障：无论如何保证 episodes 数组非空
    if (episodes.length === 0) {
      episodes.push({
        title: '网页播放',
        urls: [
          {
            name: '前往爱看机器人网页观看',
            url: targetUrl,
          },
        ],
      });
    }

    return {
      title,
      cover: cover || 'https://www.ikanbot.com/resources/logo.svg',
      desc: desc || '爱看机器人多线路在线播放',
      episodes,
    };
  }

  async watch(url) {
    const targetUrl = String(url == null ? '' : url).trim();
    console.log(`[Ikanbot] 准备播放流地址: ${targetUrl}`);

    const isHls = targetUrl.includes('.m3u8') || targetUrl.includes('/m3u8');
    return {
      type: isHls ? 'hls' : 'mp4',
      url: targetUrl,
      headers: {
        'User-Agent': DEFAULT_UA,
        Referer: `${BASE_URL}/`,
      },
    };
  }
}
