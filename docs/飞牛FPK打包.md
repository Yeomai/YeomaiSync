# 飞牛 fnOS FPK 打包通用实践

> 本文是独立于具体项目的通用经验整理，示例名称、目录、端口和应用结构均为占位内容。实际打包时应以目标 fnOS 版本和官方最新文档为准。

## 1. 先确定应用形态

开始搭 FPK 目录前，先确定应用属于哪一类：

| 类型 | 适合场景 | 重点 |
| --- | --- | --- |
| 纯静态应用 | 只提供页面或轻量前端资源 | UI 入口、静态资源路径、图标 |
| 动态 Web 应用 | 带后端、API、WebSocket 或数据库 | 生命周期、端口或统一网关、数据目录 |
| 托管运行时应用 | 依赖 Python、Node.js、Java 等系统托管运行时 | `install_dep_apps`、`PATH`、干净设备验证 |
| 自带原生二进制的应用 | 使用 Go、Rust、C/C++、Electron 辅助进程等 | CPU 架构、glibc、动态库、可执行权限 |
| Docker Compose 应用 | 多容器、复杂依赖或需要固定运行环境 | `docker-project` 资源声明、挂载路径和 Socket |

不要只看开发机能不能运行。FPK 最终要在 fnOS 设备上由专用用户、受限目录和不同的 CPU 架构执行。

## 2. 推荐工具与版本策略

使用飞牛官方提供的 `fnpack`。不同版本对签名、`--nosign`、证书和打包参数的支持可能不同，打包前先执行：

```bash
fnpack --help
fnpack cert --help
fnpack build --help
```

建议固定团队验证过的 `fnpack` 版本，并在发布记录中注明，避免同一源码在不同机器上产生不同结果。

### macOS 提示“killed”或无法验证

这通常是 macOS 对下载文件的隔离提示，不一定代表 `fnpack` 损坏。确认文件来自官方下载地址后，在“系统设置 → 隐私与安全性”中允许该文件运行。

这与 FPK 的应用签名是两套独立机制：

- `chmod +x` 解决文件执行权限。
- macOS 安全设置解决系统对下载文件的拦截。
- FPK 开发者证书解决应用包的来源和完整性校验。

## 3. 推荐目录结构

一个服务型应用的基础结构如下：

```text
myapp/
├── app/
│   ├── runtime/                  # 实际运行文件
│   └── ui/
│       ├── config
│       └── images/
│           ├── icon_64.png
│           └── icon_256.png
├── cmd/
│   ├── main
│   ├── install_init
│   ├── install_callback
│   ├── upgrade_init
│   ├── upgrade_callback
│   ├── uninstall_init
│   ├── uninstall_callback
│   ├── config_init
│   └── config_callback
├── config/
│   ├── privilege
│   └── resource
├── wizard/
│   ├── install
│   ├── config
│   └── uninstall
├── manifest
├── ICON.PNG
└── ICON_256.PNG
```

注意事项：

- 生命周期脚本必须带 shebang，并保留可执行权限。
- `manifest` 没有扩展名。
- JSON 文件不能带注释，也不能有尾随逗号。
- 目录和文件名大小写要一致，Linux 文件系统区分大小写。
- 不要将未使用的调试文件、密钥、日志、临时数据库或构建缓存打进包内。

## 4. 构建与打包目录分离

不要直接修改上一次生成的 FPK，也不要在临时目录中反复覆盖旧内容。

推荐流程：

```text
clean staging
→ copy runtime artifacts
→ normalize permissions and symlinks
→ validate required files and JSON
→ run fnpack
→ inspect artifact
→ install on clean fnOS device
→ sign and submit
```

实践建议：

- 每次从空的 staging 目录开始。
- 编译在构建机完成，安装包只携带运行所需产物。
- 构建产物和源码目录分开，便于确认包里到底有什么。
- 自动化脚本在调用 `fnpack` 前主动检查关键文件，不要等上传后才暴露缺文件。
- 产物文件名包含应用名、版本和目标架构，防止 x86 与 ARM 包混淆。

## 5. `manifest` 的关键字段

最小示例：

