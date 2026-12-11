import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/common_widgets.dart';
import '../../core/services/courses_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/app_error_dialog.dart';
import '../../core/widgets/neobrutalism.dart';
import 'academic_api.dart';
import 'academic_mappers.dart';
import 'academic_models.dart';
import 'performance_timeline.dart';
import 'subject_prerequisites.dart';
import 'attendance_screen.dart';
import 'course_progress.dart';
import 'course_windows.dart';
import 'subject_name_field.dart';
import '../notes/all_notes_screen.dart';

const String kSubjectApproved = 'approved';
const String kSubjectInProgress = 'in_progress';
const String kSubjectFailed = 'failed';
const String kSubjectPending = 'pending';

const List<String> _kWeekDays = ['Lun', 'Mar', 'Mié', 'Jue', 'Vie', 'Sáb'];

const List<List<String>> _kScheduleBlocks = [
  ['08:15', '09:45'],
  ['10:00', '11:30'],
  ['11:45', '13:15'],
  ['14:00', '15:30'],
  ['15:45', '17:15'],
  ['17:30', '19:00'],
];

String _blockLabel(List<String> block) => '${block[0]}–${block[1]}';

String? _realRoom(String? raw) {
  final value = raw?.trim();
  if (value == null || value.isEmpty || value.toLowerCase() == 'por asignar') {
    return null;
  }
  return value;
}

/// Primera sala definida en el resultado del formulario de curso.
String? _firstScheduleRoom(Map<String, dynamic> result) {
  final raw = result['schedule_rooms'];
  if (raw is Map) {
    for (final value in raw.values) {
      final room = _realRoom(value as String?);
      if (room != null) return room;
    }
  }
  return _realRoom(result['room'] as String?);
}

class _ScheduleEntry {
  const _ScheduleEntry({required this.label, this.room});

  final String label;
  final String? room;
}

/// Horario individual que se desea persistir al editar una materia.
class _ScheduleDraftRoom {
  const _ScheduleDraftRoom({
    required this.day,
    required this.start,
    required this.end,
    this.room,
  });

  final int day;
  final String start;
  final String end;
  final String? room;
}

class CoursesScreen extends StatefulWidget {
  const CoursesScreen({super.key, this.api});

  /// Permite inyectar un cliente en tests; en producción se crea uno propio.
  final AcademicApi? api;

  @override
  State<CoursesScreen> createState() => _CoursesScreenState();
}

class _CoursesScreenState extends State<CoursesScreen> {
  bool _isLoading = true;
  bool _hasError = false;

  String _searchQuery = '';
  String _statusFilter =
      'Cursando'; // Todos | Cursando | Pendiente | Finalizado

  // Backend Academic: con sesión se listan/crean materias por API
  // (fan-out de horarios multi-día); sin sesión rige el mock local.
  late final AcademicApi _academicApi = widget.api ?? AcademicApi();
  bool _backendMode = false;
  String? _curriculumId;

  /// Prerrequisitos entre ramos de la malla (modo backend).
  List<AcademicPrerequisite> _prerequisites = const [];

  /// Evaluaciones calificadas de todos los cursos (modo backend).
  List<PerformanceGrade> _performanceGrades = const [];

  List<Map<String, dynamic>> get _courses => CoursesService.instance.courses;

  @override
  void initState() {
    super.initState();
    CoursesService.instance.addListener(_handleCoursesChanged);
    _loadCourses();
  }

