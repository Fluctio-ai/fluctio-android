# fluctio gateway HTTP API 契约（安卓客户端视角）

- 反推自 `fluctio` dev 分支 `internal/setup/server.go`（路由注册）+ `internal/setup/handlers*.go` + `internal/auth/auth.go` + `internal/agent/loop.go`，2026-09-29。
- 本文档是 fluctio-android 的**唯一事实源**：端点失配先改这里再改码。标注 `待补` 的字段在实现对应功能时读 handler 补全。

## 0. 通用约定

- 基址：用户配置（如 `https://<domain>`），本地默认 `http://127.0.0.1:18953`。
- 全部 JSON（除文件上传/下载/SSE）。
- 错误形状统一为 `{"ok": false, "error": "<msg>"}`；chat/stream 早退路径是裸 `{"error": "<msg>"}`——**客户端解析错误时两种都要认**。
- 时间戳：Unix 毫秒（`int64`）。
- 路由使用 Go 1.22 method+path 风格；`{id}` 为路径段。

## 1. 认证

**主路径（APP 采用）：cookie session。**

- `POST /api/login` 成功后 `Set-Cookie: fluctio_session=<sid>`（HTTPS 下带 `Secure; HttpOnly`）。后续所有请求带该 cookie 即可，`internal/auth/auth.go` 的 `extract()` 优先读 cookie。
- 客户端持久化：将 sid 存加密存储（Keystore），启动时恢复为 cookie。session 可能被服务端撤销（改密/登出全部设备）→ 收到 401 即回登录屏。
- 限流：按 IP+登录名，超限 `429 {"error": "too many attempts; retry in a few minutes"}`。

**备用路径：Bearer apikey。**

- `Authorization: Bearer fc_...`，对 `apikeys` 表校验，可有 per-agent ACL（`agent_scope`）。程序化访问用；APP 不作主登录。

**query `?token=` 例外**（仅 3 处，其余必须 header/cookie）：
- `GET /api/agents/*/files*`、`GET /api/agents/*/system-files/*`、`GET /api/chat/subscribe`。

## 2. 探活与状态

| 端点 | 说明 |
|---|---|
| `GET /healthz` `/livez` `/readyz` | 无鉴权，200 `ok` 文本。**APP 连通性测试用这个** |
| `GET /api/status` | optionalAuth；onboard 状态等（形状待补，登录前界面分支用） |
| `POST /api/onboard` | 首次设置（自部署已有实例无需） |

## 3. 登录态与账号

| 端点 | Body / 响应 |
|---|---|
| `POST /api/login` | req `{"login": "...", "password": "..."}` → `200 {"ok":true,"user":{...}}` + Set-Cookie；`401` 凭证错；`429` 限流 |
| `POST /api/logout` | 吊销 session + 清 cookie → `{"ok":true}` |
| `GET /api/me` | → `{ok, user, authMethod, deployMode("self-hosted"\|"hosted")}`；user 含 `avatarURL`（可缓存图片 URL 而非 base64） |
| `PUT /api/me` | `{"displayName": ...}` 待补 |
| `POST /api/me/password` | 改密（待补；成功后会话吊销语义注意） |
| `GET/POST /api/me/avatar` | 头像读/传（传 base64，上限 256KB） |
| `POST /api/push/devices` `DELETE /api/push/devices/{token}` | APNS 设备注册（安卓不用） |

## 4. 发消息（核心）

### `POST /api/chat/stream` — SSE 流式（APP 默认）

请求体（`chatRequest`，全字段）：

```json
{
  "agentId": "agt_xxx",        // 必填
  "sessionId": "web-ui",       // 空串 = 沿用当前；新会话传新 key
  "projectId": "",             // 可选；会话行不存在时作为归属项目的 hint，行存在后被服务端覆盖
  "message": "文本",
  "images": ["data:...|https://..."],   // 视觉直显内容（data URL / HTTPS URL）
  "imageUrls": [...],                    // 同 images，web 历史拼写，二者合并
  "attachments": [{"url":"data:...","name":"report.pdf"}], // 仅落 /workspace，不进视觉；name 作为文件名
  "params": {},                // 可选透传（如 lang）
  "rollbackPendingUser": false // true = 先丢弃上一条未应答 user 再追加（失败重发流程）
}
```

语义要点（`handlers.go:1304`）：

- 附件先物化进会话工作区，正文自动追加 `[Attached: /workspace/X]` 面包屑。
- 助理正文里的 `/workspace/<rel>`（image src 与链接 href）是**沙箱内路径**，不是网关 URL：客户端须重映射为 `/api/agents/<agentId>/files/<workspaceRoot><rel>`（逐段 URL 编码）。`workspaceRoot` = `GET /api/agents/{id}/files` 返回 `scopePrefixes` 的最浅一档（散聊 `sessions/<sid>/`，项目聊天 `projects/<pid>/`——沙箱挂载项目根、cwd 进会话子目录，`localfs.go` scopeDir；重映射出处 web `chat-markdown.tsx:249` urlTransform）。listing 未落地前的兜底猜 `sessions/<sid>/` 与 web 一致。
- **断连不杀 turn**：agent 跑在 detached ctx（45min 上限），断线重连后用 `GET /api/chat/subscribe?since=<seq>` 补齐。**客户端绝不因网络断开把 UI 置为"已停止"**。
- **同会话在飞 turn 不再被新发送取消**（2026-12-17 修正，`handlers.go:steerOrWaitActiveTurn`）：若该会话已有 web 在飞 turn，新的 `/api/chat/stream` 优先把消息（含图片）steer 折叠进当前回合，并在当前 SSE 上继续转发该回合剩余事件直到 `done`；若旧回合已发出 `done` 进入 post-turn（不再接收 steer）或仍在排队等 agent `turnMu`，则等旧回合结束后再启动本回合（排队串行，绝不 `cancelTurn`）。只有显式 `POST /api/chat/stop` 才取消在飞 turn。
- 每 30s 一条 `: ping` 注释行保活；`X-Accel-Buffering: no`。