```ini
appname=myapp
version=1.0.0
display_name=My App
desc=应用简介
source=thirdparty
platform=all
maintainer=Example Team
maintainer_url=https://example.com
desktop_uidir=ui
desktop_applaunchname=myapp.main
ctl_stop=true
```

### 应用标识

- `appname` 必须是稳定的唯一标识，应用发布后不要随意修改。
- 修改 `appname` 会影响已安装应用识别、升级关系、用户组、目录和入口前缀。
- `version` 应遵循可比较、可排序的版本格式。
- `display_name`、`desc` 和应用内截图应反映真实功能。

### 平台

```ini
platform=x86
platform=arm
platform=all
```

只有在包内不含任何架构相关文件时，才可以使用 `platform=all`。

以下任一情况都应分别生成 x86 和 ARM 包：

- 包内含 ELF、`.so`、`.node` 等原生文件。
- 引入了带原生绑定的依赖。
- 引入了预编译二进制。
- 引入的容器镜像只支持单一架构。

### 最低系统版本

```ini
os_min_version=1.2.1200
```

只能声明真实测试过的版本范围。使用多端口或向导变量作为服务端口等较新能力时，必须把 `os_min_version` 设置为该能力实际引入的版本。

### 服务端口

静态或自行管理端口的应用可以设置：

```ini
checkport=false
```

固定或向导驱动的端口可以使用：

```ini
service_port=${wizard_port}
```

但必须核对目标 fnOS 版本是否支持向导变量和多端口。低版本系统可能无法正确解析该写法，因此不要只声明一个过低的 `os_min_version` 后使用新特性。

### 运行时依赖

例如：

```ini
install_dep_apps=python312
install_dep_apps=nodejs_v22
install_dep_apps=database>2.2.2:cache
```

依赖检查通常不递归解析。应用直接使用了哪些依赖，就明确声明哪些依赖；不要依赖其他包的间接依赖“顺便安装”。

## 6. 生命周期脚本

`cmd/main` 至少处理以下参数：

```bash
#!/bin/bash

case "$1" in
  start)
    # 启动服务
    exit 0
    ;;
  stop)
    # 停止服务
    exit 0
    ;;
  status)
    # 0 表示运行中，3 表示未运行
    exit 3
    ;;
  *)
    exit 1
    ;;
esac
```

退出码约定：

- `0`：成功；对 `status` 表示正在运行。
- `1`：失败或未知命令。
- `3`：对 `status` 表示未运行。

### 为什么脚本必须幂等

安装、升级、配置恢复和人工排障都可能重复执行生命周期脚本。脚本应做到：

- 重复启动不会产生多个后台进程。
- 重复停止不会因 PID 文件不存在而失败。
- 目录创建使用 `mkdir -p`。
- PID 文件写入是原子的或可验证的。
- 发现旧 PID 时应先检查进程归属，不能直接对任意进程发送信号。
- 配置变更前后都能恢复到一致状态。

### 推荐的生命周期顺序

| 阶段 | 推荐动作 |
| --- | --- |
| 升级前 | 停止旧进程，确认旧版本已退出 |
| 升级后 | 执行迁移、校验，再启动或等待系统启动 |
| 配置变更前 | 停止旧进程 |
| 配置变更后 | 写入新配置并用新参数启动 |
| 卸载前 | 停止进程，移除 Socket 和 PID |
| 卸载后 | 根据用户选择保留或删除数据 |

### 用户可见错误

生命周期脚本失败时，将简短、可操作的错误写入 `TRIM_TEMP_LOGFILE`：

```bash
printf '%s\n' "配置文件缺失，请重新执行应用配置。" > "${TRIM_TEMP_LOGFILE}"
exit 1
```

不要只写 `failed`，也不要把密码、令牌或完整私密配置写入日志。

## 7. 使用系统目录，不要硬编码安装路径

常见环境变量：