  void _handleCoursesChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    CoursesService.instance.removeListener(_handleCoursesChanged);
    if (widget.api == null) _academicApi.dispose();
    super.dispose();
  }

  Future<void> _loadCourses() async {
    setState(() {
      _isLoading = true;
      _hasError = false;
    });
    try {
      await Future.delayed(const Duration(milliseconds: 620));
      await _loadFromBackend();
      if (!mounted) return;
      setState(() => _isLoading = false);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _hasError = true;
      });
    }
  }

  /// Lista malla + materias + horarios agregados por materia desde el
  /// backend y reconstruye el store local. Silencioso ante no_session:
  /// se conserva el mock.
  Future<void> _loadFromBackend() async {
    try {
      final malla = await _academicApi.ensureCurriculum();
      final subjects = await _academicApi.listSubjects(malla.id);
      final rebuilt = <Map<String, dynamic>>[];
      final perf = <PerformanceGrade>[];
      for (final s in subjects) {
        final slots = await _academicApi.listSchedules(s.id);
        rebuilt.add(_courseFromBackend(s, slots));
        // Notas para "Tu promedio en el tiempo"; si falla, el curso
        // simplemente no aporta puntos.
        if (s.gradesCount > 0) {
          try {
            perf.addAll(
              performanceGradesFromNodes(
                subjectId: s.id,
                subjectName: s.name,
                credits: (s.credits ?? 5).toDouble(),
                nodes: await _academicApi.listGrades(s.id),
              ),
            );
          } on AcademicApiException {
            // sin notas para este curso
          }
        }
      }
      List<AcademicPrerequisite> links = const [];
      try {
        links = await _academicApi.listCurriculumPrerequisites(malla.id);
      } on AcademicApiException {
        // sin prerrequisitos: los cursos se muestran igual
      }
      _applyPrerequisites(rebuilt, links);
      if (!mounted) return;
      for (final c in List.of(CoursesService.instance.courses)) {
        final id = c['id'] as String?;
        if (id != null) CoursesService.instance.removeCourse(id);
      }
      for (final c in rebuilt) {
        CoursesService.instance.addCourse(c);
      }
      setState(() {
        _backendMode = true;
        _curriculumId = malla.id;
        _performanceGrades = perf;
        _prerequisites = links;
      });
    } on AcademicApiException {
      if (mounted) {
        setState(() {
          _backendMode = false;
          _curriculumId = null;
        });
      }
    }
  }

  /// Completa en cada curso su texto de requisitos, la alerta por
  /// prerrequisitos sin aprobar y los ids de sus prerrequisitos.
  void _applyPrerequisites(
    List<Map<String, dynamic>> courses,
    List<AcademicPrerequisite> links,
  ) {
    final statusById = <String, String>{
      for (final c in courses)
        if (c['id'] is String) c['id'] as String: c['status'] as String,
    };
    for (final c in courses) {
      final id = c['id'];
      if (id is! String) continue;
      final reqs = prerequisitesOf(id, links, statusById);
      c['requisite'] = requisiteText(reqs);
      c['requisite_alert'] = hasUnmetPrerequisite(c['status'] as String, reqs);
      c['prerequisite_ids'] = [for (final r in reqs) r.subjectId];
      c['prerequisite_missing'] = unmetPrerequisiteLabels(reqs);
    }
  }

  /// Vuelve a leer los prerrequisitos y actualiza la alerta de cada curso
  /// sin recargar toda la lista.
  Future<void> _reloadPrerequisites() async {
    final curriculumId = _curriculumId;
    if (curriculumId == null) return;
    List<AcademicPrerequisite> links;
    try {
      links = await _academicApi.listCurriculumPrerequisites(curriculumId);
    } on AcademicApiException {
      return;
    }
    if (!mounted) return;
    final courses = [
      for (final c in CoursesService.instance.courses)
        Map<String, dynamic>.from(c),
    ];
    _applyPrerequisites(courses, links);
    for (final c in courses) {
      CoursesService.instance.updateCourse(c['id'] as String, {
        'requisite': c['requisite'],
        'requisite_alert': c['requisite_alert'],
        'prerequisite_ids': c['prerequisite_ids'],
        'prerequisite_missing': c['prerequisite_missing'],
      });
    }
    setState(() => _prerequisites = links);
  }

  /// Ramos que se pueden elegir como prerrequisito de [subjectId] (null =
  /// ramo nuevo): todos los demás, menos los que cerrarían un ciclo.
  List<_PrerequisiteOption> _prerequisiteOptions(String? subjectId) {
    return [
      for (final c in _courses)
        if (c['id'] is String &&
            c['id'] != subjectId &&
            (subjectId == null ||
                !wouldCreateCycle(
                  _prerequisites,
                  subjectId,
                  c['id'] as String,
                )))
          _PrerequisiteOption(
            id: c['id'] as String,
            label: prerequisiteLabel(
              (c['name'] as String?) ?? '',
              c['code'] as String?,
            ),
          ),
    ];
  }

  /// Aplica altas y bajas de prerrequisitos de [subjectId]. Devuelve los
  /// mensajes de los que fallaron (vacío = todo bien).
  Future<List<String>> _syncPrerequisites(
    String subjectId,
    List<String> desiredIds,
  ) async {
    final statusById = <String, String>{
      for (final c in _courses)
        if (c['id'] is String) c['id'] as String: c['status'] as String,
    };
    final diff = diffPrerequisites(
      current: prerequisitesOf(subjectId, _prerequisites, statusById),
      desiredSubjectIds: desiredIds,
    );
    final failed = <String>[];
    for (final linkId in diff.toRemoveLinkIds) {
      try {
        await _academicApi.deletePrerequisite(linkId);
      } on AcademicApiException catch (e) {
        failed.add(e.message);
      }
    }
    for (final requiredId in diff.toAdd) {
      try {
        await _academicApi.createPrerequisite(subjectId, requiredId);
      } on AcademicApiException catch (e) {
        failed.add(e.message);
      }
    }
    return failed;
  }

  /// Materia + slots backend -> mapa de curso (misma forma que el mock).
  Map<String, dynamic> _courseFromBackend(
    AcademicSubject s,
    List<AcademicScheduleSlot> slots,
  ) {
    final byBlock = <String, List<int>>{};
    for (final slot in slots) {
      final start = _shortTime(slot.startTime);
      final end = _shortTime(slot.endTime);
      byBlock.putIfAbsent('$start–$end', () => []).add(slot.dayOfWeek);
    }
    final entries = byBlock.entries.map((e) {
      final days = e.value.toSet().toList()
        ..sort((a, b) => (a == 0 ? 7 : a).compareTo(b == 0 ? 7 : b));
      return '${days.map(dayNumberToLabel).join(' / ')} · ${e.key}';
    }).toList();
    final status = s.status;
    return {
      'id': s.id,
      'code': s.code ?? '',
      'name': s.name,
      'credits': s.credits ?? 5,
      'status': status,
      'professor': s.professor ?? 'Por asignar',
      'schedule': entries.isEmpty ? 'Por definir' : entries.join(' · '),
      'room': s.room ?? 'Por asignar',
      'requisite': 'REQ: —',
      'requisite_alert': false,
      'content_done': s.contentDone,
      'content_total': s.contentTotal,
      'grades_count': s.gradesCount,
      'graded_weight': s.gradedWeight,
      'progress': status == kSubjectApproved
          ? 100
          : (status == kSubjectPending ? 0 : 15),
      'semester': 'Semestre ${s.semester ?? 6}',
      // null = ramo quitado de la malla (sigue en Mis Cursos).
      'semester_number': s.semester,
      'icon': Icons.book_rounded,
    };
  }

  /// Ramos de la malla que se pueden inscribir como curso: los que están
  /// en algún semestre y aún no se cursan (pendientes o reprobados).
  List<Map<String, dynamic>> _enrollableSubjects() {
    // Un ramo ya aprobado no se vuelve a ofrecer, aunque exista otra copia
    // suya en la malla (mismo código o mismo nombre).
    String norm(Object? v) => (v as String?)?.trim().toLowerCase() ?? '';
    final approvedCodes = <String>{};
    final approvedNames = <String>{};
    for (final c in _courses) {
      if (c['status'] != kSubjectApproved) continue;
      if (norm(c['code']).isNotEmpty) approvedCodes.add(norm(c['code']));
      if (norm(c['name']).isNotEmpty) approvedNames.add(norm(c['name']));
    }
    final list = [
      for (final c in _courses)
        if (c['id'] is String &&
            c['semester_number'] is int &&
            (c['status'] == kSubjectPending || c['status'] == kSubjectFailed) &&
            !approvedCodes.contains(norm(c['code'])) &&
            !approvedNames.contains(norm(c['name'])))
          c,
    ];
    list.sort((a, b) {
      final bySem = (a['semester_number'] as int).compareTo(
        b['semester_number'] as int,
      );
      if (bySem != 0) return bySem;
      return ((a['name'] as String?) ?? '').compareTo(
        (b['name'] as String?) ?? '',
      );
    });
    return list;
  }

  /// Etiquetas de los ramos de [ids] que aún no están aprobados (requisitos
  /// que faltan para poder cursar un ramo).
  List<String> _missingPrerequisiteLabels(Iterable<String> ids) {
    final byId = {
      for (final c in _courses)
        if (c['id'] is String) c['id'] as String: c,
    };
    return [
      for (final id in ids)
        if (byId[id] case final c? when c['status'] != kSubjectApproved)
          prerequisiteLabel((c['name'] as String?) ?? '', c['code'] as String?),
    ];
  }

  /// "HH:MM:SS" de la API -> "HH:MM" para render.
  String _shortTime(String raw) {
    final m = hhMmToMinutes(raw);
    return m == null ? raw : minutesToHhMm(m);
  }

  /// Texto HORARIO ("A · B · C" con separador '·' también dentro de cada
  /// entrada) -> entradas individuales "días · bloque".
  List<String> _splitScheduleEntries(String text) {
    final parts = text
        .split('·')
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.length.isOdd) return const [];
    final out = <String>[];
    for (var i = 0; i < parts.length; i += 2) {
      out.add('${parts[i]} · ${parts[i + 1]}');
    }
    return out;
  }

  List<Map<String, dynamic>> get _filteredCourses {
    return _courses.where((c) {
      final q = _searchQuery.trim().toLowerCase();
      final matchesSearch =
          q.isEmpty ||
          (c['name'] as String).toLowerCase().contains(q) ||
          (c['code'] as String).toLowerCase().contains(q) ||
          (c['professor'] as String).toLowerCase().contains(q);
      if (!matchesSearch) return false;
      switch (_statusFilter) {
        case 'Cursando':
          return c['status'] == kSubjectInProgress;
        case 'Pendiente':
          return c['status'] == kSubjectPending;
        case 'Finalizado':
          return c['status'] == kSubjectApproved ||
              c['status'] == kSubjectFailed;
        default:
          return true;
      }
    }).toList();
  }

  /// Abre el detalle como ruta real, con el mismo patrón que Grupos:
  /// `Navigator.push(MaterialPageRoute(...))` (transición por defecto).
  void _openDetail(Map<String, dynamic> course) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => CourseDetailScreen(
          course: course,
          onRefresh: _refreshCourse,
          onEdit: _showEditCourseDialog,
          onDelete: _deleteCourse,
        ),
      ),
    );
  }

  /// Recarga la lista y devuelve la versión actualizada de un curso.
  Future<Map<String, dynamic>?> _refreshCourse(String id) async {
    await _loadCourses();
    for (final course in _courses) {
      if (course['id'] == id) return course;
    }
    return null;
  }

  /// Borra la materia en backend (si aplica) y del store local. La malla
  /// escucha la marca de borrado para quitar el mismo ramo de su vista.
  Future<void> _deleteCourse(Map<String, dynamic> course) async {
    final id = course['id'] as String?;
    if (id == null || id.isEmpty) {
      throw AcademicApiException('El curso no tiene identificador.');
    }
    if (_backendMode) {
      await _academicApi.deleteSubject(id);
    }
    CoursesService.instance.removeCourse(id, asDeletion: true);
  }

  /// Con backend, el alta elige un ramo ya existente en la malla (no crea
  /// ramos nuevos). Sin sesión (mock local) se mantiene el formulario libre.
  Future<void> _showCreateCourseDialog() async {
    final fromCurriculum = _backendMode && _curriculumId != null;
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => fromCurriculum
          ? _CourseDialog(
              curriculumSubjects: _enrollableSubjects(),
              prerequisiteOptionsFor: _prerequisiteOptions,
              missingPrerequisitesFor: _missingPrerequisiteLabels,
              scheduleEntriesFor: _initialScheduleEntries,
            )
          : const _CourseDialog(),
    );

    if (result == null || !mounted) return;

    if (fromCurriculum) {
      final subjectId = result['subject_id'] as String?;
      if (subjectId == null || subjectId.isEmpty) return;
      await _updateCourseBackend(subjectId, result, enrolling: true);
      return;
    }

    CoursesService.instance.addCourse({
      'id': 'course-${DateTime.now().microsecondsSinceEpoch}',
      'code': result['code'],
      'name': result['name'],
      'credits': result['credits'],
      'status': result['status'],
      'professor': result['professor'],
      'schedule': result['schedule'],
      'room': result['room'],
      'requisite': 'REQ: —',
      'requisite_alert': false,
      'progress': result['status'] == kSubjectPending ? 0 : 15,
      'semester': 'Semestre 6',
      'icon': Icons.book_rounded,
    });

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Curso creado correctamente'),
        backgroundColor: AppColors.border,
      ),
    );
  }

  /// Mismo formulario que el alta, precargado con los datos del curso.
  Future<void> _showEditCourseDialog(Map<String, dynamic> course) async {
    final entries = await _initialScheduleEntries(course);
    if (!mounted) return;

    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _CourseDialog(
        initialCourse: course,
        initialScheduleEntries: entries,
        prerequisiteOptions: _backendMode
            ? _prerequisiteOptions(course['id'] as String?)
            : null,
        lockSubjectFields: _backendMode,
      ),
    );
    if (result == null || !mounted) return;

    final id = course['id'] as String?;
    if (id == null || id.isEmpty) return;

    if (_backendMode) {
      await _updateCourseBackend(id, result);
      return;
    }

    final firstRoom = _firstScheduleRoom(result);
    CoursesService.instance.updateCourse(id, {
      'name': result['name'],
      'code': result['code'],
      'credits': result['credits'],
      'status': result['status'],
      'professor': result['professor'],
      'schedule': result['schedule'],
      'room': firstRoom ?? 'Por asignar',
      'progress': _progressForStatus(result['status'] as String),
    });

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Curso actualizado correctamente'),
        backgroundColor: AppColors.border,
      ),
    );
  }

  int _progressForStatus(String status) {
    if (status == kSubjectApproved) return 100;
    if (status == kSubjectPending) return 0;
    return 15;
  }

  List<String> _idList(Object? raw) =>
      raw is List ? raw.whereType<String>().toList() : const [];

  /// Precarga el horario: desde la API si hay sesión (conserva salas por
  /// bloque) o desde el texto del curso en modo local.
  Future<List<_ScheduleEntry>> _initialScheduleEntries(
    Map<String, dynamic> course,
  ) async {
    final subjectId = course['id'] as String?;
    if (_backendMode && subjectId != null && subjectId.isNotEmpty) {
      try {
        final slots = await _academicApi.listSchedules(subjectId);
        return _scheduleEntriesFromSlots(
          slots,
          _realRoom(course['room'] as String?),
        );
      } on AcademicApiException {
        // Si falla, se usa el texto que ya muestra el detalle.
      }
    }
    return _scheduleEntriesFromCourse(course);
  }

  List<_ScheduleEntry> _scheduleEntriesFromCourse(Map<String, dynamic> course) {
    final text = (course['schedule'] as String?)?.trim() ?? '';
    if (text.isEmpty || text == 'Por definir') return const [];
    final room = _realRoom(course['room'] as String?);
    return _splitScheduleEntries(
      text,
    ).map((label) => _ScheduleEntry(label: label, room: room)).toList();
  }

  List<_ScheduleEntry> _scheduleEntriesFromSlots(
    List<AcademicScheduleSlot> slots,
    String? fallbackRoom,
  ) {
    final daysByKey = <String, Set<int>>{};
    final blockByKey = <String, String>{};
    final roomByKey = <String, String?>{};
    for (final slot in slots) {
      final start = hhMmToMinutes(slot.startTime);
      final end = hhMmToMinutes(slot.endTime);
      if (start == null || end == null || end <= start) continue;
      final room = _realRoom(slot.room) ?? fallbackRoom;
      final block = '${minutesToHhMm(start)}–${minutesToHhMm(end)}';
      final key = '$block|${room?.toLowerCase() ?? ''}';
      daysByKey.putIfAbsent(key, () => <int>{}).add(slot.dayOfWeek);
      blockByKey[key] = block;
      roomByKey[key] = room;
    }
    final keys = daysByKey.keys.toList()
      ..sort((a, b) => blockByKey[a]!.compareTo(blockByKey[b]!));
    return keys.map((key) {
      final days = daysByKey[key]!.toList()
        ..sort((a, b) => (a == 0 ? 7 : a).compareTo(b == 0 ? 7 : b));
      return _ScheduleEntry(
        label: '${days.map(dayNumberToLabel).join(' / ')} · ${blockByKey[key]}',
        room: roomByKey[key],
      );
    }).toList();
  }

  /// Actualiza la materia y sincroniza sus horarios (la API no tiene
  /// PATCH de schedule: se borran los que sobran y se crean los nuevos).
  /// Con [enrolling] es el alta de un ramo de la malla como curso. Nombre,
  /// código y créditos solo se envían si vienen en [result] (en modo
  /// backend se editan en la malla).
  Future<void> _updateCourseBackend(
    String subjectId,
    Map<String, dynamic> result, {
    bool enrolling = false,
  }) async {
    final messenger = ScaffoldMessenger.of(context);
    final firstRoom = _firstScheduleRoom(result);
    final verb = enrolling ? 'agregar' : 'actualizar';
    final done = enrolling ? 'agregado' : 'actualizado';
    try {
      await _academicApi.patchSubject(subjectId, {
        for (final key in const ['name', 'code', 'credits'])
          if (result.containsKey(key)) key: result[key],
        'professor': result['professor'] == 'Por asignar'
            ? ''
            : result['professor'],
        'room': firstRoom ?? '',
        'status': result['status'],
      });
    } on AcademicApiException catch (e) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        message: 'No se pudo $verb el curso: ${e.message}',
      );
      return;
    }

    final failed = await _syncSchedules(subjectId, result);
    final prerequisiteFailures = result.containsKey('prerequisite_ids')
        ? await _syncPrerequisites(
            subjectId,
            _idList(result['prerequisite_ids']),
          )
        : const <String>[];
    if (!mounted) return;
    CoursesService.instance.updateCourse(subjectId, {
      for (final key in const ['name', 'code', 'credits'])
        if (result.containsKey(key)) key: result[key],
      'status': result['status'],
      'professor': result['professor'],
      'schedule': result['schedule'],
      'room': firstRoom ?? 'Por asignar',
      'progress': _progressForStatus(result['status'] as String),
    });
    if (result.containsKey('prerequisite_ids')) await _reloadPrerequisites();
    if (!mounted) return;
    if (failed.isEmpty && prerequisiteFailures.isEmpty) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('Curso $done correctamente'),
          backgroundColor: AppColors.border,
        ),
      );
    } else {
      showAppErrorDialog(
        messenger.context,
        message:
            'Curso $done, pero hubo problemas: '
            '${[...failed.map((f) => 'horarios $f'), ...prerequisiteFailures].join('; ')}. '
            'Verifica y reintenta.',
      );
    }
  }

  Future<List<String>> _syncSchedules(
    String subjectId,
    Map<String, dynamic> result,
  ) async {
    final failed = <String>[];
    List<AcademicScheduleSlot> current;
    try {
      current = await _academicApi.listSchedules(subjectId);
    } on AcademicApiException catch (e) {
      return ['no se pudieron leer los horarios (${e.message})'];
    }

    final scheduleText = (result['schedule'] as String?) ?? '';
    final rawRooms = result['schedule_rooms'];
    final scheduleRooms = rawRooms is Map
        ? Map<String, String?>.from(rawRooms)
        : const <String, String?>{};

    final desired = <String, _ScheduleDraftRoom>{};
    if (scheduleText.trim().isNotEmpty && scheduleText != 'Por definir') {
      for (final entry in _splitScheduleEntries(scheduleText)) {
        List<ScheduleDraft> drafts;
        try {
          drafts = expandScheduleEntry(entry);
        } on FormatException {
          failed.add(entry);
          continue;
        }
        final room = _realRoom(scheduleRooms[entry.trim()]);
        for (final draft in drafts) {
          final start = _normTime(draft.startTime);
          final end = _normTime(draft.endTime);
          final key =
              '${draft.dayOfWeek}|$start|$end|${room?.toLowerCase() ?? ''}';
          desired[key] = _ScheduleDraftRoom(
            day: draft.dayOfWeek,
            start: start,
            end: end,
            room: room,
          );
        }
      }
    }

    final currentKeys = <String>{};
    for (final slot in current) {
      final key =
          '${slot.dayOfWeek}|${_normTime(slot.startTime)}|${_normTime(slot.endTime)}|${slot.room?.trim().toLowerCase() ?? ''}';
      currentKeys.add(key);
      if (desired.containsKey(key)) continue;
      try {
        await _academicApi.deleteSchedule(slot.id);
      } on AcademicApiException catch (e) {
        failed.add(
          'eliminar ${dayNumberToLabel(slot.dayOfWeek)} (${e.message})',
        );
      }
    }

    for (final entry in desired.entries) {
      if (currentKeys.contains(entry.key)) continue;
      final draft = entry.value;
      try {
        await _academicApi.createSchedule(
          subjectId: subjectId,
          dayOfWeek: draft.day,
          startTime: draft.start,
          endTime: draft.end,
          room: draft.room,
        );
      } on AcademicApiException catch (e) {
        failed.add('${dayNumberToLabel(draft.day)} (${e.message})');
      }
    }

    return failed;
  }

  String _normTime(String raw) {
    final minutes = hhMmToMinutes(raw);
    return minutes == null ? raw.trim() : minutesToHhMm(minutes);
  }

  @override
  Widget build(BuildContext context) {
    final isDesktop = context.isExpanded;
    final canPop = Navigator.of(context).canPop();

    return Scaffold(
      backgroundColor: AppColors.bg,
      body: SafeArea(
        child: _hasError
            ? _buildErrorState()
            : SingleChildScrollView(
                padding: EdgeInsets.symmetric(
                  horizontal: isDesktop
                      ? AppDimens.spaceXxl
                      : AppDimens.spaceLg,
                  vertical: AppDimens.spaceXl,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      maxWidth: AppDimens.contentMaxWidth,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildHeader(canPop),
                        const SizedBox(height: AppDimens.spaceXl),
                        if (_isLoading)
                          _buildLoadingCard()
                        else
                          _buildListView(context),
                      ],
                    ),
                  ),
                ),
              ),
      ),
    );
  }

  Widget _buildHeader(bool canPop) {
    final breakpoint = context.breakpoint;

    final titleBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'MIS CURSOS',
          style: TextStyle(
            color: AppColors.title,
            fontWeight: FontWeight.w900,
            fontSize: context.isExpanded ? 28 : 22,
            letterSpacing: -0.6,
          ),
        ),
        const SizedBox(height: AppDimens.spaceXs),
        Text(
          'Planifica y visualiza tu progreso académico',
          style: TextStyle(
            color: AppColors.mutedStrong,
            fontWeight: FontWeight.w700,
            fontSize: 12.5,
          ),
        ),
      ],
    );

    final back = canPop
        ? NeobrutalistIconButton(
            icon: Icons.arrow_back_rounded,
            tooltip: 'Volver',
            onPressed: () => Navigator.of(context).pop(),
          )
        : null;

    final action = NeobrutalistButton(
      label: 'Agregar curso',
      icon: Icons.add_rounded,
      variant: NeobrutalistButtonVariant.accent,
      expand: breakpoint == AppBreakpoint.compact,
      onPressed: _showCreateCourseDialog,
    );

    if (breakpoint == AppBreakpoint.compact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (back != null) ...[
                back,
                const SizedBox(width: AppDimens.spaceMd),
              ],
              Expanded(child: titleBlock),
            ],
          ),
          const SizedBox(height: AppDimens.spaceLg),
          action,
        ],
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (back != null) ...[back, const SizedBox(width: AppDimens.spaceMd)],
        Expanded(child: titleBlock),
        const SizedBox(width: AppDimens.spaceMd),
        action,
      ],
    );
  }

  // ---------------------------------------------------------------------
  // LISTADO
  // ---------------------------------------------------------------------
  Widget _buildListView(BuildContext context) {
    final filtered = _filteredCourses;
    final hasFilters =
        _searchQuery.isNotEmpty || _statusFilter != 'Todos los estados';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildFilters(context),
        const SizedBox(height: AppDimens.spaceLg),
        if (_courses.isEmpty)
          _buildEmptyCourses()
        else if (filtered.isEmpty)
          _buildNoResults(hasFilters)
        else
          _buildGrid(context, filtered),
        if (_courses.isNotEmpty) ...[
          const SizedBox(height: AppDimens.spaceXl),
          PerformanceTimelineCard(
            grades: _performanceGrades,
            evaluatedWeight: evaluatedWeightOf(_courses),
          ),
        ],
      ],
    );
  }

  Widget _buildFilters(BuildContext context) {
    final hasFilters =
        _searchQuery.isNotEmpty || _statusFilter != 'Todos los estados';

    final search = TextField(
      onChanged: (v) => setState(() => _searchQuery = v),
      style: TextStyle(
        fontWeight: FontWeight.w700,
        fontSize: 13,
        color: AppColors.text,
      ),
      textInputAction: TextInputAction.search,
      decoration: appInputDecoration('Buscar por nombre, código o profesor…')
          .copyWith(
            prefixIcon: Icon(
              Icons.search_rounded,
              color: AppColors.muted,
              size: 20,
            ),
            filled: true,
            fillColor: AppColors.surface,
          ),
    );

    final filter = Container(
      padding: const EdgeInsets.symmetric(horizontal: AppDimens.spaceMd),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radius),
        boxShadow: AppShadows.badge,
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: _statusFilter,
          icon: Icon(
            Icons.expand_more_rounded,
            size: 20,
            color: AppColors.text,
          ),
          style: TextStyle(
            fontWeight: FontWeight.w800,
            fontSize: 13,
            color: AppColors.text,
          ),
          items: const [
            DropdownMenuItem(
              value: 'Todos los estados',
              child: Text('Todos los estados'),
            ),
            DropdownMenuItem(value: 'Cursando', child: Text('Cursando')),
            DropdownMenuItem(value: 'Pendiente', child: Text('Pendiente')),
            DropdownMenuItem(value: 'Finalizado', child: Text('Finalizado')),
          ],
          onChanged: (v) {
            if (v != null) setState(() => _statusFilter = v);
          },
        ),
      ),
    );

    final clear = hasFilters
        ? NeobrutalistButton(
            label: 'Limpiar',
            icon: Icons.filter_alt_off_rounded,
            variant: NeobrutalistButtonVariant.secondary,
            onPressed: () => setState(() {
              _searchQuery = '';
              _statusFilter = 'Cursando';
            }),
          )
        : null;

    if (context.isCompact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          search,
          const SizedBox(height: AppDimens.spaceSm),
          Row(
            children: [
              Expanded(child: filter),
              if (clear != null) ...[
                const SizedBox(width: AppDimens.spaceSm),
                clear,
              ],
            ],
          ),
        ],
      );
    }

    return Row(
      children: [
        Expanded(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: search,
          ),
        ),
        const SizedBox(width: AppDimens.spaceMd),
        filter,
        if (clear != null) ...[const SizedBox(width: AppDimens.spaceMd), clear],
      ],
    );
  }

  Widget _buildGrid(BuildContext context, List<Map<String, dynamic>> courses) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final cols = switch (context.breakpoint) {
          AppBreakpoint.compact => 1,
          AppBreakpoint.medium => 2,
          AppBreakpoint.expanded => 4,
        };
        final gap = AppDimens.gutter;
        final itemWidth = (width - gap * (cols - 1)) / cols;

        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: courses
              .map(
                (course) => SizedBox(
                  width: itemWidth,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 214),
                    child: _CourseCard(
                      course: course,
                      onTap: () => _openDetail(course),
                    ),
                  ),
                ),
              )
              .toList(),
        );
      },
    );
  }

  Widget _buildEmptyCourses() {
    return Container(
      padding: const EdgeInsets.all(AppDimens.spaceXxl),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radius),
        boxShadow: AppShadows.card,
      ),
      child: Column(
        children: [
          Icon(Icons.menu_book_rounded, size: 40, color: AppColors.muted),
          const SizedBox(height: AppDimens.spaceMd),
          Text(
            'AÚN NO TIENES CURSOS',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: 15,
              letterSpacing: 0.4,
              color: AppColors.text,
            ),
          ),
          const SizedBox(height: AppDimens.spaceXs),
          Text(
            'Agrega tu primer curso para ver unidades, materiales, evaluaciones y asistencia.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 12.5,
              color: AppColors.mutedStrong,
              height: 1.35,
            ),
          ),
          const SizedBox(height: AppDimens.spaceLg),
          NeobrutalistButton(
            label: 'Agregar curso',
            icon: Icons.add_rounded,
            variant: NeobrutalistButtonVariant.accent,
            onPressed: _showCreateCourseDialog,
          ),
        ],
      ),
    );
  }

  Widget _buildNoResults(bool hasFilters) {
    return Container(
      padding: const EdgeInsets.all(AppDimens.spaceXl),
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radius),
      ),
      child: Column(
        children: [
          Icon(Icons.search_off_rounded, size: 36, color: AppColors.muted),
          const SizedBox(height: AppDimens.spaceSm),
          Text(
            'SIN RESULTADOS',
            style: TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: 14,
              letterSpacing: 0.4,
              color: AppColors.text,
            ),
          ),
          const SizedBox(height: AppDimens.spaceXs),
          Text(
            hasFilters
                ? 'No hay cursos que coincidan con los filtros actuales.'
                : 'No hay cursos para mostrar.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 12,
              color: AppColors.mutedStrong,
            ),
          ),
          if (hasFilters) ...[
            const SizedBox(height: AppDimens.spaceLg),
            NeobrutalistButton(
              label: 'Limpiar filtros',
              icon: Icons.filter_alt_off_rounded,
              variant: NeobrutalistButtonVariant.secondary,
              onPressed: () => setState(() {
                _searchQuery = '';
                _statusFilter = 'Cursando';
              }),
            ),
          ],
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------
  // DETALLE
  // ---------------------------------------------------------------------

  Widget _buildLoadingCard() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final cols = switch (context.breakpoint) {
          AppBreakpoint.compact => 1,
          AppBreakpoint.medium => 2,
          AppBreakpoint.expanded => 4,
        };
        final gap = AppDimens.gutter;
        final itemWidth = (width - gap * (cols - 1)) / cols;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.5,
                    color: AppColors.mutedStrong,
                  ),
                ),
                SizedBox(width: AppDimens.spaceSm),
                Text(
                  'CARGANDO CURSOS…',
                  style: TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 11,
                    letterSpacing: 0.6,
                    color: AppColors.mutedStrong,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppDimens.spaceMd),
            Wrap(
              spacing: gap,
              runSpacing: gap,
              children: List.generate(
                cols * 2,
                (_) => SizedBox(
                  width: itemWidth,
                  child: Container(
                    height: 190,
                    decoration: BoxDecoration(
                      color: AppColors.surfaceLow,
                      border: Border.all(
                        color: AppColors.outline,
                        width: AppDimens.borderWidth,
                      ),
                      borderRadius: BorderRadius.circular(AppDimens.radius),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildErrorState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppDimens.spaceXl),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 520),
          padding: const EdgeInsets.all(AppDimens.spaceXxl),
          decoration: BoxDecoration(
            color: AppColors.surface,
            border: Border.all(
              color: AppColors.outline,
              width: AppDimens.borderWidth,
            ),
            borderRadius: BorderRadius.circular(AppDimens.radius),
            boxShadow: AppShadows.card,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.error_outline_rounded,
                size: 48,
                color: AppColors.text,
              ),
              const SizedBox(height: AppDimens.spaceMd),
              Text(
                'NO SE PUDIERON CARGAR TUS CURSOS',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 16,
                  color: AppColors.text,
                ),
              ),
              const SizedBox(height: AppDimens.spaceSm),
              Text(
                'Intenta nuevamente en unos segundos.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                  color: AppColors.mutedStrong,
                ),
              ),
              const SizedBox(height: AppDimens.spaceLg),
              NeobrutalistButton(
                label: 'Reintentar',
                icon: Icons.refresh_rounded,
                variant: NeobrutalistButtonVariant.primary,
                onPressed: _loadCourses,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Detalle del curso como ruta real. Replica el patrón de Grupos:
/// `Navigator.push(MaterialPageRoute(...))` con la transición por defecto.
class CourseDetailScreen extends StatefulWidget {
  const CourseDetailScreen({
    super.key,
    required this.course,
    required this.onRefresh,
    this.onEdit,
    this.onDelete,
  });

  final Map<String, dynamic> course;
  final Future<Map<String, dynamic>?> Function(String id) onRefresh;
  final Future<void> Function(Map<String, dynamic> course)? onEdit;
  final Future<void> Function(Map<String, dynamic> course)? onDelete;

  @override
  State<CourseDetailScreen> createState() => _CourseDetailScreenState();
}

class _CourseDetailScreenState extends State<CourseDetailScreen> {
  late Map<String, dynamic> _course = widget.course;
  late CourseProgressSnapshot _progress = courseProgressFromLocal(
    widget.course,
  );
  final AcademicApi _progressApi = AcademicApi();
  bool _refreshing = false;
  bool _deleting = false;

  @override
  void initState() {
    super.initState();
    _loadProgress();
  }

  @override
  void dispose() {
    _progressApi.dispose();
    super.dispose();
  }

  Future<void> _loadProgress() async {
    final id = _course['id'] as String?;
    if (id == null || id.isEmpty) return;
    try {
      final contents = await _progressApi.listContents(id);
      final grades = await _progressApi.listGrades(id);
      if (!mounted) return;
      final progress = courseProgressFromBackend(
        contents: contents,
        grades: grades,
      );
      setState(() => _progress = progress);
      CoursesService.instance.updateCourse(id, {
        'content_done': progress.contentDone,
        'content_total': progress.contentTotal,
        'grades_count': grades.length,
        'graded_weight': progress.gradedWeight,
      });
    } on AcademicApiException {
      // Sin sesión o backend se conserva el avance local del curso.
    } catch (_) {
      // Un fallo de red no debe romper el detalle.
    }
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    final updated = await widget.onRefresh(_course['id'] as String);
    if (!mounted) return;
    setState(() {
      if (updated != null) _course = updated;
      _refreshing = false;
    });
    await _loadProgress();
  }

  Future<void> _edit() async {
    final onEdit = widget.onEdit;
    if (onEdit == null) return;
    await onEdit(_course);
    if (!mounted) return;
    await _refresh();
  }

  Future<void> _delete() async {
    final onDelete = widget.onDelete;
    if (onDelete == null || _deleting) return;
    final ok = await showNeobrutalistDialog<bool>(
      context: context,
      dialog: NeobrutalistDialog(
        title: 'Eliminar curso',
        content: Text(
          '¿Estás seguro de que quieres eliminar este curso? También será '
          'eliminado de tu malla.',
          style: TextStyle(color: AppColors.text),
        ),
        cancelLabel: 'Cancelar',
        confirmLabel: 'Eliminar',
        confirmVariant: NeobrutalistButtonVariant.danger,
        onConfirm: () => Navigator.of(context).pop(true),
        closeOnConfirm: false,
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _deleting = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await onDelete(_course);
      messenger.showSnackBar(
        SnackBar(
          content: Text('Curso eliminado'),
          backgroundColor: AppColors.border,
        ),
      );
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() => _deleting = false);
      showAppErrorDialog(
        messenger.context,
        message: 'No se pudo eliminar el curso: $e',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final course = _course;
    final name = (course['name'] as String?) ?? '';
    final isCompact = context.isCompact;

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        backgroundColor: AppColors.surface,
        foregroundColor: AppColors.text,
        leading: const BackButton(),
        title: Text(
          'CURSO · ${name.toUpperCase()}',
          style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15),
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: AppDimens.spaceSm),
            child: NeobrutalistIconButton(
              icon: Icons.refresh_rounded,
              tooltip: 'Actualizar',
              onPressed: _refreshing || _deleting ? null : _refresh,
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.symmetric(
            horizontal: isCompact ? AppDimens.spaceLg : AppDimens.spaceXxl,
            vertical: AppDimens.spaceXl,
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1100),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    padding: EdgeInsets.all(
                      isCompact ? AppDimens.spaceLg : AppDimens.spaceXl,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.surface,
                      border: Border.all(
                        color: AppColors.outline,
                        width: AppDimens.borderWidthThick,
                      ),
                      borderRadius: BorderRadius.circular(AppDimens.radius),
                      boxShadow: AppShadows.card,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '${course['code']} · ${course['credits']} CRÉDITOS',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w900,
                                      fontSize: 11,
                                      color: AppColors.mutedStrong,
                                      letterSpacing: 0.6,
                                    ),
                                  ),
                                  const SizedBox(height: AppDimens.spaceXs),
                                  Text(
                                    name.toUpperCase(),
                                    style: TextStyle(
                                      fontWeight: FontWeight.w900,
                                      fontSize: isCompact ? 19 : 24,
                                      color: AppColors.text,
                                      letterSpacing: -0.4,
                                      height: 1.1,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: AppDimens.spaceMd),
                            _CourseStatusBadge(
                              status: course['status'] as String,
                              isAlert: course['requisite_alert'] == true,
                            ),
                          ],
                        ),
                        const SizedBox(height: AppDimens.spaceLg),
                        Wrap(
                          spacing: AppDimens.spaceXl,
                          runSpacing: AppDimens.spaceMd,
                          children: [
                            _DetailMeta(
                              icon: Icons.person_rounded,
                              label: 'PROFESOR',
                              value: course['professor'] as String,
                            ),
                            _DetailMeta(
                              icon: Icons.schedule_rounded,
                              label: 'HORARIO',
                              value: course['schedule'] as String,
                            ),
                            _DetailMeta(
                              icon: Icons.meeting_room_rounded,
                              label: 'SALA',
                              value: course['room'] as String,
                            ),
                            _DetailMeta(
                              icon: Icons.school_rounded,
                              label: 'CRÉDITOS',
                              value: '${course['credits']}',
                            ),
                            if (_hasRequisite(course))
                              _DetailMeta(
                                icon: course['requisite_alert'] == true
                                    ? Icons.warning_amber_rounded
                                    : Icons.account_tree_rounded,
                                label: 'PRERREQUISITOS',
                                value: _requisiteSummary(course),
                              ),
                          ],
                        ),
                        const SizedBox(height: AppDimens.spaceLg),
                        _CourseProgressBars(progress: _progress),
                        if (widget.onEdit != null ||
                            widget.onDelete != null) ...[
                          const SizedBox(height: AppDimens.spaceLg),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: Wrap(
                              spacing: AppDimens.spaceMd,
                              runSpacing: AppDimens.spaceSm,
                              children: [
                                if (widget.onEdit != null)
                                  NeobrutalistButton(
                                    label: 'Editar curso',
                                    icon: Icons.edit_rounded,
                                    variant:
                                        NeobrutalistButtonVariant.secondary,
                                    onPressed: _refreshing || _deleting
                                        ? null
                                        : _edit,
                                  ),
                                if (widget.onDelete != null)
                                  NeobrutalistButton(
                                    label: 'Eliminar curso',
                                    icon: Icons.delete_outline_rounded,
                                    variant: NeobrutalistButtonVariant.danger,
                                    onPressed: _refreshing || _deleting
                                        ? null
                                        : _delete,
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: AppDimens.spaceLg),
                  _CourseSections(
                    course: course,
                    onSectionClosed: _loadProgress,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CoursePreviewProgress extends StatelessWidget {
  const _CoursePreviewProgress({required this.progress});

  final CourseProgressSnapshot progress;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (progress.hasContent)
          _CoursePreviewProgressBar(
            label: 'CONTENIDO',
            percent: progress.contentPercent,
            color: AppColors.accentYellow,
          ),
        if (progress.hasContent && progress.hasGrades)
          const SizedBox(height: AppDimens.spaceSm),
        if (progress.hasGrades)
          _CoursePreviewProgressBar(
            label: 'NOTAS',
            percent: progress.gradesPercent,
            color: AppColors.accentBlueDeep,
          ),
      ],
    );
  }
}

class _CoursePreviewProgressBar extends StatelessWidget {
  const _CoursePreviewProgressBar({
    required this.label,
    required this.percent,
    required this.color,
  });

  final String label;
  final int percent;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              label,
              style: TextStyle(
                fontWeight: FontWeight.w900,
                fontSize: 10,
                letterSpacing: 0.6,
                color: AppColors.mutedStrong,
              ),
            ),
            Text(
              '$percent%',
              style: TextStyle(
                fontWeight: FontWeight.w900,
                fontSize: 11,
                color: AppColors.text,
              ),
            ),
          ],
        ),
        const SizedBox(height: AppDimens.spaceXs),
        Container(
          height: 8,
          decoration: BoxDecoration(
            color: AppColors.surfaceLow,
            border: Border.all(
              color: AppColors.outline,
              width: AppDimens.borderWidth,
            ),
          ),
          child: FractionallySizedBox(
            alignment: Alignment.centerLeft,
            widthFactor: percent / 100,
            child: Container(color: color),
          ),
        ),
      ],
    );
  }
}

