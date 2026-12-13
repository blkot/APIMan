# 研究报告：第三方应用通过 Touch ID / macOS 密码访问 APIMan Key

> 状态：**核心方案已实施（本地 Broker / CLI / 用户在场验证 / Keychain ACL / 服务端 scoped token / 审计）**
>
> 日期：2026-12-07（研究）｜2026-12-13（实施）
>
> 代码基线：`06bf732`（研究）｜`feat/touch-id-key-broker`（实施）
> 结论：**可行。推荐采用“本地 Key Broker + 调用方身份校验 + Touch ID / macOS 密码 + Keychain 用户在场保护”的架构。**
>
> 实施细节见 [key-broker.md](key-broker.md)。

---

## 1. 摘要

目标是在不破坏 APIMan 现有端到端加密模型的前提下，让本机其他应用或 CLI 安全地读取、使用和管理 APIMan 中保存的 API Key，并让用户通过 Touch ID 或 macOS 登录密码对每次敏感访问进行控制。

核心结论：

1. **Touch ID 不能由 NAS 服务端直接验证**。它是 macOS 本地用户会话能力，必须由 Mac 上的进程触发。
2. **不能把现有全局 `API_TOKEN` 直接交给第三方应用**。该 token 没有 scope、调用方身份、审计和吊销能力。
3. **推荐在 APIMan.app 之外增加一个本地 Broker（LaunchAgent / 常驻代理）**，由它完成：
   - 调用方应用身份校验；
   - Touch ID / macOS 密码验证；
   - 从 Keychain 取出 vault key；
   - 只解密本次请求的条目；
   - 返回短期 lease，或通过受控注入方式让子进程使用 key；
   - 记录不含明文的审计日志。
4. **不要只做 UI 层指纹按钮**。当前 macOS App 启动后会解密全部 key 并放入内存；若不改造，“指纹保护”只是表面控制。
5. 对不可信的第三方应用，最安全的模式不是返回明文 key，而是由 APIMan 本地代理代为请求目标服务，或通过 `apiman exec --env ...` 注入子进程环境变量。

推荐最终形态：

```text
第三方 App / CLI
      │
      │ XPC（首选）或 Unix Domain Socket
      │ + 调用方代码签名身份校验
      ▼
APIMan Broker（LaunchAgent / 用户会话常驻）
      │
      ├─ 1. 校验调用方 bundle id / Team ID / 授权 scope
      ├─ 2. 使用 LAContext 触发 Touch ID 或 macOS 密码
      ├─ 3. 从受 SecAccessControl 保护的 Keychain item 取出 vault key
      ├─ 4. 仅解密本次请求的单个条目
      └─ 5. 返回短期 lease / 安全注入
      │
      ▼
APIMan NAS 服务（继续只保存密文）
```

---

## 2. 背景与问题定义

APIMan 当前解决的是“API Key 集中保存、端到端加密、按需复制”的问题：

- 服务端只存密文、元数据与被主密码包裹后的 vault key；
- macOS / Web 客户端在本地解密；
- 浏览器或 macOS 客户端复制明文后交给用户。

新的使用场景是：

- 其他 macOS 应用希望直接读取指定 API Key；
- CLI、脚本、自动化工具希望通过统一接口获取 key；
- 用户希望在 key 被释放给其他进程前，使用 Touch ID 或 macOS 密码确认；
- APIMan 还应提供一定的管理能力，例如列出元数据、创建、轮换、删除 key；
- 不能让第三方应用直接接触 NAS 的全局 API Token，也不能让服务端看到明文。

因此，问题不是“给服务端 API 增加一个指纹参数”，而是：

> **如何在 Mac 本地建立一个可信的密钥释放边界，并在此边界上实现用户在场验证和应用级授权。**

---

## 3. 当前实现调研

### 3.1 服务端：单 token、全权限

服务端入口在 `server/internal/api/api.go`：

- `NewRouter` 使用 `withAuth(token, ...)` 保护所有 `/api/keys` 与 `/api/vault` 接口；
- 只有一个静态 Bearer Token；
- token 只有正确/错误两种状态，没有：
  - 调用方身份；
  - scope（只读、只写、按平台限制）；
  - 吊销；
  - 最后使用时间；
  - 审计身份；
  - 速率限制和请求配额。

因此，第三方应用如果直接获得该 token，等同于获得整个保险箱的完整 CRUD 能力。即使服务端只返回密文，也能删除数据或读取全部元数据。

