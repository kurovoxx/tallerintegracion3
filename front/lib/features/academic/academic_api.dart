// Cliente HTTP para el backend Academic (back/infacadem).
// Patrón canónico del resto del front (ver core/services/social_service.dart):
// - `Authorization: Bearer` con el token de sesión; sin sesión lanza
//   AcademicApiException(no_session) antes de llamar.
// - Todo pasa por AuthedHttp.run: refresh único ante 401 y redirección a
//   login cuando la sesión muere (main.dart).
// - Base URL configurable con --dart-define=ACADEMIC_BASE_URL (por defecto
//   Pillán, igual que api-auth/api-notes/api-social).
import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;

import '../../core/services/authed_client.dart';
import '../../core/services/session_manager.dart';
import 'academic_mappers.dart';
import 'academic_models.dart';
import 'evaluation_dates.dart';
import 'subject_name_suggestions.dart';

/// Borrador de 1 POST de nota (top o hija): score en escala backend
/// (10-70, null = pendiente), peso como fracción 0-1.
class GradeDraft {
  GradeDraft({
    this.id,
    required this.name,
    this.score,
    required this.weight,
    this.status = 'pending',
    this.isFinalExam = false,
    this.children = const [],
  });

  /// ID de la nota en Academic si ya existe (null = nota nueva). Con ID,
  /// [syncGradeTree] actualiza ese mismo registro en vez de recrearlo.
  final String? id;
  final String name;
  final int? score;
  final double weight;
  final String status;
  final bool isFinalExam;
  final List<GradeDraft> children;
}

/// Resultado del guardado de un árbol de notas: recrea todo (borra lo
/// existente y crea tops + hijas en fan-out). Fallos visibles por nombre;
/// reintentar es idempotente (primero borra lo logrado).
class GradeTreeResult {
  GradeTreeResult({
    required this.createdTops,
    required this.failedTops,
    required this.failedChildren,
    this.deleteError,
  });

  final List<String> createdTops;
  final Map<String, String> failedTops;
  final Map<String, String> failedChildren;
  final String? deleteError;

  bool get hasFailures =>
      failedTops.isNotEmpty ||
      failedChildren.isNotEmpty ||
      deleteError != null;
}

/// Resultado de [AcademicApi.syncGradeTree].
class GradeSyncResult {
  GradeSyncResult({
    this.conflict = false,
    this.failed = const {},
    this.created = 0,
    this.updated = 0,
    this.deleted = 0,
  });

  /// Las notas del ramo cambiaron desde que se cargaron (otra pantalla creó
  /// o borró una evaluación). No se modificó nada: hay que recargar.
  final bool conflict;

  /// Operaciones fallidas, por nombre de la nota.
  final Map<String, String> failed;
  final int created;
  final int updated;
  final int deleted;

  bool get hasFailures => conflict || failed.isNotEmpty;
}

const _pillanOrigin = 'https://ti3-brojas.dev.censei.cl';
const _academicBase = String.fromEnvironment(
  'ACADEMIC_BASE_URL',
  defaultValue: '$_pillanOrigin/api-academic',
);

String _resolveBase(String v) {
  if (!v.startsWith('/')) return v;
  if (kIsWeb) return '${Uri.base.origin}$v';
  return '$_pillanOrigin$v';
}

/// Resultado del fan-out de un bloque multi-día: un POST por día.
/// Si un POST falla, el error queda visible en [failed] (día + mensaje) y
/// lo ya creado en [created]: nunca estado a medias silencioso.
class FanOutResult {
  FanOutResult({
    required this.createdIds,
    required this.skippedDays,
    required this.failed,
  });

  final List<String> createdIds;
  final List<int> skippedDays;
  final Map<int, String> failed;

  bool get hasFailures => failed.isNotEmpty;
}

class AcademicApi {
  AcademicApi({http.Client? client, String? baseUrl})
    : _client = client ?? http.Client(),
      _baseUrl = baseUrl ?? _resolveBase(_academicBase);

  final http.Client _client;
  final String _baseUrl;

  static String get defaultBaseUrl => _resolveBase(_academicBase);

  void dispose() => _client.close();

  Map<String, String> _headers({bool json = false}) {
    final token = SessionManager.token;
    if (token == null || token.isEmpty) {
      throw AcademicApiException(
        'No hay sesión. Inicia sesión para ver tu malla.',
        code: 'no_session',
      );
    }
    return <String, String>{
      if (json) 'Content-Type': 'application/json',
      'Accept': 'application/json',
      'Authorization': 'Bearer $token',
    };
  }

