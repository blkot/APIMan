# 事故报告：容器僵尸进程耗尽宿主机 PID（2026-11-19）

> 状态：**已修复**（镜像内 tini 作为 PID 1 + `pids_limit: 512`；2026-11-20 线上验证）
> 影响范围：QNAP NAS（192.168.50.68）**整机**，不止 APIMan
> 报告人：Hermes（基于宿主机只读取证）｜代码版本：`264009d`｜修复提交：`5fc0a9f`

---

## 1. 摘要（TL;DR）

APIMan 容器以 `/app/apiman`（Go 二进制）作为 **PID 1** 运行，镜像和 compose 都**没有启用 init**（tini）。容器内周期性启动的进程（`healthcheck` 的 `wget`，每 30 秒一次）退出后无人回收，在 PID 1 名下堆积成**僵尸进程**。

累计到 **15,151 个僵尸**时，吃掉 NAS `pid_max`（32,768）的 46%，导致整个宿主机**无法再创建新进程/线程**：

- `sshd` fork 失败 → SSH 连接随机被 reset（实测成功率在 0/5 到 4/8 之间波动）
- `docker` CLI 起不来 → `docker ps` 报错，Container Station 打不开
- Gitea 的 SSH 会话与 `pre-receive` hook 崩（`pthread_create failed`）→ `git push` 被拒
- 但**已在运行的容器照常服务**（不申请新 PID），所以"服务没挂"是假象

处置：`kill -9 <容器 PID 1>`，命名空间销毁，僵尸随之消失。进程数 15,771 → 629，僵尸 15,156 → 9，全机恢复。

**这个问题与业务代码无关**，`cmd/server/main.go` 里没有任何 fork/exec；修复点在**容器运行配置**。

---

## 2. 影响面

| 层 | 现象 |
|---|---|
| NAS 宿主 | 进程表几乎满（15,771 进程，其中 15,156 僵尸 = 96%） |
| SSH | 连接被 reset、`exec request failed on channel 0`、`sh: fork: Resource temporarily unavailable` |
| Docker | `docker ps` 失败；Container Station Web 打不开（QTS 5001 页面本身可访问） |
| Gitea（同机） | `pthread_create failed` → auth 与 hook 崩，推送被 `pre-receive hook declined` |
| 其他容器 | `syncclipboard-server` 退出 139（SIGSEGV）、`gdl_docker-worker-1` 退出 1 —— 与本次时间接近，疑为受害者 |
| APIMan 自身 | 容器内的进程树还在（PID 1 存活），健康检查一直"通过" |

最后一条是这次事故最迷惑人的地方：**监控看到的是健康的**，因为健康检查只需要已有进程处理请求，不需要新进程。

---

## 3. 证据链（宿主机只读采集）

| 指标 | 值 | 判据 |
|---|---|---|
| `uname` | `Linux 5.10.60-qnap` | QNAP QTS |
| 进程总数 | 15,771 | — |
| 僵尸数 | **15,156** | 占 96%，远超"正常几个" |
| `pid_max` | 32,768 | 僵尸占用 46% |
| `threads-max` | 62,028 | — |
| `ulimit -u` | 31,014 | — |
| 僵尸父进程归组 | **15,151 个挂在同一 PPID: 31862** | 单点泄漏 |
| 31862 的 cmdline | `/app/apiman` | 容器主进程 |
| 31862 的 cgroup | `/docker/9c751fba9dff…` | 在容器内 |
| 31862 的父进程 | `containerd-shim-runc-v2 -id 9c751fba…` | 容器 PID 1，无 init |
| 容器创建方式 | `--rm` 语义（kill 后 `docker inspect` 报 `No such object`） | 无重启策略需清理 |

同步证据：`docker-compose.yml` 的 healthcheck 是 `["CMD","wget","-qO-","http://127.0.0.1:8080/api/health"]`，`interval: 30s`；`Dockerfile` 的 `ENTRYPOINT ["/app/apiman"]`，**compose 里没有 `init: true`，镜像里也没有 tini**。

---

## 4. 根因

### 4.1 机制

容器没有 init 进程时，**PID 1 由业务进程担任**。Docker 的 `healthcheck`（以及任何 `docker exec`）是**在容器命名空间内**执行新进程的；这些进程的中间父进程（runc）随即退出，于是它们被 reparent 到 **PID 1**。

进程退出后，必须由 PID 1 调 `wait()` 回收。**Go 运行时不会回收非自己创建的子进程**，而 `os/signal` 只处理 `SIGINT/SIGTERM`（`cmd/server/main.go:109`），没有 `SIGCHLD` 处理逻辑。

结果：每来一个 healthcheck，就留下一个 `Z` 状态条目，永不释放，直到 PID 1 结束。

