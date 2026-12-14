# 隔离测试 APIMan.app

该流程用于验证 OpenCode 自动签发/撤销 UI，同时**不影响当前正在使用的 APIMan.app、服务器连接、Keychain 和保险箱**。

隔离依赖不同的 macOS Bundle ID：

```text
生产：com.wangshenhao.APIMan
测试：com.wangshenhao.APIMan.test
```

因此测试 App 使用独立的：

- UserDefaults；
- Keychain service；
- Application Support 目录；
- Broker Unix socket；
- 日志目录。

路径如下：

| 类型 | 生产 | 测试 |
|---|---|---|
| App Support | `~/Library/Application Support/APIMan` | `~/Library/Application Support/APIMan-test` |
| Logs | `~/Library/Logs/APIMan` | `~/Library/Logs/APIMan-test` |
| UserDefaults | `com.wangshenhao.APIMan` | `com.wangshenhao.APIMan.test` |
| Keychain | 默认 service | 带 `.test` 后缀 |

---

## 1. 构建测试 App

```bash
cd /Users/wangshenhao/Documents/Projects/APIMan/macos
./Scripts/make-test-app.sh
```

产物：

```text
macos/dist-test/APIManTest.app
macos/dist-test/bin/apiman
```

确认 Bundle ID：

```bash
/usr/libexec/PlistBuddy \
  -c 'Print :CFBundleIdentifier' \
  dist-test/APIManTest.app/Contents/Info.plist
```

应为：

```text
com.wangshenhao.APIMan.test
```

---

## 2. 启动独立测试后端

在另一个终端：

```bash
cd /Users/wangshenhao/Documents/Projects/APIMan/server

TEST_TOKEN=$(openssl rand -hex 32)
printf '%s\n' "$TEST_TOKEN" > /tmp/apiman-test-token.txt

API_TOKEN="$TEST_TOKEN" \
ADDR=127.0.0.1:18080 \
DB_PATH=/tmp/apiman-opencode-test.db \
LOG_PATH=/tmp/apiman-opencode-test.log \
GOCACHE=/tmp/apiman-gocache \
go run ./cmd/server
```

测试 Token 在：

```text
/tmp/apiman-test-token.txt
```

该后端使用独立 SQLite：

```text
/tmp/apiman-opencode-test.db
```

不会连接或修改 NAS 数据库。

---

## 3. 启动隔离测试 App

```bash
cd /Users/wangshenhao/Documents/Projects/APIMan/macos
open -n dist-test/APIManTest.app
```

首次打开时：

1. 服务器填写 `http://127.0.0.1:18080`；
2. Token 使用 `/tmp/apiman-test-token.txt`；
3. 创建新的测试主密码；
4. 不需要连接真实 NAS。

> 测试 App 使用独立 Keychain service，不会读取生产 APIMan 的 vault key。

### Ad-hoc 签名的 Keychain 限制

当前测试 App 使用 ad-hoc 签名，没有 `SecAccessControl` 所需 entitlement。macOS 会对
带 `.userPresence` 的 Keychain item 返回：

```text
errSecMissingEntitlement (-34018)
```

测试 App 和 ad-hoc 本地构建会自动回退到普通 Keychain item；**Touch ID / 密码仍由
APIMan 每次敏感操作前的 `LAContext` 校验**，但 Keychain 层的第二道保护只在正式
Developer ID / 带 provisioning entitlement 的签名构建中生效。

正式发布必须使用稳定签名，不能把 ad-hoc fallback 当作生产安全保证。

---

## 4. 测试 OpenCode 管理凭据

进入「供应商管理」：

1. 粘贴 OpenCode Service Account 管理 Key；
2. 点击「验证并保存」；
3. 完成 Touch ID / macOS 密码；
4. 确认显示：
   - workspace；
   - Service Account；
   - scopes 包含 `keys:write`；
   - scopes 包含 `service-accounts:read`。

保存后它会成为 `issuer` 条目，不会出现在普通 key 列表，也不能被 Broker 或 Profile 释放。

---

## 5. 测试签发

在已保存的管理凭据行点击「签发 Key」：

- 名称：`APIMan-Isolated-Test`
- scopes：`models:read`、`models:request`
- 有效期：1 天
- 可选：绑定测试 Profile

确认后完成 Touch ID。

预期：

- 子 Key 出现在普通 key 列表；
- 明文只加密保存在测试后端；
- `providerKeyId` 写入本地 lifecycle metadata；
- 不显示完整 token；
- 可以选择「检查远端」，显示 active/total 数量。

---

## 6. 测试撤销

在「已签发凭据」区域点击「撤销」：

1. Touch ID；
2. 调用 OpenCode revoke；
3. 成功后删除测试后端中的本地 key；
4. 本地 lifecycle 记录标记 revoked。

再次点击「检查远端」，远端状态也应显示 revoked。

---

## 7. 命令行连接测试 Broker

测试 App 的 Broker socket 位于：

```text
~/Library/Application Support/APIMan-test/apiman-broker.sock
```

普通 `apiman` CLI 默认连接生产路径。测试时使用：

```bash
APIMAN_NAMESPACE=test dist-test/bin/apiman ping
```

只在测试会话中使用该环境变量。

---

## 8. 清理测试环境

退出测试 App 后：

```bash
rm -rf "$HOME/Library/Application Support/APIMan-test"
rm -rf "$HOME/Library/Logs/APIMan-test"
rm -f /tmp/apiman-opencode-test.db /tmp/apiman-opencode-test.db-* \
      /tmp/apiman-opencode-test.log /tmp/apiman-test-token.txt

security delete-generic-password -s com.wangshenhao.APIMan.test \
  -a vault-key 2>/dev/null || true
security delete-generic-password -s com.wangshenhao.APIMan.broker.test \
  -a vault-key-user-presence 2>/dev/null || true
security delete-generic-password -s com.wangshenhao.APIMan.server.test \
  -a api-token 2>/dev/null || true
```

最后在 OpenCode 网页确认所有测试子 Key 均为 revoked。