| 变量 | 用途 |
| --- | --- |
| `TRIM_APPDEST` | 已安装的只读应用文件目录 |
| `TRIM_PKGETC` | 应用配置目录 |
| `TRIM_PKGVAR` | 需要持久化的运行数据目录 |
| `TRIM_PKGTMP` | 临时目录 |
| `TRIM_PKGHOME` | 应用用户数据目录 |
| `TRIM_APPNAME` | 应用标识 |
| `TRIM_APPVER` | 当前版本 |
| `TRIM_OLD_APPVER` | 升级前版本 |
| `TRIM_TEMP_LOGFILE` | 面向用户的错误日志 |
| `TRIM_SERVICE_PORT` | 声明的服务端口 |

路径选择：

- 程序、前端静态资源和只读模板放在 `TRIM_APPDEST`。
- 配置、证书和持久设置放在 `TRIM_PKGETC`。
- 数据库、索引、导入任务、运行状态和日志放在 `TRIM_PKGVAR`。
- 临时文件放在 `TRIM_PKGTMP`。
- 不要把可写数据放到 `TRIM_APPDEST`，升级时该目录可能被整体替换。

Shell 中引用路径变量时必须加引号：

```bash
"${TRIM_PKGETC}/config.json"
```

## 8. 运行权限与资源声明

### 默认使用专用包用户

```json
{
  "defaults": {
    "run-as": "package"
  }
}
```

原则：

- 默认使用 `package`，不要为了省事使用 `run-as=root`。
- 只有准备目录、访问设备或执行系统集成等必要步骤才使用特权脚本。
- 长期运行并对外提供访问的进程应降权到专用用户。
- 只加入确实需要的系统用户组。
- 用户文件访问应由用户授权或通过资源声明获得。

### 谨慎声明资源

`config/resource` 只写应用实际需要的资源，例如共享目录、系统命令链接或 Docker 项目。不要为了调试方便暴露内部目录或通用命令名。

资源名称应在版本之间保持稳定，避免升级后出现重复共享目录、链接冲突或数据位置变化。

## 9. 安装、配置与卸载向导

向导字段会成为同名环境变量。示例：

```json
[
  {
    "stepTitle": "基础设置",
    "items": [
      {
        "type": "text",
        "field": "wizard_port",
        "label": "服务端口",
        "initValue": "8080",
        "rules": [
          {
            "required": true,
            "message": "请输入端口"
          },
          {
            "pattern": "^[0-9]+$",
            "message": "端口只能包含数字"
          }
        ]
      }
    ]
  }
]
```

实践建议：

- 自定义字段统一使用 `wizard_` 前缀，不要占用 `TRIM_` 系统前缀。
- 字段名一旦发布应尽量稳定，因为后端脚本依赖同名环境变量。
- 只询问无法安全自动检测或设置默认值的项目。
- 默认值要可直接运行，同时允许用户修改。
- 前端规则不能代替生命周期脚本中的二次校验。
- 密钥类字段使用 `password`，且不要回显到日志。
- 端口、路径、用户名和枚举值都视为不可信输入。
- 修改端口或路径后，应明确提示用户需要放行的协议、端口和重启影响。

### 卸载时保护数据

如果应用保存用户数据，应在卸载向导中让用户明确选择：

- 保留数据。
- 删除所有数据。

删除分支必须验证目标路径，只允许删除系统提供的应用数据目录。不要仅因为使用了 `rm -rf` 就认为字符串来自系统变量就一定安全。

推荐增加路径白名单或后缀校验，并在不匹配时拒绝删除。

## 10. 应用入口：端口服务与统一网关

### 端口服务

适合应用自己监听 TCP 端口，并且不需要复用 NAS 登录态的场景。

```json
{
  ".url": {
    "myapp.main": {
      "title": "My App",
      "icon": "images/icon_{0}.png",
      "type": "url",
      "protocol": "http",
      "port": "${wizard_port}",
      "url": "/",
      "allUsers": true
    }
  }
}
```

注意：

- `type=url` 通常打开独立浏览器页面。
- `type=iframe` 适合嵌入桌面窗口。
- `port` 和 `url` 必须与应用实际监听方式一致。
- 使用网关时，`port` 和 `protocol` 不参与路由。

### 统一网关

适合复用 fnOS 域名、接入系统登录态、支持 WebSocket 或提供 API 的应用。

