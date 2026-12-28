class StudyTimer {
  const StudyTimer({
    required this.id,
    required this.name,
    required this.focusMinutes,
    required this.breakMinutes,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String name;
  final int focusMinutes;
  final int breakMinutes;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  factory StudyTimer.fromJson(Map<String, dynamic> j) => StudyTimer(
    id: (j['id'] as String?) ?? '',
    name: (j['name'] as String?) ?? 'Temporizador',
    focusMinutes: (j['focus_minutes'] as num?)?.toInt() ?? 25,
    breakMinutes: (j['break_minutes'] as num?)?.toInt() ?? 5,
    createdAt: DateTime.tryParse(j['created_at']?.toString() ?? ''),
    updatedAt: DateTime.tryParse(j['updated_at']?.toString() ?? ''),
  );
}

/// Tipos de tarjeta de la Zona de estudio. El tipo es por tarjeta, así un set
/// puede mezclar tarjetas normales y de diagrama.
abstract final class StudyCardTypes {
  static const String standard = 'standard';
  static const String diagram = 'diagram';
}

/// Zona interactiva de una tarjeta tipo diagrama. [x]/[y] son el anclaje
/// normalizado (0..1) sobre la imagen y [dx]/[dy] el desplazamiento
/// normalizado del bloque de texto respecto al anclaje. [text] admite
/// Markdown/LaTeX y es la respuesta que se revela al tocar.
class DiagramHotspot {
  const DiagramHotspot({
    required this.id,
    required this.x,
    required this.y,
    this.dx = 0,
    this.dy = 0,
    required this.text,
  });

  final String id;
  final double x;
  final double y;
  final double dx;
  final double dy;
  final String text;

  factory DiagramHotspot.fromJson(Map<String, dynamic> j) => DiagramHotspot(
    id: (j['id'] as String?) ?? '',
    x: (j['x'] as num?)?.toDouble() ?? 0,
    y: (j['y'] as num?)?.toDouble() ?? 0,
    dx: (j['dx'] as num?)?.toDouble() ?? 0,
    dy: (j['dy'] as num?)?.toDouble() ?? 0,
    text: (j['text'] as String?) ?? '',
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'x': x,
    'y': y,
    'dx': dx,
    'dy': dy,
    'text': text,
  };

  DiagramHotspot copyWith({
    String? id,
    double? x,
    double? y,
    double? dx,
    double? dy,
    String? text,
  }) => DiagramHotspot(
    id: id ?? this.id,
    x: x ?? this.x,
    y: y ?? this.y,
    dx: dx ?? this.dx,
    dy: dy ?? this.dy,
    text: text ?? this.text,
  );
}

List<DiagramHotspot> _hotspotsFromJson(dynamic raw) {
  if (raw is! List) return const [];
  return raw
      .whereType<Map>()
      .map((e) => DiagramHotspot.fromJson(Map<String, dynamic>.from(e)))
      .toList(growable: false);
}

class StudyCard {
  const StudyCard({
    required this.id,
    required this.setId,
    required this.frontContent,
    required this.backContent,
    this.frontImageFileId,
    this.frontImageUrl,
    this.backImageFileId,
    this.backImageUrl,
    this.cardType = StudyCardTypes.standard,
    this.hotspots = const [],
    this.position = 0,
    this.state = 'new',
    this.dueAt,
    this.intervalDays = 0,
    this.easeFactor = 2.5,
    this.repetitions = 0,
    this.lapses = 0,
    this.lastReviewedAt,
    this.createdAt,
    this.updatedAt,
  });

  final String id;
  final String setId;
  final String frontContent;
  final String backContent;
  final String? frontImageFileId;
  final String? frontImageUrl;
  final String? backImageFileId;
  final String? backImageUrl;
  final String cardType;
  final List<DiagramHotspot> hotspots;
  final int position;
  final String state;
  final DateTime? dueAt;
  final double intervalDays;
  final double easeFactor;
  final int repetitions;
  final int lapses;
  final DateTime? lastReviewedAt;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  bool get hasFrontImage => (frontImageFileId ?? '').trim().isNotEmpty;
  bool get hasBackImage => (backImageFileId ?? '').trim().isNotEmpty;
  bool get isDiagram => cardType == StudyCardTypes.diagram;
  bool get isDue {
    if (state == 'new') return true;
    final due = dueAt;
    return due == null || !due.isAfter(DateTime.now());
  }

  factory StudyCard.fromJson(Map<String, dynamic> j) => StudyCard(
    id: (j['id'] as String?) ?? '',
    setId: (j['set_id'] as String?) ?? '',
    frontContent: (j['front_content'] as String?) ?? '',
    backContent: (j['back_content'] as String?) ?? '',
    frontImageFileId: _optString(j['front_image_file_id']),
    frontImageUrl: _optString(j['front_image_url']),
    backImageFileId: _optString(j['back_image_file_id']),
    backImageUrl: _optString(j['back_image_url']),
    cardType: _cardTypeFromJson(j['card_type']),
    hotspots: _hotspotsFromJson(j['hotspots']),
    position: (j['position'] as num?)?.toInt() ?? 0,
    state: (j['state'] as String?) ?? 'new',
    dueAt: DateTime.tryParse(j['due_at']?.toString() ?? ''),
    intervalDays: (j['interval_days'] as num?)?.toDouble() ?? 0,
    easeFactor: (j['ease_factor'] as num?)?.toDouble() ?? 2.5,
    repetitions: (j['repetitions'] as num?)?.toInt() ?? 0,
    lapses: (j['lapses'] as num?)?.toInt() ?? 0,
    lastReviewedAt: DateTime.tryParse(j['last_reviewed_at']?.toString() ?? ''),
    createdAt: DateTime.tryParse(j['created_at']?.toString() ?? ''),
    updatedAt: DateTime.tryParse(j['updated_at']?.toString() ?? ''),
  );

  StudyCard copyWith({
    String? frontContent,
    String? backContent,
    String? frontImageFileId,
    String? frontImageUrl,
    String? backImageFileId,
    String? backImageUrl,
    String? cardType,
    List<DiagramHotspot>? hotspots,
    String? state,
    DateTime? dueAt,
    double? intervalDays,
    double? easeFactor,
    int? repetitions,
    int? lapses,
  }) => StudyCard(
    id: id,
    setId: setId,
    frontContent: frontContent ?? this.frontContent,
    backContent: backContent ?? this.backContent,
    frontImageFileId: frontImageFileId ?? this.frontImageFileId,
    frontImageUrl: frontImageUrl ?? this.frontImageUrl,
    backImageFileId: backImageFileId ?? this.backImageFileId,
    backImageUrl: backImageUrl ?? this.backImageUrl,
    cardType: cardType ?? this.cardType,
    hotspots: hotspots ?? this.hotspots,
    position: position,
    state: state ?? this.state,
    dueAt: dueAt ?? this.dueAt,
    intervalDays: intervalDays ?? this.intervalDays,
    easeFactor: easeFactor ?? this.easeFactor,
    repetitions: repetitions ?? this.repetitions,
    lapses: lapses ?? this.lapses,
    lastReviewedAt: lastReviewedAt,
    createdAt: createdAt,
    updatedAt: updatedAt,
  );
}

String? _optString(dynamic v) {
  final s = v?.toString().trim() ?? '';
  return s.isEmpty ? null : s;
}

String _cardTypeFromJson(dynamic v) {
  final s = v?.toString().trim() ?? '';
  return s.isEmpty ? StudyCardTypes.standard : s;
}

class StudySet {
  const StudySet({
    required this.id,
    required this.name,
    this.subjectId,
    this.lastStudiedAt,
    this.createdAt,
    this.updatedAt,
    this.cardCount = 0,
    this.dueCount = 0,
    this.cards = const [],
  });

  final String id;
  final String name;
  final String? subjectId;
  final DateTime? lastStudiedAt;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final int cardCount;
  final int dueCount;
  final List<StudyCard> cards;

  factory StudySet.fromJson(Map<String, dynamic> j) => StudySet(
    id: (j['id'] as String?) ?? '',
    name: (j['name'] as String?) ?? 'Set sin título',
    subjectId: _optString(j['subject_id']),
    lastStudiedAt: DateTime.tryParse(j['last_studied_at']?.toString() ?? ''),
    createdAt: DateTime.tryParse(j['created_at']?.toString() ?? ''),
    updatedAt: DateTime.tryParse(j['updated_at']?.toString() ?? ''),
    cardCount: (j['card_count'] as num?)?.toInt() ?? 0,
    dueCount: (j['due_count'] as num?)?.toInt() ?? 0,
    cards:
        (j['cards'] as List?)
            ?.whereType<Map>()
            .map((e) => StudyCard.fromJson(Map<String, dynamic>.from(e)))
            .toList(growable: false) ??
        const [],
  );
}

class StudyCardInput {
  const StudyCardInput({
    this.id,
    required this.frontContent,
    required this.backContent,
    this.frontImageFileId,
    this.frontImageUrl,
    this.backImageFileId,
    this.backImageUrl,
    this.cardType = StudyCardTypes.standard,
    this.hotspots = const [],
  });

  final String? id;
  final String frontContent;
  final String backContent;
  final String? frontImageFileId;
  final String? frontImageUrl;
  final String? backImageFileId;
  final String? backImageUrl;
  final String cardType;
  final List<DiagramHotspot> hotspots;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'front_content': frontContent,
    'back_content': backContent,
    'front_image_file_id': frontImageFileId,
    'front_image_url': frontImageUrl,
    'back_image_file_id': backImageFileId,
    'back_image_url': backImageUrl,
    'card_type': cardType,
    'hotspots': hotspots.map((h) => h.toJson()).toList(),
  };
}

class StudySession {
  const StudySession({
    required this.id,
    required this.timerName,
    required this.focusMinutes,
    required this.breakMinutes,
    required this.completedFocusSeconds,
    required this.completedBreaks,
    required this.status,
    this.subjectId,
    this.startedAt,
    this.endedAt,
    this.createdAt,
  });

  final String id;
  final String? subjectId;
  final String timerName;
  final int focusMinutes;
  final int breakMinutes;
  final DateTime? startedAt;
  final DateTime? endedAt;
  final int completedFocusSeconds;
  final int completedBreaks;
  final String status;
  final DateTime? createdAt;

  factory StudySession.fromJson(Map<String, dynamic> j) => StudySession(
    id: (j['id'] as String?) ?? '',
    subjectId: _optString(j['subject_id']),
    timerName: (j['timer_name'] as String?) ?? 'Sesión de estudio',
    focusMinutes: (j['focus_minutes'] as num?)?.toInt() ?? 25,
    breakMinutes: (j['break_minutes'] as num?)?.toInt() ?? 0,
    startedAt: DateTime.tryParse(j['started_at']?.toString() ?? ''),
    endedAt: DateTime.tryParse(j['ended_at']?.toString() ?? ''),
    completedFocusSeconds: (j['completed_focus_seconds'] as num?)?.toInt() ?? 0,
    completedBreaks: (j['completed_breaks'] as num?)?.toInt() ?? 0,
    status: (j['status'] as String?) ?? 'completed',
    createdAt: DateTime.tryParse(j['created_at']?.toString() ?? ''),
  );
}

class StudyUploadedImage {
  const StudyUploadedImage({
    required this.externalFileId,
    required this.fileUrl,
    this.fileName,
  });

  final String externalFileId;
  final String fileUrl;
  final String? fileName;
}

/// Enlace público inmutable devuelto al compartir un set de flashcards.
class StudyShareLink {
  const StudyShareLink({
    required this.token,
    required this.url,
    this.createdAt,
  });

  final String token;
  final String url;
  final DateTime? createdAt;
}
