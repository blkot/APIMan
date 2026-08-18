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
cp .env.example .env       # 用 openssl rand -hex 32 生成 API_TOKEN 填进去
docker compose up -d --build
```

- 如果你在 Apple Silicon Mac 上替 NAS（Intel J4125 = linux/amd64）构建镜像：
  `docker build --platform linux/amd64 -t apiman-server .`
- 数据库落在 `server/data/apiman.db`（compose 里映射到容器 `/data`）。
- 把 NAS 的 `8080` 端口在路由器/防火墙开放给局域网，或给 mac 填 NAS 的局域网 IP，例如 `http://192.168.1.10:8080`。
- **只有加密数据走网络，明文 key 永不离开你的 Mac。**

## macOS 应用

```bash
cd macos
swift run                                   # 简单跑（开发）
# 或者打成正式 .app（无 Dock 图标，只驻留菜单栏）：
./Scripts/make-app.sh && open dist/APIMan.app
```

首次启动：设置主密码（≥8 位）→ 在设置里填服务器地址和 API Token → 开始使用。

- 点菜单栏图标 → 搜索平台/名称 → 点复制按钮即可复制原始 key；👁 临时显示明文。
- `+` 新建：常见平台下拉（OpenAI / Anthropic / DeepSeek…）+ **Custom 自定义名称**，粘贴 key，本地加密后保存。
- 右键条目可删除；复制键会在行内显示绿色 ✓ 反馈，20 秒自动清剪贴板（可在设置关闭）。

### 验证部署连通性

```bash
cd macos
xcrun swiftc Sources/APIMan/Models.swift Sources/APIMan/APIClient.swift \
    Sources/APIMan/CryptoStore.swift Scripts/e2e.swift -o /tmp/apiman-e2e
codesign --force --sign - /tmp/apiman-e2e        # CLI 访问 Keychain 需要签名
/tmp/apiman-e2e http://<NAS-IP>:8080 <API_TOKEN>
```

它会真实完成「派生密钥 → 加密 → 上传 → 拉取 → 解密 → 错钥拒绝 → 删除」全链路。

## API

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/api/health` | 健康检查（无需鉴权） |
| GET | `/api/keys` | 列出所有条目（含密文，客户端本地解密） |
| POST | `/api/keys` | 存一条 `{platform, label?, note?, cipher}`，cipher 为客户端加密后的 base64 |
| GET | `/api/keys/{id}` | 取单条 |
| DELETE | `/api/keys/{id}` | 删除 |

请求头：`Authorization: Bearer <API_TOKEN>`。

> 注：早期设计里"列表不含密文、详情单独取"，实现时改为列表直接带密文——密文本就对客户端无秘密，这样菜单栏打开时一次请求即可展示全部掩码，减少往返。安全语义不变。

## 路线图

- [x] 后端 + 端到端加密 + 菜单栏基本取用
- [ ] 编辑/更新已有 key
- [ ] 多设备：安全导出/导入 vault（主密码 + 盐）
- [ ] 剪贴板自动撤销（复制后自动切回原内容）
- [ ] 图标美化 / 自动更新
