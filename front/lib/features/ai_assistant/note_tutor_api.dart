import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;

import '../../core/services/api_config.dart';
import '../../core/services/authed_client.dart';
import '../../core/services/session_manager.dart';

/// Límites del tutor (5_4_3). El backend los vuelve a aplicar; aquí evitan
/// enviar peticiones que se rechazarían.
const int kNoteTutorMaxQuestionChars = 2000;

DateTime? _parseDate(Object? v) =>
    v is String ? DateTime.tryParse(v)?.toLocal() : null;

/// Conversación guardada del tutor sobre UN apunte.
class NoteTutorConversation {
  const NoteTutorConversation({
    required this.id,
    required this.noteId,
    required this.title,
    required this.messageCount,
    this.createdAt,
    this.updatedAt,
  });

  factory NoteTutorConversation.fromJson(Map<String, dynamic> json) =>
      NoteTutorConversation(
        id: json['id'] as String? ?? '',
        noteId: json['note_id'] as String? ?? '',
        title: (json['title'] as String? ?? '').trim(),
        messageCount: json['message_count'] is num
            ? (json['message_count'] as num).toInt()
            : 0,
        createdAt: _parseDate(json['created_at']),
        updatedAt: _parseDate(json['updated_at']),
      );

  final String id;
  final String noteId;
  final String title;
  final int messageCount;
  final DateTime? createdAt;
  final DateTime? updatedAt;
}

/// Mensaje guardado (`user` | `assistant`).
class NoteTutorMessage {
  const NoteTutorMessage({
    required this.id,
    required this.role,
    required this.content,
    this.createdAt,
    this.attachments = const <NoteTutorAttachmentUse>[],
  });

  factory NoteTutorMessage.fromJson(Map<String, dynamic> json) =>
      NoteTutorMessage(
        id: json['id'] as String? ?? '',
        role: json['role'] as String? ?? '',
        content: json['content'] as String? ?? '',
        createdAt: _parseDate(json['created_at']),
        attachments: (json['attachments'] is List)
            ? (json['attachments'] as List)
                  .whereType<Map>()
                  .map(
                    (e) => NoteTutorAttachmentUse.fromJson(
                      Map<String, dynamic>.from(e),
                    ),
                  )
                  .toList()
            : const <NoteTutorAttachmentUse>[],
      );

  final String id;
  final String role;
  final String content;
  final DateTime? createdAt;

  /// Respuestas del tutor: estados guardados de los archivos que usó la
  /// pregunta (incluye `not_needed` para el recuento).
  final List<NoteTutorAttachmentUse> attachments;

  /// Archivos que la pregunta necesitaba (sin los no necesarios).
  List<NoteTutorAttachmentUse> get neededAttachments =>
      attachments.where((a) => a.status != 'not_needed').toList();

  int get attachmentsNotUsed =>
      attachments.where((a) => a.status == 'not_needed').length;

  /// 2 si se leyó algún archivo; null si no hay estados guardados.
  int? get quotaCost =>
      attachments.isEmpty ? null : (attachments.any((a) => a.read) ? 2 : 1);
}

/// Una página de mensajes de una conversación, en orden cronológico.
class NoteTutorConversationDetail {
  const NoteTutorConversationDetail({
    required this.conversation,
    required this.messages,
    this.hasMoreBefore = false,
    this.beforeCursor,
  });

  final NoteTutorConversation conversation;
  final List<NoteTutorMessage> messages;

  /// Hay mensajes más antiguos: se piden con [beforeCursor].
  final bool hasMoreBefore;
  final String? beforeCursor;
}

/// Una página del historial de conversaciones.
class NoteTutorConversationPage {
  const NoteTutorConversationPage({
    required this.conversations,
    this.nextCursor,
  });

  final List<NoteTutorConversation> conversations;

  /// Siguiente página (más antiguas); null si no hay más.
  final String? nextCursor;
}

