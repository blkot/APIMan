# OpenCode 管理凭据验证原型

> 分支：`feat/opencode-issuer-prototype`
> 状态：**验证与安全边界原型，未启用自动签发**

## 1. 当前已确认

根据 OpenCode 官方公开资料：

- `keys:write` scope 存在；
- 只有 Custom Service Account Key 可以获得 `keys:write`；
- 该权限只能管理同一个 Service Account 自己的 Key；
- 子 Key 必须是 Custom，且不能包含 `keys:write`；
- Full access 不包含 `keys:write`。

但公开的 API Index 和 OpenAPI 3.1 文档中**没有** Service Account Key 的
create/list/update/revoke endpoint。因此本原型不会猜测 URL，也不会自动签发。

已实现的真实调用只有：

```http
GET https://opencode.ai/console/api/v2/me
Authorization: Bearer <management-key>
```

该调用只读取凭据、workspace、role 和 scopes，不创建或撤销任何内容。

---

## 2. 本分支已实现

### 服务端

- `keys` 表新增 `kind` 字段：
  - `secret`：普通调用凭据；
  - `issuer`：供应商管理凭据。
- 自动迁移旧数据库，已有行默认 `secret`。
- API 接受并返回 `kind`，拒绝未知类型。

### macOS App

新增「供应商管理」标签页：

- 输入 OpenCode Service Account 管理 Key；
- 调用 `/api/v2/me` 验证；
- 要求凭据类型为 `service_key`；
- 要求 scope 包含 `keys:write`；
- 验证通过后加密保存为 `issuer` 条目；
- 显示 workspace、Service Account、role、scopes 和到期时间；
- 管理凭据不会出现在普通 key 列表；
- 管理凭据不能通过 Broker、Profile 或 `apiman exec` 释放；
- Broker 的读取、修改、删除路径都会拒绝 `issuer` 条目。

### Web

- 普通 key 列表隐藏 `issuer` 条目；
- 备份和恢复保留 `kind` 字段。

---

## 3. 仍需确认

自动签发和撤销需要 OpenCode 官方提供或确认以下契约：

1. 创建 Service Account Key 的 HTTP 方法、路径；
2. 请求字段：名称、权限、过期时间；
3. 响应字段：明文 Key、provider key id；
4. 列出 Key 的接口；
5. 撤销 Key 的接口；
6. 子 Key 权限限制的实际错误格式；
7. 是否支持模型白名单或独立预算绑定。

在确认之前，APIMan 不会调用任何猜测的签发 endpoint。

---

## 4. 使用与测试步骤

### 4.1 构建分支

后端：

```bash
cd server
go test ./...
go build ./cmd/server
```

macOS：

```bash
cd macos
swift test --disable-sandbox
./Scripts/make-app.sh
```

然后运行构建出的 APIMan.app，或按需先部署本分支后端。

### 4.2 管理 Key 必需 scopes

建议的 Custom Service Account Key 至少包含：

```text
models:read
models:request
usage:read（可选）
service-accounts:read
keys:write
```

`service-accounts:read` 用于读取 Service Account 的远端 Key 列表；缺少它时列表/检查远端会返回 `403 Forbidden`。

### 4.3 在 OpenCode 创建 Service Account 管理 Key

在 OpenCode Console：

```text
Settings
  └── Service accounts
        └── Add Service Account（例如 APIMan）
              └── Add API Key
                    ├── Permissions: Custom
                    ├── Models: Request
                    └── This account's API keys: Write
```

可选增加 `Usage: Read`。

不要把这个 Key 用于 NBT 的模型请求，也不要通过聊天或截图发送给任何人。

### 4.4 在 APIMan 中验证

1. 打开 APIMan 主窗口；
2. 进入「供应商管理」；
3. 输入凭据名称，例如 `OpenCode APIMan`；
4. 粘贴 Service Account 管理 Key；
5. 点击「验证并保存」；
6. 确认 Touch ID / macOS 密码；
7. 检查页面显示的 workspace、Service Account、role 和 scopes。

