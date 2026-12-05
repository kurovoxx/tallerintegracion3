/// Respuesta de GET /subject-names/suggest (5_2_3).
library;

class SubjectNameOption {
  const SubjectNameOption({
    required this.name,
    required this.score,
    required this.source,
  });

  final String name;
  final double score;

  /// `catalog`, `frequent` o `ai`.
  final String source;

  bool get isAi => source == 'ai';

  static SubjectNameOption? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final name = raw['name'];
    if (name is! String || name.trim().isEmpty) return null;
    final score = raw['score'];
    return SubjectNameOption(
      name: name.trim(),
      score: score is num ? score.toDouble() : 0,
      source: (raw['source'] as String?) ?? 'catalog',
    );
  }
}

class SubjectNameSuggestions {
  const SubjectNameSuggestions({
    this.recommended,
    this.similar = const [],
    this.aiAvailable = false,
    this.aiUsed = false,
  });

  static const empty = SubjectNameSuggestions();

  final SubjectNameOption? recommended;
  final List<SubjectNameOption> similar;
  final bool aiAvailable;
  final bool aiUsed;

  factory SubjectNameSuggestions.fromJson(Map<String, dynamic> j) {
    final similar = j['similar'];
    return SubjectNameSuggestions(
      recommended: SubjectNameOption.tryParse(j['recommended']),
      similar: similar is List
          ? similar
                .map(SubjectNameOption.tryParse)
                .whereType<SubjectNameOption>()
                .toList()
          : const [],
      aiAvailable: j['ai_available'] == true,
      aiUsed: j['ai_used'] == true,
    );
  }
}
