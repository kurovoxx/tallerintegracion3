import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../../core/services/api_config.dart';
import '../../core/services/authed_client.dart';
import '../../core/services/session_manager.dart';
import '../notes/note_file_picker.dart';
import 'study_models.dart';

class StudyApiException implements Exception {
  StudyApiException(this.message, {this.statusCode, this.code});

  final String message;
  final int? statusCode;
  final String? code;

  @override
  String toString() => message;
}

class StudyApi {
  StudyApi({http.Client? client, String? baseUrl})
    : _client = client ?? http.Client(),
      _baseUrl = baseUrl ?? notesApiBaseUrl;

  final http.Client _client;
  final String _baseUrl;

  Map<String, String> _headers({bool json = false}) {
    final token = SessionManager.token;
    if (token == null || token.isEmpty) {
      throw StudyApiException(
        'No hay sesión. Inicia sesión para usar la Zona de estudio.',
        code: 'no_session',
      );
    }
    return <String, String>{
      if (json) 'Content-Type': 'application/json',
      'Accept': 'application/json',
      'Authorization': 'Bearer $token',
    };
  }

  StudyApiException _toError(http.Response res, String fallback) {
    String message = fallback;
    String? code;
    try {
      if (res.bodyBytes.isNotEmpty) {
        final body = jsonDecode(utf8.decode(res.bodyBytes));
        if (body is Map) {
          final err = body['error'];
          if (err is Map) {
            code = err['code']?.toString();
            message = err['message']?.toString() ?? message;
          } else if (body['message'] is String) {
            message = body['message'] as String;
          }
        }
      }
    } catch (_) {}
    if (res.statusCode == 401) {
      message = 'Tu sesión venció. Vuelve a iniciar sesión.';
      code ??= 'unauthorized';
    } else if (res.statusCode == 403) {
      message = message == fallback
          ? 'Conecta tu Google Drive para guardar imágenes.'
          : message;
    }
    return StudyApiException(message, statusCode: res.statusCode, code: code);
  }

  dynamic _decode(http.Response res, String fallback) {
    if (res.bodyBytes.isEmpty) return null;
    try {
      return jsonDecode(utf8.decode(res.bodyBytes));
    } catch (_) {
      throw _toError(res, 'Respuesta inesperada del servidor.');
    }
  }

  // ------------------------------ Timers ------------------------------