/// Cuota del tutor del usuario: límite por usuario y por hora (ventana
/// deslizante), no por conversación. Viene siempre del backend
/// (`GET /notes/:id/ai/quota`); Flutter no la calcula.
class NoteTutorQuota {
  const NoteTutorQuota({
    required this.limit,
    required this.remaining,
    this.retryAfterSeconds = 0,
    this.nextSlotSeconds = 0,
  });

  /// null si la respuesta no es coherente (nunca se muestra un valor dudoso).
  static NoteTutorQuota? tryParse(Map<String, dynamic> json) {
    final limit = json['limit'];
    final remaining = json['remaining'];
    if (limit is! num || remaining is! num) return null;
    final l = limit.toInt();
    final r = remaining.toInt();
    if (l <= 0 || r < 0 || r > l) return null;
    int secs(Object? v) => v is num && v > 0 ? v.toInt() : 0;
    return NoteTutorQuota(
      limit: l,
      remaining: r,
      retryAfterSeconds: secs(json['retry_after_seconds']),
      nextSlotSeconds: secs(json['next_slot_seconds']),
    );
  }

  final int limit;
  final int remaining;

  /// Segundos hasta poder volver a preguntar (solo si está agotada).
  final int retryAfterSeconds;

  /// Segundos hasta que se libere el próximo cupo usado (0 = ninguno usado).
  final int nextSlotSeconds;

  bool get exhausted => remaining <= 0;
}

/// Respuesta de `POST /notes/:id/ai/ask`.
class NoteTutorReply {
  const NoteTutorReply({
    required this.answer,
    required this.provider,
    required this.contextTruncated,
    required this.contextChars,
    required this.contextTotalChars,
    required this.answerTruncated,
    this.remaining,
    this.limit,
    this.conversation,
    this.replayed = false,
    this.attachments = const <NoteTutorAttachmentUse>[],
    this.attachmentsNotUsed = 0,
    this.quotaCost,
  });

  factory NoteTutorReply.fromJson(Map<String, dynamic> json) {
    int asInt(Object? v) => v is num ? v.toInt() : 0;
    return NoteTutorReply(
      answer: (json['answer'] as String? ?? '').trim(),
      provider: json['provider'] as String? ?? '',
      contextTruncated: json['context_truncated'] == true,
      contextChars: asInt(json['context_chars']),
      contextTotalChars: asInt(json['context_total_chars']),
      answerTruncated: json['answer_truncated'] == true,
      remaining: json['remaining'] is num
          ? (json['remaining'] as num).toInt()
          : null,
      limit: json['limit'] is num ? (json['limit'] as num).toInt() : null,
      conversation: json['conversation'] is Map
          ? NoteTutorConversation.fromJson(
              Map<String, dynamic>.from(json['conversation'] as Map),
            )
          : null,
      replayed: json['replayed'] == true,
      attachments: (json['attachments'] is List)
          ? (json['attachments'] as List)
                .whereType<Map>()
                .map(
                  (e) => NoteTutorAttachmentUse.fromJson(
                    Map<String, dynamic>.from(e),
                  ),
                )
                .toList()
          : const <NoteTutorAttachmentUse>[],
      attachmentsNotUsed: asInt(json['attachments_not_used']),
      quotaCost: json['quota_cost'] is num
          ? (json['quota_cost'] as num).toInt()
          : null,
    );
  }

  final String answer;
  final String provider;
  final bool contextTruncated;
  final int contextChars;
  final int contextTotalChars;
  final bool answerTruncated;
  final int? remaining;

  /// Preguntas por hora por usuario (junto a [remaining]).
  final int? limit;

  /// Conversación (nueva o existente) en la que quedó guardado el intercambio.
  final NoteTutorConversation? conversation;

  /// El intercambio ya estaba guardado (reintento con la misma clave).
  final bool replayed;

  /// Adjuntos que la pregunta necesitaba y qué pasó con cada uno.
  final List<NoteTutorAttachmentUse> attachments;

