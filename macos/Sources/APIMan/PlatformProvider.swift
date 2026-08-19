import SwiftUI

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

    /// Icon file name for a platform (Icons/<slug>.png). Known providers map
    /// to a canonical slug; custom names become lowercase alphanumerics
    /// ("My Service" -> "myservice"). Returns "" when no file name applies
    /// (e.g. Chinese custom names) — the app then shows the letter avatar.
    static func slug(for platform: String) -> String {
        let trimmed = platform.trimmingCharacters(in: .whitespaces)
        switch trimmed {
        case "OpenAI": return "openai"
        case "Anthropic": return "anthropic"
        case "Google (Gemini)": return "google"
        case "Azure OpenAI": return "azure"
        case "AWS": return "aws"
        case "Mistral": return "mistral"
        case "Groq": return "groq"
        case "Cohere": return "cohere"
        case "Hugging Face": return "huggingface"
        case "DeepSeek": return "deepseek"
        case "Moonshot (Kimi)": return "moonshot"
        case "Zhipu (智谱)": return "zhipu"
        case "Qwen (通义)": return "qwen"
        case "SiliconFlow": return "siliconflow"
        case "Together AI": return "together"
        case "OpenRouter": return "openrouter"
        case "Replicate": return "replicate"
        case "GitHub": return "github"
        case "GitLab": return "gitlab"
        case "ElevenLabs": return "elevenlabs"
        case "Stripe": return "stripe"
        case "Cloudflare": return "cloudflare"
        case "Vercel": return "vercel"
        case "Notion": return "notion"
        default:
            return trimmed.lowercased()
                .filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        }
    }

    /// Brand-ish color for the letter-avatar fallback; unknown platforms get
    /// a deterministic color derived from the name.
    static func brandColor(for platform: String) -> Color {
        switch slug(for: platform) {
        case "openai": return Color(hex: 0x10A37F)
        case "anthropic": return Color(hex: 0xD97757)
        case "google": return Color(hex: 0x4285F4)
        case "azure": return Color(hex: 0x0078D4)
        case "aws": return Color(hex: 0xFF9900)
        case "mistral": return Color(hex: 0xFF7000)
        case "groq": return Color(hex: 0xF55036)
        case "cohere": return Color(hex: 0x39594D)
        case "huggingface": return Color(hex: 0xFFD21E)
        case "deepseek": return Color(hex: 0x4D6BFE)
        case "moonshot": return Color(hex: 0x4A5568)
        case "zhipu": return Color(hex: 0x3366FF)
        case "qwen": return Color(hex: 0x615CED)
        case "siliconflow": return Color(hex: 0x0F8BFF)
        case "together": return Color(hex: 0x374151)
        case "openrouter": return Color(hex: 0x111827)
        case "replicate": return Color(hex: 0xFF3D81)
        case "github": return Color(hex: 0x24292F)
        case "gitlab": return Color(hex: 0xFC6D26)
        case "elevenlabs": return Color(hex: 0x6C5CE7)
        case "stripe": return Color(hex: 0x635BFF)
        case "cloudflare": return Color(hex: 0xF38020)
        case "vercel": return Color(hex: 0x111111)
        case "notion": return Color(hex: 0x1F1F1F)
        default:
            let hash = platform.unicodeScalars.reduce(0) {
                ($0 &* 31 &+ Int($1.value)) & 0xFFFF
            }
            return Color(hue: Double(hash % 360) / 360.0, saturation: 0.45, brightness: 0.75)
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255.0,
                  green: Double((hex >> 8) & 0xFF) / 255.0,
                  blue: Double(hex & 0xFF) / 255.0)
    }
}
