# YeomaiSync AI 交接文档

> 交接日期：2026-12-06
> 当前分支：`main`
> 应用版本：`1.0.5+5`
> 当前 HEAD：`d6db127`

本文是给下一位 AI 开发者的公开交接说明。项目功能、数据模型和运维步骤以
[Readme.md](Readme.md) 为主，本文件重点说明当前真实代码状态、职责划分和容易
踩坑的位置。

本文只包含占位域名和公开配置。真实服务器地址、SSH 私钥、部署路径、生产账号和
线上实时状态由维护者通过不进入 Git 的《内部开发测试文档.md》单独交接。该文件
必须继续保留在 `.gitignore` 中。

## 1. 项目现状

YeomaiSync 是一个单账号、单共享空间的跨设备同步工具：

- 客户端使用 Flutter，代码覆盖 Windows、macOS、iOS、Android、Web。
- 服务端使用 Node.js 24、TypeScript、Fastify、Node 内置 SQLite 和本地媒体目录。
- 在线同步使用原生 WebSocket，不使用 Socket.IO、APNs 或 FCM。
- 支持文字、任意类型文件、图片、视频附件；产品不包含内嵌视频播放器。
- 图片可预览，其它附件只显示文件卡并下载原文件。
- 支持离线待发送、自动重试、历史分页和全局删除。
- 支持按消息文字、直传文字或附件文件名搜索，结果可以继续分页加载。
- 支持从消息卡三点菜单收藏或取消收藏，并用星标标记已收藏消息。
- 删除消息会级联删除收藏；“清理所有消息”会保留收藏消息及其附件。
- 消息卡片文字支持鼠标拖选和系统快捷键复制，同时保留一键复制按钮。
- 三点菜单中的“关于”通过系统默认浏览器打开公开 GitHub Releases 页面。
- 支持登录设备管理、浅色/深色模式和青绿/蓝色两套配色。
- 输入框支持 Cmd/Ctrl+V 直接粘贴文件和图片，不会把文件名重复写入输入框。
- 支持账号设备在线检测、Bonjour 局域网发现和原生客户端点对点文件直传。
- 局域网直传支持文字、文件以及文字与文件混合发送；文件字节不经过服务器，
  共享时间线只同步直传元数据和状态。

当前只服务一个账号和一个共享消息时间线。不要按多租户 SaaS 假设修改数据模型。

## 2. 当前 Git 与验证状态

截至本次交接，`main` 与 `origin/main` 指向同一提交，工作区应为干净状态。
历史上的版本分支只用于追溯，不要根据旧交接中的分支图重新合并或改写历史。

当前 `app/pubspec.yaml` 为 `1.0.5+5`。后续发布前由维护者决定是否继续更新
版本号和构建号，不要自行修改版本策略。

最近一次本地与线上验证结果：

- `flutter analyze`：通过。
- `flutter test`：32 项通过。
- `npm run build`：通过。
- `npm test`：21 项通过。
- Web Release（`--pwa-strategy=none`）：通过。
- macOS Release：通过，并使用空 entitlements 做 ad-hoc 签名。
- 线上 Web 产物与本地构建哈希一致，API 健康检查通过。
- iOS、Android、Windows：本机没有完成当前版本的完整构建和真机验收。

本次修复覆盖无本地路径的剪贴板/拖放附件、Web 普通文字粘贴和复制兼容、Windows
原生文件拖放备用通道。新增回归测试位于
`app/test/queue_store_io_test.dart` 和 `app/test/widget_interaction_test.dart`。

## 3. 服务端架构

### 3.1 关键文件

```text
server/src/server.ts       Fastify 路由、上传、消息、搜索、Range、WebSocket
server/src/auth.ts         密码哈希、会话建立/撤销、Cookie 和 Token
server/src/db.ts           SQLite 表结构与迁移
server/src/config.ts       环境变量和运行配置
server/src/account-cli.ts  初始化或重置唯一账号
server/test/server.test.ts API、上传、限流、幂等、搜索和 WebSocket 集成测试
```

### 3.2 数据模型

数据库当前 `PRAGMA user_version = 5`。直传升级为旧消息新增
`kind='shared'` 默认值，并新增设备公钥、直传尝试、直传文件和文字字段。

```text
account               唯一账号、scrypt 哈希和盐
sessions              SHA-256 Token 哈希、过期时间、设备信息
uploads               原文件元数据、MIME、状态、SHA-256
messages              客户端 UUID、自增 seq、文字、kind 和创建时间
message_attachments   消息和附件的有序关系
favorite_folders      支持父子嵌套的收藏文件夹
message_favorites     消息与收藏文件夹的关系
devices               账号设备稳定 ID、Ed25519 公钥和代次
direct_transfers      直传尝试、发送/接收设备、状态和错误
direct_transfer_files 直传文件元数据和 SHA-256
```