class _CourseProgressBars extends StatelessWidget {
  const _CourseProgressBars({required this.progress});

  final CourseProgressSnapshot progress;

  @override
  Widget build(BuildContext context) {
    if (!progress.hasContent && !progress.hasGrades) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (progress.hasContent)
          _CourseProgressBar(
            label: 'AVANCE DE CONTENIDO',
            percent: progress.contentPercent,
            detail:
                '${progress.contentDone} de ${progress.contentTotal} unidades completadas',
            color: AppColors.accentYellow,
          ),
        if (progress.hasContent && progress.hasGrades)
          const SizedBox(height: AppDimens.spaceLg),
        if (progress.hasGrades)
          _CourseProgressBar(
            label: 'AVANCE DE NOTAS',
            percent: progress.gradesPercent,
            detail: 'Ponderación con nota guardada',
            color: AppColors.accentBlueDeep,
          ),
      ],
    );
  }
}

class _CourseProgressBar extends StatelessWidget {
  const _CourseProgressBar({
    required this.label,
    required this.percent,
    required this.detail,
    required this.color,
  });

  final String label;
  final int percent;
  final String detail;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              label,
              style: TextStyle(
                fontWeight: FontWeight.w900,
                fontSize: 11,
                letterSpacing: 0.6,
                color: AppColors.mutedStrong,
              ),
            ),
            Text(
              '$percent%',
              style: TextStyle(
                fontWeight: FontWeight.w900,
                fontSize: 12,
                color: AppColors.text,
              ),
            ),
          ],
        ),
        const SizedBox(height: AppDimens.spaceXs),
        Text(
          detail,
          style: TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 11,
            color: AppColors.muted,
          ),
        ),
        const SizedBox(height: AppDimens.spaceSm),
        Container(
          height: 12,
          decoration: BoxDecoration(
            color: AppColors.surfaceLow,
            border: Border.all(
              color: AppColors.outline,
              width: AppDimens.borderWidth,
            ),
          ),
          child: FractionallySizedBox(
            alignment: Alignment.centerLeft,
            widthFactor: percent / 100,
            child: Container(color: color),
          ),
        ),
      ],
    );
  }
}

