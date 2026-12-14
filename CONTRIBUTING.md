# Contributing

## 开发前

```bash
cd server && go test ./... && go vet ./...
cd ../macos && swift test --disable-sandbox
```

## 分支与提交

- 从 `main` 创建功能分支；
- 一个提交解决一个问题；
- 不提交真实密钥、Token、Cookie、数据库、证书或 `.env`；
- 安全语义变化必须同步测试和文档。

## Pull Request

PR 请说明：

1. 改动目的；
2. 安全影响；
3. 测试方式；
4. 是否涉及后端、Web、macOS App 或 Provider 接口；
5. 是否包含未公开/实验性 API。

## 代码风格

- Go：`gofmt` + `go vet`；
- Swift：保持 SwiftPM 构建和测试通过；
- Web：`node --check server/web/app.js`；
- 文档：使用相对链接，禁止写入真实凭据。

## Provider 集成

依赖未公开接口的 Provider 功能必须：

- 标记为实验性；
- 使用 mock 测试；
- 明确认证方式、scope 和撤销语义；
- 不把管理凭据暴露给普通 Broker/Profile。
