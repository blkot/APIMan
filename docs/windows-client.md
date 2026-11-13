# APIMan Windows 客户端开发指南

本文档面向 Windows 客户端开发者，说明如何与 APIMan 服务端通信，以及如何实现**与 macOS 客户端二进制兼容**的端到端加密。目标是：同一个后端、同一套密文，macOS 与 Windows 客户端可以互相读写、互相恢复备份。

> 阅读顺序建议：先看[兼容性总览](#兼容性总览)，再看[连接 API](#1-连接-api)，最后是[端到端加密](#2-端到端加密)。所有加解密细节必须以现有 macOS 实现为准，不能"重新设计"。

---

## 兼容性总览

| 项目 | 必须保持一致 |
|---|---|
| 传输 | HTTP/HTTPS + `Authorization: Bearer <token>` |
| JSON 字段名 | camelCase，见[数据模型](#13-数据模型) |
| 主密钥派生 | PBKDF2-HMAC-SHA256，210,000 次，32 字节输出 |
| 条目加密 | AES-256-GCM，12 字节随机 nonce，16 字节 tag |
| 密文格式 | `base64(nonce ‖ ciphertext ‖ tag)`（CryptoKit `combined` 布局） |
| 备份文件 | v1 JSON 格式，见[备份格式](#25-备份文件格式与-macos-互通) |
| 跨平台密钥同步 | `GET/PUT /api/vault`，服务端只存被主密码包裹的 vault key |
| 服务端角色 | 只存密文，不解密；明文与主密码永不离开客户端 |

技术栈可自由选择（WinUI 3 / WPF / Avalonia / .NET 8）。示例代码使用 **C# + .NET 8**，因为 `Rfc2898DeriveBytes.Pbkdf2` 和 `AesGcm` 是内置的，无第三方加密依赖。

---

## 1. 连接 API

### 1.1 配置项

客户端只需两项用户配置：

| 配置 | 示例 | 说明 |
|---|---|---|
| `baseURL` | `http://192.168.1.10:8080` | 服务端地址，需校验 scheme 为 `http`/`https`，去掉尾部 `/` |
| `token` | 64 位 hex 字符串 | 与服务端 `API_TOKEN` 环境变量一致 |

Token 是**唯一**的鉴权凭据，务必按机密保存（Windows 上建议用 DPAPI，见 [2.4](#24-vault-key-在-windows-上的存储)），不要写进明文配置文件或日志。

### 1.2 端点

基址：`{baseURL}/api`。请求头：`Authorization: Bearer <token>`（`/api/health` 除外）。

| 方法 | 路径 | 鉴权 | 说明 |
|---|---|---|---|
| GET | `/api/health` | 否 | 返回 `{"status":"ok"}`，可用于"测试连接" |
| GET | `/api/keys` | 是 | 返回全部条目，**包含密文** |
| POST | `/api/keys` | 是 | 新建，返回 201 + 完整条目 |
| GET | `/api/keys/{id}` | 是 | 取单条 |
| PUT | `/api/keys/{id}` | 是 | **整体替换**（不是 PATCH），返回 200 + 完整条目 |
| DELETE | `/api/keys/{id}` | 是 | 成功返回 204（无 body），不存在返回 404 |
| GET | `/api/vault` | 是 | 取跨平台同步信封；未启用返回 404 |
| PUT | `/api/vault` | 是 | 保存/更新 `{kdf:{algo,iterations,salt}, wrappedKey}` |

服务端关键行为（实现时不要假设成别的语义）：

- `GET /api/keys` 按 `platform, created_at` 排序返回数组；列表**直接带 `cipher`**，打开列表只需一次请求。
- `POST` 的 `id` 可选。普通新建不要传，由服务端生成 32 位 hex；**只有从备份导入**时才传原 `id`。
- `POST` 传入已存在的 `id` 会因主键冲突返回 **500**（不是 409）。
- `PUT` 是整条替换：`platform`、`label`、`note`、`cipher` 都会覆盖，未传字段按空字符串处理。
- 请求体使用 `json.Decoder.DisallowUnknownFields()`：**不要发送模型里没有的字段**（例如把 `createdAt`/`updatedAt` 一起 POST 回去会 400）。
- 所有错误响应为 `{"error":"..."}`，客户端应展示可读信息；401 表示 token 错误。

### 1.3 数据模型

服务端条目（读）：

```json
{
  "id": "9f2c1e0d4b8a4f6c9d3e2b1a0c5f7e8d",
  "platform": "OpenAI",
  "label": "prod",
  "note": "main key",
  "cipher": "base64(nonce||ciphertext||tag)",
  "createdAt": "2026-08-18T18:55:45.531946Z",
  "updatedAt": "2026-08-18T18:55:45.531946Z"
}
```

写入请求（`POST` / `PUT`）：

```json
{
  "id": "仅备份导入时可选",
  "platform": "OpenAI",
  "label": "prod",
  "note": "main key",
  "cipher": "base64(...)"
}
```

C# 模型：

```csharp
using System.Text.Json.Serialization;

public sealed class KeyEntry
{
    [JsonPropertyName("id")] public string Id { get; init; } = "";
    [JsonPropertyName("platform")] public string Platform { get; init; } = "";
    [JsonPropertyName("label")] public string Label { get; init; } = "";
    [JsonPropertyName("note")] public string Note { get; init; } = "";
    [JsonPropertyName("cipher")] public string Cipher { get; init; } = "";
    [JsonPropertyName("createdAt")] public DateTimeOffset CreatedAt { get; init; }
    [JsonPropertyName("updatedAt")] public DateTimeOffset UpdatedAt { get; init; }
}

public sealed class SaveKeyRequest
{
    // 普通新建不要赋值；仅备份导入时设置为原 id。
    [JsonPropertyName("id")]
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? Id { get; init; }

    [JsonPropertyName("platform")] public string Platform { get; init; } = "";
    [JsonPropertyName("label")] public string Label { get; init; } = "";
    [JsonPropertyName("note")] public string Note { get; init; } = "";
    [JsonPropertyName("cipher")] public string Cipher { get; init; } = "";
}
```

public sealed class VaultKDF
{
    [JsonPropertyName("algo")] public string Algo { get; init; } = "";
    [JsonPropertyName("iterations")] public int Iterations { get; init; }
    [JsonPropertyName("salt")] public string Salt { get; init; } = "";
}

public sealed class VaultMeta
{
    [JsonPropertyName("kdf")] public VaultKDF Kdf { get; init; } = new();
    [JsonPropertyName("wrappedKey")] public string WrappedKey { get; init; } = "";
    [JsonPropertyName("updatedAt")] public DateTimeOffset UpdatedAt { get; init; }
}

public sealed class PutVaultMetaRequest
{
    [JsonPropertyName("kdf")] public VaultKDF Kdf { get; init; } = new();
    [JsonPropertyName("wrappedKey")] public string WrappedKey { get; init; } = "";
}
```

> 时间字段是 Go 的 `time.Time`，格式为 RFC3339（可能带小数秒，例如 `2026-08-18T18:55:45.531946Z`）。`DateTimeOffset` + `System.Text.Json` 默认即可解析。若自己解析，需同时接受带/不带小数秒两种形式。
>
> 但**写备份文件时不能带小数秒**：macOS 导入备份使用 `JSONDecoder` 的 `.iso8601` 策略，只接受 `yyyy-MM-ddTHH:mm:ssZ` / `...+08:00` 这类无小数秒格式（带小数秒会解析失败）。详见 [2.5](#25-备份文件格式与-macos-互通)。

### 1.4 客户端示例（HttpClient）

```csharp
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text.Json;

public sealed class ApiClient
{
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);

    private readonly HttpClient _http;

    public ApiClient(string baseUrl, string token)
    {
        var root = new Uri(baseUrl.TrimEnd('/') + "/", UriKind.Absolute);
        _http = new HttpClient { BaseAddress = root, Timeout = TimeSpan.FromSeconds(15) };
        _http.DefaultRequestHeaders.Authorization =
            new AuthenticationHeaderValue("Bearer", token);
    }

    public async Task<bool> HealthAsync(CancellationToken ct = default)
    {
        using var resp = await _http.GetAsync("api/health", ct);
        return resp.IsSuccessStatusCode;
    }

    public async Task<List<KeyEntry>> ListAsync(CancellationToken ct = default)
        => await _http.GetFromJsonAsync<List<KeyEntry>>("api/keys", Json, ct) ?? new();

    public async Task<KeyEntry> CreateAsync(SaveKeyRequest body, CancellationToken ct = default)
    {
        using var resp = await _http.PostAsJsonAsync("api/keys", body, Json, ct);
        await EnsureOk(resp, ct);
        return (await resp.Content.ReadFromJsonAsync<KeyEntry>(Json, ct))!;
    }

    public async Task<KeyEntry> UpdateAsync(string id, SaveKeyRequest body, CancellationToken ct = default)
    {
        using var resp = await _http.PutAsJsonAsync($"api/keys/{id}", body, Json, ct);
        await EnsureOk(resp, ct);
        return (await resp.Content.ReadFromJsonAsync<KeyEntry>(Json, ct))!;
    }

    public async Task DeleteAsync(string id, CancellationToken ct = default)
    {
        using var resp = await _http.DeleteAsync($"api/keys/{id}", ct);
        await EnsureOk(resp, ct); // 204 视为成功
    }

    public async Task<VaultMeta?> GetVaultMetaAsync(CancellationToken ct = default)
    {
        using var resp = await _http.GetAsync("api/vault", ct);
        if (resp.StatusCode == System.Net.HttpStatusCode.NotFound) return null;
        await EnsureOk(resp, ct);
        return await resp.Content.ReadFromJsonAsync<VaultMeta>(Json, ct);
    }

    public async Task<VaultMeta> PutVaultMetaAsync(PutVaultMetaRequest body, CancellationToken ct = default)
    {
        using var resp = await _http.PutAsJsonAsync("api/vault", body, Json, ct);
        await EnsureOk(resp, ct);
        return (await resp.Content.ReadFromJsonAsync<VaultMeta>(Json, ct))!;
    }

    private static async Task EnsureOk(HttpResponseMessage resp, CancellationToken ct)
    {
        if (resp.IsSuccessStatusCode) return;

        var body = await resp.Content.ReadAsStringAsync(ct);
        var message = resp.StatusCode == System.Net.HttpStatusCode.Unauthorized
            ? "鉴权失败，请检查 API Token"
            : $"服务器返回错误（HTTP {(int)resp.StatusCode}）：{body}";
        throw new HttpRequestException(message, null, resp.StatusCode);
    }
}
```

连接错误处理建议：

- `HttpRequestException` / `SocketException` → "无法连接，请确认服务已启动、地址和端口正确、防火墙放行"。
- `TaskCanceledException`（非用户取消）→ "连接超时"。
- 401 → 单独提示 token 错误，不要自动重试。
- `GET` 可安全重试；`POST` 失败后盲目重试可能产生重复条目（服务端不按内容去重）。如需幂等，可在新建时自己生成 32 位 hex `id` 并传入，重试时命中 500 再 `GET` 核对。

### 1.5 网络安全提醒

当前 `docker-compose.yml` 直接把 `8080` 以 **HTTP** 暴露在局域网：

- 密文和 token 都会明文过网。密文本就设计为可公开，但 **Bearer token 泄露即可读写整个保险箱**。
- 生产/远程使用务必在服务端前加 TLS 反向代理（Caddy / nginx / Traefik），或把服务放进 WireGuard / Tailscale 等加密网络。
- 客户端应校验 TLS 证书，**不要**提供"忽略证书错误"开关作为默认行为。
- 校验 `baseURL`，只允许 `http`/`https`，防止把 token 发给异常 scheme。

---

## 2. 端到端加密

### 2.1 密钥层级

```
混淆层：主密码 --PBKDF2-HMAC-SHA256(210k, 随机盐)--> 256-bit vault key（只存本机）
存储层：每条明文 --AES-256-GCM(vault key, 随机 nonce)--> cipher（上传服务端）
迁移层：vault key --PBKDF2(导出密码, 备份盐) + AES-GCM--> wrappedVaultKey（写入备份文件）
```

- **vault key** 是唯一真正需要保护的对称密钥；服务端永远拿不到它。
- **主密码**只用于首次派生 vault key，之后由系统安全存储（macOS Keychain / Windows DPAPI）托管 vault key。
- 每台设备通过备份文件共享同一个 vault key，因此能解密同一批服务端条目。

### 2.2 密钥派生（PBKDF2）

参数必须与 macOS 完全一致：

| 参数 | 值 |
|---|---|
| KDF | PBKDF2-HMAC-SHA256 |
| 迭代次数 | `210000` |
| 盐 | 首次建库时随机 16 字节 |
| 输出长度 | 32 字节（AES-256） |
| 密码编码 | UTF-8 原始字节 |

**兼容性测试向量**（来自 `macos/Tests/APIManTests/CryptoStoreTests.swift`）：

```
password = "password", salt = "salt", iterations = 1,   len = 32
  期望(hex) = 120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b

password = "password", salt = "salt", iterations = 210000, len = 32
  期望(hex) = 9d5f68774306eaee6c79c5b4d3a263907f81c55d4daa1c50585e1e849065e090

password = "passwd",   salt = "salt", iterations = 2,   len = 42
  期望(hex) = 2d412f896e76685e30df569f0a740634e31f031f749d607d9e44210bffb91a6ab670f500c78862001959
```

C#：

```csharp
using System.Security.Cryptography;
using System.Text;

public static byte[] DeriveKey(string password, byte[] salt, int iterations = 210_000)
    => Rfc2898DeriveBytes.Pbkdf2(
        Encoding.UTF8.GetBytes(password),
        salt,
        iterations,
        HashAlgorithmName.SHA256,
        outputLength: 32);
```

> 盐只用于派生。macOS 会把盐存进 `UserDefaults`，但之后解锁直接读 Keychain 里的 vault key，不再重新派生。因此 Windows 端**只要拿到 vault key 即可工作**；如果你希望"每次启动重新输入主密码派生"，必须自己保存原始盐，且注意从备份恢复的设备没有这个盐（备份里的是另一个导出盐）。最稳妥的做法与 macOS 对齐：系统安全存储 vault key。

### 2.3 条目加密（AES-256-GCM）

CryptoKit 的 `AES.GCM.SealedBox.combined` 布局是：

```
combined = nonce(12 bytes) ‖ ciphertext(N bytes) ‖ tag(16 bytes)
cipher   = base64(combined)
```

Windows 的 `AesGcm` 把 nonce、ciphertext、tag 分开传，所以必须手动拼接/拆分。**这是跨平台互通最容易出错的地方。**

**兼容性测试向量**（用 CryptoKit 固定 nonce 生成，可直接作为单元测试）：

```
key        = 000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f
nonce      = 000102030405060708090a0b
plaintext  = "sk-test-apiman-windows-0123456789"
combined(hex) =
  000102030405060708090a0b3469fb6fa096b636ec31fee6d087551aeab8e35b8708724c0955d6b1285f378a380ba7a029de143788f729250145181b23
combined(b64) =
  AAECAwQFBgcICQoLNGn7b6CWtjbsMf7m0IdVGuq441uHCHJMCVXWsShfN4o4C6egKd4UN4j3KSUBRRgbIw==
```

实现：

```csharp
using System.Security.Cryptography;
using System.Text;

public static class VaultCrypto
{
    public const int KeySize = 32;
    public const int SaltSize = 16;
    public const int NonceSize = 12;
    public const int TagSize = 16;
    public const int DefaultIterations = 210_000;

    public static string Encrypt(string plaintext, byte[] key)
        => Convert.ToBase64String(EncryptBytes(Encoding.UTF8.GetBytes(plaintext), key));

    /// 返回 null 表示密文损坏或用错了 key（不要抛异常给 UI）。
    public static string? Decrypt(string cipherBase64, byte[] key)
    {
        try
        {
            var plain = DecryptBytes(Convert.FromBase64String(cipherBase64), key);
            return plain is null ? null : Encoding.UTF8.GetString(plain);
        }
        catch (FormatException)
        {
            return null;
        }
    }

    public static byte[] EncryptBytes(byte[] plaintext, byte[] key)
    {
        var nonce = RandomNumberGenerator.GetBytes(NonceSize);
        var ciphertext = new byte[plaintext.Length];
        var tag = new byte[TagSize];

        using var aes = new AesGcm(key, TagSize); // .NET 8+：显式 tag 长度
        aes.Encrypt(nonce, plaintext, ciphertext, tag);

        var combined = new byte[NonceSize + ciphertext.Length + TagSize];
        nonce.CopyTo(combined, 0);
        ciphertext.CopyTo(combined, NonceSize);
        tag.CopyTo(combined, NonceSize + ciphertext.Length);
        return combined;
    }

    public static byte[]? DecryptBytes(byte[] combined, byte[] key)
    {
        if (combined.Length < NonceSize + TagSize) return null;
        try
        {
            var nonce = combined.AsSpan(0, NonceSize);
            var tag = combined.AsSpan(combined.Length - TagSize, TagSize);
            var ciphertext = combined.AsSpan(NonceSize, combined.Length - NonceSize - TagSize);
            var plaintext = new byte[ciphertext.Length];

            using var aes = new AesGcm(key, TagSize);
            aes.Decrypt(nonce, ciphertext, tag, plaintext);
            return plaintext;
        }
        catch (CryptographicException)
        {
            return null; // 认证失败：错误 key / 被篡改 / 格式不符
        }
    }
}
```

要点：

- **每次加密都必须生成新的随机 nonce**（12 字节）。绝不能复用，绝不能把 nonce 固定在代码里。
- GCM 解密失败（`CryptographicException`）要转换成"无法解密"状态，而不是崩溃；列表中应统计并提示这类条目。
- 明文按 UTF-8 编解码；API key 均为 ASCII 时也不要做其他编码假设。
- 密文是 base64 文本，服务端只当字符串存取，不做任何处理。

### 2.4 vault key 在 Windows 上的存储

macOS 用 Keychain（`AfterFirstUnlock`）。Windows 的等价物是 **DPAPI（`DataProtectionScope.CurrentUser`）**，可选叠加 Windows Hello 做用户在场校验。

推荐布局：

```
%LOCALAPPDATA%\APIMan\
  vault.key     DPAPI 保护后的 32 字节 vault key
  server.token  DPAPI 保护后的 API token
  config.json   baseURL 等非机密配置（明文即可）
```

```csharp
// dotnet add package System.Security.Cryptography.ProtectedData
using System.Security.Cryptography;

public static class SecretStore
{
    // 附加熵不是秘密，只用于把密文绑定到本应用，避免同用户下其他程序直接 Unprotect。
    private static readonly byte[] Entropy = "APIMan/vault/v1"u8.ToArray();

    public static void Save(string path, byte[] secret)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var protectedBytes = ProtectedData.Protect(secret, Entropy, DataProtectionScope.CurrentUser);
        File.WriteAllBytes(path, protectedBytes);
    }

    public static byte[]? Load(string path)
    {
        if (!File.Exists(path)) return null;
        try
        {
            return ProtectedData.Unprotect(
                File.ReadAllBytes(path), Entropy, DataProtectionScope.CurrentUser);
        }
        catch (CryptographicException)
        {
            return null;
        }
    }
}
```

首次运行流程：

1. 让用户设置主密码（建议 ≥ 8 位，与 macOS 一致）。
2. 生成 16 字节随机盐，`DeriveKey(password, salt)` 得到 32 字节 vault key。
3. 用 `SecretStore.Save` 保存 vault key；盐可一并保存（便于将来"改主密码"重新派生），但**不是解密的必需品**。
4. 进入已解锁状态，拉取并解密列表。

后续启动：直接从 DPAPI 读出 vault key，无需再次输入主密码（与 macOS 行为一致）。

可选增强（不影响兼容性）：

- 用 `Windows.Security.Credentials.UI.UserConsentVerifier.RequestVerificationAsync`（Windows Hello）在读取 vault key 前要求指纹/PIN。
- 用 Windows 凭据管理器（`PasswordVault`）托管 token，替代自管文件。
- 进程退出、系统锁定（`SystemEvents.SessionSwitch`）、休眠时清空内存中的 key 并隐藏列表；重新解锁时再从 DPAPI 读取。

> 注意：`SecureString` 在 .NET 中已不推荐且并不能可靠防止内存抓取。更实际的做法是缩短明文/密钥生命周期、避免字符串拼接、用 `CryptographicOperations.ZeroMemory` 清零 `byte[]`，并禁止把敏感值写入日志/崩溃转储/遥测。

### 2.5 备份文件格式（与 macOS 互通）

导出（`VaultModel.buildExport`）生成如下 JSON：

```json
{
  "app": "APIMan",
  "version": 1,
  "exportedAt": "2026-08-18T18:55:45Z",
  "kdf": {
    "algo": "PBKDF2-HMAC-SHA256",
    "iterations": 210000,
    "salt": "<base64, 16 bytes, 随机>"
  },
  "wrappedVaultKey": "<base64(nonce||ciphertext||tag)>",
  "entries": [
    {
      "id": "…",
      "platform": "OpenAI",
      "label": "prod",
      "note": "",
      "cipher": "<base64(nonce||ciphertext||tag)>",
      "createdAt": "2026-08-18T18:55:45Z",
      "updatedAt": "2026-08-18T18:55:45Z"
    }
  ]
}
```

- `wrappedVaultKey` = 用 `DeriveKey(导出密码, kdf.salt, kdf.iterations)` 得到的 32 字节导出密钥，对 32 字节 vault key 做 AES-GCM 加密后的 `combined` 再 base64。
- `entries[].cipher` 是用 vault key 加密的条目密文，**原样携带**，不需要重新加密。
- `kdf.algo` 必须精确等于 `PBKDF2-HMAC-SHA256`；`iterations` 必须读取文件里的值，不要硬编码。
- `version` 目前是 `1`；未知版本应拒绝并给出明确提示。

> **关键兼容点**：macOS 导出时所有日期都以"秒级精度、无小数秒"的 ISO 8601 写入；导入时用 `.iso8601` 解析，**不接受小数秒**。因此 Windows 导出的备份必须使用下面的 `Iso8601NoFractionConverter`，否则 macOS 无法导入。读取时仍要兼容带小数秒的输入。

C# 模型与实现：

```csharp
using System.Globalization;
using System.Text.Json;
using System.Text.Json.Serialization;

/// 写：UTC 秒级 `yyyy-MM-ddTHH:mm:ssZ`；读：兼容小数秒与任意偏移。
public sealed class Iso8601NoFractionConverter : JsonConverter<DateTimeOffset>
{
    public override DateTimeOffset Read(
        ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
        => DateTimeOffset.Parse(
            reader.GetString()!, CultureInfo.InvariantCulture, DateTimeStyles.None);

    public override void Write(
        Utf8JsonWriter writer, DateTimeOffset value, JsonSerializerOptions options)
        => writer.WriteStringValue(
            value.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture));
}

public static class BackupJson
{
    public static readonly JsonSerializerOptions Options = Create();

    private static JsonSerializerOptions Create()
    {
        var options = new JsonSerializerOptions { WriteIndented = true };
        options.Converters.Add(new Iso8601NoFractionConverter());
        return options;
    }
}

public sealed class BackupDocument
{
    [JsonPropertyName("app")] public string App { get; init; } = "";
    [JsonPropertyName("version")] public int Version { get; init; }
    [JsonPropertyName("exportedAt")] public DateTimeOffset ExportedAt { get; init; }
    [JsonPropertyName("kdf")] public BackupKdf Kdf { get; init; } = new();
    [JsonPropertyName("wrappedVaultKey")] public string WrappedVaultKey { get; init; } = "";
    [JsonPropertyName("entries")] public List<KeyEntry> Entries { get; init; } = new();
}

public sealed class BackupKdf
{
    [JsonPropertyName("algo")] public string Algo { get; init; } = "";
    [JsonPropertyName("iterations")] public int Iterations { get; init; }
    [JsonPropertyName("salt")] public string Salt { get; init; } = "";
}
```

导出：

```csharp
public static string BuildBackup(byte[] vaultKey, IReadOnlyList<KeyEntry> entries, string exportPassword)
{
    var salt = RandomNumberGenerator.GetBytes(VaultCrypto.SaltSize);
    var exportKey = VaultCrypto.DeriveKey(exportPassword, salt, VaultCrypto.DefaultIterations);
    var wrapped = VaultCrypto.EncryptBytes(vaultKey, exportKey);
    CryptographicOperations.ZeroMemory(exportKey);

    var doc = new BackupDocument
    {
        App = "APIMan",
        Version = 1,
        ExportedAt = DateTimeOffset.UtcNow,
        Kdf = new BackupKdf
        {
            Algo = "PBKDF2-HMAC-SHA256",
            Iterations = VaultCrypto.DefaultIterations,
            Salt = Convert.ToBase64String(salt),
        },
        WrappedVaultKey = Convert.ToBase64String(wrapped),
        Entries = entries.ToList(),
    };

    return JsonSerializer.Serialize(doc, BackupJson.Options);
}
```

导入：

```csharp
public static byte[] UnwrapVaultKey(BackupDocument doc, string exportPassword)
{
    if (doc.Version != 1) throw new InvalidDataException("不支持的备份版本");
    if (doc.Kdf.Algo != "PBKDF2-HMAC-SHA256")
        throw new InvalidDataException("不支持的 KDF 算法");

    var salt = Convert.FromBase64String(doc.Kdf.Salt);
    var wrapped = Convert.FromBase64String(doc.WrappedVaultKey);
    var exportKey = VaultCrypto.DeriveKey(exportPassword, salt, doc.Kdf.Iterations);

    var vaultKey = VaultCrypto.DecryptBytes(wrapped, exportKey);
    CryptographicOperations.ZeroMemory(exportKey);

    if (vaultKey is null || vaultKey.Length != VaultCrypto.KeySize)
        throw new InvalidDataException("备份文件损坏，或密码不正确");
    return vaultKey;
}
```

导入后的同步：调 `GET /api/keys` 拿现有 id 集合，对备份中缺失的条目调 `POST /api/keys`，请求里带上原 `id`。已存在的条目跳过（不要覆盖，避免用旧备份回滚线上数据）。

### 2.6 与 macOS 共存 / 迁移路径

服务端条目的可读性完全取决于客户端是否持有**同一个 vault key**。因此：

1. **已有 macOS 数据、想加 Windows 端（推荐）**：先在 macOS「备份」页启用/更新「跨平台同步」→ Windows 输入 Token + 同一主密码，`GET /api/vault` 解出 vault key 并保存到 DPAPI → 拉取服务端条目即可全部解密（详见 2.7）。
2. **后备方式**：如果服务器未启用同步，仍然可以在 macOS 导出加密备份 → Windows「从备份恢复」，用导出密码解出 vault key。
3. **Windows 新建的 key**：用同一个 vault key 加密，macOS 直接可读，无需任何转换；创建后应 `PUT /api/vault` 让其他平台也能用主密码解锁。
4. **不要**在 Windows 上"重新初始化"一个全新的 vault key 去连接同一台服务器：旧条目会全部变成"无法解密"。如果发生，UI 应展示数量，并提供"从服务器同步"、"从备份恢复"或"删除无法解密条目"（与 macOS 一致）。
5. 备份文件是灾难恢复的后备通道；日常跨设备同步优先用 `/api/vault`。请引导用户妥善保管主密码/同步密码与导出密码。

---

### 2.7 服务器同步 vault key（推荐）

如果用户已经在 macOS 或其他设备上创建了保险箱，Windows 客户端不需要先让用户导出备份文件。客户端可以把 vault key 用主密码包裹后存到服务端：

- `GET /api/vault` 返回 `{kdf:{algo,iterations,salt}, wrappedKey, updatedAt}`；未启用时返回 404。
- `wrappedKey` = `AES-GCM(KEK, vaultKey)` 的 combined base64，布局同样为 `nonce(12) || ciphertext || tag(16)`。
- 新客户端解锁流程：
  1. 用户输入 Token + 主密码。
  2. `GET /api/vault`。
  3. `KEK = PBKDF2-HMAC-SHA256(主密码, kdf.salt, kdf.iterations)`，**读取服务端的 iterations，不要假设 210k**。
  4. base64 解码 `wrappedKey`，按 2.3 的布局拆出 nonce/ciphertext/tag，AES-GCM 解出 32 字节 vault key。
  5. 用 DPAPI 保存 vault key，之后直接解锁。
- 创建新保险箱或修改同步密码时：
  1. 随机 16 字节 salt。
  2. `KEK = PBKDF2(主密码, salt, 210000)`。
  3. `wrappedKey = base64(AES-GCM(KEK, vaultKey))`。
  4. `PUT /api/vault`。
- 服务端不理解也不解密这些数据，只做存储。
- 已有 macOS 数据：在 macOS「备份」页启用/更新同步密码，之后 Windows 输入同一密码即可解锁；备份文件仍是灾难恢复的后备通道。
- 忘记原主密码：macOS 端持有 vault key，可以设置一个新的同步密码重新包裹并上传，不需要重新加密条目。
- 建议：解锁成功后仍把 vault key 存进 DPAPI；不要把主密码或 KEK 写入磁盘/日志。

## 3. 安全最佳实践清单

必须做到：

- [ ] 明文 key、主密码、导出密码、vault key、API token **绝不**写入日志、崩溃报告、遥测或明文配置文件。
- [ ] 服务端通信优先 HTTPS；明文 HTTP 仅限受信局域网，并在 UI 中提示风险。
- [ ] API token 与 vault key 使用 DPAPI（`CurrentUser`）保存；不要依赖文件权限作为唯一保护。
- [ ] 启用服务器同步时只上传被主密码包裹后的 vault key；主密码、KEK、明文 key 绝不离开客户端。
- [ ] 同步解锁时读取服务端返回的 `kdf.iterations`；wrapped key 可被离线暴力尝试，要求用户使用强主密码。
- [ ] 校验 `baseURL` scheme；禁止默认忽略证书错误。
- [ ] AES-GCM 每次加密使用新的 12 字节随机 nonce；解密失败按"无法解密"处理。
- [ ] 备份密码与主密码都要求最小长度（≥ 8），二次确认。
- [ ] 列表默认掩码显示（如 `sk-p…abcd`），仅在用户点击时短暂显示明文。
- [ ] 复制后可选 N 秒还原剪贴板，且仅当剪贴板内容仍是刚复制的值时才还原（避免覆盖用户新内容）。
- [ ] 尽量阻止复制的 key 进入剪贴板历史/云同步：WinUI 3 用 `ClipboardContentOptions { IsAllowedInHistory = false, IsRoamable = false }`；WPF/WinForms 可设置自定义格式 `ExcludeClipboardContentFromMonitorProcessing`。
- [ ] 系统锁定/休眠/空闲超时后隐藏列表并清零内存中的密钥材料。
- [ ] 删除、批量清理等破坏性操作二次确认。
- [ ] 所有网络错误给出可操作的提示（连接失败 / 超时 / 401 / 5xx）。

建议做到：

- [ ] Windows Hello 用户在场校验后再读取 vault key。
- [ ] 使用 `CryptographicOperations.ZeroMemory` 清理临时明文缓冲；避免长生命周期字符串。
- [ ] 限制日志文件 ACL 为当前用户；日志只记录元数据（请求方法/路径/状态码/耗时）。
- [ ] 对 `POST` 使用客户端生成的 id 实现幂等重试，减少网络抖动导致的重复条目。
- [ ] 禁用或提示关闭会缓存窗口内容的第三方录屏/截图工具不在本项目控制范围内，但可对明文显示加超时自动隐藏。

---

## 4. 验收 / 互操作测试

实现完成后，至少通过以下测试：

**离线加密测试**

1. PBKDF2 三组测试向量全部匹配。
2. 用 2.3 的固定 nonce 向量解密，得到 `sk-test-apiman-windows-0123456789`；用相同 key + 相同 nonce 调用 `AesGcm` 加密，输出应与给定 `combined` 逐字节一致（AES-GCM 在 key/nonce 固定时是确定性的）。
3. 同一明文连续加密两次，得到不同密文（随机 nonce）。
4. 错误 key / 篡改一个字节 / 非 base64 输入 → 解密返回 `null`，不抛异常。
5. 导出备份再用错误密码导入 → 明确报"密码不正确或文件损坏"。

**跨平台互操作（强烈建议在 CI 或手工验收中执行）**

6. Windows 新建 key → macOS 客户端能看到并复制出正确明文。
7. macOS 新建 key → Windows 客户端能正确解密。
8. macOS 导出备份 → Windows 导入 → 能解密服务器上全部旧条目。
9. Windows 导出备份 → macOS 导入 → 同上。
10. 用错误 vault key 连接 → 列表显示"无法解密"数量，不崩溃、不误删。

**跨平台同步测试**

19. Windows 创建保险箱后 `PUT /api/vault` 成功；macOS/Web 输入同一主密码能解出同一个 vault key。
20. macOS/Web 已启用同步时，Windows 用 `GET /api/vault` + 主密码解锁，能解密服务器上全部条目。
21. 错误主密码解锁 → 明确报错，不写入 Keychain/DPAPI，不崩溃。
22. 服务器未启用同步（404）→ 提示改用「从备份恢复」，不要把本地密钥覆盖成随机新密钥。
23. 更新同步密码后，旧密码失败、新密码成功；已存条目密文不变。

**API 测试**

11. 无 token / 错 token → 401，并显示鉴权错误。
12. 空 `platform` 或空 `cipher` → 400。
13. 请求体多带 `createdAt` → 400（验证没有发送多余字段）。
14. `PUT` 后 `label`/`note`/`cipher` 全部被替换，`createdAt` 不变。
15. `DELETE` 后再 `GET` → 404。

**安全测试**

16. 全量日志中搜索明文 key、主密码、导出密码、token、vault key：应全部无命中。
17. 设备重启后仍可解锁（DPAPI 持久化生效），注销其他 Windows 用户无法读取。
18. 复制后剪贴板按配置自动还原；剪贴板历史中不应出现该 key。

---

## 5. 推荐的 Windows 工程结构

```
APIMan.Windows/
  APIMan.Windows.csproj          net8.0-windows, WinUI 3 或 WPF
  App.xaml / App.xaml.cs         托盘常驻（无主窗口也可），全局异常处理
  Models/
    KeyEntry.cs
    SaveKeyRequest.cs
    BackupDocument.cs
  Services/
    ApiClient.cs                 第 1 节
    VaultCrypto.cs               第 2.2–2.3 节
    SecretStore.cs               DPAPI（第 2.4 节）
    BackupService.cs             第 2.5 节
    VaultService.cs              解锁状态、列表、增删改、复制
    AppLog.cs                    仅元数据，写入 %LOCALAPPDATA%\APIMan\logs
  Views/
    TrayMenu.xaml                搜索 + 分组列表 + 掩码 + 复制
    MainWindow.xaml              密钥 / 连接 / 备份三个 Tab（对齐 macOS）
    AddKeyDialog.xaml
    EditKeyDialog.xaml
    ExportDialog.xaml / ImportDialog.xaml
  Tests/
    CryptoCompatibilityTests.cs  第 4 节向量
    ApiIntegrationTests.cs       可选：docker compose 起本地服务端
```

技术上需要注意：

- 托盘常驻应用建议使用 WinUI 3 + Windows App SDK，或用 WPF（更成熟、依赖更少）。
- `Package.appxmanifest` 不是必须；非打包（unpackaged）应用也能用 DPAPI。
- 自动更新可用 MSIX 或自建更新器；与 macOS 的 Sparkle 无互通要求。
- 中文字体/文案与 macOS 保持一致，便于用户迁移。

---

## 6. 已知限制（请勿在客户端"修复"成不兼容行为）

- 服务端没有速率限制、账户锁定、审计日志；不要依赖它做安全边界。
- 服务端没有并发版本控制：两个客户端同时 `PUT` 同一 id 会后者覆盖前者。
- 无法在服务端检索明文；搜索只能由客户端解密后在本地进行。
- 主密码不可"找回"；唯一恢复途径是备份文件 + 导出密码。
- 服务端默认部署是 HTTP，TLS 需自行在反向代理层解决。
- 删除不可恢复（服务端不做软删除/回收站）。

---

## 参考

- 服务端 API：`server/internal/api/api.go`、`server/internal/store/store.go`
- macOS 加密实现：`macos/Sources/APIMan/CryptoStore.swift`
- 备份与同步逻辑：`macos/Sources/APIMan/VaultModel.swift`
- 加密测试向量：`macos/Tests/APIManTests/CryptoStoreTests.swift`
- 端到端联调脚本：`macos/Scripts/e2e.swift`
- 部署与排障：仓库根目录 `README.md`
