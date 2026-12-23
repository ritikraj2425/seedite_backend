const { getActiveAIConfig } = require('../config/ai');

const DEFAULT_TIMEOUT_MS = 20000;

/**
 * Strip inline reasoning tags if a model emits <think>...</think> blocks.
 */
function stripThinkingTags(text) {
    if (typeof text !== 'string') return '';
    return text.replace(/<think>[\s\S]*?<\/think>/gi, '').trim();
}

/**
 * Parse JSON returned by an AI model, stripping thinking tags and markdown fences.
 */
function parseAIJson(rawText) {
    let cleaned = stripThinkingTags(rawText);

    if (cleaned.startsWith('```json')) {
        cleaned = cleaned.replace(/^```json\s*/i, '').replace(/```$/, '').trim();
    } else if (cleaned.startsWith('```')) {
        cleaned = cleaned.replace(/^```\s*/, '').replace(/```$/, '').trim();
    }

    try {
        return JSON.parse(cleaned);
    } catch (firstErr) {
        const firstBrace = cleaned.indexOf('{');
        const lastBrace = cleaned.lastIndexOf('}');
        if (firstBrace !== -1 && lastBrace > firstBrace) {
            return JSON.parse(cleaned.slice(firstBrace, lastBrace + 1));
        }
        throw firstErr;
    }
}

/**
 * Normalize message history into { role: 'user' | 'assistant', content: string }.
 */
function normalizeMessages(messages) {
    if (!Array.isArray(messages)) return [];

    return messages
        .filter((msg) => msg && typeof msg.content === 'string' && msg.content.trim().length > 0)
        .map((msg) => ({
            role: msg.role === 'user' ? 'user' : 'assistant',
            content: msg.content,
        }));
}

/**
 * Execute an async operation with an AbortController timeout.
 */
async function withTimeout(fn, timeoutMs, providerName) {
    const controller = new AbortController();
    let timedOut = false;

    const timer = setTimeout(() => {
        timedOut = true;
        controller.abort();
    }, timeoutMs);

    try {
        return await fn(controller.signal);
    } catch (error) {
        if (timedOut || error.name === 'AbortError') {
            const timeoutErr = new Error(`${providerName} API request timed out after ${timeoutMs}ms`);
            timeoutErr.isTimeout = true;
            throw timeoutErr;
        }
        throw error;
    } finally {
        clearTimeout(timer);
    }
}

/**
 * Extract plain text from an OpenAI-compatible chat completion payload.
 */
function extractChatCompletionText(data) {
    const content = data?.choices?.[0]?.message?.content;

    if (typeof content === 'string') {
        return stripThinkingTags(content);
    }

    if (Array.isArray(content)) {
        const joined = content
            .map((part) => (typeof part === 'string' ? part : part?.text || ''))
            .join('');
        return stripThinkingTags(joined);
    }

    return '';
}

/**
 * Call Groq, OpenAI, or any OpenAI-compatible /chat/completions endpoint.
 */
async function callOpenAICompatible(config, options) {
    const {
        systemPrompt,
        messages,
        temperature,
        maxTokens,
        jsonMode = false,
        timeoutMs = DEFAULT_TIMEOUT_MS,
    } = options;

    if (!config.baseUrl) {
        const err = new Error(`Missing baseUrl for AI provider "${config.providerName}"`);
        err.isConfigError = true;
        throw err;
    }

    const endpoint = `${config.baseUrl.replace(/\/+$/, '')}/chat/completions`;
    const payloadMessages = [];

    if (systemPrompt) {
        payloadMessages.push({ role: 'system', content: systemPrompt });
    }
    payloadMessages.push(...normalizeMessages(messages));

    const body = {
        model: config.model,
        messages: payloadMessages,
    };

    if (typeof temperature === 'number') {
        body.temperature = temperature;
    }

    if (typeof maxTokens === 'number') {
        // Groq uses max_completion_tokens; standard OpenAI-compatible providers accept max_tokens.
        if (config.providerName === 'groq' || config.providerName === 'openai') {
            body.max_completion_tokens = maxTokens;
        } else {
            body.max_tokens = maxTokens;
        }
    }

    if (jsonMode && config.supportsJsonMode !== false) {
        body.response_format = { type: 'json_object' };
    }

    // Optimize Groq GPT-OSS reasoning models for low latency and minimal free-tier token usage.
    if (config.providerName === 'groq' && /gpt-oss/i.test(config.model)) {
        body.reasoning_effort = 'low';
        body.include_reasoning = false;
    }

    if (config.extraBody && typeof config.extraBody === 'object') {
        Object.assign(body, config.extraBody);
    }

    return withTimeout(async (signal) => {
        const response = await fetch(endpoint, {
            method: 'POST',
            headers: {
                'Content-Type': 'application/json',
                Authorization: `Bearer ${config.apiKey}`,
                ...(config.extraHeaders || {}),
            },
            body: JSON.stringify(body),
            signal,
        });

        if (!response.ok) {
            const rawError = await response.text();
            let message = `${config.providerName} API error (${response.status})`;
            try {
                const parsed = JSON.parse(rawError);
                message = parsed?.error?.message || parsed?.message || message;
            } catch {
                if (rawError) message = `${message}: ${rawError.slice(0, 200)}`;
            }

            const apiError = new Error(message);
            apiError.status = response.status;

            const retryAfter = Number(response.headers.get('retry-after'));
            if (Number.isFinite(retryAfter) && retryAfter > 0) {
                apiError.retryAfterMs = retryAfter * 1000;
            }
            throw apiError;
        }

        const data = await response.json();
        const text = extractChatCompletionText(data);
        if (!text) {
            throw new Error(`${config.providerName} API returned an empty response`);
        }

        return text;
    }, timeoutMs, config.providerName);
}

