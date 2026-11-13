# APIMan — 你的 API Key 保险箱

把散落在各处的 API Key 集中管理：**后端只存密文（端到端加密）**，macOS 菜单栏常驻应用帮你按平台/名称取用、一键复制。

```
┌──────────────────────────┐            ┌──────────────────────────────┐
│  macOS 菜单栏应用 (SwiftUI) │  HTTPS    │  Go 后端（NAS 上 Docker 运行）   │
│  · 搜索/选择平台或自定义名称 │ ────────▶ │  · 只存密文 + 元数据            │
│  · 掩码显示 + 复制按钮      │  Bearer   │  · 单用户 token 鉴权           │
│  · 新建 key（本地加密后上传）│   token   │  · SQLite 单文件              │
└──────────────────────────┘            └──────────────────────────────┘
```

## 安全模型（端到端加密）

- 每条 key 用 **AES-256-GCM** 加密，每次加密随机 nonce（同一明文每次密文不同）。
- 主密钥由你的**主密码**经 **PBKDF2-HMAC-SHA256（21 万次迭代）**派生，只存在 macOS Keychain 里（`AfterFirstUnlock`，重启后自动解锁）。
- 后端**永远接触不到明文和主密码**——它只是"哑保险箱"，只存你上传的密文。即使 NAS 硬盘/数据库被偷走，攻击者拿到的也是无法解密的密文。
- 明文只在你点击"复制"的瞬间进入剪贴板，可开启"20 秒后自动清空"。
- NAS 上的 `data/apiman.db` 建议纳入备份。

## 目录结构

```
server/    Go 后端：store(SQLite) + api(鉴权/CRUD) + Dockerfile + docker-compose
docs/      开发文档：docs/windows-client.md（Windows 客户端开发指南：API + 加密兼容）
macos/     SwiftUI 菜单栏应用（SwiftPM，零第三方依赖）
  Scripts/make-app.sh   打包为 .app（菜单栏常驻，ad-hoc 签名）
  Scripts/e2e.swift     端到端联调工具（验证部署是否可用）
```

## 后端：在本机开发运行

```bash
cd server
API_TOKEN=$(openssl rand -hex 32) go run ./cmd/server   # 默认监听 :8080，库文件 apiman.db
go test ./...                                            # 跑测试
```

## 部署到 NAS（Docker）

在 NAS 或任何装了 Docker 的机器上：

```bash
cd server
cp .env.example .env        # 用 openssl rand -hex 32 生成 API_TOKEN 填进去
docker login ghcr.io --username <你的GitHub用户名> --password <含 read:packages 的token>
docker compose up -d        # 拉取 CI 构建好的镜像并启动
```

镜像由 GitHub Actions 在每次推送时用**同一份 `server/Dockerfile`** 构建并推到 `ghcr.io/blkot/apiman`（`latest` + commit sha 两个 tag，linux/amd64 + arm64）——NAS 上跑的与 CI 测试过的完全是同一个产物。

- 仓库是私有的，GHCR 镜像默认也是私有包，所以 NAS 上要先 `docker login ghcr.io`（用有 `read:packages` 权限的 token）。也可以只在 .env 里改 `APIMAN_IMAGE` 钉住某个 commit。
- 离线或 CI 还没跑过时，可回退为本地构建（同一份 Dockerfile）：`.env` 里设 `APIMAN_IMAGE=apiman-server:latest` 并给 compose 里的 `build: .` 去掉注释，然后 `docker compose up -d --build`。
- 在 Apple Silicon Mac 上替 NAS（Intel J4125 = linux/amd64）交叉构建镜像：
  `docker build --platform linux/amd64 -t apiman-server .`
- 数据库落在 `server/data/apiman.db`（compose 里映射到容器 `/data`）。
- 把 NAS 的 `8080` 端口在路由器/防火墙开放给局域网，或给 mac 填 NAS 的局域网 IP，例如 `http://192.168.1.10:8080`。
- **只有加密数据走网络，明文 key 永不离开你的 Mac。**

### 常见问题排查

- **容器一直在重启（docker ps 显示 restarting）**：先看崩溃原因
  `docker logs --tail 50 apiman`。最常见两类：
  - `API_TOKEN environment variable is required` → `.env` 没填或没生效，检查 `docker compose config | grep API_TOKEN`。
  - `open store: ... permission denied` → `/data` 挂载目录权限问题（老镜像以非 root 运行）。更新到最新镜像：`docker compose pull && docker compose up -d`。
