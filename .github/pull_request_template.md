## 改动目的

<!-- 这个 PR 解决了什么问题？ -->

## 改动范围

- [ ] 后端 (`server/`)
- [ ] Web (`server/web/`)
- [ ] macOS App (`macos/`)
- [ ] Provider / Broker / CLI
- [ ] 文档 / CI

## 安全影响

- [ ] 不改变安全边界
- [ ] 改变了认证/权限/Keychain/Broker 语义（请说明）
- [ ] 引入实验性或未公开外部 API（请说明）

## 验证

```text
- go test ./...
- go vet ./...
- swift test --disable-sandbox
- node --check server/web/app.js
```

## 敏感信息检查

- [ ] 未提交真实 API Key / Token / Cookie / 主密码 / 数据库 / 证书 / `.env`
