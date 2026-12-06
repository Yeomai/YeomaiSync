# YeomaiSync 项目实施方案

## 1. 项目目标

YeomaiSync 是一个单账号、单共享空间的跨设备同步工具。任意已登录设备可以提交文字及任意类型文件，其他在线设备通过 WebSocket 立即收到；内容在服务器持久化，需要时可向上滚动查看历史。

首版交付范围：

- Windows、macOS、iOS、Android、Web 五端，共用一套 Flutter 客户端代码和 UI。
- Node.js 24 + SQLite + Nginx，使用宝塔面板部署在单台 Linux 服务器。
- 单文件上限 50 MB，单条消息最多 4 个附件、总计 200 MB。
- 原文件保留，不转码、不生成服务端缩略图。
- 图片可预览；视频及其他文件显示文件卡并提供原文件下载，不包含内嵌媒体播放器。macOS 和 Windows 下载到系统“下载”文件夹，移动端使用临时目录。
- 输入框支持直接粘贴剪贴板中的文件和图片；纯文字仍按普通文本粘贴。
- 离线可编辑和提交，客户端持久化待发送队列，联网后自动重试。
- 可按消息文字或附件文件名搜索全部历史，结果继续分页加载。
- 支持嵌套收藏文件夹和消息收藏；清理消息时保留已收藏记录。
- 桌面端常驻 Windows 托盘或 macOS 菜单栏，关闭窗口只隐藏。
- WebSocket 断线重连；移动端后台不保证实时接收，重新打开时补齐。
- 支持查看所有在线账号设备，并在原生客户端之间通过局域网直接传输文件。
- 局域网直传字节不经过服务器；成功、失败、取消和超时的尝试会在共享时间线留下元数据记录。

## 2. 技术架构

```text
Windows / macOS / iOS / Android / Web
                 │
          HTTPS + WebSocket
                 │
               Nginx
          ┌──────┴──────┐
          │             │
     Flutter Web     Node.js API
                        │
                  SQLite + 媒体目录
```

- 客户端：Flutter 3.50.1、Material 3、Riverpod、Dio、`web_socket_channel`。
- 拉取、上传、删除：HTTPS JSON/Raw 请求。
- 实时通知：原生 WebSocket，不使用 Socket.IO 或推送服务。
- 设备发现：原生端使用 Bonjour `_yeomaisync._tcp`，本地服务使用自签名 HTTPS 和证书指纹固定。
- 服务端：Node.js 24、TypeScript、Fastify、Node 内置 `node:sqlite`。
- 数据库：单文件 SQLite，启用 WAL 和 5 秒忙等待。
- 媒体：原始文件存储在服务器磁盘，不经过对象存储。
- Web 静态文件：Nginx 直接提供 Flutter 构建产物。
- 进程模型：宝塔 Node 项目管理器只启动一个实例。

不要把 SQLite 文件或媒体目录放在 Nginx 公共根目录，也不要启动多个 Node 实例。多实例会分别维护内存中的 WebSocket 连接，并增加 SQLite 锁竞争。

## 3. 目录说明

```text
app/                         Flutter 五端客户端
  assets/app_icon.png        五端共用的 1024×1024 图标源文件
  lib/api/                   HTTP、会话、上传与媒体下载
  lib/model/                 消息、附件和待发送模型
  lib/platform/              托盘、WebSocket、本地文件条件实现
  lib/storage/               原生 SQLite/文件与 Web IndexedDB 队列
  lib/sync/                  状态编排、认证、实时连接、待发送队列与附件服务
  lib/ui/                    页面、统一主题与独立 UI 组件
server/                      Node.js 服务端
  src/server.ts              Fastify 路由、WebSocket 和媒体服务
  src/auth.ts                密码、会话和 Cookie
  src/db.ts                  SQLite 表结构
  test/server.test.ts        服务端集成测试
deploy/                      宝塔 Nginx 和备份脚本
scripts/                     macOS/iOS/Web、Android、Windows 构建脚本
Readme.md                    本实施方案与运维说明
```

## 4. 数据与协议

### 4.1 数据模型

数据库当前 `PRAGMA user_version = 5`。`messages` 使用自增 `seq` 作为历史游标，
`id` 是客户端生成的 UUID，`kind` 区分普通共享消息和局域网直传元数据。附件先以
pending 状态上传，再在同一 SQLite 事务中绑定到消息。