附件流程：

1. 客户端生成消息 UUID 和附件 UUID。
2. `PUT /api/v1/uploads/:uploadId` 流式接收附件到临时目录。
3. 文件校验完成后移入媒体目录，数据库记录为 `pending`。
4. `POST /api/v1/messages` 在一个数据库事务中创建消息并绑定附件。
5. 成功后附件状态变为 `attached`；消息通过 WebSocket 广播。

### 3.3 已实现的安全和可靠性措施

- 上传中断、空文件、超限和异常会清理 `.part` 临时文件。
- 服务启动和每小时清理超过 1 小时的孤立 `.part` 文件。
- 消息幂等同时校验文字和有序附件 ID；同 ID 不同内容返回
  `409 idempotency_conflict`。
- Range 支持 `bytes=a-b`、`bytes=a-`、`bytes=-N`。
- 无效 Range 返回 416、`Content-Range` 和空正文。
- `TRUST_PROXY=1` 只应信任本机回环 Nginx。
- Nginx 模板必须使用 `$remote_addr` 覆盖 `X-Forwarded-For`，防止伪造 IP
  绕过登录限流。
- 默认限制：单文件 50 MB、单消息附件 200 MB、登录 5 次/分钟。
- 搜索关键词限制为 100 个字符，并拒绝空值和重复 `q` 参数。
- 直传只接受公钥代次、Bonjour 签名和本地信任缓存均有效的同账号设备。
- 直传使用独立 P-256 自签 TLS 证书并固定指纹，不向对端发送服务器 Token。
- 直传文件清单校验时间戳、签名、数量、大小和 SHA-256；接收端先写 `.part`，
  校验通过后才移动到最终目录。

部署服务端时必须同时确认：

1. 上传的是本机构建的 `server/dist`，服务器只接收构建产物。
2. 重启唯一的 Node 项目进程。
3. 检查健康接口和线上构建哈希。
4. 确认线上 Nginx 的 `X-Forwarded-For` 配置正确。

线上实时状态可能变化，以维护者提供的内部文档为准。

### 3.4 主要接口

```text
POST   /api/v1/auth/login
POST   /api/v1/auth/device-login
GET    /api/v1/auth/session
POST   /api/v1/auth/logout
PUT    /api/v1/auth/account
GET    /api/v1/auth/sessions
DELETE /api/v1/auth/sessions/:sessionId

PUT    /api/v1/uploads/:uploadId
POST   /api/v1/messages
GET    /api/v1/messages?limit=30
GET    /api/v1/messages?before=<seq>
GET    /api/v1/messages?after=<seq>
GET    /api/v1/messages?q=<text>
GET    /api/v1/favorites
POST   /api/v1/favorite-folders
PUT    /api/v1/favorite-folders/:folderId
DELETE /api/v1/favorite-folders/:folderId
PUT    /api/v1/messages/:id/favorite
DELETE /api/v1/messages/:id/favorite
DELETE /api/v1/messages/:id
DELETE /api/v1/messages
GET    /api/v1/files/:attachmentId
PUT    /api/v1/devices/self
GET    /api/v1/devices
POST   /api/v1/direct-transfers
PATCH  /api/v1/direct-transfers/:transferId
GET    /api/v1/health

WS     /ws
```

WebSocket 事件：

```text
ready
message.created
message.updated
message.deleted
messages.cleared
devices.snapshot
devices.changed
session.revoked
```

### 3.5 搜索实现

`GET /api/v1/messages?q=<text>` 同时匹配：

- `messages.text`
- 已附加到消息的 `uploads.original_name`
- 局域网直传记录中的 `direct_transfer_files.name` 和直传文字

搜索复用 `before=<seq>` 游标分页，返回页内按 `seq` 升序排列，客户端展示时按
最新优先。当前实现使用 SQLite `instr` 做大小写不敏感子串扫描；历史量非常大时
再评估迁移到 FTS5。不要在没有基准测试的情况下直接替换现有搜索语义。

## 4. 客户端架构

### 4.1 入口和状态

```text
app/lib/main.dart
app/lib/sync/sync_controller.dart
app/lib/sync/sync_state.dart
```

`SyncController` 只负责状态编排和跨服务协调。具体职责已拆分：