  AcademicApiException _toError(http.Response res, String fallback) {
    String message = fallback;
    String? code;
    try {
      if (res.body.isNotEmpty) {
        final body = jsonDecode(utf8.decode(res.bodyBytes));
        if (body is Map) {
          final err = body['error'];
          if (err is Map) {
            code = err['code']?.toString();
            message = err['message']?.toString() ?? err.toString();
          } else if (err is String) {
            message = err;
          } else if (body['message'] is String) {
            message = body['message'] as String;
          }
        }
      }
    } catch (_) {}
    if (res.statusCode == 401) {
      message = 'No autorizado (401). Revisa tu sesión.';
      code ??= 'unauthorized';
    }
    if (res.statusCode == 403) {
      message = 'Acceso denegado (403).';
      code ??= 'forbidden';
    }
    if (res.statusCode == 404) {
      message = 'No encontrado (404).';
      code ??= 'not_found';
    }
    if (res.statusCode == 503) {
      message = 'Servicio no disponible (503). Intenta más tarde.';
      code ??= 'unavailable';
    }
    return AcademicApiException(
      message,
      statusCode: res.statusCode,
      code: code,
    );
  }

  List<Map<String, dynamic>> _items(http.Response res, String fallback) {
    if (res.statusCode != 200) throw _toError(res, fallback);
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    if (body is! Map || body['items'] is! List) {
      throw AcademicApiException('Respuesta inesperada del servidor.');
    }
    return (body['items'] as List)
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  Future<String> _createdId(http.Response res, String fallback) async {
    if (res.statusCode != 201) throw _toError(res, fallback);
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    final id = body is Map ? body['id']?.toString() : null;
    if (id == null || id.isEmpty) {
      throw AcademicApiException('Respuesta inesperada del servidor.');
    }
    return id;
  }

  // GET /curricula -> mallas propias.
  Future<List<AcademicCurriculum>> listCurricula() async {
    final res = await AuthedHttp.run(
      () => _client
          .get(Uri.parse('$_baseUrl/curricula'), headers: _headers())
          .timeout(const Duration(seconds: 10)),
    );
    return _items(res, 'No se pudo cargar la malla.').map(AcademicCurriculum.fromJson).toList();
  }

  // POST /curricula {name} -> 201 {id}.
  Future<String> createCurriculum(String name) async {
    final res = await AuthedHttp.run(
      () => _client
          .post(
            Uri.parse('$_baseUrl/curricula'),
            headers: _headers(json: true),
            body: jsonEncode(<String, dynamic>{'name': name.trim()}),
          )
          .timeout(const Duration(seconds: 10)),
    );
    return _createdId(res, 'No se pudo crear la malla.');
  }

  /// Primera malla propia o la crea ([name]) si no hay ninguna.
  Future<AcademicCurriculum> ensureCurriculum([
    String name = 'Malla 2026',
  ]) async {
    final all = await listCurricula();
    if (all.isNotEmpty) return all.first;
    final id = await createCurriculum(name);
    return AcademicCurriculum(id: id, name: name);
  }

  // PATCH /curricula/:id {semester_count} -> malla actualizada.
  Future<AcademicCurriculum> updateCurriculumSemesterCount(
    String curriculumId,
    int semesterCount,
  ) async {
    final res = await AuthedHttp.run(
      () => _client
          .patch(
            Uri.parse('$_baseUrl/curricula/$curriculumId'),
            headers: _headers(json: true),
            body: jsonEncode(<String, dynamic>{
              'semester_count': semesterCount,
            }),
          )
          .timeout(const Duration(seconds: 10)),
    );
    if (res.statusCode != 200) {
      throw _toError(res, 'No se pudo actualizar la malla.');
    }
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    if (body is! Map) {
      throw AcademicApiException('Respuesta inesperada del servidor.');
    }
    return AcademicCurriculum.fromJson(Map<String, dynamic>.from(body));
  }

  // GET /curricula/:id/subjects -> materias de la malla.
  Future<List<AcademicSubject>> listSubjects(String curriculumId) async {
    final res = await AuthedHttp.run(
      () => _client
          .get(
            Uri.parse('$_baseUrl/curricula/$curriculumId/subjects'),
            headers: _headers(),
          )
          .timeout(const Duration(seconds: 10)),
    );
    return _items(res, 'No se pudieron cargar las materias.').map(AcademicSubject.fromJson).toList();
  }

  // POST /curricula/:id/subjects -> 201 {id}.
  Future<String> createSubject({
    required String curriculumId,
    required String name,
    String? code,
    String? professor,
    String? room,
    int? semester,
    int? credits,
    String status = 'in_progress',
  }) async {
    final payload = <String, dynamic>{
      'name': name.trim(),
      if (code != null && code.trim().isNotEmpty) 'code': code.trim(),
      if (professor != null && professor.trim().isNotEmpty)
        'professor': professor.trim(),
      if (room != null && room.trim().isNotEmpty) 'room': room.trim(),
      'status': status,
    };
    final sem = semester;
    if (sem != null) payload['semester'] = sem;
    final cred = credits;
    if (cred != null) payload['credits'] = cred;
    final res = await AuthedHttp.run(
      () => _client
          .post(
            Uri.parse('$_baseUrl/curricula/$curriculumId/subjects'),
            headers: _headers(json: true),
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 10)),
    );
    return _createdId(res, 'No se pudo crear la materia.');
  }

