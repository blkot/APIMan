<p align="center">
  <img src="macos/Resources/AppIcon-1024.png" width="128" height="128" alt="APIMan app icon">
</p>

<h1 align="center">APIMan</h1>

<p align="center">
  <strong>端到端加密的 API Key 保险箱</strong><br>
  后端只保存密文，macOS 与 Web 在本地解密；第三方应用可通过 Touch ID / macOS 密码控制的本地 Broker 按需取用。
</p>

<p align="center">
  <a href="https://github.com/blkot/APIMan/actions/workflows/ci.yml"><img src="https://github.com/blkot/APIMan/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/blkot/APIMan/releases"><img src="https://img.shields.io/github/v/release/blkot/APIMan?display_name=tag&sort=semver" alt="Release"></a>
  <img src="https://img.shields.io/badge/Go-1.26-00ADD8?logo=go&logoColor=white" alt="Go">
  <img src="https://img.shields.io/badge/macOS-13%2B-000000?logo=apple&logoColor=white" alt="macOS">
</p>

APIMan 把散落在各处的 API Key 集中到一个小型保险箱中，同时保持一个核心原则：

**主密码、明文 Key 和 vault key 永不进入服务端。**

---

## 为什么用它

- **端到端加密**：AES-256-GCM；服务端只看到密文和元数据。
- **多端互通**：macOS 菜单栏 App、浏览器 Web UI、CLI 与 Windows 客户端共享同一套密文格式。
- **Touch ID 授权**：第三方应用读取 Key 前需要用户在场验证。
- **最小权限**：服务端 client token 支持 scope、撤销与审计。
- **多 Key 启动配置**：一次授权多个 Provider，通过 `apiman exec --profile` 注入环境变量。
- **可信本地边界**：Broker 只监听 Unix domain socket，不开放局域网 TCP 端口。
- **可恢复**：支持跨平台同步信封与独立加密的备份文件。

## 架构

```mermaid
flowchart LR
    subgraph Mac[macOS]
        App[APIMan.app<br/>菜单栏 UI]
        Broker[Local Key Broker<br/>Unix socket]
        CLI[apiman CLI]
        Web[Web UI<br/>WebCrypto]
        DB[(Keychain)]
        App <--> DB
        Broker <--> DB
        CLI <--> Broker
    end

    App -->|HTTPS + Bearer| Server
    Web -->|HTTPS + Bearer| Server
    CLI -->|HTTPS + Bearer| Server
    Broker -->|密文 CRUD| Server

    subgraph NAS[NAS / Docker]
        Server[Go backend]
        SQLite[(SQLite<br/>ciphertext only)]
        Server <--> SQLite
    end
```

| 组件 | 位置 | 作用 |
|---|---|---|
| `server/` | NAS / Docker | Go API、SQLite、审计、scoped client token |
| `server/web/` | 服务端内嵌 | 零依赖 Web UI，浏览器内加解密 |
| `macos/` | macOS | SwiftUI 菜单栏 App、本地 Broker、Touch ID |
| `macos/Sources/APIManCore/` | macOS | Broker 协议、权限、Profile、Provider 适配 |
| `macos/Sources/APIManCommand/` | macOS | `apiman` CLI |

## 安全模型

### 已保证

- 每条 Key 使用 **AES-256-GCM** 加密，随机 nonce。
- 主密码通过 **PBKDF2-HMAC-SHA256（210,000 次）** 派生密钥。
- 服务端只保存：
  - 条目密文与元数据；
  - 被主密码派生的密钥包裹后的 vault key；
  - client token 的 SHA-256 hash；
  - 不含请求体的审计日志。
- Broker 要求调用方代码签名身份，并按客户端 scope 授权。
- 敏感读取、签发、撤销前使用 `LAContext` 要求 Touch ID 或 macOS 密码。
- macOS 列表只加载密文和元数据，按需解密单条 Key。

### 明确边界

- Touch ID 只能控制 **Key 被释放的时刻**；App 拿到明文后无法阻止其自行泄漏。
- 已注入子进程的 Key 不会因 lease 到期而自动失效；严格撤销需要在 Provider 侧撤销实际 Key。
- 对不可信第三方应用，应优先使用 `apiman exec` 注入，或后续的请求代理模式。
- ad-hoc 签名缺少 Keychain ACL entitlement 时会回退到普通 Keychain item；正式构建应使用 Developer ID / provisioning 签名。
- root、调试器或已控制当前用户会话的恶意软件不在绝对防护范围内。

更完整的研究与实现说明：

- [本地 Key Broker 与 CLI](docs/key-broker.md)
- [第三方访问安全研究](docs/third-party-key-access-research.md)
- [OpenCode 管理凭据原型](docs/opencode-issuer-prototype.md)

## 快速开始

### 1. 部署后端

```bash
cd server
cp .env.example .env
# 编辑 .env，设置 API_TOKEN 和端口
docker compose up -d
```

默认接口：`http://<NAS-IP>:8080`

浏览器 Web UI 需要 HTTPS 或 localhost 安全上下文：

```bash
cd server
./scripts/gen-cert.sh <NAS-IP> nas.local
docker compose -f docker-compose.yml -f docker-compose.tls.yml up -d
# https://<NAS-IP>:8443/
```

详细部署、TLS、端口、日志、容器安全和排障见：

- [部署指南](docs/deployment.md)

### 2. 构建 macOS App

```bash
cd macos
swift build
./Scripts/make-app.sh
open dist/APIMan.app
```

首次打开：

1. 填写服务器地址与 API Token；
2. 创建主密码，或从已有保险箱同步；
3. 点菜单栏图标搜索、显示或复制 Key。

正式发布建议使用稳定签名：

