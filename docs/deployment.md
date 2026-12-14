# 部署指南

本文档覆盖 APIMan 后端的 NAS/Docker 部署、TLS、端口、日志、容器安全和常见故障排查。

## 1. 前置条件

- 一台可运行 Docker 的 NAS 或 Linux 主机；
- 能访问 `ghcr.io`；
- 一个足够强的 `API_TOKEN`；
- 如需 Web UI：HTTPS 证书或通过 localhost/SSH 端口转发访问。

生成 Token：

```bash
openssl rand -hex 32
```

## 2. Docker Compose

```bash
cd server
cp .env.example .env
# 编辑 .env，至少设置 API_TOKEN
docker login ghcr.io --username <GitHub用户名> \
  --password <含 read:packages 权限的 token>
docker compose up -d
```

默认端口：

```text
宿主机 :8080 -> 容器 :8080
```

数据卷：

```text
server/data -> /data
server/data/apiman.db
server/data/apiman.log
```

请把 `server/data/` 纳入备份。

## 3. 镜像

GitHub Actions 使用与仓库相同的 `server/Dockerfile` 构建多架构镜像：

```text
ghcr.io/blkot/apiman:latest
ghcr.io/blkot/apiman:<commit-sha>
ghcr.io/blkot/apiman:<release-tag>   # 发布 tag 构建时
```

私有仓库的 GHCR 包默认也私有，NAS 上需要先 `docker login ghcr.io`。

可固定版本：

```env
APIMAN_IMAGE=ghcr.io/blkot/apiman:v1.2.0
```

离线或 CI 未出镜像时可本地构建：

```bash
docker build --platform linux/amd64 -t apiman-server .
# .env 中设置 APIMAN_IMAGE=apiman-server:latest
# compose 中启用 build: .
docker compose up -d --build
```

## 4. TLS / Web UI

浏览器只在安全上下文（`https://` 或 `localhost`）中提供 `crypto.subtle`。

生成自签证书：

```bash
cd server
./scripts/gen-cert.sh <NAS-IP> nas.local
docker compose -f docker-compose.yml -f docker-compose.tls.yml up -d
```

访问：

```text
https://<NAS-IP>:8443/
```

- HTTP 仍保留给原生客户端；
- 端口可用 `.env` 中的 `APIMAN_HTTP_PORT` / `APIMAN_HTTPS_PORT` 修改；
- 也可使用 Caddy、nginx、Traefik 或 Tailscale 终止 TLS；
- 若威胁模型包含“服务端不可信”，Web 端需要信任服务端下发 JS，建议改用原生客户端。

单机临时使用：

```bash
ssh -L 8080:127.0.0.1:8080 <NAS>
# 浏览器打开 http://localhost:8080
```

## 5. 容器安全

- 镜像以 `tini` 作为 PID 1；
- compose 设置 `pids_limit: 512`；
- 不要删除 `tini` 或 `pids_limit`；
- 可选僵尸进程监控：

```bash
server/scripts/check-zombies.sh
```

建议 cron 每 5 分钟执行。事故背景见
[incidents/2026-11-19-zombie-pid-exhaustion.md](incidents/2026-11-19-zombie-pid-exhaustion.md)。

## 6. 日志

服务端：

```bash
docker logs -f apiman
tail -f server/data/apiman.log
```

可通过 `LOG_PATH` 修改文件位置；本地 `go run` 默认只使用 stdout。

macOS 客户端：

```text
~/Library/Logs/APIMan/apiman.log
```

隔离测试 App：

```text
~/Library/Logs/APIMan-test/apiman.log
```

日志不记录明文 Key、主密码、vault key 或 Token。

## 7. 排障

### 容器反复重启

```bash
docker logs --tail 100 apiman
```

常见原因：

- `API_TOKEN environment variable is required`
  - `.env` 未加载或变量为空；
  - `docker compose config | grep API_TOKEN`。
- `open store: ... permission denied`
  - `/data` 挂载目录权限不正确；
  - 更新镜像或修复目录权限。

### 容器 healthy 但客户端连不上

- 检查 `docker ps` 的端口映射；
- 检查 NAS 防火墙；
- 客户端地址必须带协议，例如 `http://<NAS-IP>:8080`；
- 测试：

```bash
curl http://<NAS-IP>:8080/api/health
```

### Web UI 提示加密不可用

- 当前页面不是 HTTPS；
- 或不是 localhost；
- 配置 TLS 或使用 SSH 端口转发。

### 拉取镜像失败

先在 NAS 上确认：

```bash
docker login ghcr.io
docker pull ghcr.io/blkot/apiman:latest
```

如 `latest` 暂时异常，可部署具体 commit SHA 或 release tag。