**SSE 线协议**：

```
id: 42
data: {"seq":42,"type":"content_delta","data":{"delta":"增量文本"}}
```

- 只有 `id:` 行 + `data:` 行（**无 `event:` 行**），载荷是 JSON。
- `seq` 同时在 `id:` 行与 JSON 内（fetch 解析器与并行 subscribe 去重用）。

**事件类型表**（data 形状反推自 `agent/loop.go` 各 `emitEvent` 调用点）：

| type | data 形状 | 客户端处理 |
|---|---|---|
| `content_delta` | `{"delta":"..."}` | 追加到进行中气泡。**seq=-1 且不持久化**（`loop.go:1206`）；subscribe 端点**不转发** delta（`handlers.go:1642`）——重连者收不到增量，靠最终 `content` 全文兜底 |
| `content` | `{"content":"全文"}` | 提交/替换当前流式气泡；**每轮 ReAct 迭代发一次**，多迭代 = 多个 content 段（`loop.go:3645`）。metadata 仅部分路径携带 |
| `tool_call` | `{"id","name","arguments"}` | 工具卡片区（`loop.go:3651`） |
| `tool_result` | `{"id","name","result","metadata"?}` | 按 id 配对工具卡（`loop.go:3891`） |
| `function` | — | 未观测到 wire 下发，忽略 |
| `auth_prompt` | `{"description","options":[{"cmd","label_zh","label_en"}]}`（`loop_auth.go:96`） | **持久化可回放**；应答 = 向在飞 turn steer 一条 `/yes` `/no` `/auto` `/yolo`（web 同款，`chat-screen.tsx:2553`） |
| `steer` | `{"content":"..."}`（`loop.go:2704`） | 插话回显；与本地乐观 steer 气泡按文本去重 |
| `session_title` | `{"sessionKey","title"}`（`memory.go:662`） | 更新会话列表标题 |
| `compaction_notice` | `{"content","before","after","retained_turns"}`（`loop.go:3316`） | 提示上下文压缩 |
| `reconnecting` | `{"attempt","backoffMs","reason"?}`（`loop.go:3311`） | LLM 层重连提示（从第 2 次重试起）；`reason:"rate_limit"` = 上游 429 退避，缺省 = 连接故障（web 据此把 pill 文案换成「限流」）。**不持久化**，重连回放不含它（`events.go:59`） |
| `turn_pending` | （内部信号） | **不下发到 wire**（handler 吞掉），无需处理 |
| `error` | `{"message":"..."}` | 错误提示 |
| `done` | 无 data | 结束本轮；agent 零输出时 handler 合成 `error: "agent finished without emitting a response"` + 结束 |
| `rewind` | `{"beforeSeq":N}`（`handlers.go:2406-2416`） | **撤回广播**（2026-12-05 实现）：持久化进 session_events，subscribe 实时与 `?since=` 重放都下发；客户端把本地 `seq >= beforeSeq` 的条目全部裁掉（发起端已本地裁剪，重复收到幂等） |

另：subscribe 长连上还有 **legacy bus 帧**（`handlers.go:1666`）——`id:` 行缺失、载荷为 `{"text","parseMode"}`（无 `seq`/`type` 字段）。当前 web 端**直接忽略**无 `type` 的帧；实测载荷是其他 tab 的打字指示器（`"<uid>:<ts>-0; Typing..."`，高频广播），客户端必须同样忽略，否则 transcript 会被噪声刷屏。

### 其他发送/控制端点

| 端点 | 说明 |
|---|---|
| `POST /api/chat` | 同步版本，等回复完返回 `{"reply":"..."}`（调试/降级用） |
| `POST /api/chat/stop` | **显式停止**在飞 turn。body = chatRequest（只认 `agentId`+`sessionId`）。`200 {"stopped":true}` / `409 {"stopped":false}`（无在飞 turn）（`handlers.go:1261`） |
| `POST /api/chat/steer` | 向在飞 turn 插话。body = chatRequest（`agentId`+`sessionId`+`message`）。`200 {"buffered":true}` / `409 {"buffered":false}`——客户端收 409 回退为普通发送（`handlers.go:1181`）。注意：turn 发出 `done` 进入 post-turn 阶段后（`Session.CloseSteer`）会返回 409，回退走 `/api/chat/stream` 排队为下一回合，不会被吞掉 |
| `POST /api/chat/btw` | 主 turn 在飞时的**并发只读侧问**（btw）；响应是独立 SSE 流，帧格式与主 chat 流**不同**，见下方专节（`handlers.go:2644`） |
| `POST /api/chat/team/stream` | 多 agent team 流（P2+） |
| `GET /api/chat/subscribe?agentId=&sessionId=&since=` | 长连 SSE：重放 `seq>since` + 实时事件 + cron 异步回复（`handlers.go:1538`）。首帧 `: ok`；**`since` 缺省或 `-1` = 全量回放**（`ListSessionEventsSince(-1)` 的 `seq > -1` 匹配一切，`database.go:4699`；server.go 内注释自称 "live only, no replay" 与实现不符，2026-12-12 实测确认——客户端按 seq 去重，无副作用）；query 优先于 `Last-Event-ID` 头；回放后实时段按 `seq<=已发最大seq` 去重；`content_delta` 不转发；30s ping |
| `POST /api/chat/recall-feedback` | 召回质量反馈（待补） |

### `POST /api/chat/btw` — 侧问（2026-12-12 实现）