/**
 * Call Google Gemini using @google/genai.
 */
async function callGemini(config, options) {
    const {
        systemPrompt,
        messages,
        temperature,
        maxTokens,
        jsonMode = false,
        timeoutMs = DEFAULT_TIMEOUT_MS,
    } = options;

    // Lazy-loaded so startup does not require Gemini credentials when another provider is active.
    const { GoogleGenAI } = require('@google/genai');
    const ai = new GoogleGenAI({ apiKey: config.apiKey });

    const contents = normalizeMessages(messages).map((msg) => ({
        role: msg.role === 'assistant' ? 'model' : 'user',
        parts: [{ text: msg.content }],
    }));

    return withTimeout(async (signal) => {
        const genConfig = { abortSignal: signal };

        if (systemPrompt) {
            genConfig.systemInstruction = systemPrompt;
        }
        if (typeof temperature === 'number') {
            genConfig.temperature = temperature;
        }
        if (typeof maxTokens === 'number') {
            genConfig.maxOutputTokens = maxTokens;
        }
        if (jsonMode) {
            genConfig.responseMimeType = 'application/json';
        }

        const result = await ai.models.generateContent({
            model: config.model,
            contents,
            config: genConfig,
        });

        const text = typeof result?.text === 'string' ? result.text.trim() : '';
        if (!text) {
            throw new Error('gemini API returned an empty response');
        }

        return text;
    }, timeoutMs, config.providerName);
}

function shouldRetryError(error) {
    if (error?.isConfigError) return false;
    if (typeof error?.status === 'number' && error.status >= 400 && error.status < 500 && error.status !== 429) {
        return false;
    }
    return true;
}

/**
 * Generate a response using the currently active AI provider configured in config/ai.js.
 */
async function generateAIResponse(options = {}) {
    const config = getActiveAIConfig(options.provider);

    if (!config.apiKey) {
        const err = new Error(`Missing ${config.apiKeyEnv} in environment variables for AI provider "${config.providerName}"`);
        err.isConfigError = true;
        throw err;
    }

    const retries = Number.isInteger(options.retries) && options.retries > 0 ? options.retries : 0;
    const retryDelayMs = typeof options.retryDelayMs === 'number' ? options.retryDelayMs : 1000;

    let lastError = null;

    for (let attempt = 1; attempt <= retries + 1; attempt++) {
        try {
            if (config.type === 'gemini') {
                return await callGemini(config, options);
            }
            if (config.type === 'openai-compatible') {
                return await callOpenAICompatible(config, options);
            }

            const typeErr = new Error(`Unsupported AI provider type "${config.type}"`);
            typeErr.isConfigError = true;
            throw typeErr;
        } catch (error) {
            lastError = error;

            if (attempt > retries || !shouldRetryError(error)) {
                throw error;
            }

            console.error(
                `[AI:${config.providerName}] Attempt ${attempt}/${retries + 1} failed:`,
                error.message
            );
            const delay = Math.min(error.retryAfterMs || retryDelayMs, 3000);
            await new Promise((resolve) => setTimeout(resolve, delay));
        }
    }

    throw lastError;
}

module.exports = {
    generateAIResponse,
    parseAIJson,
    stripThinkingTags,
    getActiveAIConfig,
};