```text
session_service.dart       登录、恢复、注销、账号修改、设备会话
outbox_service.dart        待发送校验、附件上传、失败重试输入
realtime_connection.dart   WebSocket 建连、心跳、断线重连、事件解析
attachment_service.dart    附件下载、打开和图片预览
device_identity.dart       稳定设备 ID、默认设备名和平台
direct_identity_io.dart    Ed25519 身份和 P-256 TLS 证书
local_network_io.dart      Bonjour、TLS、本地直传协议和文件校验
sync_state.dart            客户端不可变状态
```

搜索弹窗直接调用 `SyncController.searchMessages()`，不会替换主时间线状态。

### 4.2 本地队列

原生端：

- SQLite 保存待发送消息。
- 附件复制到应用支持目录的 `pending_media/`。
- 只有内存字节、没有文件路径的剪贴板图片或拖放文件会直接写入
  `pending_media/`，不再因为缺少路径拒绝整条消息。
- 消息发送成功后删除队列行和本地附件副本。

Web：

- IndexedDB 数据库版本为 2。
- `pending_messages` 只保存消息元数据。
- `pending_attachments` 单独保存附件二进制。
- 启动时请求 `navigator.storage.persist()`；未授权时给出风险提示。
- 队列上限为 100 条、附件总计 200 MB。
- 兼容旧版记录中内嵌的附件字节，下一次保存时会切换到新结构。

### 4.3 UI 组件

`home_screen.dart` 只负责页面编排和用户动作。可复用组件位于：

```text
app/lib/ui/widgets/home_header.dart
app/lib/ui/widgets/composer.dart
app/lib/ui/widgets/message_card.dart
app/lib/ui/widgets/pending_card.dart
app/lib/ui/widgets/empty_state.dart
app/lib/ui/widgets/account_settings_dialog.dart
app/lib/ui/widgets/login_devices_dialog.dart
app/lib/ui/widgets/image_preview_dialog.dart
app/lib/ui/widgets/search_dialog.dart
app/lib/ui/widgets/favorite_folder_picker.dart
app/lib/ui/widgets/lan_targets_bar.dart
```

当前交互约束：

- 顶部搜索按钮打开独立搜索弹窗。
- 消息卡内容包裹在 `SelectionArea` 中，允许鼠标选择和系统快捷键复制。
- “关于”菜单使用 `url_launcher` 在外部浏览器打开 Releases 页面。
- 所有平台统一从消息卡右下角三点菜单执行卡片操作。
- 长按文字只用于文本选择，不再与卡片操作菜单冲突。
- 星标只标记已收藏状态；左上角图标不再打开收藏管理界面。
- 桌面、Web、Android、iOS 均使用同一个三点操作菜单。
- 外部链接实现位于 `app/lib/platform/external_links.dart`。
- 主题菜单是一级 `主题风格`、二级配色与明暗模式。
- Web 一级菜单右边缘对齐三点按钮右边缘。
- 可直传设备在输入区上方显示快捷发送条；Web 只展示在线状态，不显示直传入口。

### 4.4 剪贴板

```text
app/lib/platform/clipboard_files.dart
app/lib/platform/clipboard_files_io.dart
app/lib/platform/clipboard_files_web.dart
```

- 桌面端优先读取剪贴板文件路径。
- 没有文件路径时读取剪贴板图片并写入临时文件。
- Web 端先读取普通文字，避免粘贴文字被文件流程吞掉；没有文字时再读取剪贴板图片。
- 浏览器通常不允许网页直接读取系统复制文件的本地路径，因此 Web 队列单独保存字节。
- 消息输入框聚焦时接管 Cmd/Ctrl+V。
- 检测到文件/图片后会恢复粘贴前的输入文本，避免文件名被重复插入。
- Android 已按 `pasteboard` 插件要求配置 `FileProvider`。
- Windows 保留 `desktop_drop 0.7.1`，同时通过原生 `WM_DROPFILES` MethodChannel
  转发文件路径，统一进入同一附件校验流程。

### 4.5 附件下载

- macOS、Windows：系统“下载”目录。
- iOS、Android：临时目录。
- 下载文件名格式：`<attachmentId>-<安全文件名>`，避免覆盖用户已有文件。
- 桌面端点击下载只保存；下载完成后图标变为小眼睛。
- 桌面端点小眼睛只打开文件所在文件夹并定位文件，不调用文件查看器。
- 移动端点击小眼睛才调用系统默认应用打开文件。

### 4.6 局域网直传实现