```text
account               唯一管理员账号与 scrypt 密码哈希
sessions              SHA-256 会话令牌哈希和过期时间
uploads               原文件元数据、真实 MIME、状态与哈希
messages              消息文字、UUID 和服务端序号
message_attachments   消息附件关系及显示顺序
favorite_folders      支持父子嵌套的收藏文件夹
message_favorites     消息与收藏文件夹的关系
devices               账号设备稳定 ID、Ed25519 公钥和公钥代次
direct_transfers      局域网直传尝试、设备、状态和错误
direct_transfer_files 局域网直传文件元数据和 SHA-256
```

普通消息删除后会删除关系记录、上传记录和服务器磁盘原文件，并通过 WebSocket
通知在线客户端。直传记录只包含设备、文件清单、SHA-256 和状态元数据，服务端
没有对应的文件原文件。清理所有消息时，带收藏关系的消息及其附件会保留。

### 4.2 接口

| 方法 | 路径 | 说明 |
|---|---|---|
| POST | `/api/v1/auth/login` | Web 登录，写入 HttpOnly Cookie |
| POST | `/api/v1/auth/device-login` | 原生设备登录，返回 Bearer Token |
| GET | `/api/v1/auth/session` | 恢复并校验会话 |
| POST | `/api/v1/auth/logout` | 撤销当前会话 |
| PUT | `/api/v1/uploads/:uploadId` | 流式上传单个附件，幂等 |
| POST | `/api/v1/messages` | 创建消息，幂等 |
| GET | `/api/v1/messages?limit=30` | 获取最近记录 |
| GET | `/api/v1/messages?before=<seq>` | 获取更早记录 |
| GET | `/api/v1/messages?after=<seq>` | 补齐断线期间的新记录 |
| GET | `/api/v1/messages?q=<text>` | 搜索消息、直传文字和附件文件名 |
| GET | `/api/v1/favorites` | 获取收藏文件夹和收藏消息 |
| POST | `/api/v1/favorite-folders` | 新建收藏文件夹或子文件夹 |
| PUT | `/api/v1/favorite-folders/:folderId` | 重命名收藏文件夹 |
| DELETE | `/api/v1/favorite-folders/:folderId` | 删除收藏文件夹及子目录 |
| PUT | `/api/v1/messages/:id/favorite` | 收藏消息或移动到其他文件夹 |
| DELETE | `/api/v1/messages/:id/favorite` | 取消消息收藏 |
| DELETE | `/api/v1/messages/:id` | 全局删除记录 |
| GET | `/api/v1/files/:attachmentId` | 鉴权下载原文件，支持 Range |
| PUT | `/api/v1/devices/self` | 登记当前设备直传公钥 |
| GET | `/api/v1/devices` | 获取账号设备目录和在线状态 |
| POST | `/api/v1/direct-transfers` | 创建局域网直传尝试记录 |
| PATCH | `/api/v1/direct-transfers/:transferId` | 更新直传状态 |
| GET | `/api/v1/health` | 健康检查 |
| WS | `/ws` | 消息、设备在线状态和直传状态事件 |

错误响应统一为：

```json
{
  "code": "stable_error_code",
  "message": "面向用户的中文说明"
}
```

## 5. 登录与安全

- 唯一账号通过服务端命令初始化或重置，密码最少 8 个字符，使用随机盐和 scrypt 哈希。
- 登录会话默认 30 天。服务端只保存令牌 SHA-256 哈希。
- Web 使用同域 `HttpOnly + Secure + SameSite=Strict` Cookie。
- 原生端使用 Bearer Token，存入系统提供的应用本地普通存储；不使用 macOS/iOS Keychain、Android Keystore 或 Windows 凭据管理器。
- 正式原生构建只允许连接 HTTPS，`localhost` 和 `127.0.0.1` 可在开发时使用 HTTP。
- 局域网直传只接受同一账号、公钥已登记且可信缓存未过期的设备；不会向对端暴露服务器 Bearer Token。
- 服务端接受任意附件类型；图片在确认安全类型后允许内嵌预览，其他文件一律通过下载方式返回。
- 登录和全局 API 均有限流；Nginx 应限制公网只开放 80/443/SSH。

## 6. 客户端行为

### 6.1 页面与输入

