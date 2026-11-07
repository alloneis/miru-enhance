// ==MiruExtension==
// @name         爱看机器人 (Ikanbot)
// @version      v0.1.0
// @author       MiruDev
// @lang         zh
// @license      MIT
// @icon         https://www.ikanbot.com/resources/logo.svg
// @package      com.ikanbot
// @type         bangumi
// @webSite      https://www.ikanbot.com
// @description  爱看机器人影视聚合检索与多线路在线播放源解析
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

export default class extends Extension {
  async load() {
    console.log('[Ikanbot] 爱看机器人扩展已就绪');
  }

  async latest(page) {
    const p = page || 1;
    const url = `${BASE_URL}/hot/index-tv-热门.html`;
    let html = '';
    try {
      html = await this.request(url, {
        headers: {
          'User-Agent': DEFAULT_UA,
          Referer: BASE_URL,
        },
      });
    } catch (e) {
      console.log(`[Ikanbot] latest 直接请求失败，尝试浏览器渲染: ${e}`);
      try {
        const rendered = await this.browserRender(url, { timeoutMs: 12000 });
        html = rendered && rendered.html ? rendered.html : '';
      } catch (err) {
        console.log(`[Ikanbot] latest browserRender 也失败: ${err}`);
      }
    }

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

    let html = '';
    try {
      html = await this.request(searchUrl, {
        headers: {
          'User-Agent': DEFAULT_UA,
          Referer: BASE_URL,
        },
      });
    } catch (e) {
      console.log(`[Ikanbot] search 请求失败，回退到 browserRender: ${e}`);
      try {
        const rendered = await this.browserRender(searchUrl, {
          waitForSelector: '.media',
          timeoutMs: 15000,
        });
        html = rendered && rendered.html ? rendered.html : '';
      } catch (err) {
        console.log(`[Ikanbot] browserRender 异常: ${err}`);
      }
    }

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

    let html = '';
    try {
      html = await this.request(targetUrl, {
        headers: {
          'User-Agent': DEFAULT_UA,
          Referer: BASE_URL,
        },
      });
    } catch (e) {
      console.log(`[Ikanbot] detail 请求失败，回退到 browserRender: ${e}`);
      try {
        const rendered = await this.browserRender(targetUrl, { timeoutMs: 15000 });
        html = rendered && rendered.html ? rendered.html : '';
      } catch (err) {
        console.log(`[Ikanbot] browserRender 失败: ${err}`);
      }
    }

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

    // 3. 提取标题与描述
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

    // 4. 调用逆向算法计算 v_tks 并请求播放源 API
    if (currentId && eToken) {
      const vTks = getTks(currentId, eToken);
      console.log(`[Ikanbot] 逆向计算 Token 成功: ${vTks}`);

      const apiUrl = `${BASE_URL}/api/getResN?videoId=${encodeURIComponent(currentId)}&mtype=2&token=${encodeURIComponent(vTks)}`;
      let apiJsonStr = '';

      try {
        apiJsonStr = await this.request(apiUrl, {
          headers: {
            'User-Agent': DEFAULT_UA,
            Referer: targetUrl,
            Accept: 'application/json, text/javascript, */*; q=0.01',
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
            let subList = [];
            try {
              subList = typeof lineItem.resData === 'string' ? JSON.parse(lineItem.resData) : lineItem.resData;
            } catch (_) {}

            if (subList && !Array.isArray(subList) && typeof subList === 'object') {
              subList = [subList];
            }
            if (!Array.isArray(subList)) continue;

            for (const sub of subList) {
              const flagName = sub.flag ? String(sub.flag).toUpperCase() : `线路 ${i + 1}`;
              const rawUrlData = String(sub.url || '');
              const epSegments = rawUrlData.split('#').filter(Boolean);
              const urls = [];

              for (const seg of epSegments) {
                const parts = seg.split('$');
                if (parts.length >= 2) {
                  const epName = parts[0].trim();
                  const epPlayUrl = parts[1].trim();
                  if (epPlayUrl) {
                    urls.push({
                      name: epName || `第 ${urls.length + 1} 集`,
                      url: epPlayUrl,
                    });
                  }
                } else if (parts.length === 1 && parts[0].trim()) {
                  urls.push({
                    name: `第 ${urls.length + 1} 集`,
                    url: parts[0].trim(),
                  });
                }
              }

              if (urls.length > 0) {
                episodes.push({
                  title: `${flagName} (${urls.length} 集)`,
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
    };
  }
}