class _CourseSections extends StatelessWidget {
  const _CourseSections({required this.course, this.onSectionClosed});

  final Map<String, dynamic> course;
  final Future<void> Function()? onSectionClosed;

  @override
  Widget build(BuildContext context) {
    final name = (course['name'] as String?) ?? '';
    final code = (course['code'] as String?) ?? '';
    final subjectId = (course['id'] as String?) ?? '';
    final breakpoint = context.breakpoint;

    final actions =
        <
          ({
            IconData icon,
            String label,
            NeobrutalistButtonVariant variant,
            WidgetBuilder builder,
          })
        >[
          (
            icon: Icons.menu_book_rounded,
            label: 'Ver Unidades',
            variant: NeobrutalistButtonVariant.secondary,
            builder: (_) => UnitsWindow(
              subjectId: subjectId,
              subjectName: name,
              subjectCode: code,
            ),
          ),
          (
            icon: Icons.description_rounded,
            label: 'Ver Materiales',
            variant: NeobrutalistButtonVariant.secondary,
            builder: (_) => AllNotesScreen(
              initialSubjectCode: code,
              initialSubjectId: subjectId,
              initialSubjectName: name,
              showBackButton: true,
            ),
          ),
          (
            icon: Icons.bar_chart_rounded,
            label: 'Ver Evaluaciones',
            variant: NeobrutalistButtonVariant.secondary,
            builder: (_) =>
                EvaluationsWindow(subjectId: subjectId, subjectName: name),
          ),
          (
            icon: Icons.fact_check_rounded,
            label: 'Ver Asistencia',
            variant: NeobrutalistButtonVariant.secondary,
            builder: (_) => AttendanceScreen(initialSubjectId: subjectId),
          ),
        ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'SECCIONES DEL CURSO',
          style: TextStyle(
            fontWeight: FontWeight.w900,
            fontSize: 12,
            letterSpacing: 0.6,
            color: AppColors.mutedStrong,
          ),
        ),
        const SizedBox(height: AppDimens.spaceXs),
        Text(
          'Cada sección se abre en su propia ventana.',
          style: TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 12,
            color: AppColors.mutedStrong,
          ),
        ),
        const SizedBox(height: AppDimens.spaceMd),
        LayoutBuilder(
          builder: (context, constraints) {
            final cols = breakpoint == AppBreakpoint.compact
                ? 1
                : breakpoint == AppBreakpoint.medium
                ? 2
                : 4;
            final gap = AppDimens.spaceMd;
            final itemWidth = (constraints.maxWidth - gap * (cols - 1)) / cols;

            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: actions
                  .map(
                    (action) => SizedBox(
                      width: itemWidth,
                      child: NeobrutalistButton(
                        label: action.label,
                        icon: action.icon,
                        variant: action.variant,
                        expand: true,
                        onPressed: () async {
                          await Navigator.of(context).push(
                            MaterialPageRoute<void>(builder: action.builder),
                          );
                          await onSectionClosed?.call();
                        },
                      ),
                    ),
                  )
                  .toList(),
            );
          },
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------
// Widgets locales
// ---------------------------------------------------------------------
class _CourseCard extends StatelessWidget {
  const _CourseCard({required this.course, required this.onTap});