  // PATCH /subjects/:id (parcial; "" limpia code/professor/room).
  Future<void> patchSubject(String subjectId, Map<String, dynamic> patch) async {
    final res = await AuthedHttp.run(
      () => _client
          .patch(
            Uri.parse('$_baseUrl/subjects/$subjectId'),
            headers: _headers(json: true),
            body: jsonEncode(patch),
          )
          .timeout(const Duration(seconds: 10)),
    );
    if (res.statusCode != 200) {
      throw _toError(res, 'No se pudo actualizar la materia.');
    }
  }

  // DELETE /subjects/:id -> 204 (horarios y demás hijos caen por cascada).
  // La materia también desaparece de la malla: es la misma fila de academic.
  Future<void> deleteSubject(String subjectId) async {
    final res = await AuthedHttp.run(
      () => _client
          .delete(
            Uri.parse('$_baseUrl/subjects/$subjectId'),
            headers: _headers(),
          )
          .timeout(const Duration(seconds: 10)),
    );
    if (res.statusCode != 204) {
      throw _toError(res, 'No se pudo eliminar la materia.');
    }
  }

  // GET /subjects/:id/schedules -> horarios de la materia.
  Future<List<AcademicScheduleSlot>> listSchedules(String subjectId) async {
    final res = await AuthedHttp.run(
      () => _client
          .get(
            Uri.parse('$_baseUrl/subjects/$subjectId/schedules'),
            headers: _headers(),
          )
          .timeout(const Duration(seconds: 10)),
    );
    return _items(res, 'No se pudieron cargar los horarios.').map(AcademicScheduleSlot.fromJson).toList();
  }

  // POST /subjects/:id/schedules -> 201 {id}.
  Future<String> createSchedule({
    required String subjectId,
    required int dayOfWeek,
    required String startTime,
    required String endTime,
    String? modality,
    String? room,
  }) async {
    final res = await AuthedHttp.run(
      () => _client
          .post(
            Uri.parse('$_baseUrl/subjects/$subjectId/schedules'),
            headers: _headers(json: true),
            body: jsonEncode(<String, dynamic>{
              'day_of_week': dayOfWeek,
              'start_time': startTime,
              'end_time': endTime,
              if (modality != null && modality.trim().isNotEmpty)
                'modality': modality.trim(),
              if (room != null && room.trim().isNotEmpty) 'room': room.trim(),
            }),
          )
          .timeout(const Duration(seconds: 10)),
    );
    return _createdId(res, 'No se pudo crear el horario.');
  }

  // DELETE /schedules/:id -> 204.
  Future<void> deleteSchedule(String scheduleId) async {
    final res = await AuthedHttp.run(
      () => _client
          .delete(
            Uri.parse('$_baseUrl/schedules/$scheduleId'),
            headers: _headers(),
          )
          .timeout(const Duration(seconds: 10)),
    );
    if (res.statusCode != 204) {
      throw _toError(res, 'No se pudo eliminar el horario.');
    }
  }

  // GET /calendar-events?from=YYYY-MM-DD -> solo eventos personales propios.
  Future<List<AcademicCalendarEvent>> listCalendarEvents({
    DateTime? from,
  }) async {
    final uri = Uri.parse('$_baseUrl/calendar-events').replace(
      queryParameters: from == null
          ? null
          : <String, String>{'from': formatIsoDate(from)},
    );
    final res = await AuthedHttp.run(
      () => _client
          .get(uri, headers: _headers())
          .timeout(const Duration(seconds: 10)),
    );
    return _items(
      res,
      'No se pudieron cargar tus eventos personales.',
    ).map(AcademicCalendarEvent.fromJson).toList();
  }

  // GET /notification-settings/me -> 200 {evaluation_email_reminders}.
  // Preferencia de recordatorios de evaluaciones por correo (5_4_4); sin
  // preferencia guardada el backend responde true.
  Future<bool> getEvaluationEmailReminders() async {
    final res = await AuthedHttp.run(
      () => _client
          .get(
            Uri.parse('$_baseUrl/notification-settings/me'),
            headers: _headers(),
          )
          .timeout(const Duration(seconds: 10)),
    );
    if (res.statusCode != 200) {
      throw _toError(
        res,
        'No se pudo cargar tu preferencia de recordatorios.',
      );
    }
    return _readEvaluationEmailReminders(res);
  }

