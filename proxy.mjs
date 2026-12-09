#!/usr/bin/env node
/**
 * OpenCode 会话头本地代理
 * ---------------------------------------------------------------
 * 作用：给不支持自定义请求头的客户端（如沉浸式翻译）补上 OpenCode Go/Zen
 *      要求但浏览器扩展发不出来的 `x-opencode-session` 请求头，其余内容原样透传。
 *
 * 用法：
 *   node proxy.mjs
 *   然后在客户端里把 API URL 填成：http://127.0.0.1:8787/inference/go/v1
 *
 * 环境变量（都可以不设）：
 *   PORT                监听端口，默认 8787
 *   UPSTREAM            上游地址，默认 https://opencode.ai
 *   SESSION_MODE        fixed（默认）| derive | random
 *                       fixed  : 一个固定的会话 ID，写进 session.json，重启不变
 *                       derive : 按 system + 首条 user 内容哈希派生，同一批文本复用同一 ID
 *                       random : 每个请求一个新 ID（不推荐，缓存亲和性最差）
 *   OPENCODE_SESSION    直接指定会话 ID，填了就不读 session.json
 *   SESSION_FILE        会话 ID 持久化文件路径
 *   FORWARD_UA          覆盖发往上游的 User-Agent（留空=原样转发客户端的 UA）
 *   UPSTREAM_TIMEOUT_MS 上游超时，默认 300000（5 分钟）
 *
 * 本地接口：
 *   GET /__health       健康检查，返回当前会话 ID 与上游地址
 */

import http from 'node:http';
import https from 'node:https';
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));

const cfg = {
  port: Number(process.env.PORT || 8787),
  host: '127.0.0.1',
  upstream: (process.env.UPSTREAM || 'https://opencode.ai').replace(/\/+$/, ''),
  sessionMode: (process.env.SESSION_MODE || 'fixed').toLowerCase(),
  forcedSession: process.env.OPENCODE_SESSION || '',
  sessionFile: process.env.SESSION_FILE || path.join(HERE, 'session.json'),
  forwardUA: process.env.FORWARD_UA || '',
  timeoutMs: Number(process.env.UPSTREAM_TIMEOUT_MS || 300000),
  maxBodyBytes: 32 * 1024 * 1024,
};

// 逐跳头，不转发
const HOP_BY_HOP = new Set([
  'connection', 'keep-alive', 'proxy-authenticate', 'proxy-authorization',
  'te', 'trailer', 'transfer-encoding', 'upgrade',
]);

// ---------------------------------------------------------------------------
// 会话 ID
// ---------------------------------------------------------------------------

const newSessionId = () => 'ses_' + crypto.randomBytes(16).toString('hex');

function loadFixedSession() {
  if (cfg.forcedSession) return cfg.forcedSession.trim();
  try {
    const raw = JSON.parse(fs.readFileSync(cfg.sessionFile, 'utf8'));
    if (typeof raw.sessionId === 'string' && raw.sessionId.trim()) return raw.sessionId.trim();
  } catch {
    /* 文件不存在或损坏：下面新建 */
  }
  const id = newSessionId();
  try {
    fs.writeFileSync(cfg.sessionFile, JSON.stringify({ sessionId: id }, null, 2) + '\n', 'utf8');
  } catch (err) {
    console.warn(`[warn] 会话 ID 写盘失败（不影响本次运行，重启后会换新 ID）：${err.message}`);
  }
  return id;
}

const fixedSession = cfg.sessionMode === 'fixed' ? loadFixedSession() : '';

function deriveSession(bodyBuffer) {
  let anchor = '';
  try {
    const body = JSON.parse(bodyBuffer.toString('utf8'));
    if (body && typeof body === 'object') {
      if (typeof body.system === 'string') anchor += body.system;
      else if (Array.isArray(body.system)) anchor += body.system.map(String).join('\n');
      if (Array.isArray(body.messages)) {
        const firstUser = body.messages.find((m) => m && m.role === 'user');
        if (firstUser) {
          anchor += '\n' + (typeof firstUser.content === 'string'
            ? firstUser.content
            : JSON.stringify(firstUser.content));
        }
      }
    }
  } catch {
    /* 不是 JSON：走随机 */
  }
  if (!anchor.trim()) return newSessionId();
  return 'ses_' + crypto.createHash('sha256').update(anchor).digest('hex').slice(0, 32);
}