```text
app/lib/model/device_presence.dart       在线/局域状态
app/lib/model/direct_transfer.dart       直传 DTO 和状态枚举
app/lib/platform/device_identity.dart    稳定设备身份
app/lib/platform/direct_identity_io.dart Ed25519 与自签 TLS
app/lib/platform/local_network_io.dart   Bonjour、HTTPS、传输与接收
app/lib/platform/local_network_stub.dart Web no-op 实现
app/lib/ui/widgets/lan_targets_bar.dart  可直传设备快捷入口
```

- `SyncController` 合并服务端设备快照、Bonjour 发现结果和可信缓存，只有
  `directCapable` 设备允许发送。
- 设备广播使用签名 TXT；服务端目录提供账号公钥，客户端缓存有效期为 30 天。
- 本地协议为 `/v1/ping`、`/v1/prepare`、`/v1/upload`、`/v1/complete` 和
  `/v1/cancel`，每次接收只允许一个活动会话。
- 发送端把文件写入 `direct_outgoing/<transferId>/` 并计算 SHA-256；接收端写入
  `direct_incoming/<sessionId>/`，成功后移动到现有下载目录。
- 失败直传发送暂存最多保留 24 小时；接收会话最长 30 分钟，应用启动时
  清理旧接收临时目录。
- 服务端不可用时，待补传的直传元数据保存在本地偏好队列；文件传输仍可继续。
- 收藏已完成直传时，客户端必须能在当前设备找到直传文件，随后上传文件并让服务端
  把 `lan_transfer` 转为 `shared`。未完成的直传不能收藏到服务器。
- Web 使用 stub，编译产物不包含 Bonjour 或本地监听能力。

## 5. 运行环境

```text
Flutter 3.50.1
Dart 3.14.0
Node.js >= 24
SQLite 使用 Node 内置 node:sqlite
```

不要降级 Flutter。当前代码已适配 Flutter 3.50 的
`material_ui` / `cupertino_ui` 导入方式，以及 Android Gradle Plugin 9.1.1。

常用检查：

```bash
cd app
flutter pub get
flutter analyze
flutter test

cd ../server
npm run build
npm test
```

## 6. 本地启动

```bash
cd server
npm ci
cp .env.example .env
npm run build
YEO_ACCOUNT_PASSWORD='<初始密码>' npm run account -- set <初始用户名>
npm run dev
```

初始化账号和密码由部署者提供，不得写入公开仓库。首次部署后应立即在客户端
三点菜单中修改用户名和密码。

原生客户端默认连接 `http://127.0.0.1:2501`。Web 使用当前页面 origin。

```bash
cd app
flutter run -d macos
flutter run -d chrome
```

## 7. 构建与部署

服务器只接收本机构建产物，禁止在服务器上执行 Flutter 或 npm 构建。

### 7.1 Web

```bash
cd app
flutter build web --release --pwa-strategy=none
```

发布目录：

```text
<部署目录>/app/build/web
```

发布后比较：

```text
本地 app/build/web/main.dart.js
服务器 app/build/web/main.dart.js
HTTPS 实际返回的 main.dart.js
```

三者 SHA-256 应一致。Web 更新不需要重启 Node。

### 7.2 Node 服务

```bash
cd server
npm ci
npm run build
npm test
```

只上传 `server/dist`，再重启唯一的 Node 项目。生产数据目录必须位于代码发布目录
之外，不能随 `dist` 覆盖。

### 7.3 Nginx

参考 [deploy/nginx.yeomai.conf](deploy/nginx.yeomai.conf)：

- `/api/` 和 `/ws` 反向代理到本机 Node 端口。
- 上传关闭请求缓冲。
- WebSocket 配置 Upgrade/Connection。
- `X-Forwarded-For` 必须使用 `$remote_addr`。
- `client_max_body_size` 至少 55 MB。
- WebSocket 读超时应覆盖长连接。

Nginx 配置修改后先执行 `nginx -t`，通过后再 reload。增加 CDN 时需要单独配置
可信 `real_ip` 来源。

### 7.4 macOS

```bash
cd app
flutter build macos --release
codesign --force --deep --sign - \
  --entitlements macos/Runner/Release.entitlements \
  build/macos/Build/Products/Release/yeomai_sync.app
open -n build/macos/Build/Products/Release/yeomai_sync.app
```

当前 macOS entitlements 为空，不使用 App Sandbox。原生文件操作使用
`MainFlutterWindow.swift` 中的 MethodChannel。

### 7.5 Windows、Android、iOS

优先使用 GitHub Actions：