- 首次显示最近 30 条，向上滚动或点击“加载更早记录”继续分页。
- 顶部搜索按钮可查找全部历史；支持消息文字和附件文件名，结果可继续分页。
- 消息卡片中的文字支持鼠标选择复制，同时保留一键复制按钮。
- 三点菜单中的“关于”会打开项目 GitHub Releases 页面。
- 点击消息卡片右下角三点菜单收藏或取消收藏；已收藏卡片显示星标和流光。
- 删除消息会同步删除收藏关系；“清理所有消息”会保留收藏消息及附件。
- 输入区固定在底部，可输入文字并选择最多 4 个图片或视频。
- 图片可解码时显示缩略预览；HEIC 等无法解码的格式降级为文件卡。
- 视频始终为文件卡，不自动下载、不嵌入播放器。
- 每条记录可复制文字、下载附件或全局删除。
- 顶部显示在线、连接中或离线状态。

### 6.2 在线设备与局域网直传

局域网直传分为三层：

- 控制面：YeomaiSync 服务端登记账号设备、Ed25519 公钥、公钥代次，并通过
  WebSocket 推送在线设备快照和直传记录状态。
- 发现面：原生客户端通过 Bonjour `_yeomaisync._tcp` 广播和发现附近设备。
- 数据面：文件只通过设备间本地 HTTPS 传输，不经过服务端、STUN、TURN 或中继。

设备与状态：

- 顶部设备入口展示账号内所有在线设备；Web 设备也会显示，但不能发送或接收直传。
- `available`（绿色）需要同时通过 Bonjour 发现、签名 TXT 校验、TLS 证书指纹固定
  和本地身份探测，不能只凭公网 IP 或服务端在线状态判断。
- 仅服务端在线、非原生设备、信任缓存过期、本地网络权限被拒绝等情况会显示为
  不同的灰色或警告状态。
- 账号内可信原生设备自动接收，不提供单独关闭自动接收的开关。

身份与信任：

- 每台安装实例使用稳定的 `device_id`，并生成 Ed25519 设备身份密钥和独立的
  P-256 自签名 TLS 证书。
- 登录后客户端向服务端登记公钥和 `keyGeneration`；设备目录变化会通过 WebSocket
  同步，每台设备同时保留本地可信设备缓存。
- 只有同一账号、公钥代次一致、签名有效且 TTL 仍有效的设备才能直传。TLS 指纹
  必须与签名后的 Bonjour 记录一致；服务器 Bearer Token 不会发送给对端。
- 可信缓存有效期为 30 天，服务端在线时自动续期。离线期间无法收到新的撤销信息，
  这是离线直传的明确安全取舍。

传输与落盘：

- 支持文字和文件混合直传，也可以只发送文字；最多 4 个文件、单文件 50 MB、
  单次合计 200 MB，文字上限 10000 个字符。
- 发送端先把内容复制到 `direct_outgoing/` 并计算 SHA-256，原始文件随后被修改
  或删除不影响本次尝试。
- 接收端先写入 `direct_incoming/` 下的 `.part` 文件，逐文件校验大小和 SHA-256，
  全部完成后再移动到现有下载目录。取消或校验失败会清理；异常中断由会话超时清理。
- 每台设备同时只处理一个接收会话，接收会话最长 30 分钟；失败发送暂存最多保留
  24 小时，启动时清理残留接收目录和过期发送暂存。
- 传输状态依次包括 `waiting`、`transferring`、`verifying`、`completed`，也可能
  进入 `rejected`、`canceled`、`failed` 或 `expired`。

共享记录与离线行为：

- 一次直传尝试在共享时间线中只有一条记录，原地更新状态；记录不包含文件字节、
  本地路径或局域网 IP。
- 服务端离线时，客户端会把直传元数据保存在本地待同步队列；已有可信缓存的设备
  仍可继续发现和直传，恢复联网后补传记录。
- 删除直传记录或清理消息只删除服务端元数据，不删除发送端暂存文件或接收端已
  落盘的文件。
- 收藏已完成的直传时，当前设备会把本地保留的文件上传到服务器，并把记录转为
  普通共享消息；未收藏的直传仍不占用服务器媒体空间。
- 搜索现有消息时也会匹配直传记录中的文字和文件名。

当前边界：

- 仅支持同一账号和可直连局域网，不兼容 LocalSend 协议，不支持跨账号、断点续传、
  文件夹或公网中继。
