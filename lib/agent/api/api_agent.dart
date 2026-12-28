import 'dart:async';
import 'dart:typed_data';

import '../agent_cli.dart' show AgentEvent;
import 'api_profile.dart';
import 'api_session.dart';

export 'api_session.dart' show ApiTurnTiming, ApiAgentSessionImpl;

/// A provider-neutral agent that calls a model API directly (no CLI process):
/// the app runs the loop itself (streaming, tool calls, tool results) and runs
/// the tools on the phone (bash in the Linux userland, where `phone` reaches
/// the phone). This file is the contract between the loop and providers
/// (lib/agent/api/) and the settings/wiring (settings sheet, home agent).

/// The providers the user can pick. `compatible`: any OpenAI-compatible
/// endpoint at a base URL the user gives (OpenRouter, Groq, Ollama, LM Studio,
/// Gemini's OpenAI endpoint, ...).
const apiProviders = apiProfileProviders;

const apiProviderTitles = {
  'anthropic': 'Anthropic',
  'openai': 'OpenAI',
  'compatible': 'OpenAI-compatible',
};

/// Used when the user hasn't picked a model. Anthropic: Opus 5.5 at effort low
/// (first token about as fast as Haiku, far better at tasks).
const apiDefaultModels = {
  'anthropic': 'claude-opus-5-5',
  'openai': 'gpt-5',
  'compatible': '',
};

/// Models offered in the settings (the user may also type any other id).
const apiSuggestedModels = {
  'anthropic': ['claude-opus-5-5', 'claude-sonnet-5-5', 'claude-haiku-5-5'],
  'openai': ['gpt-5'],
  'compatible': <String>[],
};

/// Fast mode (`speed: "fast"`) exists for this provider and model without a
/// beta flag: Anthropic Opus 5.5 only (not Haiku, Sonnet or older Opus). The settings hide the toggle otherwise and the
/// adapter never sends it.
bool apiSupportsFast(String provider, String model) =>
    provider == 'anthropic' &&
    (model == 'claude-opus-5-5' || model.startsWith('claude-opus-5-5-'));

/// Used when the base URL is empty (always required for `compatible`).
const apiDefaultBaseUrls = {
  'anthropic': 'https://api.anthropic.com',
  'openai': 'https://api.openai.com',
  'compatible': '',
};

/// What the API agent runs with. [apiKey] comes from encrypted storage and
/// must never be logged, saved in settings or shown again in full.
class ApiAgentConfig {
  const ApiAgentConfig({
    this.provider = 'anthropic',
    this.baseUrl = '',
    this.model = '',
    this.apiKey = '',
    this.effort = 'low',
    this.fast = false,
    this.thinking = 'default',
  });

  /// One of [apiProviders].
  final String provider;

  /// '' = [apiDefaultBaseUrls] for [provider]. No trailing `/v1`: the adapter
  /// adds its path (a trailing `/v1` the user pasted is accepted and dropped).
  final String baseUrl;

  /// '' = [apiDefaultModels] for [provider].
  final String model;

  final String apiKey;

  /// low, medium or high, where the provider supports it (Anthropic
  /// output_config.effort, OpenAI reasoning effort); ignored elsewhere.
  final String effort;

  /// Anthropic fast mode (`speed: "fast"`); ignored elsewhere.
  final bool fast;

  /// `default`, `on` or `off` for a compatible endpoint (see
  /// api_thinking.dart); ignored elsewhere.
  final String thinking;

  String get effectiveModel =>
      model.isNotEmpty ? model : (apiDefaultModels[provider] ?? '');
  String get effectiveBaseUrl =>
      baseUrl.isNotEmpty ? baseUrl : (apiDefaultBaseUrls[provider] ?? '');

  /// Why it can't run yet ('' when it can): no key, no model, no base URL.
  String get problem {
    if (apiKey.isEmpty && provider != 'compatible') return 'no API key';
    if (effectiveModel.isEmpty) return 'no model';
    if (effectiveBaseUrl.isEmpty) return 'no base URL';
    return '';
  }

  ApiAgentConfig copyWith({
    String? provider,
    String? baseUrl,
    String? model,
    String? apiKey,
    String? effort,
    bool? fast,
    String? thinking,
  }) => ApiAgentConfig(
    provider: provider ?? this.provider,
    baseUrl: baseUrl ?? this.baseUrl,
    model: model ?? this.model,
    apiKey: apiKey ?? this.apiKey,
    effort: effort ?? this.effort,
    fast: fast ?? this.fast,
    thinking: thinking ?? this.thinking,
  );

  @override
  String toString() =>
      'ApiAgentConfig($provider, $effectiveModel @ $effectiveBaseUrl, key: ${apiKey.isEmpty ? 'none' : 'set'})';
}

/// What [profile] runs with, given its key (read from the key store by
/// [ApiProfile.keyName]). Fast mode only where the model has it.
ApiAgentConfig apiConfigForProfile(ApiProfile profile, String key) {
  final model = profile.model.isNotEmpty
      ? profile.model
      : (apiDefaultModels[profile.provider] ?? '');
  return ApiAgentConfig(
    provider: profile.provider,
    baseUrl: profile.baseUrl,
    model: profile.model,
    apiKey: key.trim(),
    effort: profile.effort,
    fast: profile.fast && apiSupportsFast(profile.provider, model),
    thinking: profile.thinking,
  );
}