```json
{
  ".url": {
    "myapp.main": {
      "title": "My App",
      "icon": "images/icon_{0}.png",
      "type": "iframe",
      "protocol": "",
      "gatewayPrefix": "/app/myapp",
      "gatewaySocket": "app.sock",
      "url": "/app/myapp",
      "allUsers": true
    }
  }
}
```

统一网关常见坑：

- `gatewaySocket` 只填写 Socket 文件名，不要填写任意绝对路径。
- 应用服务必须实际监听 `${TRIM_APPDEST}/app.sock`。
- `gatewayPrefix`、入口 `url` 和前端生成的 API 路径必须一致。
- 所有 HTTP 和 WebSocket 路由都应位于稳定的网关前缀下。
- 前端资源使用绝对根路径时，经过 `/app/myapp` 可能返回 404，需要设置 base path 或生成时改写资源 URL。
- 网关只负责系统登录校验，不替代应用自己的业务权限检查。

## 11. 原生依赖与跨架构打包

这是 FPK 打包最常见的故障来源。

### 不要在 macOS 开发目录中直接复用原生依赖

如果应用包含以下文件，开发机架构和目标 NAS 架构必须分别检查：

```text
*.node
*.so
*.dylib
*.dll
可执行二进制
数据库客户端
图像处理库
密码哈希库
压缩库
```

macOS 上安装的依赖即使目录名看起来正确，也不能直接放进 Linux 包。

### 分别准备目标架构依赖

示例思路：

```bash
npm install --os=linux --cpu=x64 --libc=glibc <native-package>
npm install --os=linux --cpu=arm64 --libc=glibc <native-package>
```

其他包管理器也要显式指定目标和 libc，并在打包前删除不匹配架构的版本。

必须检查：

- 包内是否同时混入 macOS、Windows 或其他 CPU 的二进制。
- 目标设备是否使用 glibc 或 musl。
- 最低 glibc 版本是否满足二进制要求。
- 动态库是否真的随包携带。
- 可执行位是否保留。

### 可执行验证

在打包机无法直接执行目标架构文件时，至少使用工具检查：

```bash
file ./runtime/bin/myapp
readelf -h ./runtime/bin/myapp
readelf -d ./runtime/bin/myapp
```

最终必须在真正的 x86 和 ARM 测试设备上启动一次。仅凭文件存在不能证明依赖完整。

### 绝对软链接

源码目录、pnpm 或构建缓存中常见指向构建机绝对路径的软链接。FPK 安装后这些路径不存在，可能导致：

- 包解析失败。
- 运行时报模块或文件不存在。
- 安装包把开发机路径泄露进产物。
- 软链接逃逸出应用目录。

打包前应：

1. 遍历 staging 目录查找软链接。
2. 将绝对软链接改成相对链接。
3. 删除指向 staging 外部的链接。
4. 删除断链。
5. 在 `fnpack` 前再次断言没有绝对软链接。

## 12. Web 资源路径

Web 应用通过独立根路径访问和通过 `/app/{appname}` 访问时，资源解析规则不同。

常见问题：

- CSS 中写死 `url(/asset.png)`。
- 前端路由只识别 `/`，无法识别 `/app/myapp/...`。
- Service Worker、WebSocket 和 API 基址仍指向站点根目录。
- 反向代理后仍生成 HTTP 绝对地址。

解决顺序：

1. 优先使用框架的 base path 或 public path 配置。
2. 检查生成后的 HTML、CSS、JS 中是否仍有错误的根路径。
3. API 和 WebSocket 地址使用当前页面的 origin 或 pathname 推导。
4. 不要只修首页；同时测试深层页面刷新、静态资源和 WebSocket。

## 13. 签名、测试与上架

### 私钥和证书

推荐流程：

```bash
openssl req -new -newkey rsa:2048 -nodes \
  -keyout developer.key \
  -out developer.csr \
  -subj "/CN=fnOS Development/O=fnOS/OU=P1"

chmod 600 developer.key
```

原则：

- 只上传 CSR 给开发者中心。
- 私钥只保存在本地受控位置并做好备份。
- 不要把私钥放进源码、FPK、日志、CI 工件或公开缓存。
- 导入证书后使用 `fnpack cert status` 检查状态、有效期和本地文件位置。
- 证书与私钥必须配套，证书必须属于当前开发者账号和应用归属。