- 移动端被系统挂起后无法保证持续广播、被发现或自动接收；桌面端托盘进程存活时
  可以继续待机。
- Windows 防火墙、访客 Wi-Fi/AP Isolation、VPN、iOS 本地网络权限和不同平台的
  实际互通仍需要双设备真机验收。

### 6.3 离线队列

1. 用户点击发送后，先把输入与附件副本持久化。
2. 消息立即以“待发送”形式出现在本机时间线。
3. 联网后逐个上传附件，再创建消息。
4. 成功后移除本地队列和暂存附件。
5. HTTP 4xx 显示失败、重试和删除；网络错误自动重连。
6. 消息和上传 ID 均由客户端生成，重试不会产生重复数据。

原生端使用 SQLite 保存队列元数据，并把附件复制到应用支持目录；如果剪贴板或
拖放内容只有内存字节而没有本地路径，也会先写入 `pending_media/` 再发送。Web
使用 IndexedDB 保存元数据和文件字节。

### 6.4 桌面托盘

- Windows 和 macOS 使用 `tray_manager`、`window_manager`。
- 由开机启动触发时始终保持隐藏，包括没有有效登录状态的情况；手动启动始终显示页面。
- 点击托盘切换窗口显示；关闭按钮只隐藏。
- 只有托盘菜单的“退出”会结束后台进程。

## 7. 本地运行

### 7.1 服务端

要求 Node.js 24 或更高版本。

```bash
cd server
npm ci
cp .env.example .env
npm run build
YEO_ACCOUNT_PASSWORD='至少8位密码' npm run account -- set owner
npm run dev
```

密码通过 `YEO_ACCOUNT_PASSWORD` 环境变量传入，避免长期写入配置文件。

默认数据目录为 `server/data`，监听 `127.0.0.1:2501`。初始化后可用以下命令检查：

```bash
curl http://127.0.0.1:2501/api/v1/health
```

本地需要同时查看 Web 页面时，先执行 `cd app && flutter build web --release --pwa-strategy=none`，随后使用
`STATIC_DIR="$PWD/../app/build/web" npm run dev` 启动服务端。生产环境仍由 Nginx 提供静态文件。

服务端测试：

```bash
cd server
npm test
npm run build
```

### 7.2 客户端

```bash
cd app
flutter pub get
flutter analyze
flutter test
flutter run -d macos
```

原生客户端默认服务器是 `http://127.0.0.1:2501`，可在登录界面修改。Web 端使用当前页面 origin，生产环境必须通过同一个 HTTPS 域名访问网页和 API。

## 8. 宝塔部署

### 8.1 服务端进程

1. 在宝塔安装 Node.js 24。
2. 将仓库部署到 `/www/wwwroot/YeomaiSync`。
3. 执行 `cd server && npm ci && npm run build && npm prune --omit=dev`。
4. 把 `server/.env.example` 复制为 `server/.env`，设置域名和数据目录。
5. 执行 `npm run account -- set owner` 创建账号。
6. 在宝塔“Node 项目”中把启动目录设为 `server`，启动命令设为 `npm start`。
7. 进程数量必须为 1，不要使用集群模式。

生产环境核心变量：

```dotenv
HOST=127.0.0.1
PORT=2501
DATA_DIR=/www/wwwroot/YeomaiSync/data
PUBLIC_ORIGIN=https://sync.example.com
TRUST_PROXY=1
COOKIE_SECURE=1
```

`TRUST_PROXY=1` 仅信任本机 Nginx 回环代理；Nginx 必须用 `$remote_addr` 覆盖客户端传入的 `X-Forwarded-For`，否则登录限流仍可被伪造 IP 绕过。

`data` 目录必须位于代码发布目录之外，且只有 Node 运行用户可以读写。

### 8.2 Web 与 Nginx

```bash
cd app
flutter build web --release --pwa-strategy=none
```

把网站根目录设为：

```text
/www/wwwroot/YeomaiSync/app/build/web
```

参考 [`deploy/nginx.yeomai.conf`](deploy/nginx.yeomai.conf) 配置 `/api/`、`/ws`、上传大小和静态缓存。关键值：

- `client_max_body_size 55m`
- API 关闭 `proxy_request_buffering`
- `/ws` 设置 `Upgrade` 和 `Connection "upgrade"`
- `index.html` 不缓存，带哈希的资源和引擎文件可以缓存
- HTTPS 证书由宝塔站点证书功能管理