如果验证成功，管理 Key 会作为 `issuer` 条目保存在加密保险箱中，但不会出现在 Broker 元数据或启动配置里。

### 4.5 需要反馈的信息

只需要反馈以下脱敏结果：

- workspace 名称；
- Service Account 名称；
- `credential.kind`；
- `effective_role`；
- `scopes` 列表；
- 是否包含 `keys:write`；
- 是否包含 `models:request`；
- 验证失败时的错误码和 HTTP 状态。

**不要反馈管理 Key 本身。**

---

## 5. 不切换 APIMan 连接的命令行验证

如果当前 Mac 上正在运行的 APIMan.app 已经连接真实服务器，不要为了测试切换到测试服务器。
可以先使用完全独立的 CLI 检查管理 Key：

```bash
cd macos
swift build -c release --disable-sandbox --product APIManCLI
```

然后安全读取 Key，避免进入 shell 历史：

```bash
read -s OPENCODE_MANAGEMENT_KEY
printf '%s' "$OPENCODE_MANAGEMENT_KEY" | \
  .build/release/APIManCLI provider opencode check --stdin
unset OPENCODE_MANAGEMENT_KEY
```

也可以输出 JSON：

```bash
printf '%s' "$OPENCODE_MANAGEMENT_KEY" | \
  .build/release/APIManCLI provider opencode check --stdin --json
```

这个命令：

- 只调用 `https://opencode.ai/console/api/v2/me`；
- 不连接 APIMan Broker；
- 不读取 APIMan vault；
- 不修改任何 App 配置；
- 不创建或撤销 Key；
- 不显示管理 Key 本身。

如果测试的是本地 mock，可以额外使用：

```bash
--base-url http://127.0.0.1:18082
```

---

## 6. Console 私有创建接口（观察结果）

浏览器 DevTools 显示网页创建 Key 使用：

```http
POST https://opencode.ai/console/api/service-accounts/{serviceAccountId}/keys
```

请求体字段形态：

```json
{
  "name": "<key-name>",
  "permissions": "restricted",
  "scopes": ["models:read", "models:request"],
  "expiresAt": "<ISO-8601 timestamp>"
}
```

响应包含：

```json
{
  "key": {
    "id": "<provider-key-id>",
    "name": "<name>",
    "permissions": "restricted",
    "scopes": ["<scope>"],
    "tokenHint": "<prefix>",
    "status": "active",
    "expiresAt": "<timestamp>",
    "createdAt": "<timestamp>"
  },
  "token": "<one-time full key>"
}
```

但网页请求使用的是浏览器 Console Session Cookie 和 `x-org-id`，不是
`Authorization: Bearer <management-key>`。因此这仍属于非公开 Console 接口，
必须验证管理 Key 的 Bearer 认证是否也被接受，不能直接用于生产实现。

### 只读 Probe

新增命令：

```bash
read -s OPENCODE_MANAGEMENT_KEY
printf '%s' "$OPENCODE_MANAGEMENT_KEY" | \
  .build/release/APIManCLI provider opencode probe --stdin
unset OPENCODE_MANAGEMENT_KEY
```

该命令：

- 先调用公开的 `/api/v2/me` 获取 workspace 和 service account；
- 然后仅对 Console key endpoint 发送 `GET` 和 `OPTIONS`；
- 使用 `Authorization: Bearer` 和 `x-org-id`；
- 不发送 Cookie；
- 绝不发送 `POST`，因此不会创建 Key。

列出远端 Key：

```bash
read -s OPENCODE_MANAGEMENT_KEY
printf '%s' "$OPENCODE_MANAGEMENT_KEY" | \
  .build/release/APIManCLI provider opencode list --stdin
unset OPENCODE_MANAGEMENT_KEY
```

创建一次性测试 Key（明文只写入 0600 权限的临时文件）：

```bash
read -s OPENCODE_MANAGEMENT_KEY
printf '%s' "$OPENCODE_MANAGEMENT_KEY" | \
  .build/release/APIManCLI provider opencode issue --stdin \
    --name apiman-cli-test \
    --scopes models:read,models:request \
    --expires-in-minutes 10 \
    --output-token-file /tmp/apiman-opencode-test-token
unset OPENCODE_MANAGEMENT_KEY
```