### 3.2 macOS App：启动时解密全部条目

`macos/Sources/APIMan/VaultModel.swift` 中的 `apply(entries:key:)` 会把服务端返回的所有条目解密，并将 `plaintext` 放入内存中的 `items`：

- UI 列表、搜索、复制都直接使用已解密内容；
- 这意味着仅在 UI 层增加“点击时验证指纹”并不能保护内存中的全部 key；
- 如果第三方请求由同一进程处理，攻击面会扩大到整个已解密集合。

### 3.3 vault key 没有用户在场保护

`macos/Sources/APIMan/CryptoStore.swift` 当前使用：

```swift
kSecAttrAccessible = kSecAttrAccessibleAfterFirstUnlock
```

该设置表示设备首次解锁后可读取，但没有绑定 Touch ID / 密码。任何能以当前用户身份读取该 Keychain item 的代码路径，都可能拿到 vault key。

### 3.4 macOS App 当前为 ad-hoc 签名

`macos/Scripts/make-app.sh` 使用：

```bash
codesign --force --deep --sign -
```

ad-hoc 签名的代码身份不稳定，不适合作为以下机制的基础：

- Keychain ACL；
- XPC 客户端白名单；
- 已授权应用列表；
- 长期有效的外部应用权限记录。

正式方案必须使用 Developer ID 签名并 notarize。

### 3.5 服务端 token 的客户端存储

macOS 客户端的 server token 目前存放在 `UserDefaults`（`VaultModel.swift` 的 `DefaultsKey.token`），而不是受保护的 Keychain item。若引入 Broker，应同时把 server token 迁移到 Keychain。

---

## 4. 目标与非目标

### 4.1 目标

1. 用户可通过 Touch ID 或 macOS 登录密码授权敏感访问。
2. 第三方应用只能访问被明确授权的条目和操作。
3. 不把全局 NAS API Token 暴露给第三方应用。
4. APIMan 端到端加密模型保持不变：服务端永不接触明文。
5. 每次敏感释放都有审计记录，且日志不含明文。
6. 用户可查看、修改、撤销第三方应用授权。
7. 支持 Swift 应用与常见脚本语言（通过官方 CLI 桥接）。
8. 即使 APIMan UI 未打开，授权请求仍可工作。

### 4.2 非目标

1. 不承诺对已控制当前用户会话的恶意软件提供绝对防护。
2. 不把指纹模板或密码传给 APIMan 或 NAS 服务。
3. 不允许第三方默认列出全部明文。
4. 不将 Broker 开放到局域网。
5. 不通过“指纹参数”替代真正的本地验证。

---

## 5. 威胁模型

### 5.1 需要防护的场景

- 普通本机进程在用户不知情时批量读取 key；
- 第三方应用越权访问未授权的平台或条目；
- 第三方应用拿到全局 server token 后删除或篡改数据；
- 未签名或仿冒应用伪装成已授权应用；
- 用户离开电脑后，后台进程继续静默读取 key；
- 第三方应用将 key 写入日志、配置文件或上传到网络；
- 旧的授权在应用更新、签名变化或设备变化后继续有效。

### 5.2 明确无法完全防护的场景

- 攻击者已经取得当前用户权限并能注入、调试 APIMan / Broker 进程；
- 用户批准后，第三方应用主动泄漏拿到的明文；
- 用户被诱导点击“允许”，且未检查请求来源和 scope；
- root / 管理员级恶意软件；
- 第三方应用自身存在内存泄漏或远程代码执行漏洞。

Touch ID 解决的是“用户是否在场并同意释放”，不是“第三方应用一定安全”。

---

## 6. 推荐架构

### 6.1 组件划分

| 组件 | 职责 |
|---|---|
| `APIMan.app` | 用户界面、授权管理、审计查看、Touch ID 授权入口 |
| `APIManBroker` | 本地密钥释放边界；验证调用方；执行认证；按需解密；发放 lease |
| `APIManCLI` | 给非 Swift 应用提供统一命令行接口 |
| `APIManServer` | 只存密文、元数据与同步信封；新增 per-client token 时也只做服务端权限 |
| `APIManKit`（可选） | 给 Swift 第三方应用调用的客户端库，封装 XPC 协议 |

Broker 建议作为用户级 LaunchAgent 运行，使用 `LimitLoadToSessionType=Aqua`，保证处在 GUI 用户会话中，能够显示 Touch ID / 密码提示。APIMan.app 关闭后，Broker 仍可工作。

### 6.2 请求流程