  final Map<String, dynamic> course;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final status = course['status'] as String;
    final isAlert = course['requisite_alert'] == true;
    final progress = courseProgressFromLocal(course);
    final professor = (course['professor'] as String?) ?? 'Sin profesor';
    final schedule = (course['schedule'] as String?) ?? 'Sin horario';
    final room = (course['room'] as String?) ?? 'Sin sala';

    return NeobrutalistCard(
      onTap: onTap,
      semanticLabel: 'Abrir curso ${course['name']}',
      padding: const EdgeInsets.all(AppDimens.spaceLg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      (course['name'] as String).toUpperCase(),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 14.5,
                        color: AppColors.text,
                        height: 1.15,
                        letterSpacing: -0.2,
                      ),
                    ),
                    const SizedBox(height: AppDimens.spaceXs),
                    Text(
                      '${course['code']} · ${course['credits']} créditos',
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 11,
                        color: AppColors.mutedStrong,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppDimens.spaceSm),
              _CourseStatusBadge(status: status, isAlert: isAlert),
            ],
          ),
          const SizedBox(height: AppDimens.spaceMd),
          _CourseMeta(icon: Icons.person_rounded, text: professor),
          const SizedBox(height: AppDimens.spaceXs),
          _CourseMeta(icon: Icons.schedule_rounded, text: schedule),
          const SizedBox(height: AppDimens.spaceXs),
          _CourseMeta(icon: Icons.meeting_room_rounded, text: room),
          if (_hasRequisite(course)) ...[
            const SizedBox(height: AppDimens.spaceXs),
            _CourseMeta(
              icon: isAlert
                  ? Icons.warning_amber_rounded
                  : Icons.account_tree_rounded,
              text: _requisiteSummary(course),
            ),
          ],
          if (progress.hasContent || progress.hasGrades) ...[
            const SizedBox(height: AppDimens.spaceMd),
            _CoursePreviewProgress(progress: progress),
          ],
        ],
      ),
    );
  }
}

/// ¿El curso tiene prerrequisitos reales (no el "REQ: —" de relleno)?
bool _hasRequisite(Map<String, dynamic> course) {
  final ids = course['prerequisite_ids'];
  if (ids is List) return ids.isNotEmpty;
  final text = (course['requisite'] as String?)?.trim() ?? '';
  return text.isNotEmpty && text != 'REQ: —';
}

/// "REQ: A, B" o, si faltan por aprobar, "Falta aprobar: A".
String _requisiteSummary(Map<String, dynamic> course) {
  final missing = course['prerequisite_missing'];
  if (course['requisite_alert'] == true &&
      missing is List &&
      missing.isNotEmpty) {
    return 'Falta aprobar: ${missing.whereType<String>().join(', ')}';
  }
  return (course['requisite'] as String?) ?? 'REQ: —';
}

class _CourseStatusBadge extends StatelessWidget {
  const _CourseStatusBadge({required this.status, required this.isAlert});

  final String status;
  final bool isAlert;

  @override
  Widget build(BuildContext context) {
    if (isAlert || status == kSubjectFailed) {
      return const NeobrutalistBadge(
        label: 'Alerta requisito',
        tone: NeobrutalistTone.danger,
        compact: true,
      );
    }
    switch (status) {
      case kSubjectInProgress:
        return const NeobrutalistBadge(
          label: 'Cursando',
          tone: NeobrutalistTone.success,
          compact: true,
        );
      case kSubjectPending:
        return const NeobrutalistBadge(
          label: 'Pendiente',
          tone: NeobrutalistTone.accent,
          compact: true,
        );
      case kSubjectApproved:
        return const NeobrutalistBadge(
          label: 'Al día',
          tone: NeobrutalistTone.success,
          compact: true,
        );
      default:
        return NeobrutalistBadge(
          label: status,
          tone: NeobrutalistTone.neutral,
          compact: true,
        );
    }
  }
}

class _CourseMeta extends StatelessWidget {
  const _CourseMeta({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 14, color: AppColors.mutedStrong),
        const SizedBox(width: AppDimens.spaceXs),
        Expanded(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 11.5,
              color: AppColors.mutedStrong,
            ),
          ),
        ),
      ],
    );
  }
}

class _DetailMeta extends StatelessWidget {
  const _DetailMeta({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 150, maxWidth: 260),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(icon, size: 14, color: AppColors.mutedStrong),
              const SizedBox(width: AppDimens.spaceXs),
              Text(
                label,
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 10,
                  letterSpacing: 0.5,
                  color: AppColors.mutedStrong,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppDimens.spaceXs),
          Text(
            value,
            style: TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: 13,
              color: AppColors.text,
              height: 1.25,
            ),
          ),
        ],
      ),
    );
  }
}

/// Formulario de curso como StatefulWidget dedicado. Se reutiliza para
/// crear y editar: con [initialCourse] precarga los datos existentes. Los
/// TextEditingController viven en su State (initState) y se liberan en
/// dispose(), momento en que la ruta del diálogo ya desmontó sus widgets.
/// Esto evita el assert de ChangeNotifier '_dependents.isEmpty' que ocurría
/// al disponer los controladores justo después del pop del showDialog.
/// Ramos por página en el selector de "Agregar curso".
const int _kSubjectsPerPage = 4;

class _CourseDialog extends StatefulWidget {
  const _CourseDialog({
    this.initialCourse,
    this.initialScheduleEntries = const [],
    this.prerequisiteOptions,
    this.curriculumSubjects,
    this.prerequisiteOptionsFor,
    this.missingPrerequisitesFor,
    this.scheduleEntriesFor,
    this.lockSubjectFields = false,
  });

  final Map<String, dynamic>? initialCourse;
  final List<_ScheduleEntry> initialScheduleEntries;

  /// Ramos elegibles como prerrequisito. `null` = no disponible (modo
  /// local, sin backend): el selector no se muestra.
  final List<_PrerequisiteOption>? prerequisiteOptions;

  /// Ramos de la malla que se pueden agregar como curso. Si no es `null`,
  /// el alta elige uno de ellos en vez de escribir nombre, código y
  /// créditos: la malla es el único lugar donde se crean ramos.
  final List<Map<String, dynamic>>? curriculumSubjects;

  /// Prerrequisitos elegibles para el ramo elegido de la malla.
  final List<_PrerequisiteOption> Function(String subjectId)?
  prerequisiteOptionsFor;

  /// Requisitos aún no aprobados entre los ids dados (para alertar al
  /// inscribir un ramo sin haber aprobado sus prerrequisitos).
  final List<String> Function(Iterable<String> ids)? missingPrerequisitesFor;