function pickSession(req, bodyBuffer) {
  const fromClient = req.headers['x-opencode-session'];
  if (typeof fromClient === 'string' && fromClient.trim()) {
    return { id: fromClient.trim(), source: 'client' };
  }
  if (cfg.sessionMode === 'random') return { id: newSessionId(), source: 'random' };
  if (cfg.sessionMode === 'derive') return { id: deriveSession(bodyBuffer), source: 'derive' };
  return { id: fixedSession, source: 'fixed' };
}

// ---------------------------------------------------------------------------
// 请求处理
// ---------------------------------------------------------------------------

function corsHeaders(req) {
  const requested = req.headers['access-control-request-headers'];
  return {
    'access-control-allow-origin': '*',
    'access-control-allow-methods': 'GET, POST, OPTIONS',
    'access-control-allow-headers': requested || '*',
    'access-control-max-age': '86400',
  };
}

function readBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    req.on('data', (chunk) => {
      size += chunk.length;
      if (size > cfg.maxBodyBytes) {
        reject(new Error('请求体超过本地限制'));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => resolve(Buffer.concat(chunks)));
    req.on('error', reject);
  });
}

function sendJson(res, status, payload, extraHeaders = {}) {
  const data = Buffer.from(JSON.stringify(payload), 'utf8');
  res.writeHead(status, {
    'content-type': 'application/json; charset=utf-8',
    'content-length': String(data.length),
    ...extraHeaders,
  });
  res.end(data);
}

/** 只记录凭证指纹，不落原文：头名 + 长度 + sha256 前 10 位 */
function authFingerprint(req) {
  const h = req.headers;
  const name = h['authorization'] ? 'authorization' : h['api-key'] ? 'api-key' : h['x-api-key'] ? 'x-api-key' : null;
  if (!name) return 'none';
  const token = String(h[name]).trim().replace(/^bearer\s+/i, '');
  const sha = crypto.createHash('sha256').update(token).digest('hex').slice(0, 10);
  return `${name} len=${token.length} sha=${sha}`;
}

function buildUpstreamHeaders(req, sessionId, bodyLength) {
  const out = {};
  for (const [key, value] of Object.entries(req.headers)) {
    const lower = key.toLowerCase();
    if (HOP_BY_HOP.has(lower)) continue;
    if (lower === 'host' || lower === 'content-length') continue;
    // 不向上游要压缩，保证流式字节原样可读
    if (lower === 'accept-encoding') continue;
    out[key] = value;
  }
  out['x-opencode-session'] = sessionId;
  if (bodyLength > 0) out['content-length'] = String(bodyLength);
  if (cfg.forwardUA) out['user-agent'] = cfg.forwardUA;
  return out;
}