  /// Adjuntos del apunte que no hacían falta para esta pregunta.
  final int attachmentsNotUsed;

  /// Unidades de cuota consumidas (1, o 2 si se leyeron adjuntos).
  final int? quotaCost;
}

/// Qué pasó con un adjunto del apunte en una pregunta (lo decide Notes).
class NoteTutorAttachmentUse {
  const NoteTutorAttachmentUse({
    required this.id,
    required this.label,
    required this.name,
    required this.mimeType,
    required this.status,
    this.reason,
    this.pages,
  });

  factory NoteTutorAttachmentUse.fromJson(Map<String, dynamic> json) {
    return NoteTutorAttachmentUse(
      id: json['id'] as String? ?? '',
      label: json['label'] as String? ?? '',
      name: json['name'] as String? ?? '',
      mimeType: json['mime_type'] as String? ?? '',
      status: json['status'] as String? ?? '',
      reason: json['reason'] as String?,
      pages: json['pages'] is num ? (json['pages'] as num).toInt() : null,
    );
  }

  final String id;
  final String label;
  final String name;
  final String mimeType;

  /// read | unreadable | too_large | too_many_pages | limit_exceeded |
  /// unsupported | not_sent_no_consent | not_sent_declined |
  /// not_sent_unavailable
  final String status;
  final String? reason;
  final int? pages;

  bool get read => status == 'read';

  /// No se pudo procesar (dañado, inaccesible, formato).
  bool get failed => status == 'unreadable' || status == 'unsupported';

  /// No se envió por límites de tamaño, páginas o cantidad.
  bool get overLimit =>
      status == 'too_large' ||
      status == 'too_many_pages' ||
      status == 'limit_exceeded';
}

/// Adjunto que el usuario puede elegir (aclaración / consentimiento).
class NoteTutorAttachmentOption {
  const NoteTutorAttachmentOption({
    required this.id,
    required this.label,
    required this.name,
    required this.mimeType,
  });

  factory NoteTutorAttachmentOption.fromJson(Map<String, dynamic> json) {
    return NoteTutorAttachmentOption(
      id: json['id'] as String? ?? '',
      label: json['label'] as String? ?? '',
      name: json['name'] as String? ?? '',
      mimeType: json['mime_type'] as String? ?? '',
    );
  }

  final String id;
  final String label;
  final String name;
  final String mimeType;
}

List<NoteTutorAttachmentOption> _optionsFrom(Object? raw) {
  if (raw is! List) return const <NoteTutorAttachmentOption>[];
  return raw
      .whereType<Map>()
      .map(
        (e) => NoteTutorAttachmentOption.fromJson(Map<String, dynamic>.from(e)),
      )
      .where((o) => o.id.isNotEmpty)
      .toList();
}

/// `POST /notes/:id/ai/attachments/preview`: qué adjuntos usaría una
/// pregunta, sin descargarlos ni llamar a la IA (la decisión final la toma
/// Notes al preguntar).
class NoteTutorAttachmentPreview {
  const NoteTutorAttachmentPreview({
    required this.available,
    required this.selected,
    required this.needsClarification,
    required this.options,
    required this.featureAvailable,
    required this.consentGranted,
    required this.consentVersion,
    required this.quotaCost,
    this.reason = '',
  });

  factory NoteTutorAttachmentPreview.fromJson(Map<String, dynamic> json) {
    return NoteTutorAttachmentPreview(
      available: json['available'] is num
          ? (json['available'] as num).toInt()
          : 0,
      selected: _optionsFrom(json['selected']),
      needsClarification: json['needs_clarification'] == true,
      options: _optionsFrom(json['options']),
      featureAvailable: json['feature_available'] == true,
      consentGranted: json['consent_granted'] == true,
      consentVersion: json['consent_version'] as String? ?? '',
      quotaCost: json['quota_cost'] is num
          ? (json['quota_cost'] as num).toInt()
          : 1,
      reason: json['reason'] as String? ?? '',
    );
  }