  /// Horario que ya tiene el ramo elegido de la malla (para no perderlo).
  final Future<List<_ScheduleEntry>> Function(Map<String, dynamic> subject)?
  scheduleEntriesFor;

  /// Nombre, código y créditos vienen de la malla: se muestran sin editar.
  final bool lockSubjectFields;

  @override
  State<_CourseDialog> createState() => _CourseDialogState();
}

class _CourseDialogState extends State<_CourseDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameCtrl;
  late final TextEditingController _codeCtrl;
  late final TextEditingController _creditsCtrl;
  late final TextEditingController _professorCtrl;
  late String _status;
  // Bloques de horario añadidos, p.ej. 'Lun / Mié · 10:00–11:30', con su
  // sala opcional.
  late final List<_ScheduleEntry> _scheduleEntries;
  late final Set<String> _selectedPrerequisites;
  List<_PrerequisiteOption>? _prereqOptions;
  String? _selectedSubjectId;
  final TextEditingController _subjectSearchCtrl = TextEditingController();
  String _subjectSearch = '';

  /// Página actual del selector de ramos (0-based).
  int _subjectPage = 0;

  /// Prerrequisitos marcados que todavía no están aprobados.
  List<String> get _missingPrerequisites =>
      widget.missingPrerequisitesFor?.call(_selectedPrerequisites) ?? const [];

  bool get _isEditing => widget.initialCourse != null;
  bool get _pickFromCurriculum => widget.curriculumSubjects != null;
  bool get _subjectLocked => _pickFromCurriculum || widget.lockSubjectFields;

  Map<String, dynamic>? get _selectedSubject {
    final id = _selectedSubjectId;
    if (id == null) return null;
    for (final s in widget.curriculumSubjects ?? const []) {
      if (s['id'] == id) return s;
    }
    return null;
  }

  /// Elige un ramo de la malla: precarga profesor, horario y
  /// prerrequisitos que ya tenga.
  Future<void> _selectSubject(String? id) async {
    if (id == null || id == _selectedSubjectId) return;
    setState(() => _selectedSubjectId = id);
    final subject = _selectedSubject;
    if (subject == null) return;
    final options = widget.prerequisiteOptionsFor?.call(id);
    final available = {for (final o in options ?? const []) o.id};
    final initial = subject['prerequisite_ids'];
    final professor = subject['professor'] as String?;
    setState(() {
      _prereqOptions = options;
      _selectedPrerequisites
        ..clear()
        ..addAll([
          if (initial is List)
            for (final p in initial.whereType<String>())
              if (available.contains(p)) p,
        ]);
      _professorCtrl.text = professor == null || professor == 'Por asignar'
          ? ''
          : professor;
      _scheduleEntries.clear();
    });
    final loader = widget.scheduleEntriesFor;
    if (loader == null) return;
    final entries = await loader(subject);
    if (!mounted || _selectedSubjectId != id) return;
    setState(() {
      _scheduleEntries
        ..clear()
        ..addAll(entries);
    });
  }

  @override
  void initState() {
    super.initState();
    final course = widget.initialCourse;
    final credits = course?['credits'];
    final professor = course?['professor'] as String?;
    _nameCtrl = TextEditingController(text: (course?['name'] as String?) ?? '');
    _codeCtrl = TextEditingController(text: (course?['code'] as String?) ?? '');
    _creditsCtrl = TextEditingController(text: '${credits ?? 5}');
    _professorCtrl = TextEditingController(
      text: professor == null || professor == 'Por asignar' ? '' : professor,
    );
    _status = (course?['status'] as String?) ?? kSubjectInProgress;
    _scheduleEntries = List<_ScheduleEntry>.of(widget.initialScheduleEntries);
    _prereqOptions = widget.prerequisiteOptions;
    final available = {
      for (final o in widget.prerequisiteOptions ?? const []) o.id,
    };
    final initial = course?['prerequisite_ids'];
    _selectedPrerequisites = {
      if (initial is List)
        for (final id in initial.whereType<String>())
          if (available.contains(id)) id,
    };
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _codeCtrl.dispose();
    _creditsCtrl.dispose();
    _professorCtrl.dispose();
    _subjectSearchCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    final subject = _selectedSubject;
    if (_pickFromCurriculum && subject == null) return;
    final missing = _missingPrerequisites;
    if (_pickFromCurriculum && missing.isNotEmpty) {
      final proceed = await _confirmMissingPrerequisites(
        (subject?['name'] as String?) ?? 'este ramo',
        missing,
      );
      if (proceed != true || !mounted) return;
    }
    Navigator.of(context).pop({
      if (subject != null) 'subject_id': subject['id'],
      if (!_subjectLocked) ...{
        'name': _nameCtrl.text.trim(),
        'code': _codeCtrl.text.trim().toUpperCase(),
        'credits': int.tryParse(_creditsCtrl.text) ?? 5,
      },
      'status': _status,
      'professor': _professorCtrl.text.trim().isEmpty
          ? 'Por asignar'
          : _professorCtrl.text.trim(),
      'schedule': _scheduleEntries.isEmpty
          ? 'Por definir'
          : _scheduleEntries.map((e) => e.label).join(' · '),
      'schedule_rooms': <String, String?>{
        for (final entry in _scheduleEntries) entry.label: entry.room,
      },
      'room': 'Por asignar',
      if (_prereqOptions != null)
        'prerequisite_ids': _selectedPrerequisites.toList(),
    });
  }

  Future<bool?> _confirmMissingPrerequisites(
    String subjectName,
    List<String> missing,
  ) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppDimens.radius),
          side: BorderSide(color: AppColors.outline, width: 3),
        ),
        title: Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: AppColors.error),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'REQUISITOS PENDIENTES',
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 16,
                  color: AppColors.text,
                ),
              ),
            ),
          ],
        ),
        content: Text(
          'Para cursar "$subjectName" primero debes aprobar:\n'
          '${missing.map((m) => '• $m').join('\n')}\n\n'
          '¿Quieres agregarlo de todas formas?',
          style: TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 13,
            height: 1.4,
            color: AppColors.text,
          ),
        ),
        actions: [
          NeobrutalistButton(
            label: 'Cancelar',
            variant: NeobrutalistButtonVariant.secondary,
            onPressed: () => Navigator.of(ctx).pop(false),
          ),
          NeobrutalistButton(
            label: 'Agregar igual',
            variant: NeobrutalistButtonVariant.danger,
            onPressed: () => Navigator.of(ctx).pop(true),
          ),
        ],
      ),
    );
  }

  /// Aviso en el formulario: el ramo elegido tiene requisitos sin aprobar.
  Widget _buildMissingPrerequisitesWarning(List<String> missing) {
    return Container(
      key: const ValueKey('missing-prerequisites-warning'),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.errorTint,
        border: Border.all(color: AppColors.outline, width: 2),
        borderRadius: BorderRadius.circular(AppDimens.radius),
        boxShadow: AppShadows.badge,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.warning_amber_rounded, size: 18, color: AppColors.error),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Aún no apruebas sus requisitos: ${missing.join(', ')}.',
              style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 11.5,
                height: 1.35,
                color: AppColors.errorInk,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Ramos del selector que calzan con la búsqueda (nombre o código).
  List<Map<String, dynamic>> _filteredSubjects(
    List<Map<String, dynamic>> subjects,
  ) {
    final q = _subjectSearch.trim().toLowerCase();
    if (q.isEmpty) return subjects;
    return [
      for (final s in subjects)
        if (((s['name'] as String?) ?? '').toLowerCase().contains(q) ||
            ((s['code'] as String?) ?? '').toLowerCase().contains(q))
          s,
    ];
  }

  /// Botones de página: anterior, números (ventana de hasta 5) y siguiente.
  Widget _buildSubjectPager(int page, int pageCount) {
    const window = 5;
    var first = page - window ~/ 2;
    if (first > pageCount - window) first = pageCount - window;
    if (first < 0) first = 0;
    final last = math.min(pageCount - 1, first + window - 1);

    Widget pageButton({
      required Key key,
      required String tooltip,
      required VoidCallback? onTap,
      Widget? child,
      bool selected = false,
    }) {
      final enabled = onTap != null;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: Tooltip(
          message: tooltip,
          child: Material(
            color: selected ? AppColors.accentYellow : AppColors.surface,
            shape: RoundedRectangleBorder(
              side: BorderSide(
                color: enabled || selected
                    ? AppColors.outline
                    : AppColors.outline.withValues(alpha: 0.3),
                width: 2,
              ),
              borderRadius: BorderRadius.circular(AppDimens.radius),
            ),
            child: InkWell(
              key: key,
              onTap: onTap,
              child: SizedBox(
                width: 30,
                height: 30,
                child: Center(child: child),
              ),
            ),
          ),
        ),
      );
    }

    void goTo(int p) => setState(() => _subjectPage = p);

    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        pageButton(
          key: const ValueKey('curriculum-subject-prev'),
          tooltip: 'Página anterior',
          onTap: page > 0 ? () => goTo(page - 1) : null,
          child: Icon(
            Icons.chevron_left_rounded,
            size: 20,
            color: page > 0
                ? AppColors.text
                : AppColors.muted.withValues(alpha: 0.5),
          ),
        ),
        for (var p = first; p <= last; p++)
          pageButton(
            key: ValueKey('curriculum-subject-page-${p + 1}'),
            tooltip: 'Página ${p + 1}',
            selected: p == page,
            onTap: p == page ? null : () => goTo(p),
            child: Text(
              '${p + 1}',
              style: TextStyle(
                fontWeight: FontWeight.w900,
                fontSize: 12,
                color: AppColors.text,
              ),
            ),
          ),
        pageButton(
          key: const ValueKey('curriculum-subject-next'),
          tooltip: 'Página siguiente',
          onTap: page < pageCount - 1 ? () => goTo(page + 1) : null,
          child: Icon(
            Icons.chevron_right_rounded,
            size: 20,
            color: page < pageCount - 1
                ? AppColors.text
                : AppColors.muted.withValues(alpha: 0.5),
          ),
        ),
      ],
    );
  }

  /// Selector del ramo de la malla (alta) con su resumen de solo lectura.
  List<Widget> _buildCurriculumPicker() {
    final subjects = widget.curriculumSubjects!;
    if (subjects.isEmpty) {
      return [
        const AppFieldLabel('RAMO DE LA MALLA'),
        const SizedBox(height: 6),
        Text(
          'No hay ramos pendientes en tu malla. Agrégalos primero en '
          'Malla curricular y vuelve aquí para inscribirlos.',
          style: TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 12,
            color: AppColors.mutedStrong,
            height: 1.35,
          ),
        ),
      ];
    }
    final subject = _selectedSubject;
    final matches = _filteredSubjects(subjects);
    final pageCount = math.max(
      1,
      (matches.length + _kSubjectsPerPage - 1) ~/ _kSubjectsPerPage,
    );
    final page = _subjectPage.clamp(0, pageCount - 1);
    final visible = matches
        .skip(page * _kSubjectsPerPage)
        .take(_kSubjectsPerPage)
        .toList();
    return [
      const AppFieldLabel('RAMO DE LA MALLA'),
      const SizedBox(height: 6),
      TextField(
        key: const ValueKey('curriculum-subject-search'),
        controller: _subjectSearchCtrl,
        onChanged: (v) => setState(() {
          _subjectSearch = v;
          _subjectPage = 0;
        }),
        textInputAction: TextInputAction.search,
        style: TextStyle(
          fontWeight: FontWeight.w700,
          fontSize: 13,
          color: AppColors.text,
        ),
        decoration: appInputDecoration('Buscar ramo por nombre o código…')
            .copyWith(
              prefixIcon: Icon(
                Icons.search_rounded,
                color: AppColors.muted,
                size: 20,
              ),
              suffixIcon: _subjectSearch.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Limpiar búsqueda',
                      icon: Icon(
                        Icons.close_rounded,
                        size: 18,
                        color: AppColors.muted,
                      ),
                      onPressed: () => setState(() {
                        _subjectSearchCtrl.clear();
                        _subjectSearch = '';
                        _subjectPage = 0;
                      }),
                    ),
            ),
      ),
      const SizedBox(height: 6),
      FormField<String>(
        key: const ValueKey('curriculum-subject-picker'),
        validator: (_) =>
            _selectedSubjectId == null ? 'Elige un ramo de tu malla' : null,
        builder: (field) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              decoration: BoxDecoration(
                color: AppColors.bg,
                border: Border.all(
                  color: field.hasError ? AppColors.error : AppColors.outline,
                  width: 2,
                ),
                borderRadius: BorderRadius.circular(AppDimens.radius),
              ),
              child: visible.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(
                        'Ningún ramo coincide con "${_subjectSearch.trim()}".',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 12,
                          color: AppColors.muted,
                        ),
                      ),
                    )
                  // Column (no ListView): el AlertDialog mide el ancho
                  // intrínseco de su contenido y un viewport no lo soporta.
                  // Con 4 ramos por página no hace falta scroll.
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var i = 0; i < visible.length; i++) ...[
                          if (i > 0)
                            Divider(height: 1, color: AppColors.outline),
                          Builder(
                            builder: (context) {
                              final s = visible[i];
                              final id = s['id'] as String;
                              final selected = id == _selectedSubjectId;
                              return Material(
                                color: selected
                                    ? AppColors.accentYellow
                                    : Colors.transparent,
                                child: InkWell(
                                  key: ValueKey('curriculum-subject-$id'),
                                  onTap: () {
                                    _selectSubject(id);
                                    field.didChange(id);
                                  },
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 9,
                                    ),
                                    child: Row(
                                      children: [
                                        Icon(
                                          selected
                                              ? Icons
                                                    .radio_button_checked_rounded
                                              : Icons
                                                    .radio_button_unchecked_rounded,
                                          size: 16,
                                          color: AppColors.text,
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            _subjectOptionLabel(s),
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontWeight: selected
                                                  ? FontWeight.w900
                                                  : FontWeight.w700,
                                              fontSize: 13,
                                              color: AppColors.text,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ],
                      ],
                    ),
            ),
            if (pageCount > 1) ...[
              const SizedBox(height: 8),
              _buildSubjectPager(page, pageCount),
              const SizedBox(height: 4),
              Text(
                'Página ${page + 1} de $pageCount · ${matches.length} ramos',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 10.5,
                  color: AppColors.muted,
                ),
              ),
            ],
            if (field.hasError) ...[
              const SizedBox(height: 4),
              Text(
                field.errorText!,
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 11,
                  color: AppColors.error,
                ),
              ),
            ],
          ],
        ),
      ),
      if (subject != null) ...[
        const SizedBox(height: 8),
        _SubjectSummary(subject: subject),
      ],
    ];
  }

  static String _subjectOptionLabel(Map<String, dynamic> s) {
    final code = (s['code'] as String?)?.trim() ?? '';
    final name = (s['name'] as String?) ?? '';
    final sem = s['semester_number'];
    return [
      if (code.isNotEmpty) code,
      name,
      if (sem is int) 'Sem $sem',
    ].join(' · ');
  }

  void _removeScheduleEntry(int index) {
    setState(() {
      _scheduleEntries.removeAt(index);
    });
  }

  /// Abre el popup compacto de horario (días + bloque) que devuelve la
  /// lista final de entradas añadidas.
  Future<void> _openSchedulePicker() async {
    final result = await showDialog<List<_ScheduleEntry>>(
      context: context,
      builder: (_) => _SchedulePickerDialog(
        initialEntries: List<_ScheduleEntry>.of(_scheduleEntries),
      ),
    );
    if (result == null) return;
    setState(() {
      _scheduleEntries
        ..clear()
        ..addAll(result);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      child: AlertDialog(
        backgroundColor: AppColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppDimens.radius),
          side: BorderSide(color: AppColors.outline, width: 3),
        ),
        title: Text(
          _isEditing
              ? 'EDITAR CURSO'
              : (_pickFromCurriculum ? 'AGREGAR CURSO' : 'CREAR NUEVO CURSO'),
          style: TextStyle(
            fontWeight: FontWeight.w900,
            fontSize: 16,
            color: AppColors.text,
          ),
        ),
        content: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_pickFromCurriculum)
                  ..._buildCurriculumPicker()
                else if (widget.lockSubjectFields) ...[
                  const AppFieldLabel('RAMO'),
                  const SizedBox(height: 6),
                  _SubjectSummary(subject: widget.initialCourse!),
                ] else ...[
                  const AppFieldLabel('NOMBRE DEL RAMO'),
                  const SizedBox(height: 6),
                  // Recomienda el nombre canónico y similares mientras se escribe.
                  SubjectNameField(
                    controller: _nameCtrl,
                    hint: 'Sistemas Inteligentes',
                    validator: (v) {
                      if (v == null || v.trim().isEmpty) return 'Requerido';
                      if (v.trim().length < 3) return 'Mínimo 3 caracteres';
                      return null;
                    },
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const AppFieldLabel('CÓDIGO'),
                            const SizedBox(height: 6),
                            TextFormField(
                              controller: _codeCtrl,
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 13,
                                color: AppColors.text,
                              ),
                              decoration: appInputDecoration('INFO-301'),
                              inputFormatters: [
                                LengthLimitingTextInputFormatter(20),
                              ],
                              validator: (v) {
                                if (!isValidSubjectCode(v)) return 'Requerido';
                                return null;
                              },
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const AppFieldLabel('CRÉDITOS'),
                            const SizedBox(height: 6),
                            TextFormField(
                              controller: _creditsCtrl,
                              keyboardType: TextInputType.number,
                              inputFormatters: [
                                FilteringTextInputFormatter.digitsOnly,
                                LengthLimitingTextInputFormatter(2),
                              ],
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 13,
                                color: AppColors.text,
                              ),
                              decoration: appInputDecoration('5'),
                              validator: (v) {
                                final n = int.tryParse(v ?? '');
                                if (n == null) return 'Requerido';
                                if (n < 1 || n > 12) return '1-12';
                                return null;
                              },
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 12),
                const AppFieldLabel('PROFESOR'),
                const SizedBox(height: 6),
                TextFormField(
                  controller: _professorCtrl,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                    color: AppColors.text,
                  ),
                  decoration: appInputDecoration('Prof. Apellido'),
                ),
                const SizedBox(height: 12),
                // Selector compacto: un botón abre el popup de horario/sala
                // (días + bloque), agregando entradas tipo
                // 'Lun / Mié · 10:00–11:30'.
                Row(
                  children: [
                    Text(
                      'HORARIO SEMANAL',
                      style: TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 11,
                        color: AppColors.text,
                        letterSpacing: 0.5,
                      ),
                    ),
                    const Spacer(),
                    if (_scheduleEntries.isNotEmpty)
                      InkWell(
                        onTap: () {
                          setState(() {
                            _scheduleEntries.clear();
                          });
                        },
                        child: Text(
                          'LIMPIAR',
                          style: TextStyle(
                            fontWeight: FontWeight.w900,
                            fontSize: 10,
                            color: AppColors.error,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                NeobrutalistButton(
                  label: 'SELECCIONAR HORARIO/SALA',
                  icon: Icons.calendar_month_rounded,
                  variant: NeobrutalistButtonVariant.secondary,
                  expand: true,
                  onPressed: _openSchedulePicker,
                ),
                const SizedBox(height: 8),
                if (_scheduleEntries.isEmpty)
                  Text(
                    'Elige días y franjas en el popup para armar el horario.',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 10,
                      color: AppColors.muted,
                    ),
                  )
                else
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (var i = 0; i < _scheduleEntries.length; i++)
                        _ScheduleEntryChip(
                          label: _scheduleEntries[i].label,
                          room: _scheduleEntries[i].room,
                          onDelete: () => _removeScheduleEntry(i),
                        ),
                    ],
                  ),
                if (_prereqOptions != null) ...[
                  const SizedBox(height: 12),
                  const AppFieldLabel('PRERREQUISITOS'),
                  const SizedBox(height: 6),
                  if (_prereqOptions!.isEmpty)
                    Text(
                      'Agrega otros ramos para poder elegirlos como prerrequisito.',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 10,
                        color: AppColors.muted,
                      ),
                    )
                  else ...[
                    Text(
                      'Ramos que debes aprobar antes de cursar este.',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 10,
                        color: AppColors.muted,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final option in _prereqOptions!)
                          _PrerequisiteChip(
                            key: ValueKey('prerequisite-${option.id}'),
                            label: option.label,
                            selected: _selectedPrerequisites.contains(
                              option.id,
                            ),
                            onTap: () => setState(() {
                              if (!_selectedPrerequisites.add(option.id)) {
                                _selectedPrerequisites.remove(option.id);
                              }
                            }),
                          ),
                      ],
                    ),
                  ],
                  if (_pickFromCurriculum &&
                      _missingPrerequisites.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    _buildMissingPrerequisitesWarning(_missingPrerequisites),
                  ],
                ],
                const SizedBox(height: 12),
                const AppFieldLabel('ESTADO'),
                const SizedBox(height: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: AppColors.bg,
                    border: Border.all(color: AppColors.outline, width: 2),
                    borderRadius: BorderRadius.circular(AppDimens.radius),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: _status,
                      isExpanded: true,
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 13,
                        color: AppColors.text,
                      ),
                      items: const [
                        DropdownMenuItem(
                          value: kSubjectInProgress,
                          child: Text('Cursando'),
                        ),
                        DropdownMenuItem(
                          value: kSubjectPending,
                          child: Text('Pendiente'),
                        ),
                        DropdownMenuItem(
                          value: kSubjectApproved,
                          child: Text('Finalizado · Aprobado'),
                        ),
                        DropdownMenuItem(
                          value: kSubjectFailed,
                          child: Text('Finalizado · Reprobado'),
                        ),
                      ],
                      onChanged: (v) {
                        if (v != null) setState(() => _status = v);
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(
              'CANCELAR',
              style: TextStyle(
                fontWeight: FontWeight.w800,
                color: AppColors.muted,
              ),
            ),
          ),
          ElevatedButton(
            onPressed: _pickFromCurriculum && widget.curriculumSubjects!.isEmpty
                ? null
                : _submit,
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.accentYellow,
              foregroundColor: AppColors.text,
              side: BorderSide(color: AppColors.outline, width: 2),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppDimens.radius),
              ),
            ),
            child: Text(
              _isEditing
                  ? 'GUARDAR CAMBIOS'
                  : (_pickFromCurriculum ? 'AGREGAR CURSO' : 'CREAR RAMO'),
              style: const TextStyle(fontWeight: FontWeight.w900),
            ),
          ),
        ],
      ),
    );
  }
}