### 无签名包只用于本地测试

```bash
fnpack build --nosign
```

这类包不能提交上架，也不应作为公开分发格式。

正式包：

```bash
fnpack build
```

或显式指定签名材料：

```bash
fnpack build \
  --key /secure/path/developer.key \
  --cert /secure/path/developer.crt
```

签名完成后不要再解压、修改并重新压回 FPK。包内容变化会使签名或校验文件失效，应重新执行完整打包。

### 证书过期

- 已经审核并发布的旧版本通常不需要因证书到期而重新“补签”，但商店后续的下载或安全校验规则仍应以平台当前说明为准。
- 发布新版本时必须使用当前有效证书完整重新打包和签名。
- 过期、注销、私钥不匹配或证书归属不一致的包会被拒绝。
- 建议在到期前完成续签、签名和测试，不要等到旧包无法继续更新时再处理。

## 14. 必须完成的测试矩阵

FPK 打包成功不等于可发布。至少测试：

### 安装与启动

- 在干净 fnOS 设备手动安装。
- 使用 `appcenter-cli` 安装一次。
- 安装向导字段和校验规则正常。
- 首次启动成功。
- 桌面入口可以打开。
- 应用中心显示正确状态。

### 启停与状态

- `start` 后服务可用。
- 重复 `start` 不产生多个实例。
- `stop` 后端口和 Socket 正常释放。
- `status` 返回码正确。
- fnOS 重启后自动恢复。

### 配置

- 修改端口或路径后旧实例停止。
- 新配置真正生效。
- 新端口或新入口可访问。
- 非法输入不会破坏现有配置。
- 配置失败后可以恢复到可用状态。

### 升级

- 从上一发布版本覆盖升级。
- 数据、配置和用户文件保留。
- 数据库或文件格式迁移只执行一次。
- 旧进程完全退出。
- 升级失败时日志可定位问题。

### 卸载

- 默认保留数据。
- 选择删除时只删除该应用的数据目录。
- 取消卸载或路径异常时不误删。

### 架构

- x86 包在 x86 设备启动。
- ARM 包在 ARM 设备启动。
- 不支持的 `platform` 声明不会造成“能安装但无法启动”。

### 网络

- HTTP、HTTPS 代理设置与文档一致。
- API、WebSocket、文件下载和深层路由均可用。
- 需要额外协议的，同步验证防火墙和协议声明。

## 15. 常见故障与排查表

| 现象 | 常见原因 | 排查 |
| --- | --- | --- |
| `fnpack` 在 macOS 被 killed | 系统隔离或文件不是官方版本 | 确认来源，查看隐私与安全性设置 |
| 上传后无法解析 | 缺 `manifest`、图标、`cmd/`、`wizard/` 或 JSON 非法 | 本地先做结构和 JSON 校验 |
| 包能安装但入口打不开 | 入口 ID、端口、URL、类型或 Socket 不匹配 | 对照 `app/ui/config` 与实际监听 |
| 统一网关返回 404 | `gatewayPrefix`、`url`、Socket 或路由不一致 | 检查 `/app/{appname}` 和 `app.sock` |
| 页面能开但资源 404 | 前端仍使用站点根路径 | 配置 base path，检查 CSS 和 JS |
| 启动时报 `Exec format error` | 架构不匹配 | `file`/`readelf` 检查，分架构打包 |
| 启动时报 `GLIBC_x.y not found` | 构建机 glibc 比目标设备新 | 降低构建环境 glibc，或改用兼容运行时 |
| 缺 `.so` 或模块 | 原生依赖未按目标平台安装 | 单独安装 Linux 目标依赖，清掉其他平台版本 |
| 重启后数据丢失 | 写到了只读应用目录或临时目录 | 改写到 `TRIM_PKGVAR`/`TRIM_PKGETC` |
| 升级后服务没启动 | 升级脚本未处理启停，或迁移失败 | 检查 `upgrade_init`、`upgrade_callback` 和日志 |
| 修改配置后仍用旧值 | 只更新文件未重启，或脚本未读取新环境变量 | 修正 `config_init`/`config_callback` |
| 卸载后数据误删 | 删除路径校验不足 | 使用允许清单，只删应用专属目录 |
| 证书签名提示不一致 | 证书、私钥、账号或应用不匹配 | 核对 `fnpack cert status` 和上传账号 |
| 上传提示过期证书 | 证书已过期 | 重新签发并完整打包 |
| 本地正常、用户安装失败 | 测试设备有缓存依赖或网络差异 | 在干净设备断网/联网分别验证 |

