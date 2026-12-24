# fluctio-android

Fluctio 的 Android 客户端，Flutter 编写。Fluctio 是一个 Go 编写的单二进制 AI Agent 运行时（自带 gateway 与 web 工作台）；本仓库只负责移动端，通过对接自部署 gateway 的 HTTP API 工作：cookie session 认证、SSE 流式回复、断线重连后按 seq 重锚。

## 功能

- **对话**：SSE 流式 Markdown 回复、数学公式 / 表格 / mermaid、工具调用与在飞 turn 恢复、会话列表、`#seq-N` 深链、图片发送与预览
- **知识库**：articles / 灵感闪记 / todos（列表 + 日历 + 甘特）/ bookmarks / cards（间隔复习）/ diary / notes，紧凑列表与预览同样解析 Markdown
- **其他模块**：wiki（含图谱）、原生 research 画布、agent 文件与 workspace 文件预览、接收他端分享、本地待办提醒通知、GitHub Release 检查更新
- **形态与观感**：无底部 tab（对话即根，宽屏常驻侧栏 + master-detail）、zh/en 双语、深浅色、跟随系统字体缩放；设计系统复刻 web 的 surge cyan 青色轴
- wiki / 笔记 / research 已原生实现；workspace HTML 预览等 web 功能走通用 WebView 降级容器：内置 `assets/webui.zip` 由本地 loopback 伺服，并把 `/api/*` 代理回 gateway

## 技术栈

- Flutter 3 / Dart 3（stable），Riverpod 3 + go_router，dio + cookie（`fluctio_session`），凭据存 flutter_secure_storage
- Markdown 用本地 fork 的 [`gpt_markdown`](third_party/gpt_markdown/)（`dependency_overrides`），会话列表与近期消息有 SQLite 轻缓存，流式内容不落缓存
- minSdk 24 / targetSdk 36（由 Flutter 工具链提供）；Gradle 构建需要 JDK 17

## 开发

```bash
flutter pub get
flutter analyze
flutter test
flutter run -d <serial>     # 真机连接 adb 后
```

- 本机 gateway 默认 `http://127.0.0.1:18953`；真机或模拟器连本机先执行 `adb reverse tcp:18953 tcp:18953`，生产环境填自部署 HTTPS 域名（设置页先做 `/healthz` 连通测试再登录）。
- Windows 本机：Flutter 未进 PATH，用 `D:\flutter\bin\flutter`；adb 在 `D:\Android\Sdk\platform-tools`；Gradle 需设置 `JAVA_HOME`（JDK 17）。pub 慢时可带镜像 `PUB_HOSTED_URL=https://pub.flutter-io.cn FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn`。
- l10n 模板是 `lib/l10n/app_zh.arb`，用 `flutter gen-l10n` 生成，`app_localizations*.dart` 检入 git、禁手改。
- 更新内置 webui：先构建服务端 `fluctio/web/out`，再执行 `python tool/sync_webui.py` 重新打包 `assets/webui.zip`。
- 提交前门槛：`flutter analyze` 0 error、`flutter test` 全绿；commit message 用英文。

## 文档

- [docs/api/API.md](docs/api/API.md) —— HTTP API 契约，唯一事实源；端点失配先改契约再改码
- [CLAUDE.md](CLAUDE.md) —— 架构大图、纪律与常用命令
- [DESIGN.md](DESIGN.md) —— 设计系统：token、动效家族、anti-patterns
- [docs/ui-optimization-decisions.md](docs/ui-optimization-decisions.md) —— UI 优化决策记录
- 需求 / 决策 / 排期：服务端仓 `fluctio` 的 `specs/android-app/{REQ,ADR,TICKETS}.md`（本地私有，未提交 git）