主 turn 在飞时的并发只读侧问：从该会话**已落定**的历史回答一个新问题，主 turn 照常运行。路由 `internal/setup/server.go:408`；handler `internal/setup/handlers.go:2644 handleChatBtw`（请求体 `btwRequest` `handlers.go:2607`）；agent 侧 `internal/agent/btw.go:84 RunBTW`。web 消费参考 `web/src/lib/api.ts:1362 btwChat`。

- 请求：body `{"agentId","sessionId","question"}`；`question`/`sessionId` trim 后不得为空。
- 响应 = **独立 SSE 流，帧格式与主 chat 流不同**——无 `id:` 行、无 `seq`、无 `data` 外壳，扁平 JSON：
  - `data: {"type":"delta","delta":"..."}` — 增量文本；
  - `data: {"type":"error","error":"..."}` — 终态失败；
  - `data: {"type":"done","answer":"..."}` — 终态成功，`answer` = 全文。**流截断未收到 `done` 视为失败**（web 同语义）。
  - 30s `: ping` keepalive 注释行，与主 chat 流一致。
- HTTP 错误（SSE 头之前）：`400` JSON 坏 / `question` 空 / `sessionId` 空；`401` 无凭据；`404` agent 不存在或非 owner；**`409` 该 agentId|sessionId 已有 btw 在跑**（`handlers.go:2616 beginBTW`）。SSE 开始后出错（如 session 不存在）→ `200` + `{"type":"error"}` 终帧。
- **abort = 客户端断开即取消**：响应绑定 `r.Context()`，断连服务端立即终止——与主 turn「断连≠Stop、detached 续跑」语义**相反**（btw 零持久化，断连续跑纯烧 token）。因此 btw 无重连/重锚，取消 = 关闭请求。
- **零持久化、零广播**：不进 history/transcript/session_events，subscribe 连接收不到任何帧；面板关闭 = 答案丢失（web BtwPanel 同语义）。
- 无能力探测：`GET /api/chat/btw` 走 catch-all → 404（`handlers_rewind_test.go:68` 固化，与 rewind 的 405 探测不同）。客户端不做探测，409 按侧问运行中报错处理。
- 语义边界：只读工具白名单（read_file/list_dir/get_time/web_search/web_fetch/memory_search/memory_fetch/knowledgebase_search(_raw)）；历史切到「最后一条已落定的 assistant 消息」（在途回复不泄漏）；上下文上限 60 条 / 48KB；不绕过主 turn 锁。

## 5. 会话管理

| 端点 | 说明 |
|---|---|
| `GET /api/chat/sessions?agentId=` | 当前 user 的 session 列表 → `{"sessions":[WebSession]}`。WebSession 字段（`session/manager.go:1179`）：`id`/`title`/`preview`/`createdAt`/`updatedAt`（unix ms）+ omitempty 的 `pinned`/`chatOnly`/`projectId`/`channel`/`accountId`/`chatId`/`thumbnailUrl`。**顺序即展示序：`pinned DESC → updatedAt DESC`**（服务端排好，客户端勿再重排；`store.ListSessions`）。agent 不存在 → `{"sessions":[]}`。`channel` 判定（2026-11-19 修订，原"非空且非 web 即只读"误伤 heartbeat）：**空 / `web` / `heartbeat` = 可 compose**（heartbeat 定时任务会话运行在自有通道、无 IM adapter 注册，compose 直接进入该会话，出处 `internal/cron/scheduler.go:340-344`；后端 POST /api/chat 无 channel 守卫，只读是客户端策略）；其余 channel（wechat/telegram/qq/feishu/discord/line/…真 IM、插件 manifest ID、`api`、`subagent`）= 只读渲染——app/web 的 compose 通道无法送达对端（web 现状 `chat-screen.tsx:1549`：`channel !== "web"` 一律只读，heartbeat 尚未跟进；只读 slash 白名单 help/status/usage/insights/version 例外）。未知 channel 按 IM 只读处理（宁保守） |
| `PUT /api/chat/sessions/{key}` | 重命名，body `{"agentId","title"}`（agentId 也可走 query）→ `{"ok":true}` |
| `DELETE /api/chat/sessions/{key}?agentId=` | 删除。有 fork 子会话 → `409 {"error":...,"code":"has_fork_children"}` |
| `PATCH /api/chat/sessions/{key}/project` | 移动到项目 `{"projectId":...}`（空=脱离） |
| `PATCH /api/chat/sessions/{key}/chat-only` | 仅聊天模式开关，body `{"agentId","chatOnly":bool}`（agentId 也可走 query）→ `{"ok":true}`（`handlers.go:2039`，owner-only） |
| `PATCH /api/chat/sessions/{key}/pin` | 置顶开关，body `{"agentId","pinned":bool}`（agentId 也可走 query）→ `{"ok":true}`（`handlers.go:2112`，owner-only）。纯展示元数据：每轮 SaveSession upsert 不触碰它，`pinned=true` 的会话在列表中置顶 |
| `POST /api/chat/sessions/fork` | 分叉，body `{"agentId","sourceSessionKey","forkSeq"}` → `{"sessionKey":...}`。`forkSeq` 含端点，按父会话**自身**归档的位置取 `[:forkSeq+1]`（`session.ParentPrefixMessages`，按位置而非 seq 值）；小于 0 钳到 0，所以前缀不可能为空；只继承一代（fork 的归档不含它继承来的前缀，再 fork 会丢掉上现代际）；子会话复制 `project_id`，标题为空 |
| `POST /api/chat/sessions/{key}/rewind` | **原地撤回到某条消息**（已实现，2026-12-05），语义见下方「rewind 端点」 |
| `GET /api/chat/history?agentId=&sessionId=&before=&limit=` | 历史消息（`handlers.go:handleChatHistory`）。`before`=earliestSeq 上翻一页（缺省=最新页）；`limit` 默认 50 上限 200。响应 `{"history":[...],"earliestSeq":n,"hasMore":bool,"latestEventSeq":n?,"turnInFlight":bool}`（`turnInFlight` 为 2026-12-17 新增：`agent.WebTurnInFlight` 进程级在飞注册表 ∨ 该会话已注册的 web stream，供刷新/重进/撤回重同步后恢复运行态与「对方正在输入」提示）。条目（`agent/loop.go:1838`）：user=`{role,content,timestamp,seq,imageUrls?,senderName?,senderChannel?,senderAvatarUrl?,senderId?}`（sender* 仅在 `senderName` 非空时随行——群聊第三方发言的元数据，`loop.go:2230-2241`；`senderChannel` 供共享身份会话在用户气泡渲染渠道角标，fluctio `7ffd5b5` 2026-12-19）；assistant=`{role,content?,toolCalls?:[{id,name,arguments}],metadata?,timestamp,seq}`；tool=`{role,content,name,toolCallId,timestamp,seq,metadata?}`；notice 条目带 `kind`（`turn_aborted_notice`\|`compaction_notice`）无 seq；fork 继承前缀 seq<0 |
| `GET /api/chat/todo?agentId=&sessionId=` | 读会话 todo.md → `{"items":[{"text","done","cancelled"?}],"raw"}`；文件缺失=空 items 非错误（`handlers.go:1701`） |
| `DELETE /api/chat/todo?agentId=&sessionId=` | 用户清除待办（2026-12-05 新增，web 进度面板的 dismiss）：把 todo.md 归档为同日 `todo.<TS>.cancelled.md` 快照后清空 live 文件 → `{"ok":true,"archived":bool}`（`handlers.go:handleChatTodoClear`，路由 `server.go:384`）。幂等：本就缺失/为空 = `archived:false` 的 ok；agent 不存在=404 |
| `GET /api/chats` | chat 列表（旧，分页 page/pageSize，含跨 agent 视图） |
| `POST /api/agents/{id}/projects` (+GET/PATCH/DELETE) | 项目 CRUD；GET → `{"projects":[{id,name,description,pinned,createdAt,updatedAt}]}`（`handlers_projects.go:71`，`pinned` 恒返回非 omitempty），**顺序即展示序：`pinned DESC → updatedAt DESC`**（`store.ListProjects`）；POST body `{"name","description"}`；PATCH 各字段可选（`{"name"?,"description"?,"pinned"?}`）：仅 `pinned` 的 PATCH 走单列 UPDATE、不 bump updatedAt（`handlers_projects.go:194`），混合 PATCH 走 read-modify-write（bump updatedAt，pinned 经此保留）；POST sessions 属于「项目内新聊天」路径 |

