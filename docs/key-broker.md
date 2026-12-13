# APIMan 本地 Key Broker 与 CLI

本文档说明如何让第三方应用通过 Touch ID / macOS 密码访问 APIMan 中的 API Key。

> 安全边界：Broker 只在本机 Unix domain socket 上监听，不开放 TCP 端口，也不跨设备提供明文 key。

---

## 1. 架构

```text
第三方 App / CLI
      │  Unix domain socket
      │  + 调用方代码签名身份
      ▼
APIMan.app（内置 Broker）
      │
      ├─ 校验客户端 scope
      ├─ Touch ID / macOS 密码
      ├─ Keychain 用户在场保护
      ├─ 仅解密本次请求的单条 key
      └─ 写入不含明文的审计日志
      │
      ▼
NAS APIMan 服务（只存密文）
```

首次连接时：

1. 客户端请求 `secret.metadata.list` 或 `secret.lease`；
2. APIMan 弹出确认框，显示客户端名称、Bundle ID、Team ID 和请求动作；
3. 用户允许后，客户端获得只读权限；
4. 每次读取仍需 Touch ID / macOS 密码。

写入、删除、客户端管理权限默认不授予首次连接的应用，需要在 APIMan 主窗口的「访问控制」页手动开启。

---

## 2. 构建与签名

```bash
cd macos
CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./Scripts/make-app.sh
```

产物：

```text
macos/dist/APIMan.app
macos/dist/bin/apiman
```

开发测试可以使用默认 ad-hoc 签名，但生产使用必须使用稳定的 Developer ID：

- Keychain 用户在场保护依赖稳定的代码签名；
- 第三方客户端白名单依赖 bundle id / Team ID / designated requirement；
- ad-hoc 构建的身份会随构建变化，只适合本机临时测试。

---

## 3. 保持 Broker 常驻

APIMan.app 本身是菜单栏应用。要让它登录后自动启动并保持 Broker 可用：

```bash
cp -R macos/dist/APIMan.app ~/Applications/
cd macos
./Scripts/install-launchagent.sh ~/Applications/APIMan.app
```

LaunchAgent 位于：

```text
~/Library/LaunchAgents/com.wangshenhao.APIMan.broker.plist
```

---

## 4. CLI 用法

把 `macos/dist/bin/apiman` 放入 `PATH`，例如：

```bash
export PATH="$PWD/macos/dist/bin:$PATH"
```

### 检查 Broker

```bash
apiman ping
```

### 列出元数据

```bash
apiman metadata
apiman metadata --platform OpenAI
```

元数据只包含平台、标签、备注和更新时间，不包含明文 key。

### 读取单个 key

```bash
apiman get --id <entry-id>
apiman get --platform OpenAI --label 生产 --ttl 60
```

`--ttl` 范围为 1–300 秒，默认 60 秒。每次请求都会触发 Touch ID 或 macOS 密码。

### 注入单个子进程环境变量

```bash
apiman exec --platform OpenAI --label 生产 \
  --env OPENAI_API_KEY \
  -- your-command --with-args
```

子进程退出后 lease 到期；key 不出现在 APIMan 配置文件或第三方应用配置中。

### 多 key 启动配置（Profile）

对于同时使用多个 LLM Provider 的长期应用（例如 NBT），在 APIMan 主窗口的
「启动配置」页创建一个 Profile，例如 `nbt`：

```text
NBT_LLM_OPENAI    ← OpenAI / 生产
NBT_LLM_DEEPSEEK  ← DeepSeek / 个人
NBT_LLM_DASHSCOPE ← 百炼 / 生产（optional）
```

Profile 只保存 vault 条目 ID 和环境变量名，不保存 key 明文。启动时：

```bash
apiman exec --profile nbt -- node src/server/main.ts --serve-web
```

一次 Touch ID / macOS 密码确认后，CLI 会：

1. 从 Broker 取得 Profile 中所有 required / optional key 的短期 lease；
2. 将每个 key 注入对应的环境变量；
3. 启动子进程；
4. 不把 key 写入磁盘。

`required` 绑定缺失时启动失败；`optional` 绑定缺失时跳过。当前子进程已获得的
明文 key 不会因 lease 到期而自动失效；lease 只约束 Broker 的发放行为。

