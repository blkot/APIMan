# Security Policy

## Supported Versions

安全修复优先覆盖最新 release tag。

| Version | Supported |
|---|---|
| 1.2.x | Yes |
| < 1.2 | Best effort |

## Reporting a Vulnerability

请使用 GitHub 仓库的 **Security → Report a vulnerability**（Private Vulnerability Reporting）提交安全问题。

不要在公开 Issue、PR、截图或日志中放入：

- API Key、API Token、管理 Key
- 主密码、vault key、备份密码
- 浏览器 Cookie、Authorization Header
- 完整加密/解密响应
- 可登录第三方 Console 的 Session 数据

报告中可以提供：

- 受影响版本 / commit
- 复现步骤
- 脱敏日志
- 影响范围
- 建议修复方向（如有）

## Security Boundaries

APIMan 保证服务端只保存密文和元数据，但不能防御：

- 已控制当前 macOS 用户会话的攻击者；
- root / 调试器 / 进程注入；
- 第三方应用获得明文后的主动泄漏；
- 已被注入子进程且 Provider 未撤销的 Key；
- ad-hoc 签名 fallback 下缺失的 Keychain ACL 第二层保护。

更多威胁模型见
[third-party-key-access-research.md](docs/third-party-key-access-research.md)。