  final int available;
  final List<NoteTutorAttachmentOption> selected;
  final bool needsClarification;
  final List<NoteTutorAttachmentOption> options;
  final bool featureAvailable;
  final bool consentGranted;
  final String consentVersion;
  final int quotaCost;

  /// Por qué se eligieron (o se pide elegir) archivos: `explicit`,
  /// `follow_up` (continúa con archivos ya leídos en la conversación) o
  /// `maybe_in_files` (el dato no está en el texto del apunte).
  final String reason;
}

/// `GET /notes/:id/ai/attachments/status`: adjuntos del apunte y estado del
/// consentimiento (para pedirlo al abrir el tutor). Sin IA ni Drive.
class NoteTutorAttachmentStatus {
  const NoteTutorAttachmentStatus({
    required this.available,
    required this.featureAvailable,
    required this.consentGranted,
    required this.consentVersion,
  });

  factory NoteTutorAttachmentStatus.fromJson(Map<String, dynamic> json) {
    return NoteTutorAttachmentStatus(
      available: json['available'] is num
          ? (json['available'] as num).toInt()
          : 0,
      featureAvailable: json['feature_available'] == true,
      consentGranted: json['consent_granted'] == true,
      consentVersion: json['consent_version'] as String? ?? '',
    );
  }

  final int available;
  final bool featureAvailable;
  final bool consentGranted;
  final String consentVersion;
}

/// Consentimiento (por usuario, en el backend) para enviar PDF e imágenes
/// de los apuntes a Google Gemini.
class NoteTutorConsent {
  const NoteTutorConsent({
    required this.available,
    required this.granted,
    required this.version,
  });

  factory NoteTutorConsent.fromJson(Map<String, dynamic> json) {
    return NoteTutorConsent(
      available: json['available'] == true,
      granted: json['granted'] == true,
      version: json['version'] as String? ?? '',
    );
  }

  final bool available;
  final bool granted;
  final String version;
}

/// Error del tutor con un mensaje apto para el usuario (sin detalles internos).
class NoteTutorException implements Exception {
  NoteTutorException(
    this.message, {
    this.statusCode,
    this.code,
    this.retryable = true,
    this.retryAfterSeconds,
    this.details = const <String, dynamic>{},
  });

  /// Copia con los datos extra del error (candidatos, versión del aviso…).
  NoteTutorException withDetails(Map<String, dynamic> details) =>
      NoteTutorException(
        message,
        statusCode: statusCode,
        code: code,
        retryable: retryable,
        retryAfterSeconds: retryAfterSeconds,
        details: details,
      );

  final String message;
  final int? statusCode;
  final String? code;

  /// false cuando reintentar no puede funcionar (apunte inexistente, sin
  /// permiso, eliminado, vacío o sesión vencida).
  final bool retryable;
  final int? retryAfterSeconds;
  final Map<String, dynamic> details;

  /// Archivos entre los que elegir (aclaración) o que se enviarían
  /// (consentimiento).
  List<NoteTutorAttachmentOption> get attachmentOptions =>
      _optionsFrom(details['options'] ?? details['attachments']);

  @override
  String toString() => 'NoteTutorException[$code:$statusCode] $message';
}