```text
1. 第三方 App 连接 Broker，提交请求：
   {requestId, action, secretRef, purpose, ttl}

2. Broker 获取调用方代码签名身份：
   bundle id、Team ID、designated requirement、进程 audit token

3. Broker 检查该身份的授权配置：
   - 是否已登记；
   - 是否有对应 action 的 scope；
   - 是否允许访问对应 secretRef；
   - 是否被撤销或过期。

4. 如需要用户在场：
   - 使用 LAContext 触发 Touch ID 或 macOS 密码；
   - localizedReason 中显示请求应用名、平台、标签、操作类型。

5. 通过认证后，从 Keychain 取出 vault key：
   - Keychain item 本身也配置 .userPresence；
   - 认证失败、Keychain 锁定或用户取消时拒绝请求。

6. 只解密本次请求对应的条目：
   - 不返回其他条目；
   - 不把全部明文长期缓存在 Broker 内存。

7. 发放短期 lease：
   - 默认 30–60 秒；
   - 记录 requestId、应用身份、secret id、scope、过期时间；
   - 到期后再次请求必须重新授权。

8. 写审计日志并返回结果。
```

---

## 7. 用户认证设计

### 7.1 Touch ID / macOS 密码

macOS 的 `LocalAuthentication` 提供：

- `LAPolicy.deviceOwnerAuthenticationWithBiometrics`：仅生物识别；
- `LAPolicy.deviceOwnerAuthentication`：生物识别或 macOS 登录密码；
- `LAContext.localizedReason`：说明为什么请求认证；
- `LAContext.biometryType`：判断当前设备使用的生物识别类型。

推荐：

```swift
let context = LAContext()
context.localizedReason =
    "「VS Code」请求读取 OpenAI / 生产环境的 API Key"

do {
    let ok = try await context.evaluatePolicy(
        .deviceOwnerAuthentication,
        localizedReason: context.localizedReason
    )
    // ok 后才能进入 Keychain 取 vault key
} catch {
    // 用户取消、认证失败、设备无可用认证方式等
}
```

选择 `.deviceOwnerAuthentication` 的原因：

- 同时满足“指纹或 macOS 密码”；
- 没有 Touch ID 的 Mac 也能使用；
- 生物识别被锁定后可由系统引导输入账户密码。

`touchIDAuthenticationAllowableReuseDuration` 仅用于复用系统锁屏最近一次生物识别结果，最长约 5 分钟，**不能**作为应用间授权令牌使用。Broker 应实现自己的 lease TTL。

### 7.2 Keychain 用户在场保护

仅调用 `LAContext` 不足以形成硬边界。vault key 应存入带 `SecAccessControl` 的 Keychain item：

```swift
let access = SecAccessControlCreateWithFlags(
    nil,
    kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
    .userPresence,
    nil
)
```

查询时使用 `kSecAttrAccessControl`，并可通过 `kSecUseAuthenticationContext` 关联 `LAContext` 和自定义说明。

建议：

- 日常模式：`.userPresence`，允许 Touch ID 或密码；
- 高安全模式：`.biometryCurrentSet`，仅当前录入的指纹，用户换指纹后授权失效；
- vault key 使用 `ThisDeviceOnly`，不同步到 iCloud Keychain。

### 7.3 可选的 Secure Enclave 强化

如需更高安全等级，可创建 Secure Enclave 保护的 P-256 私钥：

- 私钥使用 `.userPresence` 或 `.biometryCurrentSet`；
- 用该私钥包装一个本地 release key；
- 每次解包 release key 都触发用户在场验证；
- 好处是密钥材料由 Secure Enclave 管理，应用进程无法直接导出私钥；
- 代价是实现复杂度、签名与兼容性要求更高。

第一版建议使用“Keychain + userPresence”；Secure Enclave 作为第二版强化项。

---

## 8. 调用方身份与权限模型

### 8.1 为什么需要调用方身份

Touch ID 验证的是“用户在场”，不是“哪个应用在请求”。如果不校验调用方，任何本机进程都可以触发 Touch ID，并诱导用户批准。

Broker 必须验证：

- 调用方路径；
- code signing identity；
- Team ID；
- bundle id；
- designated requirement；
- 可选：可执行文件 hash（不建议作为唯一身份）。

不能只依赖 PID：PID 会被复用，且存在检查与使用之间的竞态。

### 8.2 推荐权限粒度

