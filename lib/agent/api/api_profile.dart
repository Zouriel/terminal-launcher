// API agent profiles: each saved API setup (provider, address, key, model)
// stands on its own. Pure Dart (no Flutter), so Settings can hold them.

import 'api_thinking.dart' show apiThinkingModes;

/// The providers a profile can use. `compatible`: any OpenAI-compatible
/// endpoint at a base URL the user gives (a local model on a PC, OpenRouter,
/// Groq, Ollama, LM Studio, ...).
const apiProfileProviders = ['anthropic', 'openai', 'compatible'];

/// One saved API setup. Nothing here is shared with another profile: a
/// profile's base URL, model, options and key are its own. The key itself is
/// never here (never in settings): [keyName] names it in the encrypted key
/// store.
class ApiProfile {
  const ApiProfile({
    required this.id,
    required this.name,
    this.provider = 'anthropic',
    this.baseUrl = '',
    this.model = '',
    this.effort = 'low',
    this.fast = false,
    this.thinking = 'default',
    this.keyName = '',
  });

  /// Stable, never shown; new ones are made by [newId].
  final String id;

  /// What the user calls it ("Claude", "PC llama").
  final String name;

  /// One of [apiProfileProviders].
  final String provider;

  /// Empty: the provider's default (required for `compatible`).
  final String baseUrl;

  /// Empty: the provider's default model.
  final String model;

  /// low, medium or high (Anthropic and OpenAI).
  final String effort;

  /// Anthropic fast mode, where the model has it.
  final bool fast;

  /// One of [apiThinkingModes] (compatible endpoints; profiles saved before
  /// it existed are `default`).
  final String thinking;

  /// Where its key is in the encrypted key store. Profiles made from the
  /// settings of 1.10.51 and earlier keep the key where it was (named by the
  /// provider: `anthropic`, `openai`, `compatible`); new ones get their own.
  final String keyName;

  /// The key-store name for a new profile's key.
  static String keyNameFor(String id) => 'profile.$id';

  static int _seq = 0;

  /// A new id, unique among [taken].
  static String newId([Iterable<String> taken = const []]) {
    final used = taken.toSet();
    while (true) {
      final id =
          'p${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}${(_seq++).toRadixString(36)}';
      if (!used.contains(id)) return id;
    }
  }

  ApiProfile copyWith({
    String? id,
    String? name,
    String? provider,
    String? baseUrl,
    String? model,
    String? effort,
    bool? fast,
    String? thinking,
    String? keyName,
  }) => ApiProfile(
    id: id ?? this.id,
    name: name ?? this.name,
    provider: provider ?? this.provider,
    baseUrl: baseUrl ?? this.baseUrl,
    model: model ?? this.model,
    effort: effort ?? this.effort,
    fast: fast ?? this.fast,
    thinking: thinking ?? this.thinking,
    keyName: keyName ?? this.keyName,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'provider': provider,
    'baseUrl': baseUrl,
    'model': model,
    'effort': effort,
    'fast': fast,
    'thinking': thinking,
    'keyName': keyName,
  };

  static ApiProfile? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final name = raw['name'];
    final provider = raw['provider'];
    if (id is! String || id.isEmpty) return null;
    if (!apiProfileProviders.contains(provider)) return null;
    String str(String k) => raw[k] is String ? (raw[k] as String).trim() : '';
    final keyName = str('keyName');
    return ApiProfile(
      id: id,
      name: name is String && name.trim().isNotEmpty ? name.trim() : id,
      provider: provider as String,
      baseUrl: str('baseUrl'),
      model: str('model'),
      effort: const ['low', 'medium', 'high'].contains(raw['effort'])
          ? raw['effort'] as String
          : 'low',
      fast: raw['fast'] == true,
      thinking: apiThinkingModes.contains(raw['thinking'])
          ? raw['thinking'] as String
          : 'default',
      keyName: keyName.isEmpty ? keyNameFor(id) : keyName,
    );
  }

  /// Valid entries only, each id once.
  static List<ApiProfile> listFromJson(Object? raw) {
    if (raw is! List) return const [];
    final out = <ApiProfile>[];
    for (final e in raw) {
      final p = fromJson(e);
      if (p == null || out.any((o) => o.id == p.id)) continue;
      out.add(p);
    }
    return List.unmodifiable(out);
  }

  @override
  bool operator ==(Object other) =>
      other is ApiProfile &&
      other.id == id &&
      other.name == name &&
      other.provider == provider &&
      other.baseUrl == baseUrl &&
      other.model == model &&
      other.effort == effort &&
      other.fast == fast &&
      other.thinking == thinking &&
      other.keyName == keyName;

  @override
  int get hashCode => Object.hash(
    id,
    name,
    provider,
    baseUrl,
    model,
    effort,
    fast,
    thinking,
    keyName,
  );

  /// Never contains the key (there is none here).
  @override
  String toString() => 'ApiProfile($id "$name" $provider $model @ $baseUrl)';
}
