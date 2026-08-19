# 平台图标目录（Icons）

把平台 logo 放在**这个目录**里，命名规则见下，然后重新打包（`./Scripts/make-app.sh`），图标会自动出现在菜单栏和主窗口的列表/分组标题中。

## 文件要求

- 格式：**PNG**，正方形，建议 64×64 或 128×128（界面里实际渲染 14–18pt）
- 透明背景优先；没有图标文件时应用自动显示「品牌色圆形字母头像」兜底
- 文件名 = 平台的 **slug**，见下方映射表

## 内置平台的文件名（slug）

| 平台 | 文件名 |
|---|---|
| OpenAI | `openai.png` |
| Anthropic | `anthropic.png` |
| Google (Gemini) | `google.png` |
| Azure OpenAI | `azure.png` |
| AWS | `aws.png` |
| Mistral | `mistral.png` |
| Groq | `groq.png` |
| Cohere | `cohere.png` |
| Hugging Face | `huggingface.png` |
| DeepSeek | `deepseek.png` |
| Moonshot (Kimi) | `moonshot.png` |
| Zhipu (智谱) | `zhipu.png` |
| Qwen (通义) | `qwen.png` |
| SiliconFlow | `siliconflow.png` |
| Together AI | `together.png` |
| OpenRouter | `openrouter.png` |
| Replicate | `replicate.png` |
| GitHub | `github.png` |
| GitLab | `gitlab.png` |
| ElevenLabs | `elevenlabs.png` |
| Stripe | `stripe.png` |
| Cloudflare | `cloudflare.png` |
| Vercel | `vercel.png` |
| Notion | `notion.png` |

## 自定义平台

自定义名称也支持图标：文件名 = 名称转小写、只保留 a–z 和 0–9。
例如 `My Service` → `myservice.png`、`V2ex` → `v2ex.png`。

**不含英文/数字的名称（如纯中文）没有对应的文件名**，应用会自动显示字母头像——这种情况想换图标的话，建议把平台名改成同时含英文的形式，或就用兜底头像。

> 商标归各公司所有，图标仅用于个人用途。