```text
clientId
  ├─ appName
  ├─ bundleId
  ├─ teamId
  ├─ codeSigningRequirement
  ├─ scopes
  │    ├─ secret.metadata.read
  │    ├─ secret.read
  │    ├─ secret.write
  │    ├─ secret.delete
  │    └─ client.admin
  ├─ secretFilter
  │    ├─ platform: OpenAI
  │    └─ label: 生产环境
  ├─ leaseTTLSeconds
  ├─ requireUserPresence: always | once-per-lease | never
  ├─ createdAt
  ├─ lastUsedAt
  └─ revokedAt
```

默认策略：

- `secret.read` 必须触发用户在场；
- `secret.delete` 只允许 APIMan UI 执行，或必须二次确认；
- 新建授权时默认选择最小 scope；
- 禁止默认 `*` 通配；
- 授权可设置过期时间；
- 应用签名变化后授权自动失效或需要重新确认。

### 8.3 授权 UI 示例

请求弹窗至少展示：

```text
应用：VS Code（com.microsoft.VSCode，Team ID XXXXX）
请求：读取 API Key
条目：OpenAI / 生产环境
有效期：60 秒
```

按钮：

- 拒绝
- 允许一次
- 允许 5 分钟
- 始终允许（不推荐，仍需在设置中显式开启）

---

## 9. 本地接口方案对比

| 方案 | 跨语言能力 | 调用方身份 | 是否暴露端口 | 相对安全 | 建议 |
|---|---:|---:|---:|---:|---|
| XPC / LaunchAgent | Swift 原生最好，其他语言需桥接 | 强 | 否 | 高 | **首选** |
| Unix Domain Socket | 好 | 中高，需要 peer audit | 否 | 中高 | 适合 CLI/SDK |
| localhost HTTP | 最好 | 弱，需额外 token | 是（仅 loopback） | 中低 | 不建议首版用于明文 |

### 9.1 首选：XPC + 官方 CLI

- Swift / Objective-C 应用通过 XPC 直接调用 Broker；
- Python / Node / Shell 通过官方 `apiman` CLI；
- Broker 不开放 TCP 端口；
- 使用 macOS 原生代码签名与 XPC 连接身份信息做第一层校验；
- 非 Swift 应用不直接实现 XPC，降低协议和签名校验实现错误的风险。

### 9.2 备选：Unix Domain Socket

适用于确实无法使用 XPC 的跨语言客户端：

- socket 位于 `~/Library/Application Support/APIMan/`；
- 权限 0600；
- 仅允许当前用户；
- 使用 `LOCAL_PEERPID` / audit token 获取调用方；
- 通过 Security framework 校验调用方代码签名；
- 请求使用 nonce + 时间戳 + HMAC，防止重放；
- 仍然不监听网络端口。

注意：仅靠 socket 文件权限不足以防同用户其他进程冒用，必须做代码签名校验或客户端私钥挑战应答。

### 9.3 不推荐首版使用 localhost HTTP

localhost HTTP 接入最简单，但：

- 同用户进程可以扫描端口；
- 无法可靠识别 HTTP 请求来自哪个应用；
- token 一旦泄露，攻击者可以重放；
- 若使用明文回环 HTTP，容易被本机恶意进程监听或注入。

只有在明确接受风险、并且只提供低敏感管理接口时，才考虑 loopback HTTP。

---

## 10. 建议的接口协议

以下为概念接口，不绑定最终传输协议。

### 10.1 元数据

```json
{
  "action": "secret.metadata.list",
  "requestId": "uuid",
  "filter": {
    "platform": "OpenAI"
  }
}
```

返回：

```json
{
  "items": [
    {
      "id": "entry-id",
      "platform": "OpenAI",
      "label": "生产环境",
      "note": "主账号",
      "updatedAt": "2026-12-07T00:00:00Z"
    }
  ]
}
```

### 10.2 读取 / lease

```json
{
  "action": "secret.lease",
  "requestId": "uuid",
  "secretId": "entry-id",
  "purpose": "为当前任务调用 OpenAI API",
  "ttlSeconds": 60
}
```

返回：

```json
{
  "leaseId": "uuid",
  "value": "sk-...",
  "expiresAt": "2026-12-07T00:01:00Z"
}
```

约束：

- 默认不提供“批量 lease 全部 key”；
- 不允许无界 TTL；
- 过期后 Broker 和调用方都应丢弃 key；
- 日志不记录 `value`；
- 如果调用方只支持本地配置文件，应优先使用 `exec` 注入模式。

### 10.3 管理操作