/// Mensaje amigable por código/estado del backend de Notes.
NoteTutorException noteTutorErrorFor(
  int status,
  String? code,
  String? serverMessage, {
  int? retryAfterSeconds,
}) {
  switch (code) {
    case 'question_required':
    case 'question_too_long':
      return NoteTutorException(
        serverMessage ?? 'Revisa tu pregunta.',
        statusCode: status,
        code: code,
      );
    case 'rate_limited':
      return NoteTutorException(
        serverMessage ??
            'Alcanzaste el límite de preguntas por hora al tutor de IA.',
        statusCode: status,
        code: code,
        retryAfterSeconds: retryAfterSeconds,
      );
    case 'ai_timeout':
      return NoteTutorException(
        'El tutor tardó demasiado en responder. Puedes reintentar.',
        statusCode: status,
        code: code,
      );
    case 'ai_overloaded':
      return NoteTutorException(
        'Gemini está recibiendo muchas solicitudes en este momento. Espera unos segundos y vuelve a intentarlo.',
        statusCode: status,
        code: code,
      );
    case 'ai_unavailable':
      return NoteTutorException(
        'El tutor de IA no está disponible en este momento. Inténtalo en unos minutos.',
        statusCode: status,
        code: code,
      );
    case 'ai_provider_error':
      return NoteTutorException(
        'El tutor no pudo generar una respuesta. Reintenta o reformula tu pregunta.',
        statusCode: status,
        code: code,
      );
    case 'conversation_not_found':
      return NoteTutorException(
        'Esta conversación ya no existe.',
        statusCode: status,
        code: code,
        retryable: false,
      );
    case 'conversation_busy':
      return NoteTutorException(
        'El tutor todavía está respondiendo tu pregunta anterior. Espera unos segundos y reintenta.',
        statusCode: status,
        code: code,
      );
    case 'ai_history_unavailable':
      return NoteTutorException(
        'El historial del tutor no está disponible en este momento. Inténtalo más tarde.',
        statusCode: status,
        code: code,
      );
    case 'ai_history_save_failed':
      return NoteTutorException(
        'La respuesta no se pudo guardar en el historial. Inténtalo de nuevo.',
        statusCode: status,
        code: code,
      );
    case 'note_empty':
      return NoteTutorException(
        'Este apunte no tiene contenido para consultar.',
        statusCode: status,
        code: code,
        retryable: false,
      );
    case 'note_unavailable':
      return NoteTutorException(
        'El contenido del apunte no está disponible en Google Drive en este momento.',
        statusCode: status,
        code: code,
      );
    case 'note_deleted':
      return NoteTutorException(
        'Apunte no disponible: su autor lo eliminó.',
        statusCode: status,
        code: code,
        retryable: false,
      );
    case 'attachment_consent_required':
    case 'attachment_clarification_required':
    case 'consent_version_outdated':
      return NoteTutorException(
        serverMessage ?? 'Revisa los archivos del apunte.',
        statusCode: status,
        code: code,
      );
    case 'invalid_attachment':
      return NoteTutorException(
        'Uno de los archivos elegidos ya no pertenece a este apunte.',
        statusCode: status,
        code: code,
      );
    case 'ai_attachments_unavailable':
      return NoteTutorException(
        'La lectura de PDF e imágenes no está disponible en este momento.',
        statusCode: status,
        code: code,
      );
    case 'payload_too_large':
      return NoteTutorException(
        'La conversación es demasiado extensa. Empieza una conversación nueva.',
        statusCode: status,
        code: code,
        retryable: false,
      );
  }
  switch (status) {
    case 401:
      return NoteTutorException(
        'Tu sesión venció. Vuelve a iniciar sesión.',
        statusCode: status,
        code: code ?? 'unauthorized',
        retryable: false,
      );
    case 403:
      return NoteTutorException(
        'Conecta o renueva tu Google Drive para continuar.',
        statusCode: status,
        code: code,
      );
    case 404:
      return NoteTutorException(
        'Este apunte no existe o no tienes permiso para consultarlo.',
        statusCode: status,
        code: code,
        retryable: false,
      );
    case 410:
      return NoteTutorException(
        'Apunte no disponible: su autor lo eliminó.',
        statusCode: status,
        code: code,
        retryable: false,
      );
    case 502:
      return NoteTutorException(
        'No pudimos leer el apunte desde Google Drive. Inténtalo de nuevo.',
        statusCode: status,
        code: code,
      );
  }
  return NoteTutorException(
    'No se pudo consultar al tutor de IA. Inténtalo de nuevo.',
    statusCode: status,
    code: code,
  );
}