async function handle(req, res) {
  const startedAt = Date.now();
  const cors = corsHeaders(req);

  if (req.method === 'OPTIONS') {
    res.writeHead(204, cors);
    res.end();
    return;
  }

  if (req.url === '/__health' || req.url === '/healthz') {
    sendJson(res, 200, {
      ok: true,
      upstream: cfg.upstream,
      sessionMode: cfg.sessionMode,
      session: cfg.sessionMode === 'fixed' ? fixedSession : '(per-request)',
      baseUrlHint: `http://${cfg.host}:${cfg.port}/inference/go/v1`,
    }, cors);
    return;
  }

  let body = Buffer.alloc(0);
  if (req.method !== 'GET' && req.method !== 'HEAD') {
    try {
      body = await readBody(req);
    } catch (err) {
      sendJson(res, 413, { error: { type: 'proxy_error', message: err.message } }, cors);
      return;
    }
  }

  if (req.url === '/__echo' || req.url === '/__debug') {
    const redacted = {};
    for (const [k, v] of Object.entries(req.headers)) {
      redacted[k] = /authorization|api-key|^cookie$/i.test(k) ? `*** (${String(v).length} chars)` : v;
    }
    sendJson(res, 200, {
      method: req.method,
      url: req.url,
      auth: authFingerprint(req),
      headers: redacted,
      bodyBytes: body.length,
      bodyPreview: body.length ? body.toString('utf8').slice(0, 400) : '',
    }, cors);
    return;
  }

  const { id: sessionId, source } = pickSession(req, body);
  const target = new URL(req.url, cfg.upstream);
  const headers = buildUpstreamHeaders(req, sessionId, body.length);
  const transport = target.protocol === 'http:' ? http : https;

  const upstreamReq = transport.request(
    {
      protocol: target.protocol,
      hostname: target.hostname,
      port: target.port || (target.protocol === 'http:' ? 80 : 443),
      method: req.method,
      path: target.pathname + target.search,
      headers,
      timeout: cfg.timeoutMs,
    },
    (upstreamRes) => {
      const outHeaders = { ...cors };
      for (const [key, value] of Object.entries(upstreamRes.headers)) {
        const lower = key.toLowerCase();
        if (lower === 'transfer-encoding' || lower === 'connection' || lower === 'keep-alive') continue;
        outHeaders[key] = value;
      }
      res.writeHead(upstreamRes.statusCode || 502, outHeaders);
      if (typeof res.flushHeaders === 'function') res.flushHeaders();
      upstreamRes.pipe(res);

      upstreamRes.on('end', () => {
        const ms = Date.now() - startedAt;
        const flag = (upstreamRes.statusCode || 0) >= 400 ? '[warn]' : '[ok]';
        console.log(`${flag} ${req.method} ${req.url} -> ${upstreamRes.statusCode} ${ms}ms session=${source} auth=${authFingerprint(req)}`);
      });
      upstreamRes.on('error', (err) => {
        console.error(`[error] 上游响应中断：${err.message}`);
        res.destroy();
      });
    },
  );

  upstreamReq.on('timeout', () => {
    console.error(`[error] 上游 ${cfg.timeoutMs}ms 无响应，已中断`);
    upstreamReq.destroy(new Error('上游超时'));
  });

  upstreamReq.on('error', (err) => {
    if (res.headersSent) {
      res.destroy();
      return;
    }
    console.error(`[error] 连接上游失败：${err.message}`);
    sendJson(res, 502, {
      error: { type: 'proxy_error', message: `无法连接上游 ${cfg.upstream}：${err.message}` },
    }, cors);
  });

  if (body.length > 0) upstreamReq.write(body);
  upstreamReq.end();
}

// ---------------------------------------------------------------------------
// 启动
// ---------------------------------------------------------------------------

const server = http.createServer((req, res) => {
  handle(req, res).catch((err) => {
    console.error(`[error] 未捕获异常：${err && err.message}`);
    if (!res.headersSent) {
      sendJson(res, 500, { error: { type: 'proxy_error', message: String(err && err.message) } });
    } else {
      res.destroy();
    }
  });
});

server.keepAliveTimeout = 65_000;
server.headersTimeout = 66_000;

server.on('error', (err) => {
  if (err.code === 'EADDRINUSE') {
    console.error(`[fatal] 端口 ${cfg.port} 已被占用，换个端口再启动：set PORT=8788 && node proxy.mjs`);
  } else {
    console.error(`[fatal] ${err.message}`);
  }
  process.exit(1);
});

server.listen(cfg.port, cfg.host, () => {
  console.log('OpenCode 会话头本地代理已启动');
  console.log(`  监听:    http://${cfg.host}:${cfg.port}`);
  console.log(`  上游:    ${cfg.upstream}`);
  console.log(`  会话:    ${cfg.sessionMode}${cfg.sessionMode === 'fixed' ? ' / ' + fixedSession : ''}`);
  console.log(`  客户端 API URL 填: http://${cfg.host}:${cfg.port}/inference/go/v1`);
  console.log(`  健康检查: http://${cfg.host}:${cfg.port}/__health`);
  console.log('  停止: Ctrl+C');
});

for (const sig of ['SIGINT', 'SIGTERM']) {
  process.on(sig, () => {
    console.log('\n正在退出…');
    server.close(() => process.exit(0));
    setTimeout(() => process.exit(0), 1500).unref();
  });
}