```bash
CODESIGN_IDENTITY="Developer ID Application: ..." ./Scripts/make-app.sh
```

### 3. 使用 Web UI

打开 `https://<NAS-IP>:8443/`，输入 API Token 和主密码即可。

Web UI 的所有加解密都在浏览器 WebCrypto 内完成；主密码不保存。

## 第三方应用与自动化

### 单 Key 注入

```bash
apiman exec \
  --platform OpenAI \
  --label 生产 \
  --env OPENAI_API_KEY \
  -- your-command
```

### 多 Key Profile

在 macOS App「启动配置」中创建一个 Profile，然后：

```bash
apiman exec --profile nbt -- node src/server/main.ts --serve-web
```

- Profile 只保存条目 ID 和环境变量名；
- 一次 Touch ID 可授权多个 Key；
- 支持 required / optional 绑定；
- 不把明文 Key 写入配置文件。

### 命令行读取

```bash
apiman metadata
apiman get --platform OpenAI --label 生产 --ttl 60
apiman profiles
apiman clients
apiman audit
```

完整命令与权限模型见 [docs/key-broker.md](docs/key-broker.md)。

## 实验性 Provider 生命周期

当前原型支持 OpenCode Service Account 管理凭据的：

- `/api/v2/me` 权限验证；
- 子 Key 创建；
- 远端 Key 列表查询；
- 撤销；
- Lifecycle 元数据与 Profile 自动绑定。

> OpenCode 创建/撤销使用未公开 Console 接口，属于实验功能，不能视为稳定 API 承诺。

参见 [docs/opencode-issuer-prototype.md](docs/opencode-issuer-prototype.md)。

## 文档

| 文档 | 内容 |
|---|---|
| [部署指南](docs/deployment.md) | NAS、Docker、TLS、端口、日志与排障 |
| [开发指南](docs/development.md) | 本地运行、测试、构建、发布流程 |
| [Key Broker](docs/key-broker.md) | 本地 Broker、CLI、Profile、scope 与审计 |
| [第三方访问研究](docs/third-party-key-access-research.md) | Touch ID / Keychain / Broker 架构研究 |
| [OpenCode 原型](docs/opencode-issuer-prototype.md) | 管理凭据、签发、查询、撤销 |
| [隔离测试 App](docs/isolated-test-app.md) | 不触碰生产 APIMan 的测试环境 |
| [Windows 客户端](docs/windows-client.md) | 协议与加密兼容说明 |

## API 摘要

完整说明见 [docs/windows-client.md](docs/windows-client.md) 和 [docs/key-broker.md](docs/key-broker.md)。

| 方法 | 路径 | 说明 |
|---|---|---|
| `GET` | `/api/health` | 健康检查与后端版本 |
| `GET` | `/api/version` | 后端组件版本 |
| `GET` | `/api/keys` | 列出密文条目与元数据 |
| `POST` | `/api/keys` | 创建条目 |
| `GET` | `/api/keys/{id}` | 获取单条 |
| `PUT` | `/api/keys/{id}` | 更新条目 |
| `DELETE` | `/api/keys/{id}` | 删除条目 |
| `GET` | `/api/vault` | 获取同步信封 |
| `PUT` | `/api/vault` | 保存同步信封 |
| `POST` | `/api/clients` | 创建 scoped client token |
| `GET` | `/api/clients` | 列出客户端 |
| `DELETE` | `/api/clients/{id}` | 撤销客户端 |
| `GET` | `/api/audit` | 审计日志 |

认证头：`Authorization: Bearer <token>`

- 旧 `API_TOKEN`：管理员全权限 token；
- client token：支持 `keys.read`、`keys.write`、`keys.delete`、`vault.read`、`vault.write`、`clients.admin`。

## 开发与测试

```bash
# 后端
cd server
go test ./...
go vet ./...

# macOS
cd ../macos
swift test --disable-sandbox
./Scripts/make-test-app.sh    # 隔离测试 App
```

本地后端默认只输出到终端；Docker Compose 设置 `LOG_PATH=/data/apiman.log`。

隔离测试 App 使用独立 Bundle ID、Keychain、UserDefaults、Application Support、日志和 Broker socket，不会影响生产保险箱。

详见 [开发指南](docs/development.md) 与 [隔离测试 App](docs/isolated-test-app.md)。贡献流程见 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 版本与发布

当前版本：**1.2.0**。变更历史见 [CHANGELOG.md](CHANGELOG.md)。

| 版本源 | 文件 |
|---|---|
| 后端 | `server/internal/version/version.txt` |
| Web | `server/web/app.js` 的 `WEB_VERSION` |
| macOS | `macos/VERSION` + `macos/BUILD` |

发布流程：

1. 更新三端版本；
2. 运行 Go / Swift 测试；
3. 合并到 `main`；
4. 创建 annotated tag，例如 `v1.2.0`；
5. GitHub Release 与 Docker 镜像由 CI 发布。

## 路线图

- [x] 端到端加密 Vault
- [x] macOS 菜单栏 Client
- [x] Web Client
- [x] 跨平台同步与备份
- [x] 本地 Touch ID Key Broker
- [x] Scoped client token 与审计
- [x] 多 Key Launch Profile
- [x] macOS App 图标与版本显示
- [x] OpenCode 管理凭据实验原型
- [ ] OpenCode 官方稳定 API 接入
- [ ] Developer ID 签名与 notarization
- [ ] 自动更新
- [ ] 请求代理模式与更严格的 Key 撤销
- [ ] Windows 原生 Client

## 安全报告

请不要在公开 Issue 中粘贴：

- API Key / Token
- 主密码
- vault key
- 浏览器 Cookie
- 完整加解密数据

安全问题的报告方式见 [SECURITY.md](SECURITY.md)。
