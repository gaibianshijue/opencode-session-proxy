# OpenCode 会话头本地代理

给沉浸式翻译这类**发不出自定义请求头**的浏览器扩展，在本地补上 OpenCode Go / Zen 必需的
`x-opencode-session`，让它们也能用上 OpenCode 的模型。

单文件、零依赖，只需要 Node.js。Windows 下自带一个图形界面，双击即可启动。

```
浏览器扩展 ──► 127.0.0.1:8787 本地代理 ──► opencode.ai/inference/go
                （补 x-opencode-session）
```

## 为什么需要

OpenCode 的 Go / Zen 接口要求每个请求都带 `x-opencode-session`，用来把同一段对话路由到同一处，
否则直接拒绝：

```json
{"type":"error","error":{"type":"MissingSessionID",
 "message":"Request is missing x-opencode-session and cannot be routed efficiently."}}
```

沉浸式翻译、DeepLX 客户端这类插件只能填 Base URL、Key 和模型，加不了自定义请求头，于是每个请求
都是 400。这个代理补上这个头，其余（路径、请求体、Authorization、流式 SSE）原样透传。

## 快速开始

### Windows：图形界面（推荐）

双击 **`启动 OpenCode 代理.bat`**，会打开一个窗口并自动启动代理：

- 顶部显示运行状态、当前会话 ID
- 「启动代理 / 停止」一键控制
- 「复制 API 地址」把 `http://127.0.0.1:8787/inference/go/v1` 放进剪贴板，直接粘到扩展里
- 「打开健康检查」「打开项目目录」
- 勾选「开机自动启动」后，登录 Windows 会自动起一个缩在托盘里的实例
- 关闭窗口只是缩到托盘，代理继续跑；要彻底退出用托盘菜单的「退出」

需要 Node.js 18+，界面本身用系统自带 PowerShell 的 WinForms，不装任何东西。

### 命令行

```powershell
node proxy.mjs
```

或者双击 `start.bat`。看到下面这段就是起来了：

```
OpenCode 会话头本地代理已启动
  监听:    http://127.0.0.1:8787
  上游:    https://opencode.ai
  会话:    fixed / ses_xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx
  客户端 API URL 填: http://127.0.0.1:8787/inference/go/v1
```

## 配置沉浸式翻译

设置 → 翻译服务 → 添加「OpenAI」或「自定义 AI」：

| 配置项 | 填什么 |
| --- | --- |
| API 接口地址 / Base URL | `http://127.0.0.1:8787/inference/go/v1` |
| API Key | 你的 OpenCode Key，代理只转发不落地 |
| 模型 | `deepseek-v4.1-flash`（或 `GET /v1/models` 里任一 `type: chat` 的 ID） |

- 地址末尾要带 `/v1`，扩展会自己拼 `/chat/completions`。
- 别填 `https://opencode.ai/...`，那样会绕过代理，还是 400。
- 用「自定义 AI」那类要求完整地址的入口时，填 `http://127.0.0.1:8787/inference/go/v1/chat/completions`。

## 验证

```powershell
# 健康检查，返回当前会话 ID
curl.exe http://127.0.0.1:8787/__health

# 模型列表：公开接口，200 说明链路正常
curl.exe http://127.0.0.1:8787/inference/go/v1/models

# 看看扩展实际发过来的头（凭证只显示长度和指纹）
curl.exe http://127.0.0.1:8787/__echo
```

判断标准：

| 扩展里的结果 | 含义 |
| --- | --- |
| 正常翻译 | 成功 |
| `400 MissingSessionID` | 请求没走代理：Base URL 写错或代理没启动 |
| `401 Invalid credential` | Key 不对，或扩展没把 Key 发出来（用 `/__echo` 看 `auth=`） |
| `403 EntitlementError` | 这个 Key 没有对应的 Go 订阅 / 额度 |

## 参数

用环境变量，不设就用默认值。

| 变量 | 默认 | 说明 |
| --- | --- | --- |
| `PORT` | `8787` | 监听端口 |
| `UPSTREAM` | `https://opencode.ai` | 上游地址 |
| `SESSION_MODE` | `fixed` | `fixed` 固定一个 ID（写进 `session.json`，重启不变）；`derive` 按 system + 首条用户内容派生，同一段文本复用同一 ID；`random` 每请求一个新 ID（缓存亲和性最差） |
| `OPENCODE_SESSION` | 空 | 直接指定会话 ID，优先于 `session.json` |
| `FORWARD_UA` | 空 | 覆盖发往上游的 UA；留空则原样转发客户端的 UA |
| `UPSTREAM_TIMEOUT_MS` | `300000` | 上游超时（毫秒） |

图形界面里改端口只需要改「端口」输入框再点启动。

## 目录结构

```
proxy.mjs                代理本体，单文件零依赖
gui.ps1                  Windows 图形界面（WinForms，走系统 PowerShell）
启动 OpenCode 代理.bat    双击打开图形界面
start.bat                控制台方式启动
session.json             自动生成的固定会话 ID（首次运行后出现）
```

## 常见问题

**为什么默认用固定会话 ID？**
上游按会话做缓存亲和，固定一个 ID 命中率最高、也最不容易被判定成异常流量。`derive` 模式适合
一个 Key 同时被多人/多用途共享时，把不同文本隔离开。`random` 每请求一个新 ID，缓存亲和最差，不建议。

**能同时开多个实例吗？**
换端口即可，比如图形界面里把端口改成 8788，扩展里同步改地址。

**会不会 429？**
会。Go 有 5 小时 / 每周 / 月度额度，用尽就是 429；另外上游端点偶发 `Endpoint is unavailable`，
等一会或换个模型再试。

## 风险提示

OpenCode Go 的官方定位是给 OpenCode 及同类**编码 agent** 用的，文档写明会监控「影响其他用户的
滥用流量」，把订阅额度用于翻译属于预期用途之外。这个代理只补一个必需的请求头、不改写任何内容，
但账号层面的风控风险请自行评估。

## License

MIT

## FAQ：双击 bat 没反应、窗口不出现

1. 先双击 诊断.bat，它会把控制台输出写到 .gui-diag.log 并打开给你看。
2. 若日志里有 ParserError：gui.ps1 的 UTF-8 BOM 丢了，用 PowerShell 重写并加 BOM。
3. 若**完全没有任何输出**：本机上某些终端安全软件会静默结束含套接字 API（如 TcpClient）的 PowerShell 脚本。本项目已规避这点（端口检测改为访问本地 /__health），请更新到最新代码。

