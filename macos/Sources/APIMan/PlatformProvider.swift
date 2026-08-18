import Foundation

/// Curated list of common API providers shown in the "add key" picker.
/// Selecting "Custom" lets the user enter any name.
enum PlatformProvider {
    static let common: [String] = [
        "OpenAI",
        "Anthropic",
        "Google (Gemini)",
        "Azure OpenAI",
        "AWS",
        "Mistral",
        "Groq",
        "Cohere",
        "Hugging Face",
        "DeepSeek",
        "Moonshot (Kimi)",
        "Zhipu (智谱)",
        "Qwen (通义)",
        "SiliconFlow",
        "Together AI",
        "OpenRouter",
        "Replicate",
        "GitHub",
        "GitLab",
        "ElevenLabs",
        "Stripe",
        "Cloudflare",
        "Vercel",
        "Notion",
    ]

    static let custom = "Custom"
}
