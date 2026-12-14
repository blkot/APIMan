# 开发指南

## 1. 环境

| 组件 | 要求 |
|---|---|
| Go | 参见 `server/go.mod` |
| macOS | 13+ |
| Swift | SwiftPM / Xcode Command Line Tools |
| Docker | 可选，用于部署验证 |

仓库无第三方 Swift 依赖。

## 2. 后端

```bash
cd server

# 运行
API_TOKEN=dev-token go run ./cmd/server

# 指定端口 / 数据库 / 日志
API_TOKEN=dev-token \
ADDR=127.0.0.1:18080 \
DB_PATH=/tmp/apiman-dev.db \
LOG_PATH=/tmp/apiman-dev.log \
go run ./cmd/server

# 测试
go test ./...
go vet ./...
```

本地默认只输出 stdout；Docker Compose 显式设置
`LOG_PATH=/data/apiman.log`。

## 3. macOS App

```bash
cd macos

# 开发运行
swift run

# 测试
swift test --disable-sandbox

# 打包 .app + CLI
./Scripts/make-app.sh

# 隔离测试 App：独立 Bundle ID / Keychain / 数据目录 / Broker socket
./Scripts/make-test-app.sh
open -n dist-test/APIManTest.app
```

正式包建议：

```bash
CODESIGN_IDENTITY="Developer ID Application: ..." ./Scripts/make-app.sh
```

ad-hoc 签名缺少 Keychain `SecAccessControl` entitlement 时会回退到普通 Keychain item；
正式发布不能把该 fallback 当作生产安全保证。

## 4. Web

Web 端是 `server/web/` 下的静态资源，由 Go 服务内嵌并直接服务。

```bash
node --check server/web/app.js
```

浏览器加解密需要 HTTPS 或 localhost。

## 5. 隔离测试

不要用测试分支 App 覆盖正在使用的生产 APIMan 配置。使用：

```bash
cd macos
./Scripts/make-test-app.sh
open -n dist-test/APIManTest.app
```

完整流程见 [isolated-test-app.md](isolated-test-app.md)。

## 6. CI

GitHub Actions：

- Go vet / test；
- Docker 多架构构建并推送到 GHCR；
- macOS 测试为可选 job，需要仓库变量：

```text
ENABLE_MACOS_CI=true
```

若 GitHub 账户/套餐没有可用的 macOS runner，该 job 会跳过而不是阻塞主 CI。

## 7. 发布流程

1. 更新版本源：
   - `server/internal/version/version.txt`
   - `server/web/app.js` 的 `WEB_VERSION`
   - `macos/VERSION`
   - `macos/BUILD`
   - README / CHANGELOG
2. 运行测试；
3. 合并到 `main`；
4. 创建 annotated tag：

```bash
git tag -a vX.Y.Z -m "APIMan vX.Y.Z"
git push origin vX.Y.Z
```

5. 创建 GitHub Release；
6. 等待 tag CI 构建并发布 Docker 镜像。

## 8. 提交约定

- 不提交 `.env`、数据库、证书、Token、Cookie 或真实 Key；
- 一个提交只解决一个问题；
- 安全语义变化必须同步文档和测试；
- Provider 集成若依赖未公开接口，必须明确标记为实验性。