/// Popup compacto para armar el horario al crear un curso (estilo Agendar
/// Reunión): chips de días (multi-selección), chips de bloque/hora común,
/// botón 'AÑADIR BLOQUE' y la lista de bloques ya añadidos. Devuelve la
/// lista final de entradas cuando se confirma con 'LISTO'.
/// Datos del ramo que vienen de la malla (nombre, código, créditos y
/// semestre), de solo lectura en el formulario de curso.
class _SubjectSummary extends StatelessWidget {
  const _SubjectSummary({required this.subject});

  final Map<String, dynamic> subject;

  @override
  Widget build(BuildContext context) {
    final code = (subject['code'] as String?)?.trim() ?? '';
    final credits = subject['credits'];
    final sem = subject['semester_number'];
    final meta = [
      if (code.isNotEmpty) code,
      if (credits != null) '$credits créditos',
      if (sem is int) 'Semestre $sem',
    ].join(' · ');
    return Container(
      key: const ValueKey('course-subject-summary'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.bg,
        border: Border.all(color: AppColors.outline, width: 2),
        borderRadius: BorderRadius.circular(AppDimens.radius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            (subject['name'] as String?) ?? '',
            style: TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: 14,
              color: AppColors.text,
            ),
          ),
          if (meta.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              meta,
              style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 12,
                color: AppColors.mutedStrong,
              ),
            ),
          ],
          const SizedBox(height: 6),
          Text(
            'Nombre, código y créditos se editan en Malla curricular.',
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 10,
              color: AppColors.muted,
            ),
          ),
        ],
      ),
    );
  }
}