### `POST /api/chat/sessions/{key}/rewind` — 原地撤回（已实现）

**状态：后端已实现**（2026-12-05，fluctio `99290aa`/`51f925e`/`0434bcb`）。路由 `internal/setup/server.go:409`（owner + 可写会话守卫）；handler `internal/setup/handlers.go:2355 handleRewindSession`。

- 请求：body `{"agentId": "agt_xxx", "beforeSeq": <int>}`。`beforeSeq` = 要回到的那条 user 消息的 seq，**该条及其后全部撤除**（inclusive）。
- 响应：`200 {"ok": true, "removed": <n>}`（`removed` = 归档行裁撤数，仅供诊断）。
- 语义：
  - 删除该会话 `seq >= beforeSeq` 的**全部**归档消息——实现为软删除 tombstone，**seq 不复用**（`#seq-N` 深链 §8 与 fork 前缀不受影响）；之后 `GET /api/chat/history` 只返回 `seq < beforeSeq` 的行。
  - LLM 工作集从存活前缀重建，summary 水位降到 `beforeSeq-1`（`RewindWebChatSession` `loop.go:2421`）。
  - 不回退工具副作用：被删轮次里 agent 已执行的文件操作、记忆写入等保持不变。
  - 把会话裁空时（`beforeSeq` 覆盖全部消息），该会话从 `GET /api/chat/sessions` 列表**消失**（列表链 `handlers.go:1959` → `agent/loop.go:2277` → `session/manager.go:1431` → store 层只列有消息的会话，2026-12-12 实测确认）；客户端本地缓存可能残留幽灵条目直到下次列表刷新。
- 错误（形状同 §0）：
  - `400`：JSON 坏 / `agentId` 缺 / `beforeSeq` 负数 / 目标不是该会话自身的 live user 行（fork 继承前缀 seq<0 不可撤回）。
  - `401`：无凭据；`404`：会话或 agent 不存在。
  - `409`，`code: "turn_in_flight"`：该会话有回合在跑，先 `POST /api/chat/stop`。
  - `409`，`code: "has_fork_children"`：存在 fork 子会话依赖该前缀。
  - `500`，`code: "unsupported"`：file-backed dev 模式。
- 能力探测：`GET /api/chat/sessions/{key}/rewind` **显式注册**为 405 + `Allow: POST`（无需鉴权、无副作用，`server.go:414-417`，注释明确写给 mobile client）；客户端把 405 以外的任何结果（含 404/网络错）都按「不支持」处理。app 现行探测逻辑与此一致。
- 多端同步（已实现）：撤回成功后向 `session_events` 持久化一条 `rewind` 事件并 Publish 到 hub（`handlers.go:2406-2416`）。该会话的 subscribe 连接（实时与 `?since=` 重放 alike）会收到 `id:<seq>` + `data:{"seq":N,"type":"rewind","data":{"beforeSeq":M}}`——在线的其它端据此本地裁剪 transcript（移除 `seq >= beforeSeq` 的全部条目；发起端本地已先裁剪，重复收到幂等）。