### 8.3 数据备份

在宝塔计划任务中安排低流量备份。先停止 Node 项目，执行：

```bash
DATA_DIR=/www/wwwroot/YeomaiSync/data \
BACKUP_DIR=/www/backup/yeomai-sync \
./deploy/backup.sh
```

完成后重启 Node 项目。备份包含 SQLite 与媒体文件，两者必须作为同一份数据恢复。默认保留 14 天。

## 9. 客户端构建

修改 `app/assets/app_icon.png` 后，在仓库根目录执行以下命令即可同步生成五端应用图标和桌面托盘图标：

```bash
./scripts/generate-icons.sh
```

### 9.1 macOS、iOS、Web

```bash
./scripts/build-macos-ios-web.sh
```

产物：

- `artifacts/YeomaiSync-macos.zip`
- `artifacts/YeomaiSync-unsigned.ipa`
- `app/build/web/`

IPA 无签名，必须由使用者自行签名后才能真机安装。macOS 和 Windows 首版也未做开发者签名与公证。

### 9.2 Android

在安装 Android SDK/JDK 的构建机执行：

```bash
./scripts/build-android.sh
```

脚本使用 `--split-per-abi`，并输出 `artifacts/YeomaiSync-android-arm64.apk`。当前 release 使用本机调试签名，正式分发前应替换为自己的 keystore。

### 9.3 Windows

在 Windows PowerShell 执行：

```powershell
./scripts/build-windows.ps1
```

该脚本生成便携 zip。安装包使用 Inno Setup 打开 `app/windows/installer.iss` 构建，输出到 `artifacts/`。

### 9.4 GitHub Actions Release 与签名

仓库提供 `.github/workflows/release.yml`，仅支持在 GitHub Actions 页面手动触发：

```text
Actions → Build and Release → Run workflow
```

工作流会从 `app/pubspec.yaml` 的 `version` 自动读取版本（忽略 `+` 后的构建号），并用于安装包文件名、服务端包名、Git tag 和 Release 标题。修改版本时只需修改 `app/pubspec.yaml`，当前版本为 `1.0.5`，Release 会发布以下包体：

- `YeomaiSync-1.0.5-android-armeabi-v7a.apk`
- `YeomaiSync-1.0.5-android-arm64-v8a.apk`
- `YeomaiSync-1.0.5-android-x86_64.apk`
- `YeomaiSync-1.0.5-windows-x64-setup.exe`
- `YeomaiSync-1.0.5-macos.dmg`
- `YeomaiSync-1.0.5-ios-unsigned.ipa`
- `YeomaiSync-1.0.5-server.tar.gz`

服务端包面向 Linux x64 和 Node.js 24，已包含 `server/dist`、生产依赖、`app/build/web` 与 `deploy/`。在服务器执行 `tar -xzf YeomaiSync-1.0.5-server.tar.gz -C /www/wwwroot` 后会得到 `YeomaiSync/` 目录，不需要再运行 npm 构建。首次部署将 `server/.env.example` 复制为 `server/.env` 并填写实际配置，再执行 `npm run account -- set owner` 初始化账号。

#### Android 签名说明

当前 `app/android/app/build.gradle.kts` 的 release 构建使用 Android 调试签名：

```kotlin
signingConfig = signingConfigs.getByName("debug")
```

因此该 APK 可以直接侧载安装和测试，但**不能用于 Google Play 正式发布**，也不具备正式发布所需的稳定应用签名。正式发布前必须创建自己的 release keystore，把签名密钥放入 GitHub Actions Secrets，并将 Gradle release 构建切换到该签名配置。调试签名文件不能提交到 Git。

#### iOS 签名说明

GitHub Actions 使用以下命令构建：

```bash
flutter build ios --release --no-codesign
```

生成的 IPA 不包含 Apple 开发者签名，不能直接安装到 iPhone 或 iPad。使用者需要通过 Xcode、自己的 Apple Development 证书或可信的侧载工具重新签名。该文件不等同于 TestFlight 或 App Store 包；正式发布需要 Apple Developer Program、证书、Provisioning Profile 和 App Store Connect 流程。

Windows 和 macOS Release 产物当前也未做代码签名或 Apple 公证，首次启动时操作系统可能显示来源未验证警告。

### 9.5 单客户端构建