```json
{ "action": "secret.create", "platform": "OpenAI", "label": "新环境", "value": "sk-..." }
{ "action": "secret.update", "secretId": "entry-id", "value": "sk-..." }
{ "action": "secret.delete", "secretId": "entry-id" }
```

管理操作要求：

- 单独的 `secret.write` / `secret.delete` scope；
- 创建和轮换需要用户在场；
- 删除需要强烈确认，默认不开放给第三方；
- 所有操作写审计日志。

### 10.4 安全注入模式

```bash
apiman exec \
  --secret openai:production \
  --env OPENAI_API_KEY \
  -- your-app
```

流程：

1. CLI 向 Broker 申请 lease；
2. 用户通过 Touch ID / 密码确认；
3. CLI 拉起子进程并注入环境变量；
4. 子进程退出后清理环境变量；
5. lease 到期。

优点：

- 不需要第三方应用自己保存 key 文件；
- 不改变应用本身的代码；
- key 的可见范围被限制在子进程环境。

局限：

- 子进程及其子进程仍能读取环境变量；
- 不能防御应用主动泄漏；
- 对需要长期运行的服务，需要更细的 lease 续期设计。

---

## 11. 服务端演进建议

Broker 是本地安全边界，服务端不需要也不应该承担 Touch ID 验证。但服务端仍建议做以下增强。

### 11.1 短期：服务端单 token 保持不变

第一版可以让 Broker 持有现有的 server token，第三方应用完全不接触 NAS。

前提：

- token 存入 Keychain，而不是 UserDefaults；
- Broker 只通过 HTTPS 或受信任局域网访问服务端；
- 不把 server token 传给第三方应用。

### 11.2 中期：per-client token 与 scope

为不同客户端签发独立 token：

```text
client_tokens
  id
  name
  token_hash
  scopes
  created_at
  last_used_at
  revoked_at
```

服务端中间件从“单 token 比较”升级为：

- token hash 查询；
- 调用方 principal；
- scope 校验；
- 审计日志；
- 吊销；
- 速率限制。

但必须明确：服务端 token 只能控制“服务端操作权限”，不能证明本机 Touch ID。Touch ID 仍由 Mac Broker 完成。

### 11.3 远程设备场景

如果第三方应用运行在另一台设备上，本机 Touch ID 无法直接控制远端请求。可行方案是：

- 每台设备安装本地 Broker；
- Broker 在本机触发 Touch ID；
- 设备使用 Secure Enclave 私钥对请求签名；
- 服务端验证设备公钥和签名；
- 服务端只返回密文或授权信封，不返回明文。

这属于更大的跨设备身份体系，建议在单机 Broker 稳定后再做。

---

## 12. 审计与可观测性

每次请求建议记录：

```text
timestamp
requestId
clientId / bundleId / teamId
action
secretId（不记录明文）
platform
label
result（allowed / denied / cancelled / error）
authMethod（biometry / password / none）
leaseDuration
durationMs
```

禁止记录：

- API Key 明文；
- vault key；
- 主密码；
- server token；
- 完整的请求体（可能包含新建 key 的明文）。

建议在 APIMan UI 中提供：

- 最近 7 天请求记录；
- 按应用筛选；
- 拒绝记录高亮；
- 一键撤销某个应用；
- 导出脱敏审计日志。

---

## 13. 安全边界与限制

必须向用户明确说明：

1. **Touch ID 只控制释放，不控制后续使用。**
   - 第三方应用拿到明文后，APIMan 无法阻止其保存或上传。

2. **只靠 UI 层指纹按钮不够。**
   - vault key 必须由 Keychain `SecAccessControl` 保护；
   - App 不应在启动时解密全部条目；
   - 应按需解密单条。

3. **必须验证调用方代码签名。**
   - PID 不够；
   - 文件路径不够；
   - 同用户恶意程序可能伪造名称。

4. **生产签名是前提。**
   - ad-hoc 签名不足以支撑 Keychain ACL 和长期授权；
   - 建议 Developer ID + notarization；
   - 应用更新、签名变化时授权应失效或重新确认。

5. **不要监听局域网。**
   - Broker 只允许本机通信；
   - 不把本地管理端口暴露给其他设备。

6. **root / 已控制用户会话的攻击者不在防护范围内。**
   - Touch ID 主要应对普通进程滥用、误操作和无人值守访问。

7. **对不可信应用优先使用代理或注入模式。**
   - 不要把明文 key 返回给来源不明、无签名或权限过大的应用。

---