新会话 key 约定：web 端生成 `s-<unix_ms>-<rand6>`（`chat/page.tsx:24`）；`web-ui` 是历史默认会话。`sessionId` 空串=沿用当前。

## 6. Agents

| 端点 | 说明 |
|---|---|
| `GET /api/agents` / `POST /api/agents` | 列表（`?all=true` 仅管理员）/ 创建。列表响应 `{"agents":[{id,name,description,model,avatarUrl,createdAt,userId,role}]}`（`handlers_agents.go:256`） |
| `GET/PUT/DELETE /api/agents/{id}` | 配置读/写/删（name/description/promptMode/guidance/mcpServers/kb/…）。**模型覆盖 = `"<provider名>/<模型id>"` 字符串**，写入 agent 作用域 `agents.defaults` 行（`handlers_agents.go:620`）；provider 段即 provider 行 `name`，后端按首个 `/` 前缀反查（`provider_models.go:64`、`scope.go:83`）；`""` 清除覆盖、回落系统默认（`handlers_agents.go:620-627`）。没有独立的 provider 字段 |
| `GET /api/agents/{id}/config` | 配置视图 |
| `GET /api/agents/{id}/tools/registered` | 活跃工具注册表（Tools 页勾选） |
| recall 系 | `GET/PUT .../recall-tuning`、`GET .../recall-events`、`POST .../recall-test` |
| IM 绑定 | `POST .../im-claim|im-unbind|im-rebind`、`GET .../im-claim/{channel}` |
| 文件 | `GET/POST/DELETE .../files*`、`GET .../files.zip`、`POST .../workspace/reveal`（self-hosted） |
| system-files | `GET/PUT/DELETE .../system-files/{name}` |
| 频道绑定 | `GET .../channels` + 各 IM 的 connect/status/retry/disconnect |
| usage | `GET .../usage`、`GET /api/usage`（管理员） |
| 模型 | `GET /api/models/builtin` → 对象 `{modelId:{contextWindow,maxTokens}}`（`handlers.go:709`，**不是数组**）；`POST /api/models/fetch`（global 表单）；`POST /api/agents/{id}/models/fetch` → `[{id,contextWindow,maxTokens}]`，上游不可达/不支持 501（`handlers.go:723`） |
| 上下文 | `GET .../compaction/preview` |

## 7. 知识库（KB）

端点组 `/api/agents/{id}/kb/*`（`handlers_kb.go`；形状见 `internal/kb/types.go`）：

**通用形状**
- `KBSource`：`{id, agent_id, title, source_type("text"|"url"|"file"), source_ref, entry_count, total_chars, created_at, updated_at, wiki_generated_at?, insights_generated_at?（深读已生成时间 = kb_article_insights.generated_at，未深读缺省；列表查询在 internal/kb/store.go:1024 ListSources 带出——app 文章列表行用它区分星星态）, type?("article"|"flash"|"todo"), status?(todo: pending/in_progress/done/cancelled), start_at?/end_at?(todo，RFC3339 必须带时区：写路径原样入库，读路径 internal/kb/store_types.go:60 parseRFC3339Ptr 用 time.Parse(time.RFC3339) 解析，无时区串写入后读回即丢弃), reminded_at?}`
- `KBEntry`：`{id, source_id, chunk_index, content}`（详情 = chunks 拼接）
- `KBBookmark`：`{id, agent_id, url, title, summary, content?, fetched_at?, source?, created_at, updated_at, promoted_to_article_id?}`
- `KBResult`：`{source_id, source_title, source_kind("kb"|"wiki"), content_type?("flash"|"todo"), chunk_index, content, snippet, rank}`

**文章（type=article，默认）**
| 端点 | 说明 |
|---|---|
| `GET /kb/sources` | 全类型混合列表 `KBSource[]`（上限 50，客户端按 `type` 过滤） |
| `POST /kb/ingest/text` `{title?, content}` | → `201 {source_id, chars}` |
| `POST /kb/ingest/url` `{url, title?}` | 抓取入库 |
| `DELETE /kb/sources/{sid}` | 删除（级联清 wiki 派生页） |
| `GET /kb/sources/{sid}/entries` | → `KBEntry[]` |
| `POST /kb/search` `{query, limit?}` | → `KBResult[]`（默认 5；向量召回可选） |
| `GET /kb/sources/{sid}/insights` | 深读 → `ArticleInsights{summary{core,topics[],chapters[]}, quotes[], actions[], sprouts, generated_at}` |
| `POST /kb/sources/{sid}/insights/generate` | LLM 生成深读并返回 |
| `GET /kb/stats` | `{source_count, entry_count, total_chars}` |

**闪记（flash）**
- `POST /kb/flash` `{content}` → `201 {source_id}`；命中去重 → `200 {deduped:true, existing_source_id, existing_title, reason}`
- `PATCH /kb/flash/{sid}` `{content}` → `{status:"updated"}`（重写重嵌）
- 列表复用 `GET /kb/sources` 过滤 `type=flash`

**待办（todo）**
- `POST /kb/todo` `{content, status?("pending"), start_at?, end_at?}` → `201 {source_id}` / 去重 200
- `GET /kb/todos?status=&due_within_hours=` → `KBSource[]`（status 空全量；`active`=未完成）
- `PATCH /kb/todos/{sid}` `{content?, status?, start_at?, end_at?}` — 仅非空字段生效（start_at/end_at 同为 RFC3339 带时区）→ `{status:"updated"}`

