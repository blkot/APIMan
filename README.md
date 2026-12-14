# APIMan — 你的 API Key 保险箱

把散落在各处的 API Key 集中管理：**后端只存密文（端到端加密）**，macOS 客户端或浏览器 Web 界面帮你按平台/名称取用、一键复制。

```
┌──────────────────────────┐            ┌──────────────────────────────┐
│  macOS 客户端 / 浏览器 Web UI│  HTTPS    │  Go 后端（NAS 上 Docker 运行）   │
│  · 搜索/选择平台或自定义名称 │ ────────▶ │  · 只存密文 + 元数据            │
│  · 掩码显示 + 复制按钮      │  Bearer   │  · 单用户 token 鉴权           │
│  · 新建 key（本地加密后上传）│   token   │  · SQLite 单文件              │
└──────────────────────────┘            └──────────────────────────────┘
```

## 安全模型（端到端加密）

- 每条 key 用 **AES-256-GCM** 加密，每次加密随机 nonce（同一明文每次密文不同）。
- 主密钥由你的**主密码**经 **PBKDF2-HMAC-SHA256（21 万次迭代）**派生，默认存在 macOS Keychain（`AfterFirstUnlock`，重启后自动解锁）。
- 开启跨平台同步后，客户端会把 vault key 用主密码派生的密钥包裹后存到服务器；服务端仍无法解密，只会多一份 **wrapped key + KDF 盐**。
- 后端**永远接触不到明文和主密码**——它只存条目密文和（可选的）包裹后的 vault key。即使 NAS 硬盘/数据库被偷走，攻击者拿到的也是无法解密的密文；但开启同步后可以对 wrapped key 做离线暴力尝试，所以主密码要足够强。
- 明文只在你点击"复制"的瞬间进入剪贴板，可开启"20 秒后自动清空"。
- NAS 上的 `data/apiman.db` 建议纳入备份。

## 目录结构

```
server/    Go 后端：store(SQLite) + api(鉴权/CRUD) + Dockerfile + docker-compose
server/web/ Web 前端（内嵌静态资源 + 供应商 logo：浏览器 WebCrypto 加解密）
docs/      开发文档：docs/windows-client.md（Windows 客户端开发指南：API + 加密兼容）
macos/     SwiftUI 菜单栏应用（SwiftPM，零第三方依赖）
  Scripts/make-app.sh   打包 .app + apiman CLI（支持 Developer ID 签名）
  Scripts/install-launchagent.sh  登录时启动 APIMan/Broker
  Scripts/e2e.swift     端到端联调工具（验证部署是否可用）
```

## 后端：在本机开发运行

```bash
cd server
API_TOKEN=$(openssl rand -hex 32) go run ./cmd/server   # 默认监听 :8080，库文件 apiman.db
go test ./...                                            # 跑测试
```

本地默认只输出到终端；Docker Compose 会显式设置
`LOG_PATH=/data/apiman.log`。本地如需文件日志可设置
`LOG_PATH=/tmp/apiman.log`；显式路径无法打开时服务器会警告并继续使用 stdout。

```bash
# 可选：本地文件日志
API_TOKEN=$(openssl rand -hex 32) LOG_PATH=/tmp/apiman.log go run ./cmd/server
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
- 把 NAS 的 `APIMAN_HTTP_PORT`（默认 8080）端口在路由器/防火墙开放给局域网，或给 mac 填 NAS 的局域网 IP，例如 `http://192.168.1.10:8080`。如果 8080 已被占用（本 NAS 上被 comfy-gallery 使用），在 `.env` 里设 `APIMAN_HTTP_PORT=11111`。
- **想在局域网用 Web 界面**：浏览器要求 HTTPS。运行 `./scripts/gen-cert.sh <NAS-IP> [别名...]` 生成自签证书后，用 `docker compose -f docker-compose.yml -f docker-compose.tls.yml up -d` 启动，访问 `https://<NAS-IP>:8443/`。详见「Web 界面」。
- **只有加密数据走网络，明文 key 永不离开你的 Mac。**

### 容器 PID 安全（重要）

- 镜像内以 tini 作为 PID 1（`ENTRYPOINT ["/sbin/tini", "--", "/app/apiman"]`），healthcheck / `docker exec` 产生的孤儿进程会被回收，不再堆积僵尸。即使通过 Container Station 或 `docker run` 启动也有效。
- compose 里的 `pids_limit: 512` 限制单个容器最多 512 个 PID/线程，避免再次泄漏时拖垮整台 NAS。
- 迁移或手写 compose 时不要删掉 `pids_limit`；如果自定义 entrypoint，确保前面仍有 init/tini。
- 可选监控：`server/scripts/check-zombies.sh`，建议 cron 每 5 分钟执行；僵尸超过 200 或占比超过 20% 时返回非 0。
- 事故背景与取证：`docs/incidents/2026-11-19-zombie-pid-exhaustion.md`。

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