  Future<List<StudyTimer>> listTimers() async {
    final res = await AuthedHttp.run(
      () => _client
          .get(Uri.parse('$_baseUrl/study/timers'), headers: _headers())
          .timeout(const Duration(seconds: 10)),
    );
    if (res.statusCode != 200) {
      throw _toError(res, 'No se pudieron cargar los temporizadores.');
    }
    final body = _decode(res, '');
    final list = body is Map ? body['timers'] : null;
    if (list is! List) {
      throw StudyApiException('Respuesta inesperada del servidor.');
    }
    return list
        .whereType<Map>()
        .map((e) => StudyTimer.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<StudyTimer> createTimer({
    required String name,
    required int focusMinutes,
    required int breakMinutes,
  }) async {
    final res = await AuthedHttp.run(
      () => _client
          .post(
            Uri.parse('$_baseUrl/study/timers'),
            headers: _headers(json: true),
            body: jsonEncode(<String, dynamic>{
              'name': name.trim(),
              'focus_minutes': focusMinutes,
              'break_minutes': breakMinutes,
            }),
          )
          .timeout(const Duration(seconds: 10)),
    );
    if (res.statusCode != 201) {
      throw _toError(res, 'No se pudo crear el temporizador.');
    }
    return StudyTimer.fromJson(
      Map<String, dynamic>.from(_decode(res, '') as Map),
    );
  }

  Future<StudyTimer> updateTimer({
    required String id,
    required String name,
    required int focusMinutes,
    required int breakMinutes,
  }) async {
    final res = await AuthedHttp.run(
      () => _client
          .patch(
            Uri.parse('$_baseUrl/study/timers/$id'),
            headers: _headers(json: true),
            body: jsonEncode(<String, dynamic>{
              'name': name.trim(),
              'focus_minutes': focusMinutes,
              'break_minutes': breakMinutes,
            }),
          )
          .timeout(const Duration(seconds: 10)),
    );
    if (res.statusCode != 200) {
      throw _toError(res, 'No se pudo actualizar el temporizador.');
    }
    return StudyTimer.fromJson(
      Map<String, dynamic>.from(_decode(res, '') as Map),
    );
  }

  Future<void> deleteTimer(String id) async {
    final res = await AuthedHttp.run(
      () => _client
          .delete(Uri.parse('$_baseUrl/study/timers/$id'), headers: _headers())
          .timeout(const Duration(seconds: 10)),
    );
    if (res.statusCode != 204) {
      throw _toError(res, 'No se pudo eliminar el temporizador.');
    }
  }

  // ------------------------------- Sets -------------------------------

  Future<List<StudySet>> listSets({
    String? subjectId,
    String query = '',
  }) async {
    final params = <String, String>{
      if ((subjectId ?? '').trim().isNotEmpty) 'subject_id': subjectId!.trim(),
      if (query.trim().isNotEmpty) 'q': query.trim(),
    };
    final uri = Uri.parse(
      '$_baseUrl/study/sets',
    ).replace(queryParameters: params.isEmpty ? null : params);
    final res = await AuthedHttp.run(
      () => _client
          .get(uri, headers: _headers())
          .timeout(const Duration(seconds: 10)),
    );
    if (res.statusCode != 200) {
      throw _toError(res, 'No se pudieron cargar los sets de flashcards.');
    }
    final body = _decode(res, '');
    final list = body is Map ? body['sets'] : null;
    if (list is! List) {
      throw StudyApiException('Respuesta inesperada del servidor.');
    }
    return list
        .whereType<Map>()
        .map((e) => StudySet.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<StudySet> getSet(String id) async {
    final res = await AuthedHttp.run(
      () => _client
          .get(Uri.parse('$_baseUrl/study/sets/$id'), headers: _headers())
          .timeout(const Duration(seconds: 10)),
    );
    if (res.statusCode != 200) {
      throw _toError(res, 'No se pudo cargar el set.');
    }
    return StudySet.fromJson(
      Map<String, dynamic>.from(_decode(res, '') as Map),
    );
  }

  Future<StudySet> saveSet({
    String? id,
    required String name,
    String? subjectId,
    required List<StudyCardInput> cards,
  }) async {
    final payload = jsonEncode(<String, dynamic>{
      'name': name.trim(),
      'subject_id': (subjectId ?? '').trim().isEmpty ? null : subjectId,
      'cards': cards.map((c) => c.toJson()).toList(),
    });
    final res = await AuthedHttp.run(() {
      if (id == null || id.isEmpty) {
        return _client
            .post(
              Uri.parse('$_baseUrl/study/sets'),
              headers: _headers(json: true),
              body: payload,
            )
            .timeout(const Duration(seconds: 20));
      }
      return _client
          .put(
            Uri.parse('$_baseUrl/study/sets/$id'),
            headers: _headers(json: true),
            body: payload,
          )
          .timeout(const Duration(seconds: 20));
    });
    if (res.statusCode != 201 && res.statusCode != 200) {
      throw _toError(res, 'No se pudo guardar el set de flashcards.');
    }
    return StudySet.fromJson(
      Map<String, dynamic>.from(_decode(res, '') as Map),
    );
  }

  Future<void> deleteSet(String id) async {
    final res = await AuthedHttp.run(
      () => _client
          .delete(Uri.parse('$_baseUrl/study/sets/$id'), headers: _headers())
          .timeout(const Duration(seconds: 10)),
    );
    if (res.statusCode != 204) {
      throw _toError(res, 'No se pudo eliminar el set.');
    }
  }

  // POST /study/sets/:id/share-link -> 201 {token, url, created_at}.
  Future<StudyShareLink> createShareLink(String setId) async {
    final sid = setId.trim();
    if (sid.isEmpty) {
      throw StudyApiException('setId requerido.', code: 'invalid_args');
    }
    final res = await AuthedHttp.run(
      () => _client
          .post(
            Uri.parse('$_baseUrl/study/sets/$sid/share-link'),
            headers: _headers(json: true),
            body: '{}',
          )
          // Puede tardar si el set tiene varias imágenes que embeder desde Drive.
          .timeout(const Duration(seconds: 60)),
    );
    if (res.statusCode != 201) {
      throw _toError(res, 'No se pudo crear el enlace público.');
    }
    final body = _decode(res, '');
    if (body is! Map) {
      throw StudyApiException('Respuesta inesperada del servidor.');
    }
    final token = (body['token'] as String?)?.trim() ?? '';
    if (token.isEmpty) {
      throw StudyApiException(
        'El backend no devolvió el token del enlace.',
        statusCode: res.statusCode,
        code: 'missing_public_token',
      );
    }
    return StudyShareLink(
      token: token,
      url: (body['url'] as String?)?.trim() ?? '',
      createdAt: DateTime.tryParse(body['created_at']?.toString() ?? ''),
    );
  }

  Future<List<StudyCard>> getQueue(String setId, {int limit = 20}) async {
    final res = await AuthedHttp.run(
      () => _client
          .get(
            Uri.parse('$_baseUrl/study/sets/$setId/queue?limit=$limit'),
            headers: _headers(),
          )
          .timeout(const Duration(seconds: 15)),
    );
    if (res.statusCode != 200) {
      throw _toError(res, 'No se pudo cargar la cola de repaso.');
    }
    final body = _decode(res, '');
    final list = body is Map ? body['cards'] : null;
    if (list is! List) {
      throw StudyApiException('Respuesta inesperada del servidor.');
    }
    return list
        .whereType<Map>()
        .map((e) => StudyCard.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<StudyCard> reviewCard(String cardId, String rating) async {
    final res = await AuthedHttp.run(
      () => _client
          .post(
            Uri.parse('$_baseUrl/study/cards/$cardId/review'),
            headers: _headers(json: true),
            body: jsonEncode(<String, dynamic>{'rating': rating}),
          )
          .timeout(const Duration(seconds: 10)),
    );
    if (res.statusCode != 200) {
      throw _toError(res, 'No se pudo guardar el repaso.');
    }
    return StudyCard.fromJson(
      Map<String, dynamic>.from(_decode(res, '') as Map),
    );
  }

  Future<List<StudySession>> listSessions({int days = 7}) async {
    final res = await AuthedHttp.run(
      () => _client
          .get(
            Uri.parse('$_baseUrl/study/sessions?days=$days'),
            headers: _headers(),
          )
          .timeout(const Duration(seconds: 10)),
    );
    if (res.statusCode != 200) {
      throw _toError(res, 'No se pudo cargar el resumen de estudio.');
    }
    final body = _decode(res, '');
    final list = body is Map ? body['sessions'] : null;
    if (list is! List) {
      throw StudyApiException('Respuesta inesperada del servidor.');
    }
    return list
        .whereType<Map>()
        .map((e) => StudySession.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<StudySession> createSession({
    String? subjectId,
    required String timerName,
    required int focusMinutes,
    required int breakMinutes,
    required DateTime startedAt,
    DateTime? endedAt,
    required int completedFocusSeconds,
    required int completedBreaks,
    required String status,
  }) async {
    final res = await AuthedHttp.run(
      () => _client
          .post(
            Uri.parse('$_baseUrl/study/sessions'),
            headers: _headers(json: true),
            body: jsonEncode(<String, dynamic>{
              'subject_id': (subjectId ?? '').trim().isEmpty ? null : subjectId,
              'timer_name': timerName,
              'focus_minutes': focusMinutes,
              'break_minutes': breakMinutes,
              'started_at': startedAt.toUtc().toIso8601String(),
              'ended_at': (endedAt ?? DateTime.now()).toUtc().toIso8601String(),
              'completed_focus_seconds': completedFocusSeconds,
              'completed_breaks': completedBreaks,
              'status': status,
            }),
          )
          .timeout(const Duration(seconds: 10)),
    );
    if (res.statusCode != 201) {
      throw _toError(res, 'No se pudo guardar la sesión de estudio.');
    }
    return StudySession.fromJson(
      Map<String, dynamic>.from(_decode(res, '') as Map),
    );
  }

  // ------------------------------ Images ------------------------------

  Future<StudyUploadedImage> uploadImage(PickedNoteFile file) async {
    final token = SessionManager.token;
    if (token == null || token.isEmpty) {
      throw StudyApiException('No hay sesión activa.');
    }
    final res = await AuthedHttp.run(() async {
      final request = http.MultipartRequest(
        'POST',
        Uri.parse('$_baseUrl/notes/upload'),
      );
      request.headers['Authorization'] = 'Bearer ${SessionManager.token}';
      request.files.add(
        http.MultipartFile.fromBytes('file', file.bytes, filename: file.name),
      );
      final streamed = await _client
          .send(request)
          .timeout(const Duration(seconds: 30));
      return http.Response.fromStream(
        streamed,
      ).timeout(const Duration(seconds: 30));
    });
    if (res.statusCode != 201) {
      throw _toError(res, 'No se pudo subir la imagen a Google Drive.');
    }
    final body = Map<String, dynamic>.from(_decode(res, '') as Map);
    final externalId = (body['external_file_id'] as String?)?.trim() ?? '';
    final fileUrl = (body['file_url'] as String?)?.trim() ?? '';
    if (externalId.isEmpty) {
      throw StudyApiException('Drive no devolvió el ID de la imagen.');
    }
    return StudyUploadedImage(
      externalFileId: externalId,
      fileUrl: fileUrl,
      fileName: body['file_name']?.toString(),
    );
  }

  Future<Uint8List> fetchCardImage(String cardId, String side) async {
    final res = await AuthedHttp.run(
      () => _client
          .get(
            Uri.parse('$_baseUrl/study/cards/$cardId/images/$side/content'),
            headers: <String, String>{
              'Authorization': 'Bearer ${SessionManager.token ?? ''}',
              'Accept': 'image/*',
            },
          )
          .timeout(const Duration(seconds: 25)),
    );
    if (res.statusCode != 200) {
      throw _toError(res, 'No se pudo cargar la imagen de la tarjeta.');
    }
    return res.bodyBytes;
  }

  void dispose() => _client.close();
}