## 16. 发布前检查清单

- [ ] 使用官方且版本明确的 `fnpack`
- [ ] staging 目录从空白开始
- [ ] `manifest` 字段完整、标识稳定、版本正确
- [ ] `platform` 与实际二进制架构一致
- [ ] `os_min_version` 与所用能力一致
- [ ] 运行时依赖已声明
- [ ] `cmd/main` 可执行，覆盖 `start`、`stop`、`status`
- [ ] 所有生命周期脚本可重复执行
- [ ] JSON 文件通过解析校验
- [ ] 图标尺寸和路径正确
- [ ] 桌面入口与真实监听端口、Socket、URL 一致
- [ ] 统一网关资源路径经过基路径测试
- [ ] 可写数据只放在持久化目录
- [ ] 没有绝对软链接、断链或跨目录软链接
- [ ] 没有混入 macOS、Windows 或错误 CPU 的原生文件
- [ ] 没有私钥、令牌、测试数据库和开发日志
- [ ] 使用 `--nosign` 包完成本地安装测试
- [ ] 使用有效证书生成最终签名包
- [ ] 签名后未再修改包内容
- [ ] 在干净设备完成安装、启动、停止、配置、升级和卸载测试
- [ ] x86 和 ARM 包分别验证
- [ ] 商店截图、说明、审核说明与实际功能一致

## 17. 推荐的成功路径

1. 先用最小可运行包打通安装和桌面入口。
2. 再加入生命周期、数据目录和卸载保护。
3. 然后接真实运行时、数据库和网络服务。
4. 单独处理原生依赖和跨架构产物。
5. 在干净设备完成无签名包闭环测试。
6. 再配置开发者证书生成正式签名包。
7. 对正式包重新执行完整测试，避免测试后再改包。
8. 提交前做一次“只看包内内容”的安全和结构审计。

先让最小链路跑通，比一开始把所有功能塞进安装流程更容易定位问题。

## 18. 信息来源

官方文档：

- [fnpack](https://developer.fnnas.com/docs/cli/fnpack/)
- [Manifest](https://developer.fnnas.com/docs/core-concepts/manifest/)
- [应用框架与生命周期](https://developer.fnnas.com/docs/core-concepts/framework/)
- [环境变量](https://developer.fnnas.com/docs/core-concepts/environment-variables/)
- [应用权限](https://developer.fnnas.com/docs/core-concepts/privilege/)
- [应用资源](https://developer.fnnas.com/docs/core-concepts/resource/)
- [用户向导](https://developer.fnnas.com/docs/core-concepts/wizard/)
- [应用入口](https://developer.fnnas.com/docs/core-concepts/app-entry/)
- [统一网关](https://developer.fnnas.com/docs/core-concepts/gateway-registration/)
- [运行时环境](https://developer.fnnas.com/docs/core-concepts/runtime/)
- [应用依赖](https://developer.fnnas.com/docs/core-concepts/dependency/)
- [创建应用示例](https://developer.fnnas.com/docs/quick-started/create-application/)
- [测试应用](https://developer.fnnas.com/docs/quick-started/test-application/)
- [应用签名](https://developer.fnnas.com/docs/quick-started/app-signing/)
- [上架应用](https://developer.fnnas.com/docs/quick-started/publish-application/)

工程经验来源：

- 官方字段和生命周期规范。
- 原生二进制、动态库和运行时的跨架构验证经验。
- FPK staging 目录的软链接、权限和隐私审计经验。
- 生命周期脚本幂等、升级迁移和卸载数据保护经验。
- 干净设备安装、配置变更、升级和多架构回归测试经验。

