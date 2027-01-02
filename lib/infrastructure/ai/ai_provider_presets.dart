/// Built-in AI provider templates for quick mobile onboarding.
class AiProviderPreset {
  const AiProviderPreset({
    required this.id,
    required this.name,
    required this.endpoint,
    required this.defaultModels,
    this.apiFormat = 'openai',
    this.supportsReasoning = true,
    this.hint = '',
  });

  final String id;
  final String name;
  final String endpoint;
  final List<String> defaultModels;

  /// `'openai'` (Chat Completions / Responses) or `'anthropic'` (Messages API).
  final String apiFormat;
  final bool supportsReasoning;
  final String hint;
}

const aiProviderPresets = <AiProviderPreset>[
  AiProviderPreset(
    id: 'openai',
    name: 'OpenAI',
    endpoint: 'https://api.openai.com/v1',
    defaultModels: ['gpt-6-luna', 'gpt-5.4', 'gpt-5.4-mini'],
    apiFormat: 'openai',
    supportsReasoning: true,
    hint: 'OpenAI API',
  ),
  AiProviderPreset(
    id: 'anthropic',
    name: 'Anthropic',
    endpoint: 'https://api.anthropic.com/v1',
    defaultModels: [
      'claude-sonnet-4-6',
      'claude-opus-4-6',
      'claude-haiku-4-5',
    ],
    apiFormat: 'anthropic',
    supportsReasoning: false,
    hint: 'Claude Messages API',
  ),
  AiProviderPreset(
    id: 'gemini',
    name: 'Gemini',
    endpoint: 'https://generativelanguage.googleapis.com/v1beta/openai',
    defaultModels: ['gemini-2.5-pro', 'gemini-2.5-flash'],
    apiFormat: 'openai',
    supportsReasoning: true,
    hint: 'Gemini OpenAI 兼容',
  ),
  AiProviderPreset(
    id: 'deepseek',
    name: 'DeepSeek',
    endpoint: 'https://api.deepseek.com/v1',
    defaultModels: ['deepseek-chat', 'deepseek-reasoner'],
    apiFormat: 'openai',
    supportsReasoning: true,
    hint: 'DeepSeek API',
  ),
  AiProviderPreset(
    id: 'openrouter',
    name: 'OpenRouter',
    endpoint: 'https://openrouter.ai/api/v1',
    defaultModels: [
      'anthropic/claude-sonnet-4.6',
      'openai/gpt-5.4',
      'deepseek/deepseek-chat-v3',
    ],
    apiFormat: 'openai',
    supportsReasoning: true,
    hint: '聚合多模型接口',
  ),
  AiProviderPreset(
    id: 'siliconflow',
    name: 'SiliconFlow',
    endpoint: 'https://api.siliconflow.cn/v1',
    defaultModels: [
      'deepseek-ai/DeepSeek-V3',
      'Qwen/Qwen3-235B-A22B',
    ],
    apiFormat: 'openai',
    supportsReasoning: true,
    hint: '硅基流动',
  ),
  AiProviderPreset(
    id: 'aiapi-network',
    name: 'AI API (aiapi.network)',
    endpoint: 'https://api.aiapi.network/v1',
    defaultModels: ['glm-5.3-flash', 'gpt-6.1-terra'],
    apiFormat: 'openai',
    supportsReasoning: true,
    hint: '聚合多模型接口',
  ),
  AiProviderPreset(
    id: 'ollama',
    name: 'Ollama',
    endpoint: 'http://127.0.0.1:11434/v1',
    defaultModels: ['qwen3:8b', 'llama3.3'],
    apiFormat: 'openai',
    supportsReasoning: false,
    hint: '本地无鉴权模型',
  ),
];

/// Best-effort detection for Anthropic Messages endpoints when no explicit
/// [apiFormat] was stored.
bool isAnthropicEndpoint(String endpoint) {
  final uri = Uri.tryParse(endpoint.trim());
  if (uri == null) return false;
  return uri.host.toLowerCase() == 'api.anthropic.com' ||
      uri.host.toLowerCase().endsWith('.anthropic.com');
}

String normalizeAiApiFormat(String? format, {String endpoint = ''}) {
  if (format == 'anthropic') return 'anthropic';
  if (format == 'openai') return 'openai';
  return isAnthropicEndpoint(endpoint) ? 'anthropic' : 'openai';
}
