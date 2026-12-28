// The "thinking" setting of an OpenAI-compatible profile: what each known
// endpoint wants in the request. Pure Dart, so it is unit-tested.

/// `default`: send nothing, the model decides. `on` / `off`: ask for it where
/// the endpoint is known to have a switch ([apiThinkingParams]).
const apiThinkingModes = ['default', 'on', 'off'];

/// Compatible endpoints with a known thinking switch; `other` gets nothing
/// (an unknown parameter can make a server refuse the request).
enum ApiThinkingEndpoint { openRouter, deepSeek, other }

/// Which endpoint [baseUrl] is, by its host alone.
ApiThinkingEndpoint apiThinkingEndpoint(String baseUrl) {
  final host = Uri.tryParse(baseUrl.trim())?.host.toLowerCase() ?? '';
  bool at(String domain) => host == domain || host.endsWith('.$domain');
  if (at('openrouter.ai')) return ApiThinkingEndpoint.openRouter;
  if (host == 'api.deepseek.com') return ApiThinkingEndpoint.deepSeek;
  return ApiThinkingEndpoint.other;
}

/// The request parameters for [thinking] at [endpoint] (empty: send nothing).
/// [effort] goes with `on` at OpenRouter. [mandatory]: this model refused to
/// have its thinking turned off, so ask only that it isn't sent back.
Map<String, Object?> apiThinkingParams(
  ApiThinkingEndpoint endpoint,
  String thinking, {
  String? effort,
  bool mandatory = false,
}) => switch ((endpoint, thinking)) {
  // https://openrouter.ai/docs/use-cases/reasoning-tokens
  (ApiThinkingEndpoint.openRouter, 'off') => {
    'reasoning': mandatory ? {'exclude': true} : {'enabled': false},
  },
  (ApiThinkingEndpoint.openRouter, 'on') => {
    'reasoning': {'enabled': true, 'effort': ?effort},
  },
  // https://api-docs.deepseek.com/guides/thinking_mode (on is its default)
  (ApiThinkingEndpoint.deepSeek, 'off') => {
    'thinking': {'type': 'disabled'},
  },
  _ => const {},
};

/// The hint under the setting.
String apiThinkingHint(ApiThinkingEndpoint endpoint, String thinking) =>
    switch ((endpoint, thinking)) {
      (ApiThinkingEndpoint.other, 'default') => "the model's own default",
      (ApiThinkingEndpoint.other, _) => 'this endpoint may ignore it',
      (_, 'off') => 'answers without thinking first',
      (_, 'on') => 'slower, better on hard tasks',
      _ => "the model's own default",
    };