以下工作流可在 Actions 页面单独手动运行，同时上传 Actions Artifact，并更新 `v<version>` Release 中对应的客户端产物：

- `Build Android` → `YeomaiSync-<version>-android-<abi>.apk`
- `Build Windows` → `YeomaiSync-<version>-windows-x64-setup.exe`
- `Build macOS` → `YeomaiSync-<version>-macos.dmg`
- `Build iOS` → `YeomaiSync-<version>-ios-unsigned.ipa`
- `Build Web` → `YeomaiSync-<version>-web.zip`

各工作流同样从 `app/pubspec.yaml` 读取版本。需要一次性构建全部客户端并发布 Release 时，继续使用 `Build and Release`。

单客户端工作流使用 `gh release upload --clobber` 只替换同名文件，不影响其他客户端产物或 Release 说明。如果对应版本的 Release 尚不存在，会先创建一个基础 Release。

## 10. 验收清单

- Web、Windows、macOS、iOS、Android 均可输入服务器地址并登录。
- 一个端提交文字，其他在线端在正常网络下 2 秒内出现。
- 一条消息可携带最多 4 个附件，超过 50 MB 被拒绝。
- 视频只显示文件卡，点击下载原文件，不触发播放器。
- 断网提交后重启客户端，待发送项仍存在并在联网后只同步一次。
- 关闭 Windows/macOS 窗口后进程仍在线，托盘可恢复窗口。
- 滚动时间线能加载更早消息，断线重连后最新页与删除状态正确。
- 搜索消息文字和附件文件名时只返回匹配记录，并能继续加载更多结果。
- 删除消息后在线端立即移除，服务端原文件不可再下载。
- Nginx 可处理 50 MB 上传和长时间 WebSocket 连接。
- SQLite 与媒体目录位于持久化目录，备份恢复演练成功。
- 同一账号的原生设备能在设备列表中区分在线、仅云端在线和可局域直传。
- Web 设备只显示在线状态，没有局域网发送或接收入口。
- 局域网直传覆盖文字、单文件、4 文件、50 MB/200 MB 边界、SHA-256 不一致、
  取消、断连和重名场景。
- 服务端离线时直传元数据进入本地待同步队列，恢复联网后不会产生重复时间线记录。
- 删除直传记录不会删除任一设备已经保存的文件；收藏已完成直传后才会上传服务器。

## 11. 当前限制与后续升级

### 当前验证状态

截至 2026-12-06 的本地与线上快照：

- Flutter 静态分析无问题，32 项客户端测试通过。
- 服务端 TypeScript 编译通过，21 项 API/WebSocket/SQLite 集成测试通过。
- Web Release（`--pwa-strategy=none`）和 macOS Release 构建通过。
- 线上 Web 产物与本地构建哈希一致，API 健康检查通过。
- 在 macOS 实机验证了登录、在线消息、离线待发送、恢复联网后的自动重试、
  普通文字粘贴以及无路径剪贴板/拖放附件持久化。
- 设备身份签名、直传模型、直传卡片和服务器设备/元数据接口已有自动化测试。
- Windows、Android、iOS 尚未完成当前版本的本机构建和真机验收。
- 局域网直传核心链路已实现，但仍需完成 macOS、Windows、iOS、Android 之间的
  双设备实际互通、权限、防火墙和异常恢复验收。

当前明确不包含：

- 多用户、邀请、多频道和权限管理。
- APNs/FCM 后台推送。
- 视频播放、视频转码和缩略图服务。
- 端到端加密。
- 完整离线历史浏览。
- 商店审核、Apple 公证、Windows 代码签名。
- SQLite 多实例横向扩展。

已知风险：

- 原文件保留会包含 EXIF 等元数据，HEIC、MOV 或特殊编码在其他端可能无法预览，只能下载。
- 移动系统挂起 App 后不会实时接收，重新打开才会补齐。
- 浏览器关闭后 Web 端不在线。
- 客户端当前实际验证了 Web 和 macOS 构建；Windows、Android、iOS 需在对应构建
  设备完成构建和真机验收。
- 局域网直传依赖同一可直连子网和 Bonjour/mDNS；AP Isolation、VPN 和防火墙
  可能导致设备只能显示为“仅云端在线”。
- 移动系统挂起后 Bonjour 广播和本地监听会停止，不能承诺后台自动接收。
- 当前备份要求短暂停止 Node，以确保 SQLite 与媒体文件一致。