测试后立即撤销：

```bash
read -s OPENCODE_MANAGEMENT_KEY
printf '%s' "$OPENCODE_MANAGEMENT_KEY" | \
  .build/release/APIManCLI provider opencode revoke --stdin \
    --key-id <providerKeyId>
unset OPENCODE_MANAGEMENT_KEY
rm -f /tmp/apiman-opencode-test-token
```

这些 CLI 命令不连接 APIMan Broker，不读取或修改当前 APIMan.app 的连接配置。

结果解释：

- `GET 200`：Bearer 认证很可能可用于该接口；
- `GET 405 + Allow: POST`：endpoint 存在，但还需要确认认证是否通过；
- `GET 401/403`：Bearer 管理 Key 不被该 Console endpoint 接受；
- `GET 404`：该路径对 Bearer 客户端不存在或不可用。

---

## 7. Bearer 管理 Key 实测结果（2026-12-14）

只读探测：

- `GET /console/api/service-accounts/{id}/keys` → `404`
- `OPTIONS` → `204`

使用错误 `Content-Type: text/plain` 的受控 POST：

- 返回 `415 Unsupported content-type`
- 说明请求已通过路由/认证层，只被请求体类型拒绝

随后使用**真实 JSON** 和 Bearer 管理 Key 创建了 10 分钟临时 Key：

- HTTP `200`
- 响应包含 `key.id`、`token`、scopes、expiresAt
- 没有使用浏览器 Cookie

查询实测：

```http
GET /console/api/service-accounts/{serviceAccountId}
Authorization: Bearer <management-key>
x-org-id: <workspace-id>
Origin: https://opencode.ai
Referer: https://opencode.ai/console/
```

返回：

```json
{
  "account": {"id": "<service-account-id>", "name": "<name>"},
  "keys": [
    {
      "id": "<provider-key-id>",
      "name": "<name>",
      "permissions": "restricted",
      "scopes": ["<scope>"],
      "tokenHint": "<prefix>",
      "status": "active|revoked",
      "expiresAt": "<timestamp|null>",
      "lastUsedAt": "<timestamp|null>",
      "createdAt": "<timestamp>"
    }
  ]
}
```

撤销实测：

```http
POST /console/api/service-accounts/keys/{providerKeyId}/revoke
Authorization: Bearer <management-key>
x-org-id: <workspace-id>
Origin: https://opencode.ai
Referer: https://opencode.ai/console/
Content-Type: application/json
```

响应：

```json
{"ok": true}
```

结论：

> Service Account Custom Key 的 `keys:write` 权限可以通过 Bearer 认证调用
> Console 私有 key endpoint。该接口仍未出现在公开 OpenAPI 中，因此实现必须标记为实验性，
> 并用 mock + 短有效期真实 Key 做回归。

### 本分支新增能力

「供应商管理」页面现在支持：

- 验证并保存 OpenCode 管理凭据为不可释放的 `issuer`；
- 使用已保存的管理凭据签发 OpenCode 子 Key；
- 选择 scopes 和有效期；
- 子 Key 一次性明文直接加密写入 APIMan 保险箱；
- 保存 `providerKeyId`、scopes、expiresAt 生命周期元数据；
- 可选自动绑定到 Profile 和环境变量；
- 发起真实撤销，成功后清理本地条目；
- 撤销前必须 Touch ID / macOS 密码；
- 拉取 Service Account 的远端 Key 列表，显示 active/revoked 状态；
- 本地生命周期记录与远端 revoked 状态进行对齐。

---

## 8. 安全边界

- 管理 Key 是高风险凭据，可以管理同一 Service Account 下的子 Key；
- 它被标记为 `issuer`，Broker 不会释放；
- Profile UI 不会列出 `issuer` 条目；
- Web 和 macOS 的普通 key 列表不会显示它；
- 删除、修改 issuer 只能通过受控的管理入口；
- 签发/撤销功能未实现前，APIMan 不会向未确认接口发送请求。