### 4.2 泄漏速率：已确认机制，未确认速率

可以确定的是**"有进程被 exec 进命名空间、退出后无人回收"**；但每秒漏几个，证据互相矛盾，尚未定论：

| 假说 | 支持 | 反证 |
|---|---|---|
| **A. healthcheck 周期泄漏**：每 30s 一个 `wget` → 2,880/天 → 15,151 需 **5.26 天** | 数量与"同机其他容器 Up 7 days"同量级；compose 里确有 30s healthcheck | 我在 15:22 读到 `/proc/31862` 的 mtime 是 15:22:19，若那是进程真实启动时间，则 1.5 万僵尸是在 13 分钟内产生的（≈19 个/秒） |
| **B. 高频 exec 泄漏**：QNAP Container Station 的监控探针、或 `docker exec` 轮询 | 能在分钟级堆出 1.5 万 | 同为 QNAP 上的其他容器没有同样症状，需要解释为什么只有它 |

**两种假说的修复方式完全相同**（见 §5：把 PID 1 换成 init），所以不必等到定论才动手。但**下次复现时请先把这两条固定证据留存**：

```bash
ps -o pid,lstart,stat,comm -p <PID1>              # 真实启动时间（别只信 /proc 目录 mtime）
docker inspect -f '{{.State.StartedAt}} {{.Config.Entrypoint}} {{json .Config.Env}}' <容器>
docker events --filter container=<容器> --since 1h  # 有没有反复 start/exec
```

### 4.3 已知信息缺口（本次无法补齐）

- 该容器是 **`--rm` 语义**：处置后 `docker inspect` 直接 `No such object`，**完整的容器配置（env、真实监听端口、StartedAt）已不可追溯**。
- 端口存疑：compose 默认把 `${APIMAN_HTTP_PORT:-8080}` 映射到容器 8080，但事故期间宿主 `:8080` 的响应头是 `server: uvicorn`（Python/FastAPI），**不是 Go 的 `net/http`** —— 说明 8080 当时被另一个 Python 服务占用（很可能是 comfy-gallery 的 API），APIMan 要么改用了别的宿主端口，要么根本没绑定成功。下次部署务必记录 `APIMAN_HTTP_PORT` 的实际值，并在 README 里写明与 comfy-gallery 的端口冲突。

### 4.4 为什么拖垮整机

容器共享宿主 PID 表。`pid_max=32768` 是 Linux 默认小值；1.5 万僵尸让任何新进程都拿不到 PID。QNAP 上 `sshd`、`docker` CLI、Gitea hook 全都是"一次请求起一个进程/线程"的模型，于是集体失效——**而它们的容器/守护进程本身并没有崩**。

这就是"服务还在跑但系统半死"的来源。

---

## 5. 修复建议

### P0 —— 让容器有 init（真正的根因修复）

`server/docker-compose.yml`：

```yaml
services:
  apiman:
    image: ${APIMAN_IMAGE:-ghcr.io/blkot/apiman:latest}
    container_name: apiman
    init: true            # ← 新增：注入 tini 作为 PID 1，自动 reap 孤儿进程
    restart: unless-stopped
```

`init: true` 由 Docker 注入 `/dev/init`（tini），PID 1 变成 tini，业务进程变 PID 7 左右，所有孤儿由 tini 回收。

如果希望镜像自带、不依赖部署方配置（推荐**两者都做**）：

```dockerfile
FROM alpine:3.21
RUN apk add --no-cache tini
WORKDIR /app
COPY --from=build /out/apiman .
EXPOSE 8080
VOLUME ["/data"]
ENTRYPOINT ["/sbin/tini", "--", "/app/apiman"]
```

### P1 —— 限制爆炸半径

```yaml
    pids_limit: 512       # 即使再次泄漏，也只影响自己，不会拖垮宿主机
```

这条很重要：本次事故的严重性 90% 来自"一个容器的 bug 能吃掉全机 PID"。有了上限，最坏情况是该容器自己起不来，宿主和其他服务不受影响。

### P2 —— 降低 healthcheck 的进程开销

现状是每 30s 起一个 `wget` 进程。可选项（按性价比排）：

1. **保留 healthcheck 但接受开销**——加了 `init` 之后这些进程会被立刻回收，成本可忽略（首选，改动最小）；
2. 改用 Docker 的 `--health-cmd` 之外的外部探活（如 Uptime Kuma / NAS 监控），容器内不再起进程；
3. `/api/health` 目前确实**不鉴权**（`internal/api/api.go:40`，未经 `withAuth` 包装），保持即可；重点是缩短超时，避免 `wget` 挂住 3s 被 Docker SIGKILL。

### P3 —— 监控

在 NAS 上加一条最低成本告警（守护进程或 cron）：