首次启动：填服务器地址和 API Token。已有其他设备的数据，用「从服务器同步」输入主密码；没有则设置主密码（≥8 位）创建新保险箱。

- 点菜单栏图标 → 搜索平台/名称 → 点复制按钮即可复制原始 key；👁 临时显示明文；右键可**编辑**或删除。
- 复制后默认开启「20 秒自动还原剪贴板」：把剪贴板还原成复制 key 之前的内容，而不是简单清空（可在设置关闭）。
- `+` 新建：常见平台下拉（OpenAI / Anthropic / DeepSeek…）+ **Custom 自定义名称**，粘贴 key，本地加密后保存。
- **跨平台同步**：在「备份」页输入主密码（或新同步密码）→「启用 / 更新同步密码」，把 vault key 包裹后存到服务器。之后 Web/Windows 输入 Token + 同一密码即可解锁，无需备份文件；忘记原主密码也可以直接设一个新的同步密码。
- 设置里仍可**导出备份 / 从备份恢复**：备份文件用导出密码加密（PBKDF2 + AES-GCM 包裹主密钥），作为迁移或灾难恢复的后备通道。
- **平台图标**：列表和分组标题显示各平台 logo。图标是本地文件（`macos/Sources/APIMan/Icons/`，命名规则见该目录 README），没有图标文件的平台（含自定义名称）自动显示品牌色字母头像；放入 PNG 后重新 `./Scripts/make-app.sh` 即生效。
- **第三方应用访问**：内置本地 Key Broker，通过 Unix domain socket 向本机应用提供元数据、单条 key 读取、多 key 启动配置（Profile）和管理接口。首次连接需用户确认，读取/写入/删除需 Touch ID 或 macOS 密码；支持 `apiman` CLI、启动配置/访问控制 UI 和审计日志。详见 [docs/key-broker.md](docs/key-broker.md)。供应商管理凭据验证原型见 [docs/opencode-issuer-prototype.md](docs/opencode-issuer-prototype.md)，隔离测试流程见 [docs/isolated-test-app.md](docs/isolated-test-app.md)。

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

## Web 界面（浏览器客户端）

服务端内嵌了一个零依赖的浏览器客户端，无需额外部署。请通过 **HTTPS** 或 **localhost** 打开（原因见下方安全上下文说明）。

- **首次使用**：填 API Token。已有其他设备的保险箱，输入主密码点「从服务器同步」即可（需先在 macOS 客户端启用「跨平台同步」）；没有旧数据则设置主密码创建新保险箱。
- **之后使用**：Token + 主密码解锁。所有加解密在浏览器内用 WebCrypto 完成（PBKDF2-HMAC-SHA256 210k + AES-256-GCM），密文格式与 macOS/Windows 客户端完全互通。
- **本机存储**：只保存「用主密码派生的密钥包裹后的 vault key」（localStorage），主密码本身不保存；Token 可选择是否记住。服务器上同样只保存被主密码包裹后的 vault key。
- **布局**：每个供应商一张便利贴卡片，采用纵向瀑布流——列宽固定，卡片高度随 key 数量自然增长，不强行让同一行等高；桌面 3 列、平板 2 列、手机 1 列。卡片显示供应商 logo（`server/web/icons/`，由 `server/scripts/sync-web-icons.sh` 从 macOS 图标同步），没有图标时回退为品牌色字母头像。
- **功能**：搜索/按平台分组、掩码显示、显示/复制、新增/编辑/删除、清理无法解密条目、备份导入导出。每个平台卡片右上角可直接为该平台添加 key；顶部「添加 key」的平台下拉会先列出最近使用过的 3 个平台，再按首字母顺序列出全部平台。
- **后备通道**：备份导入/导出仍然保留，用于迁移、灾难恢复或忘记同步密码时的兜底。

### 在局域网使用（HTTPS）

浏览器只在安全上下文（`https://` 或 `localhost`）提供 `crypto.subtle`。直接访问 `http://<NAS-IP>:8080` 时 Web UI 会提示不可用（原生 macOS 客户端不受影响，它使用系统加密，HTTP 也能工作）。

最省事的方式是给服务端启用 TLS + 自签证书：

```bash
cd server
./scripts/gen-cert.sh 192.168.1.10 nas.local     # 换成你的 NAS IP / 主机名
docker compose -f docker-compose.yml -f docker-compose.tls.yml up -d
# 打开 https://192.168.1.10:8443/
```