/// Genera una clave de idempotencia (UUID v4) para una pregunta. Se reutiliza
/// al reintentar la MISMA pregunta: el servidor devuelve el intercambio ya
/// guardado en vez de volver a consultar a la IA.
String newNoteTutorRequestId([Random? random]) {
  final r = random ?? Random.secure();
  final b = List<int>.generate(16, (_) => r.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  String hex(int i) => b[i].toRadixString(16).padLeft(2, '0');
  final h = List<String>.generate(16, hex).join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-'
      '${h.substring(16, 20)}-${h.substring(20)}';
}

/// Cliente del tutor de IA de un apunte.
///
/// Habla con **Notes** (no con el servicio de IA): Notes comprueba permisos,
/// lee el apunte guardado en Drive, arma el contexto con el historial guardado
/// de la conversación, consulta a la IA y guarda el intercambio. El cliente
/// nunca envía el contenido del apunte ni el historial.
class NoteTutorApi {
  NoteTutorApi({http.Client? client, String? baseUrl})
    : _client = client ?? http.Client(),
      _baseUrl = baseUrl ?? notesApiBaseUrl;

  final http.Client _client;
  final String _baseUrl;

  /// La IA puede tardar: Drive (≤15 s) + IA (≤42 s).
  static const Duration timeout = Duration(seconds: 75);

  /// Operaciones de historial (sin IA).
  static const Duration historyTimeout = Duration(seconds: 20);

  void dispose() => _client.close();

  String _notePath(String noteId) =>
      '$_baseUrl/notes/${Uri.encodeComponent(noteId)}/ai';

  Future<http.Response> _send(
    String method,
    Uri uri, {
    String? body,
    Map<String, String> extraHeaders = const <String, String>{},
    Duration? limit,
  }) async {
    try {
      return await AuthedHttp.run(() {
        final token = SessionManager.token;
        if (token == null || token.isEmpty) {
          throw NoteTutorException(
            'Inicia sesión para usar el tutor de IA.',
            code: 'no_session',
            retryable: false,
          );
        }
        final headers = <String, String>{
          'Accept': 'application/json',
          'Authorization': 'Bearer $token',
          if (body != null) 'Content-Type': 'application/json',
          ...extraHeaders,
        };
        final Future<http.Response> f;
        switch (method) {
          case 'POST':
            f = _client.post(uri, headers: headers, body: body);
          case 'PUT':
            f = _client.put(uri, headers: headers, body: body);
          case 'DELETE':
            f = _client.delete(uri, headers: headers);
          default:
            f = _client.get(uri, headers: headers);
        }
        return f.timeout(limit ?? historyTimeout);
      });
    } on NoteTutorException {
      rethrow;
    } on TimeoutException {
      throw NoteTutorException(
        'El tutor tardó demasiado en responder. Puedes reintentar.',
        code: 'client_timeout',
      );
    } catch (_) {
      throw NoteTutorException(
        'Sin conexión con el servidor. Revisa tu conexión e inténtalo de nuevo.',
        statusCode: -1,
        code: 'network_error',
      );
    }
  }

  NoteTutorException _error(http.Response res) {
    String? code;
    String? message;
    int? retryAfter;
    var details = const <String, dynamic>{};
    try {
      final json = jsonDecode(utf8.decode(res.bodyBytes));
      final err = json is Map ? json['error'] : null;
      if (err is Map) {
        details = Map<String, dynamic>.from(err);
        code = err['code']?.toString();
        message = err['message']?.toString();
        final ra = err['retry_after_seconds'];
        if (ra is num) retryAfter = ra.toInt();
      }
    } catch (_) {}
    retryAfter ??= int.tryParse(res.headers['retry-after'] ?? '');
    return noteTutorErrorFor(
      res.statusCode,
      code,
      message,
      retryAfterSeconds: retryAfter,
    ).withDetails(details);
  }

  Map<String, dynamic>? _json(http.Response res) {
    try {
      final json = jsonDecode(utf8.decode(res.bodyBytes));
      if (json is Map) return Map<String, dynamic>.from(json);
    } catch (_) {}
    return null;
  }

  /// `POST /notes/:id/ai/ask`. Sin [conversationId] crea una conversación
  /// nueva con esta primera pregunta. [requestId] (X-Idempotency-Key) debe
  /// reutilizarse al reintentar la misma pregunta.
  Future<NoteTutorReply> ask({
    required String noteId,
    required String question,
    String? conversationId,
    String? requestId,
    List<String>? attachmentIds,
    bool textOnly = false,
  }) async {
    final res = await _send(
      'POST',
      Uri.parse('${_notePath(noteId)}/ask'),
      body: jsonEncode(<String, dynamic>{
        'question': question.trim(),
        if (conversationId != null && conversationId.isNotEmpty)
          'conversation_id': conversationId,
        // Solo identificadores: Notes los valida y lee los archivos él mismo.
        if (attachmentIds != null && attachmentIds.isNotEmpty)
          'attachment_ids': attachmentIds,
        if (textOnly) 'attachments_mode': 'text_only',
      }),
      extraHeaders: <String, String>{
        if (requestId != null && requestId.isNotEmpty)
          'X-Idempotency-Key': requestId,
      },
      limit: timeout,
    );
    if (res.statusCode == 200) {
      final json = _json(res);
      if (json != null) {
        final reply = NoteTutorReply.fromJson(json);
        if (reply.answer.isNotEmpty) return reply;
      }
      throw NoteTutorException(
        'El tutor no pudo generar una respuesta. Reintenta o reformula tu pregunta.',
        statusCode: res.statusCode,
        code: 'invalid_response',
      );
    }
    throw _error(res);
  }

  /// Adjuntos del apunte y consentimiento del usuario (al abrir el tutor).
  Future<NoteTutorAttachmentStatus> getAttachmentStatus(String noteId) async {
    final res = await _send(
      'GET',
      Uri.parse('${_notePath(noteId)}/attachments/status'),
    );
    if (res.statusCode != 200) throw _error(res);
    final json = _json(res);
    if (json == null) {
      throw NoteTutorException(
        'No se pudo revisar los archivos del apunte.',
        statusCode: res.statusCode,
        code: 'invalid_response',
      );
    }
    return NoteTutorAttachmentStatus.fromJson(json);
  }

  /// Qué adjuntos usaría [question] (sin IA ni cuota).
  /// [conversationId]: la selección es contextual (usa los archivos ya
  /// leídos en esa conversación).
  Future<NoteTutorAttachmentPreview> previewAttachments(
    String noteId,
    String question, {
    String? conversationId,
  }) async {
    final res = await _send(
      'POST',
      Uri.parse('${_notePath(noteId)}/attachments/preview'),
      body: jsonEncode(<String, dynamic>{
        'question': question.trim(),
        if (conversationId != null && conversationId.isNotEmpty)
          'conversation_id': conversationId,
      }),
    );
    if (res.statusCode != 200) throw _error(res);
    final json = _json(res);
    if (json == null) {
      throw NoteTutorException(
        'No se pudo revisar los archivos del apunte.',
        statusCode: res.statusCode,
        code: 'invalid_response',
      );
    }
    return NoteTutorAttachmentPreview.fromJson(json);
  }

  Uri get _consentUri => Uri.parse('$_baseUrl/notes/ai/attachment-consent');

  Future<NoteTutorConsent> _consentCall(String method, {Object? body}) async {
    final res = await _send(
      method,
      _consentUri,
      body: body == null ? null : jsonEncode(body),
    );
    if (res.statusCode != 200) throw _error(res);
    final json = _json(res);
    if (json == null) {
      throw NoteTutorException(
        'No se pudo consultar la autorización de archivos.',
        statusCode: res.statusCode,
        code: 'invalid_response',
      );
    }
    return NoteTutorConsent.fromJson(json);
  }

  /// Estado del consentimiento para enviar PDF e imágenes a Gemini.
  Future<NoteTutorConsent> getConsent() => _consentCall('GET');

  /// Acepta la versión [version] del aviso mostrado.
  Future<NoteTutorConsent> grantConsent(String version) =>
      _consentCall('PUT', body: <String, dynamic>{'version': version});

  /// Revoca el consentimiento: no se envían más archivos.
  Future<NoteTutorConsent> revokeConsent() => _consentCall('DELETE');

  /// `GET /notes/:id/ai/quota`: preguntas disponibles del usuario (no
  /// consume cupo ni llama a Gemini).
  Future<NoteTutorQuota> getQuota(String noteId) async {
    final res = await _send('GET', Uri.parse('${_notePath(noteId)}/quota'));
    if (res.statusCode != 200) throw _error(res);
    final json = _json(res);
    final quota = json == null ? null : NoteTutorQuota.tryParse(json);
    if (quota == null) {
      throw NoteTutorException(
        'No se pudo consultar la cuota del tutor.',
        statusCode: res.statusCode,
        code: 'invalid_response',
      );
    }
    return quota;
  }

  /// `GET /notes/:id/ai/conversations`: una página del historial del usuario
  /// en el apunte, por última actividad.
  Future<NoteTutorConversationPage> listConversations(
    String noteId, {
    String? cursor,
    int? limit,
  }) async {
    final query = <String, String>{
      if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      if (limit != null) 'limit': '$limit',
    };
    final uri = Uri.parse(
      '${_notePath(noteId)}/conversations',
    ).replace(queryParameters: query.isEmpty ? null : query);
    final res = await _send('GET', uri);
    if (res.statusCode != 200) throw _error(res);
    final json = _json(res);
    final items = json?['conversations'];
    if (items is! List) {
      throw NoteTutorException(
        'No se pudo cargar el historial del tutor.',
        statusCode: res.statusCode,
        code: 'invalid_response',
      );
    }
    final next = json?['next_cursor'];
    return NoteTutorConversationPage(
      conversations: items
          .whereType<Map>()
          .map(
            (e) => NoteTutorConversation.fromJson(Map<String, dynamic>.from(e)),
          )
          .toList(),
      nextCursor: next is String && next.isNotEmpty ? next : null,
    );
  }

  /// `GET /notes/:id/ai/conversations/:conversationId`: los mensajes más
  /// recientes o, con [before], los anteriores.
  Future<NoteTutorConversationDetail> getConversation(
    String noteId,
    String conversationId, {
    String? before,
  }) async {
    var uri = Uri.parse(
      '${_notePath(noteId)}/conversations/${Uri.encodeComponent(conversationId)}',
    );
    if (before != null && before.isNotEmpty) {
      uri = uri.replace(queryParameters: <String, String>{'before': before});
    }
    final res = await _send('GET', uri);
    if (res.statusCode != 200) throw _error(res);
    final json = _json(res);
    final conv = json?['conversation'];
    final msgs = json?['messages'];
    if (conv is! Map || msgs is! List) {
      throw NoteTutorException(
        'No se pudo recuperar la conversación.',
        statusCode: res.statusCode,
        code: 'invalid_response',
      );
    }
    final cursor = json?['before_cursor'];
    return NoteTutorConversationDetail(
      conversation: NoteTutorConversation.fromJson(
        Map<String, dynamic>.from(conv),
      ),
      messages: msgs
          .whereType<Map>()
          .map((e) => NoteTutorMessage.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      hasMoreBefore: json?['has_more_before'] == true,
      beforeCursor: cursor is String && cursor.isNotEmpty ? cursor : null,
    );
  }

  /// `DELETE /notes/:id/ai/conversations/:conversationId` (204).
  Future<void> deleteConversation(String noteId, String conversationId) async {
    final res = await _send(
      'DELETE',
      Uri.parse(
        '${_notePath(noteId)}/conversations/${Uri.encodeComponent(conversationId)}',
      ),
    );
    if (res.statusCode == 204 || res.statusCode == 200) return;
    throw _error(res);
  }
}