**书签（bookmark）**
- `GET /kb/bookmarks` → `KBBookmark[]`（新→旧，上限 200）
- `POST /kb/bookmarks` `{url, title?, summary?}` — 保存时抓取正文防失效，失败仅存 URL → `201 {id, title, content_chars}`
- `PATCH /kb/bookmarks/{bid}` `{title?, summary?}`；`DELETE /kb/bookmarks/{bid}` → `{status:"deleted"}`
- `POST /kb/bookmarks/{bid}/promote` → `{article_source_id, bookmark_id}`（升格为文章进 wiki 生成，幂等）

**笔记（note）**
- `GET /kb/notes` → `{notes:[KBNote]}`；`POST /kb/notes` `{id?, title, content_md, whiteboard?}` — upsert（id 空即新建）→ `{id}`（handlers_kb.go:865）；`DELETE /kb/notes/{noteId}` → `{ok:true}`
- `KBNote`：`{id, agent_id, title, content_md, whiteboard?, created_at, updated_at}`（internal/kb/types.go:65）
- 附件（server.go:471-473）：`GET /kb/notes/{noteId}/attachments` → `{attachments:[KBNoteAttachment]}`；`POST` 同路径 multipart `file` 字段（可多个，单请求 ≤64MB，`requireWritable`）→ `{attachments:[...]}`；`DELETE /kb/notes/{noteId}/attachments/{attId}` → `{ok:true}`（handlers_kb.go:926/950/1018）
- `KBNoteAttachment`：`{id, note_id, agent_id, file_name, file_path, mime, size, created_at}`（internal/kb/types.go:78）。字节落在 agent workspace `notes/<noteId>/<uuid>-<name>`，经标准 `/api/agents/{id}/files/<path>`（cookie 鉴权）伺服（handlers_kb.go:946）
- web 端把图片附件以 `![name](/api/agents/<agentId>/files/<file_path>)` 根相对 URL 写进 content_md（notes-view.tsx:251 insertImageRef），客户端渲染笔记 markdown 须按同网关 cookie 请求解析

（cards/pending 查重留待票 06 补。）

**卡片（ticket 06）**
- `GET /kb/cards?queue=1&limit=` — **到期复习队列**（most-overdue first）；不带 queue → 卡片库 `?filter=(due|active|mastered|archived)&source=&q=&limit=&offset=`
- `GET /kb/cards/stats` → `{due_today, active, mastered, archived, streak_days}`
- `POST /kb/cards` `{question, answer}`（manual 来源）→ `201 {id}`；`PATCH /kb/cards/{cid}` `{question?, answer?}`；`DELETE /kb/cards/{cid}`
- `POST /kb/cards/{cid}/review` `{grade: "forgot"|"fuzzy"|"remembered"}` → 更新后的 `KBCard`（间隔步进，客户端拿返回值刷新）
- `POST /kb/cards/{cid}/archive` `/restore` → `{status}`
- `KBCard`：`{id, question, answer, source_type, source_ref, source_excerpt, status(active|mastered|archived), interval_index, due_at?, last_reviewed_at?, review_count, lapse_count, created_at, updated_at}`

## 8. Wiki / Diary / Research

- Wiki（internal/setup/handlers_wiki.go、internal/wiki）：
  - `WikiPage`：`{id, agent_id, page_type, slug, title, body?, summary, source_ids, tags, created_at, updated_at, revision}`（RFC3339）。页面 id 有两形态：UUID 与 `page_type:slug`（正文 `[[链接]]` 用后者，handler 两种都解析，handlers_wiki.go:104）
  - `GET /api/agents/{id}/wiki/stats` → `{page_counts:{type:count}, total_pages, total_edges}`
  - `GET /api/agents/{id}/wiki/pages?type=&limit=&offset=` → `{pages:[WikiPage], total}`（limit 默认 100 上限 500；type 过滤 entity/concept/source/overview）
  - `GET /api/agents/{id}/wiki/pages/{pageId}` → `WikiPage`；404 不存在
  - `GET /api/agents/{id}/wiki/graph` → `{nodes:[WikiPage], edges:[{src_page_id,dst_page_id,relation,weight}]|null}`
  - `DELETE /api/agents/{id}/wiki/pages/{pageId}` → `{status:"ok"}`
  - `POST /api/agents/{id}/wiki/generate` body `{source_ids:[...],force?}` → `202 {status:"started"}`；已在生成 `409 {status:"already_running"}`；进度轮询 `GET .../wiki/progress` → `{total,done,failed,status(running|done),updated_at}` 或 `{status:"idle"}`
  - `PUT /api/agents/{id}/wiki/pages/{pageId}` body `{title?,body}` → 更新后的 `WikiPage`（只改传入字段；slug/page_type/source_ids 归生成器不可改；updated_at 重盖、revision+1，owner-only，handlers_wiki.go handleWikiUpdatePage）