- **容器是 healthy 但 App 连不上**：确认 `docker ps` 里端口 `0.0.0.0:8080` 已发布、App 里填的地址端口正确（`http://<NAS-IP>:8080`，别漏 http://）、NAS 防火墙已放行 8080。App 的报错现在会明确区分「连不上 / 超时 / 无网络」。

### 日志（排查用）

- **服务端**：日志同时输出到 `docker logs apiman` 和持久卷上的 `server/data/apiman.log`（重启不丢，`LOG_PATH` 可改）。每行含时间、客户端 IP、方法、路径、状态码、耗时。
- **客户端**：`~/Library/Logs/APIMan/apiman.log`，记录启动、状态切换、每次请求（方法/路径/状态码/耗时）、增删改、复制、备份导入导出、解密失败等。日志**不含任何密钥明文、主密码或 token**（只记录是否已设置）。
- 排查连接问题：先看客户端 `tail -f ~/Library/Logs/APIMan/apiman.log`（有没有发出请求、报什么错），再 `docker logs apiman` 看服务端有没有收到请求。

## macOS 应用

```bash
cd macos
swift run                                   # 简单跑（开发）
# 或者打成正式 .app（无 Dock 图标，只驻留菜单栏）：
./Scripts/make-app.sh && open dist/APIMan.app
```

首次启动：设置主密码（≥8 位）→ 在设置里填服务器地址和 API Token → 开始使用。

- 点菜单栏图标 → 搜索平台/名称 → 点复制按钮即可复制原始 key；👁 临时显示明文；右键可**编辑**或删除。
- 复制后默认开启「20 秒自动还原剪贴板」：把剪贴板还原成复制 key 之前的内容，而不是简单清空（可在设置关闭）。
- `+` 新建：常见平台下拉（OpenAI / Anthropic / DeepSeek…）+ **Custom 自定义名称**，粘贴 key，本地加密后保存。
- 设置里可**导出备份 / 从备份恢复**：备份文件用导出密码加密（PBKDF2 + AES-GCM 包裹主密钥），换设备时用它恢复主密钥并同步条目。
- **平台图标**：列表和分组标题显示各平台 logo。图标是本地文件（`macos/Sources/APIMan/Icons/`，命名规则见该目录 README），没有图标文件的平台（含自定义名称）自动显示品牌色字母头像；放入 PNG 后重新 `./Scripts/make-app.sh` 即生效。

### 验证部署连通性

```bash
cd macos
xcrun swiftc Sources/APIMan/Models.swift Sources/APIMan/APIClient.swift \
    Sources/APIMan/CryptoStore.swift Sources/APIMan/AppLog.swift \
    Scripts/e2e.swift -o /tmp/apiman-e2e
codesign --force --sign - /tmp/apiman-e2e        # CLI 访问 Keychain 需要签名
/tmp/apiman-e2e http://<NAS-IP>:8080 <API_TOKEN>
```

它会真实完成「派生密钥 → 加密 → 上传 → 拉取 → 解密 → 错钥拒绝 → 删除」全链路。

## API

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/api/health` | 健康检查（无需鉴权） |
| GET | `/api/keys` | 列出所有条目（含密文，客户端本地解密） |
| POST | `/api/keys` | 存一条 `{platform, label?, note?, cipher, id?}`，cipher 为客户端加密后的 base64；`id` 可选（备份导入时指定，缺省服务端生成） |
| GET | `/api/keys/{id}` | 取单条 |
| PUT | `/api/keys/{id}` | 整体更新（编辑 key） |
| DELETE | `/api/keys/{id}` | 删除 |

请求头：`Authorization: Bearer <API_TOKEN>`。

> 注：早期设计里"列表不含密文、详情单独取"，实现时改为列表直接带密文——密文本就对客户端无秘密，这样菜单栏打开时一次请求即可展示全部掩码，减少往返。安全语义不变。

## 路线图

- [x] 后端 + 端到端加密 + 菜单栏基本取用
- [x] 编辑/更新已有 key（右键 → 编辑）
- [x] 剪贴板自动还原（复制后还原为原内容）
- [x] 多设备：导出/导入备份（导出密码 + 盐，端到端）
- [x] CI：Go/Swift 测试 + 自动构建 Docker 镜像到 GHCR
- [ ] 应用图标 / 菜单栏 icon 美化
- [ ] 自动更新（Sparkle）
- [ ] 复制历史（最近 N 个 key）
- [ ] CLI（`apiman get openai --copy`）
