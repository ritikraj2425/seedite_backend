// =============================================================================
// CENTRAL AI PROVIDER CONFIGURATION
// =============================================================================
// Change ACTIVE_PROVIDER below to switch BOTH the chatbot (/api/chat) and
// admin AI queries (/api/admin/ai-query/*) across providers.
//
// Available keys in AI_PROVIDERS:
//   - 'groq'   (default; fast free-tier Groq endpoint)
//   - 'gemini' (Google Gemini via @google/genai)
//   - 'openai' (OpenAI or OPENAI_BASE_URL override)
//   - 'custom' (any OpenAI-compatible endpoint via CUSTOM_AI_BASE_URL)
//
// Keep all API keys in .env so switching here takes a single edit.
// =============================================================================
const ACTIVE_PROVIDER = 'groq';

const AI_PROVIDERS = {
    groq: {
        type: 'openai-compatible',
        baseUrl: 'https://api.groq.com/openai/v1',
        apiKeyEnv: 'GROQ_API_KEY',
        // Fast free-tier Groq model (~1,000 tok/s).
        // Other free-tier options: 'openai/gpt-oss-120b', 'qwen/qwen3.8-27b'
        model: 'openai/gpt-oss-20b',
    },
    gemini: {
        type: 'gemini',
        apiKeyEnv: 'GEMINI_API_KEY',
        // Other options: 'gemini-2.5-flash'
        model: 'gemini-2.5-pro',
    },
    openai: {
        type: 'openai-compatible',
        baseUrl: 'https://api.openai.com/v1',
        baseUrlEnv: 'OPENAI_BASE_URL',
        apiKeyEnv: 'OPENAI_API_KEY',
        model: 'gpt-4o-mini',
    },
    custom: {
        type: 'openai-compatible',
        baseUrl: 'https://openrouter.ai/api/v1',
        baseUrlEnv: 'CUSTOM_AI_BASE_URL',
        apiKeyEnv: 'CUSTOM_AI_API_KEY',
        model: 'openai/gpt-4o-mini',
        modelEnv: 'CUSTOM_AI_MODEL',
    },
};

function getActiveAIConfig(providerOverride) {
    const providerName = providerOverride || ACTIVE_PROVIDER;
    const provider = AI_PROVIDERS[providerName];

    if (!provider) {
        const supported = Object.keys(AI_PROVIDERS).join(', ');
        const err = new Error(`Unsupported AI provider "${providerName}". Supported providers: ${supported}`);
        err.isConfigError = true;
        throw err;
    }

    const rawKey = process.env[provider.apiKeyEnv];
    const apiKey = typeof rawKey === 'string' ? rawKey.trim() : '';
    const baseUrl = (provider.baseUrlEnv && process.env[provider.baseUrlEnv]?.trim()) || provider.baseUrl;
    const model = (provider.modelEnv && process.env[provider.modelEnv]?.trim()) || provider.model;

    return {
        providerName,
        ...provider,
        baseUrl,
        model,
        apiKey,
    };
}

module.exports = {
    ACTIVE_PROVIDER,
    AI_PROVIDERS,
    getActiveAIConfig,
};