- Diary（internal/setup/handlers_diary.go、internal/store/diary.go）：
  - `GET /api/agents/{id}/diary?from=&to=` → `DailyDiary[]`（[from,to] 闭区间，YYYY-MM-DD、UTC+8，新→旧；缺省=近 30 天）
  - `GET /api/agents/{id}/diary/{date}` → `DailyDiary`；无记录 404；该 (agent,date) 手动生成进行中 → `200 {agentId,date,generating:true}`
  - `POST /api/agents/{id}/diary/generate` `{date?}`（缺省=昨天 UTC+8）→ `202 {status:"started",date}`；同 (agent,date) 已在生成 → `409 {status:"already_running"}`。异步：LLM 生成完 upsert 落库，客户端轮询 GET（生成中态或 generatedAt 前进判定完成）
  - `GET /api/agents/{id}/diary/shelved` → `{enabled, items:[DiaryShelved]}`（handlers_diary.go handleDiaryShelved）：当前搁浅话题账本（候选表投影：open + 近期 pickup，`shelved_candidates` 表，summary 提取实时写入——不再滞后日记快照一天）；agent 未开启该功能 → `{enabled:false, items:[]}`（前端整块隐藏）；注意路由注册在 `/diary/{date}` 之前
  - `PATCH /api/agents/{id}/diary/shelved/{cid}` body `{"status":"resolved"|"dropped"}` → `200 {status, settled}`（handlers_diary.go handleDiaryShelvedSettle）：手动结算一条账本——resolved=点击条目即确认（查看就算，不要求真去继续对话）/dropped=不再提醒。`settled:true` 本次生效，`settled:false` 幂等 no-op（已结算或 id 不存在，重复点击安全）；非法 status 400；agent 不存在 404。结算写 `resolution="manual"`，`source`（创建出处）不动。app 侧触发纪律：**点击条目时 fire-and-forget PATCH + 跳会话深链，渲染时绝不能触发**（否则列表一显示就自动清空）。服务端另有退役 sweep：超账本窗口（3 天，沉默=默认认可）的 open 行每半小时批量转 `dropped/resolution="expired"`，行保留不删除——点击结算与 sweep 竞态安全（两者都只动 open 行）
  - `DailyDiary`：`{agentId, date, overview, themes:[{title,summary,points[],topics?,session?,segments?:[{session,start,end}]}], blindspots:[{point,reason}], shelved:[DiaryShelved], archives:[string], model, generatedAt}`；themes/blindspots 均空 = 当日无对话内容（生成过但空，shelved 不计入）；segments 为 #seq-N 会话引用
  - `DiaryShelved`（store/diary.go:44）：`{id?, topic, context, since(YYYY-MM-DD 首次搁浅), session, seq, status("open"|"resolved")}`——用户说"回头再说"后未捡起的话题，跨日记滚动账本：每天 Pass 3 继承前账，捡起的标 resolved（当日展示后退役）；session/seq 是回到搁浅现场的 #seq-N 深链。`id` 是 shelved_candidates 行 id（上述 PATCH 的地址），旧快照缺省/0 = 只可跳转不可结算
- Research（internal/setup/handlers_research.go；路由注册 server.go:364-372；SPEC `specs/research-canvas/SPEC.md`）：
  - `GET /api/agents/{id}/research` → `{ok, researches:[Research]}`（列表带 `node_count`，store/research.go:13）
  - `POST /api/agents/{id}/research` body `{question}` → `{ok, research, nodeId}`：建研究 + 根节点（status=running），异步起 turn
  - `GET /api/agents/{id}/research/{rid}` → `{ok, research, nodes:[ResearchNode]}`：树由客户端按 `parent_id` 拼装；有 running 节点时画布 2s 轮询此端点
  - `DELETE /api/agents/{id}/research/{rid}` → `{ok:true}`：级联删节点
  - `POST /api/agents/{id}/research/{rid}/nodes` body `{parentId?, question}` → `{ok, nodeId}`：`parentId` 省略 = 再加一个根；父节点必须是同研究中 status=done 的节点（否则 409）
  - `POST /api/agents/{id}/research/{rid}/nodes/{nodeID}/stop` → `{ok:true}`：仅 running 可停（否则 409），行落 failed、error=`已手动停止`
  - `POST /api/agents/{id}/research/{rid}/nodes/{nodeID}/retry` → `{ok:true}`：仅 failed 可重试（否则 409），原地重置后重跑
  - `POST /api/agents/{id}/research/{rid}/compose` body `{nodeIds, instruction}` → `{ok, summary, composed}`：同步把选中节点沿问题链整理成文档并写 KB；选中节点必须全部 done（否则 409），单次上限 10min
  - `Research`：`{id, agent_id, title, question, created_at, updated_at, node_count}`
  - `ResearchNode`：`{id, research_id, agent_id, parent_id, question, answer_md, summary, options_json, sources_json, status(running|done|failed), error, created_at, updated_at}`；`summary` 是模型在答案开头写出的 1–2 句摘要（≤120 字；turn 运行中就可能先落库供轮询展示，旧行/旧服务可能为空，客户端需回退到 answer_md 预览）；`options_json`/`sources_json` 是 JSON **字符串**（内容为字符串数组），web 端 `JSON.parse` 后使用
  - 节点 turn 异步执行、单节点 15min 上限；`options_json` 是模型末尾的延伸问题，供画布/大纲派生下一层节点；节点有 `summary` 后先更新摘要、再在完成时写 `answer_md`/`sources_json`

## 9. 设置面（system settings）

- `GET/POST /api/config` — 用户级系统设置（providers/channels scope 内）
- providers：`/api/providers` CRUD + `/{id}/test`。**作用域查询参数**：`GET /api/providers?scope=system|user|agent&scopeId=<id>`（`handlers_scoped.go:144`）；**缺省回退按调用者角色**——普通用户→user 层、超管→system 层，即无参调用**永远不含 agent 层行**。读权限（`authorizeScope`，`handlers_scoped.go:41`）：system 读开放；user 需 scopeId=本人；agent 需拥有该 agent。写权限：system 仅超管。列表行 `{id,scope,scopeId,name,apiBase,apiKey(打码),apiType,authType,models:[{id,name,contextWindow,maxTokens,…}],updatedAt}`（`handlers_scoped.go:161`）；`models[]` 即该 provider 的预设模型清单（`config.go:448` ModelEntry）。**运行时解析链 = system → agent 两层按 name 内层遮蔽合并**（`scope.ProvidersResolved`，user 层已退役不在 live merge chain）；**合并视图**：`GET /api/providers?scope=agent&scopeId=<agentId>&merged=1` → 后端按运行时同一规则合并两层返回（行保留胜出行 id/scope/scopeId 溯源、按 name 排序，信封加 `merged:true`；`merged=1` 仅限 scope=agent，否则 400）；agent 模型切换器一律走此出口，勿客户端自行合并两份 scope 拉取——后端改遮蔽方式时客户端会静默错配
- scoped-channels：`/api/scoped-channels` CRUD
- memory/向量化/隐私：`/api/memory/test-embedding|test-reranker`、`.../memory`、`.../vectorization`、`/api/vectorization`、`.../privacy`、`/api/privacy`
- 备份：`/api/backup` 系列（get/update/list/now/download/delete）
- cron：`/api/cron` CRUD + per-agent `/api/agents/{id}/cron`
- regex-hooks：`/api/agents/{id}/regex-hooks` CRUD + reorder + scripts
- apikeys：`/api/apikeys` CRUD + rotate
- users：`POST /api/users/{id}/apikeys`、`GET/POST /api/users/{id}/agents`
- skills：`/api/skills` 系列 + per-agent skills
- plugins/tools/channels/tasks/diag：`/api/plugins`、`/api/tools`、`/api/channels`、`/api/tasks`、`/api/diag/reports` 系列