## 14. 实施路线图

### 阶段 0：安全基础（必须先做）

- [ ] macOS App 改为只缓存密文和元数据，按需解密单条。
- [ ] vault key 迁移为带 `.userPresence` 的 Keychain item。
- [ ] server token 从 UserDefaults 迁移到 Keychain。
- [ ] 使用 Developer ID 签名和 notarization。
- [ ] 建立稳定的 bundle id / Team ID / designated requirement。

### 阶段 1：Broker MVP

- [ ] 创建 `APIManBroker` LaunchAgent。
- [ ] 提供只读元数据接口。
- [ ] 提供单条 key lease 接口。
- [ ] 集成 `LAContext.deviceOwnerAuthentication`。
- [ ] 实现 30–60 秒 lease 和过期清理。
- [ ] 实现不含明文的审计日志。
- [ ] 实现 APIMan UI 中的授权确认弹窗。

### 阶段 2：跨语言 CLI

- [ ] 实现官方 `apiman` CLI。
- [ ] 支持 `apiman get`、`apiman exec --env`。
- [ ] 非 Swift 客户端通过 CLI 访问 Broker。
- [ ] 添加拒绝、取消、认证失败、lease 过期等错误码。

### 阶段 3：授权管理

- [ ] 已授权应用列表。
- [ ] scope 与条目范围配置。
- [ ] 授权过期时间。
- [ ] 一键撤销。
- [ ] 应用签名变化检测。
- [ ] 审计查看与脱敏导出。

### 阶段 4：强化与扩展

- [ ] Secure Enclave 包装 release key。
- [ ] 管理操作（创建 / 轮换 / 删除）的独立权限。
- [ ] 本地代理/请求转发模式。
- [ ] 服务端 per-client token 与 scope。
- [ ] 跨设备 Secure Enclave 签名认证。

---

## 15. 验收标准

第一版 Broker 至少应满足：

- [ ] 未授权应用无法读取任何 key。
- [ ] 已授权应用只能读取授权范围内的 key。
- [ ] 每次敏感读取都触发 Touch ID 或 macOS 密码，除非用户显式选择短时授权。
- [ ] 用户取消或认证失败时，不返回任何明文。
- [ ] 非 APIMan 签名的客户端无法伪装成已授权客户端。
- [ ] 第三方应用无法接触 NAS 全局 API Token。
- [ ] lease 到期后再次请求必须重新授权。
- [ ] 审计日志不包含明文、vault key、主密码或 server token。
- [ ] APIMan UI 可以查看并撤销第三方应用授权。
- [ ] APIMan UI 未启动时，Broker 仍能处理授权请求。
- [ ] 断开网络时，已缓存的元数据和本地解密路径不会泄漏 key。

---

## 16. 最终建议

推荐落地顺序：

1. **先修安全基础**：按需解密、Keychain 用户在场保护、正式签名。
2. **再做本地 Broker**：XPC / LaunchAgent，只读单条 key。
3. **提供官方 CLI**：覆盖 Python、Node、Shell 等非 Swift 场景。
4. **最后做管理 API 和服务端 per-client token**：避免过早扩大攻击面。

不建议：

- 直接把 NAS 的全局 `API_TOKEN` 分发给第三方应用；
- 在服务端增加“传指纹参数”的接口；
- 首版就开放 localhost 明文 HTTP；
- 在 App 已缓存全部明文 key 的情况下只加一个 UI 指纹按钮；
- 向不可信应用直接返回明文 key。

一句话总结：

> **APIMan 应该成为一个受 Touch ID / macOS 密码保护的本地密钥 Broker；服务端继续保持“只存密文”的角色。第三方应用通过受签名校验和 scope 限制的本地接口申请短期 lease，而不是直接访问 NAS 或拿到全局 token。**

---

## 17. 参考 API

- Apple `LocalAuthentication` / `LAContext`
  - `LAPolicy.deviceOwnerAuthentication`
  - `LAPolicy.deviceOwnerAuthenticationWithBiometrics`
  - `localizedReason`
  - `biometryType`
- Apple `Security` framework
  - `SecAccessControlCreateWithFlags`
  - `kSecAccessControlUserPresence`
  - `kSecAccessControlBiometryCurrentSet`
  - `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`
  - `kSecUseAuthenticationContext`
- Apple `Foundation`
  - `NSXPCConnection`
  - `NSXPCListener`
- Apple `ServiceManagement`
  - `SMAppService` / LaunchAgent 生命周期管理