- 首次打开需在设备上接受证书；也可以把 `certs/cert.pem` 安装为受信任证书（iOS/Android 需装成受信任根证书），之后无警告。
- `docker-compose.tls.yml` 同时保留 HTTP（给 macOS/Windows 原生客户端），Web 界面走 HTTPS；宿主机端口可用 `.env` 里的 `APIMAN_HTTP_PORT` / `APIMAN_HTTPS_PORT` 改（例如 NAS 上 8080 已被占用时设为 `11111` / `8443`）。若想强制 HTTP→HTTPS，把 `HTTP_ADDR` 换成 `REDIRECT_ADDR`（原生客户端需信任证书）。
- 本机开发也可以：`ADDR=:8443 HTTP_ADDR=:8080 TLS_CERT=certs/cert.pem TLS_KEY=certs/key.pem API_TOKEN=... go run ./cmd/server`（`HTTP_ADDR` 保留原生客户端的 HTTP 访问；可选 `REDIRECT_ADDR=:8081` 做强制跳转）。
- 其他等价方案：Caddy / nginx / Traefik 终止 TLS（mkcert 或内部 CA）、Tailscale 提供的 HTTPS；关键是浏览器地址栏必须是 `https://`。
- 单台电脑临时使用可 `ssh -L 8080:127.0.0.1:8080 <NAS>` 后打开 `http://localhost:8080`（localhost 是安全上下文）。

> **信任提示**：Web 端需要信任服务端下发的 JS。若你的威胁模型包含"服务器本身不可信"，仍建议使用 macOS 客户端。

## 版本号

- 后端版本：`server/internal/version/version.txt`
- Web 版本：`server/web/app.js` 中的 `WEB_VERSION`
- macOS App 版本：`macos/VERSION`；构建号：`macos/BUILD`
- 当前版本：**1.1.0**

后端通过 `GET /api/health` 和 `GET /api/version` 暴露版本；Web 页脚与登录页显示
`Web v...` 和服务端版本；macOS App 在主窗口底部及菜单栏弹窗显示 App 版本，并在连接
服务器后显示服务器版本。

## API

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/api/health` | 健康检查（无需鉴权） |
| GET | `/api/keys` | 列出所有条目（含密文，客户端本地解密） |
| POST | `/api/keys` | 存一条 `{platform, label?, note?, cipher, id?}`，cipher 为客户端加密后的 base64；`id` 可选（备份导入时指定，缺省服务端生成） |
| GET | `/api/keys/{id}` | 取单条 |
| PUT | `/api/keys/{id}` | 整体更新（编辑 key） |
| DELETE | `/api/keys/{id}` | 删除 |
| GET | `/api/vault` | 取跨平台同步信封；未启用返回 404 |
| PUT | `/api/vault` | 保存/更新 `{kdf:{algo,iterations,salt}, wrappedKey}`（salt/wrappedKey 为 base64，服务端不解密） |
| POST | `/api/clients` | 管理员创建带 scope 的客户端 token；明文 token 只返回一次 |
| GET | `/api/clients` | 管理员列出客户端 token 元数据 |
| DELETE | `/api/clients/{id}` | 管理员撤销客户端 token |
| GET | `/api/audit` | 管理员读取服务端审计日志 |

原有 `API_TOKEN` 仍作为全权限管理员 token；客户端 token 支持 `keys.read`、`keys.write`、`keys.delete`、`vault.read`、`vault.write`、`clients.admin` scopes。服务端只保存 token 的 SHA-256 hash，并记录不含请求体的审计日志。

请求头：`Authorization: Bearer <API_TOKEN>`。

> 注：早期设计里"列表不含密文、详情单独取"，实现时改为列表直接带密文——密文本就对客户端无秘密，这样菜单栏打开时一次请求即可展示全部掩码，减少往返。安全语义不变。

## 路线图

- [x] 后端 + 端到端加密 + 菜单栏基本取用
- [x] 编辑/更新已有 key（右键 → 编辑）
- [x] 剪贴板自动还原（复制后还原为原内容）
- [x] 多设备：导出/导入备份（导出密码 + 盐，端到端）
- [x] 跨平台密钥同步（主密码包裹 vault key 存服务端，新设备免备份导入）
- [x] Web 管理界面（浏览器内加解密，与 macOS 客户端互通）
- [x] CI：Go/Swift 测试 + 自动构建 Docker 镜像到 GHCR
- [ ] 应用图标 / 菜单栏 icon 美化
- [ ] 自动更新（Sparkle）
- [ ] 复制历史（最近 N 个 key）
- [ ] CLI（`apiman get openai --copy`）