/// Runs a bash command in the Linux userland and returns what it printed
/// (stdout and stderr, with the exit code when not 0).
typedef ApiShell = Future<String> Function(String command);

/// Reads uncapped bytes from the Arch filesystem for `view_image`.
typedef ApiImageReader = Future<Uint8List?> Function(String path);

/// One conversation with a model API. The home agent holds one per config and
/// uses it like [AgentRunner.run]: same [AgentEvent]s (text, tool, delta, done,
/// error), so the blob, history, "needs you" and voice work unchanged.
abstract class ApiAgentSession {
  /// [system]: the short stable system prompt (cached where the provider can).
  /// [onTiming]: told how fast each finished turn was (first token, first
  /// sentence; also [ApiAgentSessionImpl.lastTiming]).
  factory ApiAgentSession({
    required ApiAgentConfig config,
    required ApiShell shell,
    required String system,
    ApiImageReader? imageReader,
    void Function(ApiTurnTiming timing)? onTiming,
    void Function()? onStop,
  }) = ApiAgentSessionImpl;

  ApiAgentConfig get config;

  /// The system prompt. Setting it (between turns) keeps the conversation: the
  /// next request goes with the new prompt and the history so far (the
  /// provider's prompt cache starts again from there).
  String get system;
  set system(String value);

  /// A turn is under way.
  bool get busy;

  /// One turn: events as they arrive, ending with exactly one done (its text is
  /// the final answer) or error. With [deltas], streamed pieces of the answer
  /// come as [AgentEventKind.delta] too (voice speaks them). [images]:
  /// absolute Linux paths of pictures sent with the prompt (a photo from the
  /// image task's camera); the model sees them with this turn.
  Stream<AgentEvent> run(
    String prompt, {
    bool deltas = false,
    List<String> images = const [],
  });

  /// Ends the running turn (the stream ends with error 'stopped').
  void stop();

  /// Forgets the conversation.
  void reset();
}

/// Checks [config] with one tiny request: null when it works, else a short
/// reason for the user (never containing the key).
Future<String?> apiTestConnection(ApiAgentConfig config) =>
    apiTestConnectionImpl(config);

// The core (track D) is in api_session.dart, api_providers.dart and api_http.dart.

/// Starts the second part of the system prompt: the user's own files (read on
/// the phone at runtime, see ApiPromptFiles). Anthropic gets the parts as two
/// cached system blocks, split here; other providers get the text as it is.
const apiContextHeading =
    "# The owner's files (from the phone's Linux home; ~ is /root)";

/// What the agent is told when the "Ask before acting" setting is on (the API
/// agent's system prompt and, before each message, the CLI agents' prompt).
const askBeforeActingNote =
    'Ask before acting is on: before anything that sends, posts, pays, deletes, '
    'installs, pushes, or changes settings or accounts, unless the user explicitly asked for exactly that '
    'in this message, stop and ask one short yes/no question as the last line of your reply, ending with "?".';

/// The API agent's system prompt: a stable block (who it is, how it works,
/// [rules] (the shipped rules.md) and [skill] (the phone skill), and the
/// strict approval mode when [askBeforeActing]), then the user's files
/// ([context], after [apiContextHeading]) when there are any.
String apiAgentSystemPrompt({
  required String rules,
  required String skill,
  bool askBeforeActing = false,
  String context = '',
}) {
  final stable =
      'You are the agent behind Terminal Launcher, an Android home screen, working for the phone\'s '
      'owner. Answer briefly in plain text (no tables, no markdown headings); your words may be read aloud. '
      'Use the bash tool to act rather than describe: it runs in Arch Linux on the phone (as root, ~ is /root), '
      'where the `phone` command reaches the phone (`phone help` lists everything): `phone ask` asks the user '
      'on screen (a question bubble, also over other apps: --options, --text, --auth) and waits for the answer, '
      '`phone show` shows the user text or images. To read and use an app\'s screen, call `screen_labels`, then '
      '`screen_act` with a label or a name (it waits, never sleep after it); to look at it as a picture, run `phone screenshot <path>` then call '
      '`view_image` with that same absolute path; use `view_image` too for any photo or file the owner wants looked at.\n'
      'The owner wants things done. Do the task end to end with the tools; do not ask for confirmation of what '
      'they asked for (sending or posting included, when that is the request) and do not stop to report a plan. '
      'Only ask when information is genuinely missing, or before an irreversible outward action they did not '
      'ask for (paying, deleting, sending to someone new). Before an app task, read its lesson in '
      '~/phone-lessons/ (below, or `cat` it) and follow it; after the task, create or update that lesson with '
      'what worked. While another app is open the home bar is hidden: ask with `phone ask`, then continue. '
      'Otherwise you may end your answer with the question; the home screen shows it as needing the user.'
      '${askBeforeActing ? '\n$askBeforeActingNote Do nothing more until they answer.' : ''}'
      '\n\n$rules\n\nThe phone skill:\n$skill';
  return context.trim().isEmpty
      ? stable
      : '$stable\n\n$apiContextHeading\n\n$context';
}

/// [system] as cached blocks: the stable part, and the user's files (from
/// [apiContextHeading]) when present.
List<String> apiSystemParts(String system) {
  final i = system.indexOf('\n\n$apiContextHeading');
  if (i < 0) return [system];
  return [system.substring(0, i), system.substring(i + 2)];
}
