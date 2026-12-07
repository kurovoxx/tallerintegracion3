import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../core/services/api_config.dart';
import '../../core/services/authed_client.dart';
import '../../core/services/session_manager.dart';

/// Límites del tutor (5_4_3). El backend los vuelve a aplicar; aquí evitan
/// enviar peticiones que se rechazarían.
const int kNoteTutorMaxQuestionChars = 2000;
const int kNoteTutorMaxHistoryTurns = 10;
const int kNoteTutorMaxAnswerCharsInHistory = 8000;

/// Mensaje previo de la conversación (`user` | `assistant`).
class NoteTutorTurn {
  const NoteTutorTurn({required this.role, required this.content});

  final String role;
  final String content;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'role': role,
    'content': content,
  };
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
    );
  }

  final String answer;
  final String provider;
  final bool contextTruncated;
  final int contextChars;
  final int contextTotalChars;
  final bool answerTruncated;
  final int? remaining;
}

/// Error del tutor con un mensaje apto para el usuario (sin detalles internos).
class NoteTutorException implements Exception {
  NoteTutorException(
    this.message, {
    this.statusCode,
    this.code,
    this.retryable = true,
    this.retryAfterSeconds,
  });

  final String message;
  final int? statusCode;
  final String? code;

  /// false cuando reintentar no puede funcionar (apunte inexistente, sin
  /// permiso, eliminado, vacío o sesión vencida).
  final bool retryable;
  final int? retryAfterSeconds;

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

/// Recorta el historial a los últimos [kNoteTutorMaxHistoryTurns]
/// intercambios y acota las respuestas largas (el backend hace lo mismo).
List<NoteTutorTurn> trimNoteTutorHistory(List<NoteTutorTurn> history) {
  final max = kNoteTutorMaxHistoryTurns * 2;
  final recent = history.length > max
      ? history.sublist(history.length - max)
      : history;
  return recent.map((t) {
    if (t.role == 'assistant' &&
        t.content.length > kNoteTutorMaxAnswerCharsInHistory) {
      return NoteTutorTurn(
        role: t.role,
        content:
            '${t.content.substring(0, kNoteTutorMaxAnswerCharsInHistory)}…',
      );
    }
    return t;
  }).toList();
}

/// Cliente del tutor de IA de un apunte.
///
/// Habla con **Notes** (no con el servicio de IA): Notes comprueba permisos,
/// lee el apunte guardado en Drive y consulta a la IA. El cliente nunca envía
/// el contenido del apunte, solo la pregunta y el historial de esta sesión.
class NoteTutorApi {
  NoteTutorApi({http.Client? client, String? baseUrl})
    : _client = client ?? http.Client(),
      _baseUrl = baseUrl ?? notesApiBaseUrl;

  final http.Client _client;
  final String _baseUrl;

  /// La IA puede tardar: Drive (≤15 s) + proveedor (≤45 s).
  static const Duration timeout = Duration(seconds: 75);

  void dispose() => _client.close();

  Future<NoteTutorReply> ask({
    required String noteId,
    required String question,
    List<NoteTutorTurn> history = const <NoteTutorTurn>[],
  }) async {
    final body = jsonEncode(<String, dynamic>{
      'question': question.trim(),
      'history': trimNoteTutorHistory(history).map((t) => t.toJson()).toList(),
    });
    final uri = Uri.parse(
      '$_baseUrl/notes/${Uri.encodeComponent(noteId)}/ai/ask',
    );
    http.Response res;
    try {
      res = await AuthedHttp.run(() {
        final token = SessionManager.token;
        if (token == null || token.isEmpty) {
          throw NoteTutorException(
            'Inicia sesión para usar el tutor de IA.',
            code: 'no_session',
            retryable: false,
          );
        }
        return _client
            .post(
              uri,
              headers: <String, String>{
                'Content-Type': 'application/json',
                'Accept': 'application/json',
                'Authorization': 'Bearer $token',
              },
              body: body,
            )
            .timeout(timeout);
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

    if (res.statusCode == 200) {
      try {
        final json = jsonDecode(utf8.decode(res.bodyBytes));
        if (json is Map) {
          final reply = NoteTutorReply.fromJson(
            Map<String, dynamic>.from(json),
          );
          if (reply.answer.isNotEmpty) return reply;
        }
      } catch (_) {}
      throw NoteTutorException(
        'El tutor no pudo generar una respuesta. Reintenta o reformula tu pregunta.',
        statusCode: res.statusCode,
        code: 'invalid_response',
      );
    }

    String? code;
    String? message;
    int? retryAfter;
    try {
      final json = jsonDecode(utf8.decode(res.bodyBytes));
      final err = json is Map ? json['error'] : null;
      if (err is Map) {
        code = err['code']?.toString();
        message = err['message']?.toString();
        final ra = err['retry_after_seconds'];
        if (ra is num) retryAfter = ra.toInt();
      }
    } catch (_) {}
    retryAfter ??= int.tryParse(res.headers['retry-after'] ?? '');
    throw noteTutorErrorFor(
      res.statusCode,
      code,
      message,
      retryAfterSeconds: retryAfter,
    );
  }
}