查看 Agent 可以读取的 Profile 列表：

```bash
apiman profiles
```

### 访问权限

首次使用 `apiman exec --profile` 或 `apiman profiles` 时，APIMan 弹出确认框并授予：

- `secret.metadata.read`
- `secret.read`
- `profile.exec`

写入、删除和管理授权仍需在 APIMan「访问控制」中手动开启。

### 管理 key

首次使用管理命令前，请先在 APIMan「访问控制」中给该客户端开启「写入」或「删除」权限。

```bash
apiman create --platform OpenAI --label 新环境 --value sk-...
apiman update --id <entry-id> --value sk-...
apiman delete --id <entry-id>
```

### 客户端与审计

需要「管理授权」scope：

```bash
apiman clients
apiman revoke-client --id <client-id>
apiman audit --limit 50
```

---

## 5. 访问控制 UI

APIMan 主窗口新增「启动配置」和「访问控制」标签页。

「启动配置」包含：

- 创建 / 编辑 / 删除多 key Profile；
- 为每个绑定选择 vault 条目；
- 指定环境变量名；
- 标记 required / optional；
- 显示 Profile 中的引用关系，不显示 key 明文。

「访问控制」包含：

- Broker 运行状态；
- 已授权客户端列表；
- 每个客户端的 scope 开关：
  - 元数据；
  - 读取；
  - 启动配置；
  - 写入；
  - 删除；
  - 管理授权；
- 一键撤销；
- 最近审计记录。

审计记录不包含 API Key 明文、vault key、主密码或 server token。

---

## 6. Keychain 与用户在场

- vault key 存储为带 `SecAccessControl` 的 Keychain item；
- 使用 `.userPresence`：支持 Touch ID 或 macOS 登录密码；
- 使用 `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`：不随 iCloud Keychain 同步；
- 列表刷新只加载密文和元数据，不自动解密全部 key；
- 显示、复制、编辑、Broker 读取时才按需解密单个条目。

服务端 token 已迁移到 Keychain，不再写入 `UserDefaults`。如果迁移失败，会保留原有 token 作为回退并记录日志。

---

## 7. 服务端 per-client token

服务端保留原有 `API_TOKEN` 作为管理员 token，同时支持带 scope 的客户端 token。

### Scope

| Scope | 权限 |
|---|---|
| `keys.read` | 列出/读取密文条目 |
| `keys.write` | 创建/修改条目 |
| `keys.delete` | 删除条目 |
| `vault.read` | 读取跨平台同步信封 |
| `vault.write` | 更新跨平台同步信封 |
| `clients.admin` | 管理客户端 token、读取审计日志 |

### 创建客户端 token（管理员）

```bash
curl -fsS -X POST http://<nas>:11111/api/clients \
  -H "Authorization: Bearer $API_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"name":"deploy-agent","scopes":["keys.read"]}'
```

响应中的 `token` 只返回一次，服务端仅保存 SHA-256 hash。

### 列出与撤销

```bash
curl -fsS http://<nas>:11111/api/clients \
  -H "Authorization: Bearer $API_TOKEN"

curl -fsS -X DELETE http://<nas>:11111/api/clients/<client-id> \
  -H "Authorization: Bearer $API_TOKEN"
```

### 审计日志

```bash
curl -fsS "http://<nas>:11111/api/audit?limit=100" \
  -H "Authorization: Bearer $API_TOKEN"
```

---

## 8. 当前实现边界

- Broker 通过 Unix domain socket 提供跨语言接口，Swift 客户端可以通过官方 `apiman` CLI 调用；XPC 仅作为后续可选增强。
- `apiman exec` 的调用方在 Broker 视角中是已签名的 `apiman` CLI，不是被启动的 Node 应用；当前授权按 CLI 客户端和 Profile 管理，严格身份隔离需后续使用专用签名启动器。
- Touch ID 控制的是“key 被释放”的时刻，不能阻止已获授权的客户端在拿到 key 后主动泄漏。
- 对不完全信任的客户端，推荐使用 `apiman exec --env` 注入，或后续增加本地请求代理模式。
- root / 已控制当前用户会话的恶意软件不在防护范围内。
- broker 当前不提供局域网 TCP 接口，也不提供跨设备明文转发。