  // PATCH /notification-settings/me {evaluation_email_reminders} -> 200 con
  // el estado guardado (5_4_4).
  Future<bool> setEvaluationEmailReminders(bool enabled) async {
    final res = await AuthedHttp.run(
      () => _client
          .patch(
            Uri.parse('$_baseUrl/notification-settings/me'),
            headers: _headers(json: true),
            body: jsonEncode(<String, dynamic>{
              'evaluation_email_reminders': enabled,
            }),
          )
          .timeout(const Duration(seconds: 10)),
    );
    if (res.statusCode != 200) {
      throw _toError(
        res,
        'No se pudo guardar tu preferencia de recordatorios.',
      );
    }
    return _readEvaluationEmailReminders(res);
  }

  bool _readEvaluationEmailReminders(http.Response res) {
    final decoded = jsonDecode(utf8.decode(res.bodyBytes));
    final value = decoded is Map ? decoded['evaluation_email_reminders'] : null;
    if (value is! bool) {
      throw AcademicApiException('Respuesta inesperada del servidor.');
    }
    return value;
  }

  // POST /calendar-events -> 201 evento personal creado.
  Future<AcademicCalendarEvent> createCalendarEvent({
    required String title,
    required String type,
    required DateTime eventDate,
    String? description,
  }) async {
    final res = await AuthedHttp.run(
      () => _client
          .post(
            Uri.parse('$_baseUrl/calendar-events'),
            headers: _headers(json: true),
            body: jsonEncode(<String, dynamic>{
              'title': title.trim(),
              'type': type,
              'event_date': formatIsoDate(eventDate),
              if (description != null) 'description': description.trim(),
            }),
          )
          .timeout(const Duration(seconds: 10)),
    );
    if (res.statusCode != 201) {
      throw _toError(res, 'No se pudo crear el evento.');
    }
    return AcademicCalendarEvent.fromJson(
      Map<String, dynamic>.from(jsonDecode(utf8.decode(res.bodyBytes)) as Map),
    );
  }

  // PATCH /calendar-events/:id -> actualiza campos; "" limpia descripción.
  Future<AcademicCalendarEvent> patchCalendarEvent({
    required String eventId,
    required String title,
    required String type,
    required DateTime eventDate,
    required String description,
  }) async {
    final res = await AuthedHttp.run(
      () => _client
          .patch(
            Uri.parse('$_baseUrl/calendar-events/$eventId'),
            headers: _headers(json: true),
            body: jsonEncode(<String, dynamic>{
              'title': title.trim(),
              'type': type,
              'event_date': formatIsoDate(eventDate),
              'description': description.trim(),
            }),
          )
          .timeout(const Duration(seconds: 10)),
    );
    if (res.statusCode != 200) {
      throw _toError(res, 'No se pudo actualizar el evento.');
    }
    return AcademicCalendarEvent.fromJson(
      Map<String, dynamic>.from(jsonDecode(utf8.decode(res.bodyBytes)) as Map),
    );
  }

  // DELETE /calendar-events/:id -> 204.
  Future<void> deleteCalendarEvent(String eventId) async {
    final res = await AuthedHttp.run(
      () => _client
          .delete(
            Uri.parse('$_baseUrl/calendar-events/$eventId'),
            headers: _headers(),
          )
          .timeout(const Duration(seconds: 10)),
    );
    if (res.statusCode != 204) {
      throw _toError(res, 'No se pudo eliminar el evento.');
    }
  }

  /// Normaliza "HH:MM[:SS]" a "HH:MM" para comparar horarios.
  String _normTime(String raw) {
    final m = hhMmToMinutes(raw);
    return m == null ? raw.trim() : minutesToHhMm(m);
  }

  /// Fan-out de un bloque multi-día: un POST por día (Lun->1 ... Dom->0).
  /// Con [skipExisting] (defecto true, para reintentos) primero hace
  /// GET y omite los días ya creados con igual inicio/fin, así reintentar
  /// no duplica lo logrado: verificar por GET antes de reintentar.
  Future<FanOutResult> createSchedulesFanOut({
    required String subjectId,
    required List<int> days,
    required String startTime,
    required String endTime,
    String? modality,
    String? room,
    bool skipExisting = true,
  }) async {
    final created = <String>[];
    final skipped = <int>[];
    final failed = <int, String>{};

    Set<String> existing = {};
    if (skipExisting) {
      try {
        final current = await listSchedules(subjectId);
        // La API responde "HH:MM:SS" y el draft usa "HH:MM": normalizar
        // ambos lados para que el reintento detecte lo ya creado.
        existing = current
            .map((s) => '${s.dayOfWeek}|${_normTime(s.startTime)}|${_normTime(s.endTime)}')
            .toSet();
      } catch (_) {
        // Si el GET falla, se intenta crear igual (los POST dirán).
      }
    }

    final wantStart = _normTime(startTime);
    final wantEnd = _normTime(endTime);
    for (final day in days) {
      if (existing.contains('$day|$wantStart|$wantEnd')) {
        skipped.add(day);
        continue;
      }
      try {
        created.add(
          await createSchedule(
            subjectId: subjectId,
            dayOfWeek: day,
            startTime: startTime,
            endTime: endTime,
            modality: modality,
            room: room,
          ),
        );
      } on AcademicApiException catch (e) {
        failed[day] = e.message;
      }
    }
    return FanOutResult(
      createdIds: created,
      skippedDays: skipped,
      failed: failed,
    );
  }