/// Ramo que se puede elegir como prerrequisito.
class _PrerequisiteOption {
  const _PrerequisiteOption({required this.id, required this.label});

  final String id;
  final String label;
}

/// Chip seleccionable (selección múltiple) para elegir prerrequisitos.
class _PrerequisiteChip extends StatelessWidget {
  const _PrerequisiteChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppDimens.radius),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: selected ? AppColors.accentYellow : AppColors.bg,
            border: Border.all(color: AppColors.outline, width: 2),
            borderRadius: BorderRadius.circular(AppDimens.radius),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                selected
                    ? Icons.check_box_rounded
                    : Icons.check_box_outline_blank_rounded,
                size: 14,
                color: selected ? AppColors.onAccent : AppColors.text,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 11.5,
                    color: selected ? AppColors.onAccent : AppColors.text,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SchedulePickerDialog extends StatefulWidget {
  final List<_ScheduleEntry> initialEntries;
  const _SchedulePickerDialog({required this.initialEntries});

  @override
  State<_SchedulePickerDialog> createState() => _SchedulePickerDialogState();
}

class _SchedulePickerDialogState extends State<_SchedulePickerDialog> {
  late final List<_ScheduleEntry> _added;
  final Set<String> _selectedDays = <String>{};
  String? _selectedBlock;
  late final TextEditingController _manualStartCtrl;
  late final TextEditingController _manualEndCtrl;
  late final TextEditingController _roomCtrl;

  @override
  void initState() {
    super.initState();
    _added = List<_ScheduleEntry>.of(widget.initialEntries);
    _manualStartCtrl = TextEditingController();
    _manualEndCtrl = TextEditingController();
    _roomCtrl = TextEditingController();
  }

  @override
  void dispose() {
    _manualStartCtrl.dispose();
    _manualEndCtrl.dispose();
    _roomCtrl.dispose();
    super.dispose();
  }

  /// Bloque manual "HH:MM–HH:MM" normalizado, o null si está incompleto
  /// o es inválido (ver [_manualErrorText]).
  List<String>? _manualParts() {
    final s = _manualStartCtrl.text.trim();
    final e = _manualEndCtrl.text.trim();
    if (s.isEmpty && e.isEmpty) return null;
    return splitTimeBlock('$s–$e');
  }

  /// Error visible del bloque manual, o null si está incompleto o válido.
  String? _manualErrorText() {
    final s = _manualStartCtrl.text.trim();
    final e = _manualEndCtrl.text.trim();
    if (s.isEmpty && e.isEmpty) return null;
    if (_manualParts() != null) return null;
    final badTime = hhMmToMinutes(s) == null || hhMmToMinutes(e) == null;
    return badTime
        ? 'Hora inválida: usa HH:MM (ej. 10:20).'
        : 'El fin debe ser mayor al inicio.';
  }

  bool get _hasManualInput =>
      _manualStartCtrl.text.trim().isNotEmpty ||
      _manualEndCtrl.text.trim().isNotEmpty;

  /// Vista previa de la entrada en construcción, p.ej. 'Lun / Mié · 10:00–11:30'.
  /// Lo manual manda sobre el bloque estático seleccionado.
  String get _preview {
    final days = _selectedDays.toList()
      ..sort((a, b) => _kWeekDays.indexOf(a).compareTo(_kWeekDays.indexOf(b)));
    if (days.isEmpty) return '';
    final manual = _manualParts();
    if (manual != null) {
      return '${days.join(' / ')} · ${manual[0]}–${manual[1]}';
    }
    if (_hasManualInput) return '';
    if (_selectedBlock == null) return '';
    return '${days.join(' / ')} · $_selectedBlock';
  }

  void _pickBlock(List<String> block) {
    setState(() {
      _selectedBlock = _blockLabel(block);
      _manualStartCtrl.text = block[0];
      _manualEndCtrl.text = block[1];
    });
  }

  void _addBlock() {
    final preview = _preview;
    if (preview.isEmpty) return;
    setState(() {
      _added.add(
        _ScheduleEntry(label: preview, room: _realRoom(_roomCtrl.text)),
      );
      _selectedDays.clear();
      _selectedBlock = null;
      _manualStartCtrl.clear();
      _manualEndCtrl.clear();
      _roomCtrl.clear();
    });
  }

  void _removeAt(int index) {
    setState(() => _added.removeAt(index));
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      child: AlertDialog(
        backgroundColor: AppColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppDimens.radius),
          side: BorderSide(color: AppColors.outline, width: 3),
        ),
        title: Text(
          'SELECCIONAR HORARIO/SALA',
          style: TextStyle(
            fontWeight: FontWeight.w900,
            fontSize: 14,
            color: AppColors.text,
          ),
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'DÍAS',
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 10,
                  color: AppColors.muted,
                  letterSpacing: 0.5,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final day in _kWeekDays)
                    _ScheduleDayChip(
                      label: day,
                      selected: _selectedDays.contains(day),
                      onTap: () {
                        setState(() {
                          if (_selectedDays.contains(day)) {
                            _selectedDays.remove(day);
                          } else {
                            _selectedDays.add(day);
                          }
                        });
                      },
                    ),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                'BLOQUE / HORA',
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 10,
                  color: AppColors.muted,
                  letterSpacing: 0.5,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final block in _kScheduleBlocks)
                    _ScheduleDayChip(
                      label: _blockLabel(block),
                      selected: _selectedBlock == _blockLabel(block),
                      onTap: () => _pickBlock(block),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                'MANUAL (HH:MM)',
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 10,
                  color: AppColors.muted,
                  letterSpacing: 0.5,
                ),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _manualStartCtrl,
                      keyboardType: TextInputType.datetime,
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                        color: AppColors.text,
                      ),
                      decoration: appInputDecoration('10:20'),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: 8),
                    child: Text(
                      '–',
                      style: TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 14,
                        color: AppColors.text,
                      ),
                    ),
                  ),
                  Expanded(
                    child: TextField(
                      controller: _manualEndCtrl,
                      keyboardType: TextInputType.datetime,
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                        color: AppColors.text,
                      ),
                      decoration: appInputDecoration('11:50'),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                ],
              ),
              if (_manualErrorText() != null) ...[
                const SizedBox(height: 6),
                Text(
                  _manualErrorText()!,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 11,
                    color: AppColors.error,
                  ),
                ),
              ],
              const SizedBox(height: 10),
              Text(
                'SALA DEL BLOQUE (OPCIONAL)',
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 10,
                  color: AppColors.muted,
                  letterSpacing: 0.5,
                ),
              ),
              const SizedBox(height: 6),
              TextField(
                controller: _roomCtrl,
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                  color: AppColors.text,
                ),
                decoration: appInputDecoration('CJP11-204'),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 14),
              if (_preview.isNotEmpty) ...[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.accentYellow,
                    border: Border.all(color: AppColors.outline, width: 2),
                    borderRadius: BorderRadius.circular(AppDimens.radius),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _preview,
                        style: TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: 11,
                          color: AppColors.text,
                        ),
                      ),
                      if (_realRoom(_roomCtrl.text) != null)
                        Text(
                          'SALA ${_realRoom(_roomCtrl.text)}',
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 10,
                            color: AppColors.muted,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
              ],
              NeobrutalistButton(
                label: 'AÑADIR BLOQUE',
                icon: Icons.add_rounded,
                variant: NeobrutalistButtonVariant.accent,
                expand: true,
                onPressed: _preview.isEmpty ? null : _addBlock,
              ),
              if (_added.isNotEmpty) ...[
                const SizedBox(height: 14),
                Text(
                  'BLOQUES AÑADIDOS',
                  style: TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 10,
                    color: AppColors.muted,
                    letterSpacing: 0.5,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (var i = 0; i < _added.length; i++)
                      _ScheduleEntryChip(
                        label: _added[i].label,
                        room: _added[i].room,
                        onDelete: () => _removeAt(i),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(
              'CANCELAR',
              style: TextStyle(
                fontWeight: FontWeight.w800,
                color: AppColors.muted,
              ),
            ),
          ),
          NeobrutalistButton(
            label: 'LISTO',
            icon: Icons.check_rounded,
            variant: NeobrutalistButtonVariant.primary,
            onPressed: () =>
                Navigator.of(context).pop(List<_ScheduleEntry>.of(_added)),
          ),
        ],
      ),
    );
  }
}

/// Chip con la entrada de horario añadida (p.ej. 'Lun / Mié · 10:00–11:30')
/// y una 'X' para eliminarla.
class _ScheduleEntryChip extends StatelessWidget {
  final String label;
  final String? room;
  final VoidCallback onDelete;
  const _ScheduleEntryChip({
    required this.label,
    this.room,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.only(left: 10, right: 4, top: 6, bottom: 6),
      decoration: BoxDecoration(
        color: AppColors.accentYellow,
        border: Border.all(color: AppColors.outline, width: 1.5),
        borderRadius: BorderRadius.circular(AppDimens.radiusChip),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 10,
                  color: AppColors.text,
                ),
              ),
              if (_realRoom(room) != null)
                Text(
                  'SALA ${_realRoom(room)}',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 9,
                    color: AppColors.muted,
                  ),
                ),
            ],
          ),
          const SizedBox(width: 4),
          InkWell(
            onTap: onDelete,
            borderRadius: BorderRadius.circular(4),
            child: Padding(
              padding: EdgeInsets.all(2),
              child: Icon(Icons.close_rounded, size: 14, color: AppColors.text),
            ),
          ),
        ],
      ),
    );
  }
}

/// Chip sticker de día en el selector semanal: resaltador invertido al
/// seleccionarse, hundimiento mecánico al presionar.
class _ScheduleDayChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _ScheduleDayChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: AppMotion.press,
          curve: AppMotion.standard,
          transform: Matrix4.translationValues(
            selected ? AppShadows.offsetBadge.dx : 0,
            selected ? AppShadows.offsetBadge.dy : 0,
            0,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: selected ? AppColors.accentYellow : AppColors.surface,
            border: Border.all(color: AppColors.outline, width: 1.5),
            borderRadius: BorderRadius.circular(AppDimens.radiusChip),
            boxShadow: selected ? null : AppShadows.badge,
          ),
          child: Text(
            label,
            style: TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: 10,
              color: selected ? AppColors.text : AppColors.muted,
            ),
          ),
        ),
      ),
    );
  }
}