## 10. OpenAI 兼容层

`POST /v1/chat/completions` 等（`internal/api`）——第三方客户端用，APP 不走。

## 11. 通知队列（Gotify 式直连推送，无 FCM）

服务端四条主动 sweep（到期待办 `gateway_due_todo.go` / 卡片摘要 `cards_push.go` / 搁浅 `shelved_push.go` / 日记盲点 `blindspot_push.go`）入队的通知行，APP 两种方式排空：**后台** WorkManager 周期轮询 list；**前台**挂 SSE stream 实时收。投递模型是**游标+删除**：客户端持 `since` 游标（本地持久化），ack 一个水位即服务端删到该位（`handlers_notifications.go`）。

| 端点 | 说明 |
|---|---|
| `GET /api/notifications?since=<id>&limit=<n>` | → `{"notifications":[...],"lastId":N}`（id>since 未投递行，id 升序，lastId=页内最大 id，空页=since）。limit 默认 50 上限 200。行形状 `{id, agentId, kind, title, body, deepLink, createdAt}`，kind ∈ `todo_reminder\|cards_digest\|shelved_nudge\|blindspot\|chat_reply`。`deepLink` 是 web 相对路径（`/agents/<id>/knowledge/diary`、`/agents/<id>/chat/<session>` 等），客户端自行映射自家路由。`chat_reply` 由无 SSE 订阅者的 web 渠道出站消息产生（cron/异步回复），同 (agent, session) 60s 合并一条 |
| `POST /api/notifications/ack` | req `{"lastId": N}` → `{"ok":true}`；删除该用户 id≤N 的行。语义是水位而非逐条：设备 A ack 后设备 B 若未拉过则错过（接受的竞争——晨间摘要类低害，web 会话气泡是持久副本） |
| `GET /api/notifications/stream?since=<id>` | SSE。帧 `id:<nid>` + `data:{通知行 JSON}`（与 §4 同线协议：无 `event:` 行，30s `: ping`）；服务端 5s DB 轮询源（`handlers_notifications.go` handleNotificationsStream），连接时补发 since 之后的存量 |

语义要点：

- **ack 时机**：渲染/弹完一批后立即 ack（lastId=批内最大 id），且**先推进本地游标再 ack**——ack 失败下次重拉靠客户端去重（本地已展示过的 id 不再弹）。
- 通知频率：晨间批量（每 agent 每天 0-4 条），SSE 5s 延迟无感知。
- retention：服务端 7 天兜底清行（`FLUCTIO_NOTIFICATIONS_RETENTION_HOURS`），客户端游标可能超前于已清行——空页响应即对齐。

---

## 附：版本

- 契约 v0.7（2026-12-12）：对齐 fluctio `1027fb4`（/btw）与 `99290aa`（rewind 落地）——§4 新增 `POST /api/chat/btw` 侧问专节（独立 SSE、扁平帧 delta/error/done、abort=断开即取消、零持久化零广播、409 互斥）；§4 事件表补 `rewind` 广播事件、§5 rewind 节由「提案」转「已实现」（405 探测不变、补 handler 出处与错误码全集）。主 chat 流事件 type 无新增（loop guard 截断说明走 `content` 正文，`tool_search`/`mcp_invoke` 走既有 tool_call 形状）。
- 契约 v0.6（2026-12-05）：对齐 fluctio `9a6042d`/`6b3d74d`——`reconnecting` data 增加可选 `reason`（`"rate_limit"` = 上游 429 退避，不持久化）；新增 `DELETE /api/chat/todo`（归档并清除会话待办，web 进度面板 dismiss 同源）。
- 契约 v0.5（2026-12-05）：§5 新增 `POST /api/chat/sessions/{key}/rewind` 原地撤回端点——**提案，后端待实现**（含能力探测约定）；fork 行补上已核实的语义（`ParentPrefixMessages` 按位置取前缀、只继承一代）。
- 契约 v0.4（2026-12-02）：后端移除 workflow 子系统（fluctio `73790b1`）；§8 换为 Research 画布端点（出处 `internal/setup/handlers_research.go`，路由 `server.go:364-372`），补 `ResearchNode.summary`（turn 运行中先落摘要）与 compose（同步 ≤10min）。
- 契约 v0.3（2026-10-29）：新增 §11 通知队列（list/ack/stream；出处 `handlers_notifications.go` + `store/notifications.go` 游标+删除模型）。
- 契约 v0.2（2026-09-29）：补全票 04 所需字段——事件 data 形状全表、stop/steer body 与响应、subscribe 回放/去重规则、history 分页与条目形状、WebSession/todo/chat-only/agents 列表响应（出处见各条）。KB/Wiki/Workflow body 细节按票补。