  // GET /subjects/:id/grades -> [{grade, children}].
  Future<List<AcademicGradeNode>> listGrades(String subjectId) async {
    final res = await AuthedHttp.run(
      () => _client
          .get(
            Uri.parse('$_baseUrl/subjects/$subjectId/grades'),
            headers: _headers(),
          )
          .timeout(const Duration(seconds: 10)),
    );
    return _items(res, 'No se pudieron cargar las notas.')
        .map(AcademicGradeNode.fromJson)
        .toList();
  }

  // POST /subjects/:id/grades {name, score?, weight, status?, ...} -> {id}.
  Future<String> createGrade({
    required String subjectId,
    required String name,
    int? score,
    required double weight,
    String? status,
    bool isFinalExam = false,
    String? scheduledDate,
  }) async {
    final payload = <String, dynamic>{
      'name': name.trim(),
      'weight': weight,
      'status': status ?? (score != null ? 'graded' : 'pending'),
      if (isFinalExam) 'is_final_exam': true,
      'scheduled_date': ?scheduledDate,
    };
    final sc = score;
    if (sc != null) payload['score'] = sc;
    final res = await AuthedHttp.run(
      () => _client
          .post(
            Uri.parse('$_baseUrl/subjects/$subjectId/grades'),
            headers: _headers(json: true),
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 10)),
    );
    return _createdId(res, 'No se pudo crear la nota.');
  }

  // POST /grades/:id/children -> {id} (fan-out de subdivisión).
  Future<String> createGradeChild({
    required String parentGradeId,
    required String name,
    int? score,
    required double weight,
    String? status,
    String? scheduledDate,
  }) async {
    final payload = <String, dynamic>{
      'name': name.trim(),
      'weight': weight,
      'status': status ?? (score != null ? 'graded' : 'pending'),
      'scheduled_date': ?scheduledDate,
    };
    final sc = score;
    if (sc != null) payload['score'] = sc;
    final res = await AuthedHttp.run(
      () => _client
          .post(
            Uri.parse('$_baseUrl/grades/$parentGradeId/children'),
            headers: _headers(json: true),
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 10)),
    );
    return _createdId(res, 'No se pudo crear la subnota.');
  }

  // PATCH /grades/:id (parcial).
  Future<void> patchGrade(String gradeId, Map<String, dynamic> patch) async {
    final res = await AuthedHttp.run(
      () => _client
          .patch(
            Uri.parse('$_baseUrl/grades/$gradeId'),
            headers: _headers(json: true),
            body: jsonEncode(patch),
          )
          .timeout(const Duration(seconds: 10)),
    );
    if (res.statusCode != 200) {
      throw _toError(res, 'No se pudo actualizar la nota.');
    }
  }

  // DELETE /grades/:id (las hijas caen por cascada).
  Future<void> deleteGrade(String gradeId) async {
    final res = await AuthedHttp.run(
      () => _client
          .delete(
            Uri.parse('$_baseUrl/grades/$gradeId'),
            headers: _headers(),
          )
          .timeout(const Duration(seconds: 10)),
    );
    if (res.statusCode != 204) {
      throw _toError(res, 'No se pudo eliminar la nota.');
    }
  }

  /// Guarda el árbol de notas de la calculadora actualizando cada nota por
  /// su ID, sin borrar y recrear:
  ///  - nota con [GradeDraft.id]: PATCH de nota, ponderación y estado. No se
  ///    envían nombre ni fecha (scheduled_date), así que la fecha programada
  ///    y un renombrado hecho en otra pantalla se conservan;
  ///  - nota sin ID: se crea (top o subnota de su top);
  ///  - ID de [knownIds] que ya no está en [tops]: el usuario la quitó en la
  ///    calculadora, se elimina.
  /// [knownIds] son las notas (tops y subnotas) que la calculadora cargó. Si
  /// el ramo tiene ahora notas distintas (p. ej. una evaluación creada desde
  /// el calendario después de cargar), no se toca nada y se devuelve
  /// `conflict`, para no borrar evaluaciones que la calculadora no conoce.
  Future<GradeSyncResult> syncGradeTree({
    required String subjectId,
    required List<GradeDraft> tops,
    required Set<String> knownIds,
  }) async {
    final current = await listGrades(subjectId);
    final currentIds = <String>{
      for (final node in current) ...[
        node.grade.id,
        for (final child in node.children) child.id,
      ],
    };
    if (currentIds.length != knownIds.length ||
        !currentIds.containsAll(knownIds)) {
      return GradeSyncResult(conflict: true);
    }

    final failed = <String, String>{};
    var created = 0, updated = 0, deleted = 0;

    Map<String, dynamic> patchOf(GradeDraft d) => <String, dynamic>{
      'score': d.score,
      'weight': d.weight,
      'status': d.status,
    };

    // 1. Bajas: notas que la calculadora cargó y el usuario quitó. Al
    //    borrar un top caen sus subnotas por cascada.
    final keptIds = <String>{
      for (final top in tops) ...[
        ?top.id,
        for (final child in top.children) ?child.id,
      ],
    };
    final removedTops = <String>{};
    for (final node in current) {
      if (!keptIds.contains(node.grade.id)) {
        try {
          await deleteGrade(node.grade.id);
          removedTops.add(node.grade.id);
          deleted++;
        } on AcademicApiException catch (e) {
          failed[node.grade.name] = e.message;
        }
      }
    }
    for (final node in current) {
      if (removedTops.contains(node.grade.id)) continue;
      for (final child in node.children) {
        if (keptIds.contains(child.id)) continue;
        try {
          await deleteGrade(child.id);
          deleted++;
        } on AcademicApiException catch (e) {
          failed['${node.grade.name} › ${child.name}'] = e.message;
        }
      }
    }

    // 2. Altas y cambios, en el orden de la calculadora.
    for (final top in tops) {
      String? topId = top.id;
      try {
        if (topId != null) {
          await patchGrade(topId, patchOf(top));
          updated++;
        } else {
          topId = await createGrade(
            subjectId: subjectId,
            name: top.name,
            score: top.score,
            weight: top.weight,
            status: top.status,
            isFinalExam: top.isFinalExam,
          );
          created++;
        }
      } on AcademicApiException catch (e) {
        failed[top.name] = e.message;
        continue;
      }
      for (final child in top.children) {
        try {
          if (child.id != null) {
            await patchGrade(child.id!, patchOf(child));
            updated++;
          } else {
            await createGradeChild(
              parentGradeId: topId,
              name: child.name,
              score: child.score,
              weight: child.weight,
              status: child.status,
            );
            created++;
          }
        } on AcademicApiException catch (e) {
          failed['${top.name} › ${child.name}'] = e.message;
        }
      }
    }
    return GradeSyncResult(
      failed: failed,
      created: created,
      updated: updated,
      deleted: deleted,
    );
  }

  /// Guardado completo del árbol: borra las notas actuales y recrea tops
  /// + hijas en fan-out. Idempotente ante reintento (borra primero).
  Future<GradeTreeResult> saveGradeTree({
    required String subjectId,
    required List<GradeDraft> tops,
  }) async {
    final created = <String>[];
    final failedTops = <String, String>{};
    final failedChildren = <String, String>{};

    List<AcademicGradeNode> current = [];
    try {
      current = await listGrades(subjectId);
    } catch (_) {
      // Si el GET falla, se intenta crear igual (los POST dirán).
    }
    // El guardado recrea el árbol, así que las fechas programadas
    // (scheduled_date) se conservan por nombre para no perder el calendario
    // de evaluaciones del curso.
    final topDates = <String, String>{};
    final childDates = <String, String>{};
    for (final node in current) {
      final topKey = node.grade.name.trim().toLowerCase();
      final topDate = scheduledDateOnly(node.grade.scheduledDate);
      if (topDate != null) topDates.putIfAbsent(topKey, () => topDate);
      for (final child in node.children) {
        final childDate = scheduledDateOnly(child.scheduledDate);
        if (childDate == null) continue;
        childDates.putIfAbsent(
          '$topKey/${child.name.trim().toLowerCase()}',
          () => childDate,
        );
      }
    }

    for (final node in current) {
      try {
        await deleteGrade(node.grade.id);
      } on AcademicApiException catch (e) {
        return GradeTreeResult(
          createdTops: created,
          failedTops: failedTops,
          failedChildren: failedChildren,
          deleteError: e.message,
        );
      }
    }

    for (final top in tops) {
      String topId;
      try {
        topId = await createGrade(
          subjectId: subjectId,
          name: top.name,
          score: top.score,
          weight: top.weight,
          status: top.status,
          isFinalExam: top.isFinalExam,
          scheduledDate: topDates[top.name.trim().toLowerCase()],
        );
        created.add(topId);
      } on AcademicApiException catch (e) {
        failedTops[top.name] = e.message;
        continue;
      }
      for (var i = 0; i < top.children.length; i++) {
        final ch = top.children[i];
        try {
          await createGradeChild(
            parentGradeId: topId,
            name: ch.name,
            score: ch.score,
            weight: ch.weight,
            status: ch.status,
            scheduledDate:
                childDates['${top.name.trim().toLowerCase()}/'
                    '${ch.name.trim().toLowerCase()}'],
          );
        } on AcademicApiException catch (e) {
          failedChildren['${top.name} · hija ${i + 1}'] = e.message;
        }
      }
    }
    return GradeTreeResult(
      createdTops: created,
      failedTops: failedTops,
      failedChildren: failedChildren,
    );
  }

  // GET /subjects/:id/average -> {average, status}.
  Future<AcademicAverage> getAverage(String subjectId) async {
    final res = await AuthedHttp.run(
      () => _client
          .get(
            Uri.parse('$_baseUrl/subjects/$subjectId/average'),
            headers: _headers(),
          )
          .timeout(const Duration(seconds: 10)),
    );
    if (res.statusCode != 200) {
      throw _toError(res, 'No se pudo calcular el promedio.');
    }
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    if (body is! Map) {
      throw AcademicApiException('Respuesta inesperada del servidor.');
    }
    return AcademicAverage.fromJson(Map<String, dynamic>.from(body));
  }

  // GET /subject-names/suggest?q=..&ai=.. -> nombre recomendado + similares.
  // ai=true solo cuando el usuario lo pide y no hubo coincidencia local.
  Future<SubjectNameSuggestions> suggestSubjectNames(
    String query, {
    bool ai = false,
  }) async {
    final uri = Uri.parse('$_baseUrl/subject-names/suggest').replace(
      queryParameters: {'q': query, if (ai) 'ai': 'true'},
    );
    final res = await AuthedHttp.run(
      () => _client
          .get(uri, headers: _headers())
          .timeout(Duration(seconds: ai ? 8 : 5)),
    );
    if (res.statusCode != 200) {
      throw _toError(res, 'No se pudieron cargar sugerencias.');
    }
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    if (body is! Map) {
      throw AcademicApiException('Respuesta inesperada del servidor.');
    }
    return SubjectNameSuggestions.fromJson(Map<String, dynamic>.from(body));
  }

  // GET /curricula/:id/prerequisites -> todos los prerrequisitos de la malla.
  Future<List<AcademicPrerequisite>> listCurriculumPrerequisites(
    String curriculumId,
  ) async {
    final res = await AuthedHttp.run(
      () => _client
          .get(
            Uri.parse('$_baseUrl/curricula/$curriculumId/prerequisites'),
            headers: _headers(),
          )
          .timeout(const Duration(seconds: 10)),
    );
    return _items(
      res,
      'No se pudieron cargar los prerrequisitos.',
    ).map(AcademicPrerequisite.fromJson).toList();
  }

  // POST /subjects/:id/prerequisites {required_subject_id} -> {id}.
  Future<String> createPrerequisite(
    String subjectId,
    String requiredSubjectId,
  ) async {
    final res = await AuthedHttp.run(
      () => _client
          .post(
            Uri.parse('$_baseUrl/subjects/$subjectId/prerequisites'),
            headers: _headers(json: true),
            body: jsonEncode({'required_subject_id': requiredSubjectId}),
          )
          .timeout(const Duration(seconds: 10)),
    );
    return _createdId(res, 'No se pudo agregar el prerrequisito.');
  }

  // DELETE /prerequisites/:id.
  Future<void> deletePrerequisite(String prerequisiteId) async {
    final res = await AuthedHttp.run(
      () => _client
          .delete(
            Uri.parse('$_baseUrl/prerequisites/$prerequisiteId'),
            headers: _headers(),
          )
          .timeout(const Duration(seconds: 10)),
    );
    if (res.statusCode != 204) {
      throw _toError(res, 'No se pudo quitar el prerrequisito.');
    }
  }

  // GET /subjects/:id/requirements (lectura).
  Future<List<AcademicRequirement>> listRequirements(String subjectId) async {
    final res = await AuthedHttp.run(
      () => _client
          .get(
            Uri.parse('$_baseUrl/subjects/$subjectId/requirements'),
            headers: _headers(),
          )
          .timeout(const Duration(seconds: 10)),
    );
    return _items(res, 'No se pudieron cargar los requisitos.')
        .map(AcademicRequirement.fromJson)
        .toList();
  }

  // GET /subjects/:id/absences -> faltas ordenadas por fecha.
  Future<List<AcademicAbsence>> listAbsences(String subjectId) async {
    final res = await AuthedHttp.run(
      () => _client
          .get(
            Uri.parse('$_baseUrl/subjects/$subjectId/absences'),
            headers: _headers(),
          )
          .timeout(const Duration(seconds: 10)),
    );
    return _items(res, 'No se pudieron cargar las inasistencias.')
        .map(AcademicAbsence.fromJson)
        .toList();
  }

  // POST /subjects/:id/absences {date, justified?, source?, type?} -> {id}.
  Future<String> createAbsence({
    required String subjectId,
    required String date,
    bool justified = false,
    String? source,
    String? type,
  }) async {
    final res = await AuthedHttp.run(
      () => _client
          .post(
            Uri.parse('$_baseUrl/subjects/$subjectId/absences'),
            headers: _headers(json: true),
            body: jsonEncode(<String, dynamic>{
              'date': date,
              'justified': justified,
              if (source != null && source.trim().isNotEmpty)
                'source': source.trim(),
              if (type != null && type.trim().isNotEmpty) 'type': type.trim(),
            }),
          )
          .timeout(const Duration(seconds: 10)),
    );
    return _createdId(res, 'No se pudo registrar la inasistencia.');
  }

  // PATCH /absences/:id (justified y/o source/type; "" limpia).
  Future<void> patchAbsence(String absenceId, Map<String, dynamic> patch) async {
    final res = await AuthedHttp.run(
      () => _client
          .patch(
            Uri.parse('$_baseUrl/absences/$absenceId'),
            headers: _headers(json: true),
            body: jsonEncode(patch),
          )
          .timeout(const Duration(seconds: 10)),
    );
    if (res.statusCode != 200) {
      throw _toError(res, 'No se pudo actualizar la inasistencia.');
    }
  }

  // DELETE /absences/:id.
  Future<void> deleteAbsence(String absenceId) async {
    final res = await AuthedHttp.run(
      () => _client
          .delete(
            Uri.parse('$_baseUrl/absences/$absenceId'),
            headers: _headers(),
          )
          .timeout(const Duration(seconds: 10)),
    );
    if (res.statusCode != 204) {
      throw _toError(res, 'No se pudo eliminar la inasistencia.');
    }
  }

  // GET /subjects/:id/attendance -> resumen con la fórmula oficial.
  Future<AcademicAttendance> getAttendance(String subjectId) async {    final res = await AuthedHttp.run(
      () => _client
          .get(
            Uri.parse('$_baseUrl/subjects/$subjectId/attendance'),
            headers: _headers(),
          )
          .timeout(const Duration(seconds: 10)),
    );
    if (res.statusCode != 200) {
      throw _toError(res, 'No se pudo cargar la asistencia.');
    }
    final body = jsonDecode(utf8.decode(res.bodyBytes));
    if (body is! Map) {
      throw AcademicApiException('Respuesta inesperada del servidor.');
    }
    return AcademicAttendance.fromJson(Map<String, dynamic>.from(body));
  }

  // GET /subjects/:id/contents -> unidades ordenadas por posición.
  Future<List<AcademicContent>> listContents(String subjectId) async {
    final res = await AuthedHttp.run(
      () => _client
          .get(
            Uri.parse('$_baseUrl/subjects/$subjectId/contents'),
            headers: _headers(),
          )
          .timeout(const Duration(seconds: 10)),
    );
    return _items(res, 'No se pudieron cargar los contenidos.')
        .map(AcademicContent.fromJson)
        .toList();
  }

  // POST /subjects/:id/contents {title, body?, position?} -> {id}.
  Future<String> createContent({
    required String subjectId,
    required String title,
    String? body,
    int position = 0,
  }) async {
    final payload = <String, dynamic>{
      'title': title.trim(),
      'position': position,
    };
    final b = body;
    if (b != null && b.trim().isNotEmpty) payload['body'] = b.trim();
    final res = await AuthedHttp.run(
      () => _client
          .post(
            Uri.parse('$_baseUrl/subjects/$subjectId/contents'),
            headers: _headers(json: true),
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 10)),
    );
    return _createdId(res, 'No se pudo crear el contenido.');
  }

  // PATCH /contents/:id (title/body/position; body "" limpia).
  Future<void> patchContent(String contentId, Map<String, dynamic> patch) async {
    final res = await AuthedHttp.run(
      () => _client
          .patch(
            Uri.parse('$_baseUrl/contents/$contentId'),
            headers: _headers(json: true),
            body: jsonEncode(patch),
          )
          .timeout(const Duration(seconds: 10)),
    );
    if (res.statusCode != 200) {
      throw _toError(res, 'No se pudo actualizar el contenido.');
    }
  }

  // DELETE /contents/:id.
  Future<void> deleteContent(String contentId) async {
    final res = await AuthedHttp.run(
      () => _client
          .delete(
            Uri.parse('$_baseUrl/contents/$contentId'),
            headers: _headers(),
          )
          .timeout(const Duration(seconds: 10)),
    );
    if (res.statusCode != 204) {
      throw _toError(res, 'No se pudo eliminar el contenido.');
    }
  }

  /// Renombra una nota (PATCH existente).
  Future<void> renameGrade(String gradeId, String name) {
    return patchGrade(gradeId, {'name': name.trim()});
  }

  /// Programa o reprograma la fecha de una evaluación. `null` la deja sin
  /// fecha (PATCH con scheduled_date: null limpia la columna).
  Future<void> setGradeScheduledDate(String gradeId, DateTime? date) {
    return patchGrade(gradeId, {
      'scheduled_date': date == null ? null : formatIsoDate(date),
    });
  }
}