- `Build Windows`
- `Build Android`
- `Build iOS`
- `Build macOS`
- `Build Web`

现状：

- Android release 仍使用 debug 签名，不能直接上架 Google Play。
- iOS Actions 产物无签名，必须由使用者自行签名。
- Windows/macOS 当前没有正式代码签名或公证。

六条工作流当前都只通过 `workflow_dispatch` 手动触发，提交代码不会自动发布。
`Build and Release` 的 `quality` 任务会运行服务端构建和测试、Flutter 静态分析
和测试；单平台工作流负责构建并覆盖对应 Release 资源。Android 稳定签名依赖
`ANDROID_DEBUG_KEYSTORE_B64` Secret，不要在文档或日志中输出其内容。

本地附件队列修复没有新增依赖、原生代码或服务端契约，不需要修改工作流。发布前
仍需在 Actions 页手动运行完整 release；未获维护者明确授权时不要推送提交、创建
标签或改写 GitHub Release。

## 8. 配置与隐私

公开环境配置只能使用占位值：

```dotenv
HOST=127.0.0.1
PORT=2501
DATA_DIR=<服务器持久化数据目录>
PUBLIC_ORIGIN=https://sync.example.com
TRUST_PROXY=1
COOKIE_SECURE=1
STATIC_DIR=<服务器 Web 构建目录>
```

仓库中必须继续使用 `https://sync.example.com` 一类占位域名。

不要提交：

- 真实 SSH 私钥
- 真实服务器 IP 或域名
- 生产环境 `.env`
- 正式域名证书私钥
- Apple Team ID、Provisioning Profile
- Android keystore 和密码
- 用户媒体、SQLite 数据库或备份
- 内部开发测试文档

当前原生登录 Token 设计为应用本地普通存储，不使用 Keychain、Keystore 或凭据管理器。
这是既定产品决策；若修改，需要同步评估日志、备份和迁移风险。

## 9. 已知限制与风险

1. Web 任意文件粘贴受浏览器能力限制；剪贴板图片支持稳定，系统文件直接粘贴
   不保证所有浏览器可用。
2. Web 持久存储权限可能被浏览器拒绝；用户手动清理站点数据仍会删除待发送队列。
3. 没有多用户、频道、权限、端到端加密或后台推送。
4. 移动系统挂起 App 后不会实时接收，重新打开后才补齐。
5. 视频不播放、不转码、不生成缩略图。
6. 服务端媒体依赖本地磁盘，不适合直接横向扩容到多实例。
7. SQLite 与媒体目录必须一起备份和恢复。
8. 搜索当前扫描单账号时间线和附件名；历史量很大时应升级为 SQLite FTS5。
9. Windows、Android 和 iOS 需要对应设备完成安装、升级和文件粘贴真机验收。
10. 局域网直传已完成核心实现，但跨平台双设备、防火墙、AP Isolation、VPN、
    移动端挂起和信任缓存过期场景尚未完成完整真机验收。
11. 直传不支持断点续传、文件夹、跨账号或公网中继；Web 只能查看在线状态。
12. 收藏已完成的直传会把文件上传到服务器并转为共享消息；执行前要确认当前设备
    确实持有对应文件。

## 10. 下一任 AI 的建议顺序

1. 读取被忽略的内部开发测试文档，确认真实部署状态、密钥位置和当前授权范围。
2. 检查 `git status`、当前分支、HEAD、版本号和部署产物哈希，不要覆盖用户修改。
3. 在任何部署前确认用户是否授权；不要自行 commit、push、建分支或改 Git 历史。
4. 继续开发前运行本文第 5 节的全部检查，并确认六条 Actions 工作流仍为手动触发。
5. 完成局域网直传的双设备真机矩阵：设备发现、TLS 固定、文字/文件混合、4 文件、
   大小边界、SHA-256 错误、取消、断连、服务端离线补传和文件落盘。
6. 在 Windows、Android 和 iOS 实机验证剪贴板文件/图片粘贴、拖放、下载目录、
   本地网络权限、防火墙、关于链接和后台恢复。
7. 回归登录限流、上传中断清理、幂等冲突、搜索分页、`bytes=-N` 和直传收藏转共享。

## 11. 最近验证参考

截至 2026-12-06 的本地与线上快照：

```text
Flutter tests: 32 passed
Server tests: 21 passed
Flutter analyze: passed
Web release build: passed
macOS release build: passed
Web and Node deployed: yes
```

部署哈希会随构建变化，不要把旧哈希当成永久校验值。每次发布都应重新计算并比较
本地、服务器和 HTTPS 返回产物。