```bash
z=$(ps -o stat | grep -c '^Z'); p=$(ps -e | wc -l)
[ "$z" -gt 200 ] && echo "WARN: $z zombies / $p procs" | logger
```

判据用**占比**（僵尸 > 20% 进程数）而不是绝对值。

### 不建议的做法

- **提高 `pid_max`**：治标，只是把爆炸推迟，而且 QNAP 上改内核参数需要重启；
- **只在 Go 里加 `SIGCHLD` 处理**：Go 无法 `wait()` 非自己创建的子进程，绕不过去；正确做法是 init；
- **去掉 healthcheck**：会失去存活检测，且下次换别的 exec 路径（`docker exec`、备份脚本）照样泄漏。

---

## 6. 验证清单（改完怎么确认修好了）

```bash
# 1) PID 1 应该是 tini，不是 apiman
docker exec apiman ps -o pid,ppid,stat,comm | head -3
#    期望：  1  0  Ss  tini     /   7  1  Ssl apiman

# 2) 连续观察 30 分钟，僵尸数不应增长
for i in $(seq 1 10); do
  docker exec apiman sh -c 'ps -o stat | grep -c "^Z"'; sleep 180
done

# 3) 人为压测：连续触发 100 次 healthcheck，看是否留下 Z
docker exec apiman sh -c 'for i in $(seq 1 100); do wget -qO- http://127.0.0.1:8080/api/health >/dev/null; done; ps -o stat | grep -c "^Z"'
#    期望： 0

# 4) 宿主侧总账
ps -e | wc -l; ps -o stat | grep -c '^Z'
```

---

## 7. 时间线（本地时间）

| 时间 | 事件 |
|---|---|
| 15:22 | 首次取证：宿主 15,771 进程 / 15,156 僵尸；31862 名下 15,151 僵尸 |
| 15:25 | SSH 开始间歇失败（0/5 → 4/8 波动）；`docker ps` 报错 |
| 15:30 前后 | 确认 Gitea 推送失败与 docker 报错同源（`pthread_create failed`） |
| 15:40 | 定位到容器 `/app/apiman`（cgroup `/docker/9c751fba…`，父进程为 containerd-shim） |
| 处置 | 用户 `kill -9 31862` |
| 处置后 | 进程 629 / 僵尸 9；docker CLI、SSH、Gitea、`git push` 全部恢复 |

---

## 8. 附录：本次使用的只读取证命令

```bash
# 进程与僵尸
ps -e | wc -l
ps -o stat | grep -c '^Z'
cat /proc/sys/kernel/pid_max /proc/sys/kernel/threads-max
ulimit -u

# 定位泄漏父进程
ps -o pid,ppid,stat,comm | awk 'NR>1 && $3 ~ /^Z/ {c[$2]++} END {for (p in c) print c[p], p}' | sort -rn | head
tr '\0' ' ' < /proc/<pid>/cmdline; echo
cat /proc/<pid>/cgroup
cat /proc/<ppid>/cmdline

# QNAP 上 docker 不在 PATH 里
/share/CACHEDEV1_DATA/.qpkg/container-station/bin/docker ps -a --format '{{.Names}} | {{.Status}}'
```

> 注：BusyBox 的 `ps` 不支持 `-eLf`，`-L` 会直接报 invalid option；Linux 侧统计线程用 `ps -T` 或数 `/proc/*/task`。

---

## 9. 修复记录（2026-11-20）

- `server/Dockerfile`：运行时镜像安装 tini，入口改为 `ENTRYPOINT ["/sbin/tini", "--", "/app/apiman"]`。
- `server/docker-compose.yml`：增加 `pids_limit: 512`。
- 采用**镜像内 tini 单层 init**：
  - 同时启用 compose 的 `init: true` 与镜像 tini 时，docker-init 会成为 PID 1，内层 tini 打印 “not PID 1 / won't reap” 告警；因此移除 `init: true`，让镜像 tini 直接作为 PID 1。
  - 这样即使通过 Container Station 或 `docker run` 启动（事故容器就是非 compose 语义），也仍然有 init 回收孤儿进程。
- 线上验证（NAS `192.168.50.68`）：
  - `docker exec apiman ps -o pid,ppid,stat,comm`：`1 tini`、`7 apiman`
  - `HostConfig.PidsLimit = 512`
  - 容器内连续触发 100 次 healthcheck：僵尸 `0 -> 0`
  - 宿主僵尸数：`5 -> 5`（未增长）
  - HTTP / HTTPS 健康检查均为 200，容器状态 `healthy`
- 可选告警：`server/scripts/check-zombies.sh`；建议 cron 每 5 分钟执行，僵尸 > 200 或占比 > 20% 时返回非 0。
