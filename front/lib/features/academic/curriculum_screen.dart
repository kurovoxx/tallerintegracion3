import 'dart:async';
import 'dart:ui';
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
import 'curriculum_links.dart';
import 'subject_name_field.dart';
import 'subject_prerequisites.dart';

const String kSubjectApproved = 'approved';
const String kSubjectInProgress = 'in_progress';
const String kSubjectFailed = 'failed';
const String kSubjectPending = 'pending';

/// Ancho de cada columna de semestre en la fila horizontal única (desktop).
const double _kSemesterColumnWidth = 350;

/// Ancho compacto de cada columna de semestre en pantallas móviles.
const double _kSemesterColumnWidthMobile = 285;

/// Breakpoint móvil: por debajo se aplica la malla compacta.
const double _kMobileBreakpoint = 600;

/// Semestre en el que se insertan los cursos creados en Mis Cursos que no
/// existen aún en la malla.
const int _kCoursesInsertSemester = 6;

/// Cantidad de semestres por defecto y máximo permitido por el backend.
const int _kDefaultSemesters = 8;
const int _kMaxSemesters = 20;

class CurriculumScreen extends StatefulWidget {
  const CurriculumScreen({super.key, this.api});

  /// Permite inyectar un cliente en tests; en producción se crea uno propio.
  final AcademicApi? api;

  @override
  State<CurriculumScreen> createState() => _CurriculumScreenState();
}

class _CurriculumScreenState extends State<CurriculumScreen> {
  bool _isLoading = true;
  bool _hasError = false;

  final ScrollController _horizontalScrollController = ScrollController();

  // semestre -> ramos
  Map<int, List<Map<String, dynamic>>> _semesters = {};
  int _semesterCount = _kDefaultSemesters;

  // Backend Academic: si hay sesión y backend, la malla se lista/crea por
  // API; si no, se usa el mock local (mismo comportamiento que antes).
  late final AcademicApi _academicApi = widget.api ?? AcademicApi();
  bool get _ownsApi => widget.api == null;
  bool _backendMode = false;
  String? _curriculumId;

  /// Materias backend para el combobox del diálogo (vacío en modo local).
  List<AcademicSubject> _backendSubjects = const [];

  /// Materias quitadas de la malla pero que siguen existiendo en Mis Cursos.
  /// El backend las representa con `semester = NULL`.
  final Set<String> _hiddenSubjectIds = <String>{};

  // Hilos de prerrequisitos: `subjectId` requiere `requiredSubjectId`.
  List<AcademicPrerequisite> _prerequisites = const [];
  final LinkAnchorRegistry _linkAnchors = LinkAnchorRegistry();
  final GlobalKey _linkCanvasKey = GlobalKey();
  final ValueNotifier<int> _linkScrollTick = ValueNotifier<int>(0);
  final ValueNotifier<LinkDrag?> _linkDrag = ValueNotifier<LinkDrag?>(null);
  PrerequisiteLinksPainter? _linksPainter;
  Timer? _linkAutoScroll;

  @override
  void initState() {
    super.initState();
    CoursesService.instance.addListener(_onCoursesChanged);
    _loadCurriculum();
  }

  void _onCoursesChanged() {
    if (!mounted) return;
    setState(() {
      _dropDeletedCourseFromMalla();
      _syncWithCoursesService();
    });
  }

  /// Un curso borrado en Mis Cursos también se elimina de la malla local y
  /// del combobox. El aviso se consume una sola vez para no re-borrar.
  void _dropDeletedCourseFromMalla() {
    final deleted = CoursesService.instance.takeLastDeletedCourse();
    if (deleted == null) return;
    final id = deleted['id'] as String?;
    final code = (deleted['code'] as String?)?.trim().toUpperCase() ?? '';
    bool matches(String? rawId, String? rawCode) {
      final sameId = id != null && id.isNotEmpty && rawId == id;
      final sameCode =
          code.isNotEmpty && (rawCode ?? '').trim().toUpperCase() == code;
      return sameId || sameCode;
    }

    for (final list in _semesters.values) {
      list.removeWhere(
        (ramo) => matches(ramo['id'] as String?, ramo['code'] as String?),
      );
    }
    _backendSubjects = _backendSubjects
        .where((subject) => !matches(subject.id, subject.code))
        .toList();
    _hiddenSubjectIds.removeWhere((hiddenId) => matches(hiddenId, null));
    // El backend borra en cascada sus vínculos; aquí se reflejan igual.
    _prerequisites = _prerequisites
        .where(
          (l) =>
              !matches(l.subjectId, null) &&
              !matches(l.requiredSubjectId, null),
        )
        .toList();
  }

  @override
  void dispose() {
    CoursesService.instance.removeListener(_onCoursesChanged);
    _horizontalScrollController.dispose();
    _linkAutoScroll?.cancel();
    _linkScrollTick.dispose();
    _linkDrag.dispose();
    if (_ownsApi) _academicApi.dispose();
    super.dispose();
  }

  Future<void> _loadCurriculum() async {
    setState(() {
      _isLoading = true;
      _hasError = false;
    });
    try {
      await Future.delayed(const Duration(milliseconds: 620));
      if (await _loadFromBackend()) {
        _syncWithCoursesService();
        if (!mounted) return;
        setState(() => _isLoading = false);
        return;
      }
      _semesters = {
        1: [
          {
            'id': 'info1001',
            'code': 'INFO1001',
            'name': 'Programación I',
            'credits': 6,
            'status': kSubjectApproved,
            'requisite': null,
          },
          {
            'id': 'mat1001',
            'code': 'MAT1001',
            'name': 'Matemática I',
            'credits': 6,
            'status': kSubjectApproved,
            'requisite': null,
          },
          {
            'id': 'fis1000',
            'code': 'FIS1000',
            'name': 'Física General I',
            'credits': 5,
            'status': kSubjectApproved,
            'requisite': null,
          },
          {
            'id': 'com1000',
            'code': 'COM1000',
            'name': 'Comunicación Efectiva',
            'credits': 3,
            'status': kSubjectApproved,
            'requisite': null,
          },
        ],
        2: [
          {
            'id': 'info1002',
            'code': 'CC1001',
            'name': 'Programación II',
            'credits': 6,
            'status': kSubjectPending,
            'requisite': 'CC1001',
            'requisite_label': 'Req: CC1001',
          },
          {
            'id': 'mat1002',
            'code': 'MAT1002',
            'name': 'Matemática II',
            'credits': 6,
            'status': kSubjectInProgress,
            'requisite': 'MAT1001',
          },
          {
            'id': 'taller1',
            'code': 'INFO1005',
            'name': 'Taller de Integración 1',
            'credits': 4,
            'status': kSubjectFailed,
            'requisite': 'MA1101',
          },
        ],
        3: [
          {
            'id': 'info2001',
            'code': 'INFO2001',
            'name': 'Estructuras de Datos',
            'credits': 6,
            'status': kSubjectInProgress,
            'requisite': 'CC1001',
          },
          {
            'id': 'arq2001',
            'code': 'INF210',
            'name': 'Arquitectura de Hardware',
            'credits': 5,
            'status': kSubjectPending,
            'requisite': null,
          },
        ],
        4: [
          {
            'id': 'bd2001',
            'code': 'INF220',
            'name': 'Bases de Datos',
            'credits': 5,
            'status': kSubjectPending,
            'requisite': 'INFO2001',
          },
        ],
        5: [],
        6: [
          {
            'id': 'calc3',
            'code': 'INF-1111',
            'name': 'Cálculo III',
            'credits': 5,
            'status': kSubjectInProgress,
            'requisite': 'MA1101',
          },
          {
            'id': 'taller3',
            'code': 'INF-360',
            'name': 'Taller de Integración III',
            'credits': 4,
            'status': kSubjectPending,
            'requisite': 'INF-200',
          },
          {
            'id': 'seginf',
            'code': 'INF-350',
            'name': 'Seguridad Informática',
            'credits': 4,
            'status': kSubjectFailed,
            'requisite': 'INF-330',
          },
          {
            'id': 'redes',
            'code': 'INF-330',
            'name': 'Redes de Computadores',
            'credits': 5,
            'status': kSubjectApproved,
            'requisite': 'INF-100',
          },
        ],
      };
      _semesterCount = _kDefaultSemesters;
      _prerequisites = _mockLinksFromCodes();
      _syncWithCoursesService();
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

  /// Carga la malla desde el backend (primera malla propia + sus materias).
  /// Retorna false si no hay sesión/backend: la pantalla usa el mock local.
  Future<bool> _loadFromBackend() async {
    try {
      final malla = await _academicApi.ensureCurriculum();
      final subjects = await _academicApi.listSubjects(malla.id);
      // Sin prerrequisitos la malla igual se muestra (solo sin hilos).
      List<AcademicPrerequisite> links = const [];
      try {
        links = await _academicApi.listCurriculumPrerequisites(malla.id);
      } on AcademicApiException {
        links = const [];
      }
      if (!mounted) return true;
      var count = malla.semesterCount;
      if (count < 1) count = _kDefaultSemesters;
      if (count > _kMaxSemesters) count = _kMaxSemesters;
      final fallback = _kCoursesInsertSemester <= count
          ? _kCoursesInsertSemester
          : count;
      final map = <int, List<Map<String, dynamic>>>{};
      final hidden = <String>{};
      for (final s in subjects) {
        final sem = s.semester;
        // semester NULL = materia conservada en Mis Cursos pero fuera de la malla.
        if (sem == null) {
          hidden.add(s.id);
          continue;
        }
        final key = (sem >= 1 && sem <= count) ? sem : fallback;
        (map[key] ??= []).add({
          'id': s.id,
          'code': s.code ?? '',
          'name': s.name,
          'credits': s.credits ?? 5,
          'status': s.status,
          'requisite': null,
        });
      }
      setState(() {
        _semesters = map;
        _semesterCount = count;
        _curriculumId = malla.id;
        _backendMode = true;
        _backendSubjects = subjects;
        _prerequisites = links;
        _hiddenSubjectIds
          ..clear()
          ..addAll(hidden);
      });
      return true;
    } on AcademicApiException {
      if (mounted) {
        setState(() {
          _backendMode = false;
          _curriculumId = null;
          _backendSubjects = const [];
          _prerequisites = const [];
          _hiddenSubjectIds.clear();
        });
      }
      return false;
    }
  }

  /// Refleja en la malla el estado de los cursos registrados en Mis Cursos:
  /// los cursos que ya existen (por código o id) sincronizan su estado y
  /// créditos; los nuevos se insertan en el semestre en curso (6to).
  void _syncWithCoursesService() {
    final courses = CoursesService.instance.courses;
    if (courses.isEmpty) return;
    for (final course in courses) {
      final code = (course['code'] as String?)?.trim().toUpperCase() ?? '';
      final id = course['id'] as String?;
      Map<String, dynamic>? match;
      for (final entry in _semesters.entries) {
        for (final r in entry.value) {
          final rCode = (r['code'] as String?)?.trim().toUpperCase() ?? '';
          final rId = r['id'] as String?;
          if ((code.isNotEmpty && rCode == code) || (id != null && id == rId)) {
            match = r;
            break;
          }
        }
        if (match != null) break;
      }
      if (match != null) {
        if (course['status'] is String) match['status'] = course['status'];
        if (course['credits'] is int) match['credits'] = course['credits'];
        continue;
      }
      // Quitada de la malla: sigue en Mis Cursos pero no se reinserta sola.
      if (id != null && _hiddenSubjectIds.contains(id)) continue;
      final semester = _semesterFromCourse(course);
      final list = _semesters[semester] ??= [];
      list.add({
        'id': id ?? 'ramo-${DateTime.now().microsecondsSinceEpoch}',
        'code': course['code'] ?? '',
        'name': course['name'] ?? 'Nuevo ramo',
        'credits': course['credits'],
        'status': course['status'] is String
            ? course['status']
            : kSubjectPending,
        'requisite': null,
      });
    }
  }

  int _semesterFromCourse(Map<String, dynamic> course) {
    final raw = course['semester'];
    if (raw is String) {
      final match = RegExp(r'(\d+)').firstMatch(raw);
      final n = int.tryParse(match?.group(1) ?? '');
      if (n != null) {
        if (n >= 1 && n <= _semesterCount) return n;
        if (n > _semesterCount) return _semesterCount;
      }
    }
    return _kCoursesInsertSemester <= _semesterCount
        ? _kCoursesInsertSemester
        : _semesterCount;
  }

  static int _creditsOf(Map<String, dynamic> row) =>
      (row['credits'] as num?)?.toInt() ?? 0;

  int _creditsForSemester(int sem) {
    final list = _semesters[sem] ?? [];
    return list.fold<int>(0, (sum, r) => sum + _creditsOf(r));
  }

  int get _totalCreditsApproved {
    int total = 0;
    _semesters.forEach((_, list) {
      for (final r in list) {
        if (r['status'] == kSubjectApproved) total += _creditsOf(r);
      }
    });
    return total;
  }

  int get _totalCreditsAll {
    int total = 0;
    _semesters.forEach((_, list) {
      for (final r in list) {
        total += _creditsOf(r);
      }
    });
    return total;
  }

  /// Porcentaje de avance de la carrera en base a los créditos aprobados
  /// sobre el total cargado en la malla (dinámica: se recalcula al agregar,
  /// remover o cambiar estado de ramos).
  int get _careerProgressPercent {
    final total = _totalCreditsAll;
    if (total == 0) return 0;
    return (_totalCreditsApproved * 100 / total).round();
  }

  Future<void> _handleClearAll() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppDimens.radius),
          side: BorderSide(color: AppColors.outline, width: 3),
        ),
        title: Text(
          'LIMPIAR MALLA',
          style: TextStyle(
            fontWeight: FontWeight.w900,
            fontSize: 16,
            color: AppColors.text,
          ),
        ),
        content: Text(
          '¿Seguro que quieres limpiar todos los ramos? Esta acción dejará los semestres vacíos.',
          style: TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 13,
            color: AppColors.muted,
          ),
        ),
        actions: [
          NeobrutalistButton(
            label: 'Cancelar',
            variant: NeobrutalistButtonVariant.secondary,
            onPressed: () => Navigator.of(ctx).pop(false),
          ),
          NeobrutalistButton(
            label: 'Limpiar todo',
            variant: NeobrutalistButtonVariant.danger,
            onPressed: () => Navigator.of(ctx).pop(true),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    final ids = <String>{};
    for (final list in _semesters.values) {
      for (final ramo in list) {
        final id = ramo['id'];
        if (id is String && id.isNotEmpty) ids.add(id);
      }
    }

    final failed = <String>[];
    if (_backendMode) {
      for (final id in ids) {
        try {
          await _academicApi.patchSubject(id, {'clear_semester': true});
        } on AcademicApiException {
          failed.add(id);
        }
      }
    }
    if (!mounted) return;

    final cleared = ids.where((id) => !failed.contains(id)).toSet();
    setState(() {
      _hiddenSubjectIds.addAll(cleared);
      for (final k in _semesters.keys.toList()) {
        _semesters[k] = (_semesters[k] ?? [])
            .where((r) => !cleared.contains(r['id']))
            .toList();
      }
    });
    _showSnack(
      failed.isEmpty
          ? 'Malla limpiada'
          : 'No se pudieron quitar ${failed.length} ramos de la malla. Revisa tu conexión e intenta nuevamente.',
      error: failed.isNotEmpty,
    );
  }

  Future<void> _changeSemesterCount(int next) async {
    if (next < 1 || next > _kMaxSemesters || next == _semesterCount) return;
    final adding = next > _semesterCount;
    if (!adding && (_semesters[_semesterCount] ?? []).isNotEmpty) {
      _showSnack('Vacía el último semestre antes de eliminarlo.', error: true);
      return;
    }
    if (_backendMode && _curriculumId != null) {
      try {
        await _academicApi.updateCurriculumSemesterCount(_curriculumId!, next);
      } on AcademicApiException catch (e) {
        if (!mounted) return;
        _showSnack('No se pudo actualizar la malla: ${e.message}', error: true);
        return;
      }
    }
    if (!mounted) return;
    setState(() {
      if (adding) {
        for (var s = _semesterCount + 1; s <= next; s++) {
          _semesters.putIfAbsent(s, () => []);
        }
      } else {
        for (var s = next + 1; s <= _semesterCount; s++) {
          _semesters.remove(s);
        }
      }
      _semesterCount = next;
    });
    if (adding) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_horizontalScrollController.hasClients) return;
        _horizontalScrollController.animateTo(
          _horizontalScrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOut,
        );
      });
    }
  }

  void _handleAddSemester() {
    _changeSemesterCount(_semesterCount + 1);
  }

  void _handleRemoveLastSemester() {
    _changeSemesterCount(_semesterCount - 1);
  }

  void _showSnack(String message, {bool error = false}) {
    if (!mounted) return;
    if (error) {
      showAppErrorDialog(context, message: message);
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: AppColors.border),
    );
  }

  Future<void> _showAddSubjectDialog(int semester) async {
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _AddSubjectDialog(
        semester: semester,
        existing: _backendMode ? _backendSubjects : const [],
      ),
    );

    if (result != null) {
      final existingId = result['existingId'] as String?;
      if (existingId != null) {
        await _assignExistingSubject(semester, result, existingId);
        return;
      }
      String subjectId = 'ramo-${DateTime.now().microsecondsSinceEpoch}';
      if (_backendMode && _curriculumId != null) {
        try {
          subjectId = await _academicApi.createSubject(
            curriculumId: _curriculumId!,
            name: (result['name'] as String?) ?? '',
            code: result['code'] as String?,
            credits: result['credits'] as int?,
            status: (result['status'] as String?) ?? kSubjectPending,
            semester: semester,
          );
        } on AcademicApiException catch (e) {
          if (!mounted) return;
          showAppErrorDialog(
            context,
            message: 'No se pudo crear el ramo: ${e.message}',
          );
          return;
        }
      }
      if (!mounted) return;
      setState(() {
        final list = _semesters[semester] ?? [];
        list.add({
          'id': subjectId,
          'code': result['code'],
          'name': result['name'],
          'credits': result['credits'],
          'status': result['status'],
          'requisite': null,
        });
        _semesters[semester] = list;
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Ramo "${result['name']}" añadido a Semestre $semester',
          ),
          backgroundColor: AppColors.border,
        ),
      );
    }
  }

  /// Asigna una materia backend existente al semestre (PATCH semester).
  /// En modo local solo la refleja en la malla visible.
  Future<void> _assignExistingSubject(
    int semester,
    Map<String, dynamic> result,
    String existingId,
  ) async {
    if (_backendMode) {
      try {
        await _academicApi.patchSubject(existingId, {'semester': semester});
      } on AcademicApiException catch (e) {
        if (!mounted) return;
        showAppErrorDialog(
          context,
          message: 'No se pudo asignar el ramo: ${e.message}',
        );
        return;
      }
      // Refresca el cache del combobox con el semestre nuevo.
      final idx = _backendSubjects.indexWhere((s) => s.id == existingId);
      if (idx != -1) {
        final s = _backendSubjects[idx];
        _backendSubjects = List<AcademicSubject>.of(_backendSubjects)
          ..[idx] = AcademicSubject(
            id: s.id,
            curriculumId: s.curriculumId,
            name: s.name,
            code: s.code,
            professor: s.professor,
            room: s.room,
            semester: semester,
            credits: s.credits,
            status: s.status,
            totalClasses: s.totalClasses,
            minAttendancePct: s.minAttendancePct,
          );
      }
    }
    if (!mounted) return;
    setState(() {
      _hiddenSubjectIds.remove(existingId);
      // Evita duplicados si ya estaba en otro semestre visible.
      for (final entry in _semesters.entries) {
        entry.value.removeWhere((r) => r['id'] == existingId);
      }
      final list = _semesters[semester] ?? [];
      list.add({
        'id': existingId,
        'code': result['code'] ?? '',
        'name': result['name'] ?? 'Ramo',
        'credits': result['credits'],
        'status': result['status'] ?? kSubjectPending,
        'requisite': null,
      });
      _semesters[semester] = list;
    });
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Ramo "${result['name']}" asignado a Semestre $semester'),
        backgroundColor: AppColors.border,
      ),
    );
  }

  Future<void> _removeSubject(int semester, String id) async {
    if (_backendMode) {
      try {
        await _academicApi.patchSubject(id, {'clear_semester': true});
      } on AcademicApiException catch (e) {
        if (!mounted) return;
        _showSnack(
          'No se pudo quitar el ramo de la malla: ${e.message}',
          error: true,
        );
        return;
      }
    }
    if (!mounted) return;
    setState(() {
      _hiddenSubjectIds.add(id);
      _semesters[semester] = (_semesters[semester] ?? [])
          .where((r) => r['id'] != id)
          .toList();
    });
    _showSnack('Ramo quitado de la malla');
  }

  Future<void> _cycleStatus(int semester, String id) async {
    final list = _semesters[semester] ?? [];
    final idx = list.indexWhere((r) => r['id'] == id);
    if (idx == -1) return;
    final current = list[idx]['status'] as String;
    String next;
    switch (current) {
      case kSubjectApproved:
        next = kSubjectInProgress;
        break;
      case kSubjectInProgress:
        next = kSubjectPending;
        break;
      case kSubjectPending:
        next = kSubjectFailed;
        break;
      case kSubjectFailed:
      default:
        next = kSubjectApproved;
    }

    // Persistir el cambio en el backend antes de actualizar localmente,
    // para que el estado sobreviva al navegar entre pantallas.
    try {
      await _academicApi.patchSubject(id, {'status': next});
    } on AcademicApiException catch (e) {
      if (!mounted) return;
      _showSnack('No se pudo actualizar el estado: ${e.message}', error: true);
      return;
    }

    if (!mounted) return;
    setState(() {
      list[idx]['status'] = next;
    });
    // Propagar el cambio a Mis Cursos para que ambas pantallas se mantengan sincronizadas.
    CoursesService.instance.updateCourse(id, {'status': next});
  }

  // -------------------------------------------------------------------------
  // Hilos de prerrequisitos
  // -------------------------------------------------------------------------

  /// Malla de ejemplo (sin backend): los `requisite` por código que apuntan a
  /// otro ramo de la malla se convierten en hilos.
  List<AcademicPrerequisite> _mockLinksFromCodes() {
    final byCode = <String, Map<String, dynamic>>{};
    for (final r in _semesters.values.expand((l) => l)) {
      final code = (r['code'] as String?)?.trim().toUpperCase() ?? '';
      if (code.isNotEmpty) byCode[code] = r;
    }
    final links = <AcademicPrerequisite>[];
    for (final r in _semesters.values.expand((l) => l)) {
      final req = (r['requisite'] as String?)?.trim().toUpperCase() ?? '';
      final required = byCode[req];
      if (required == null || required['id'] == r['id']) continue;
      links.add(
        AcademicPrerequisite(
          id: 'local-${r['id']}-${required['id']}',
          subjectId: r['id'] as String,
          requiredSubjectId: required['id'] as String,
          requiredSubjectName: required['name'] as String? ?? '',
          requiredSubjectCode: required['code'] as String?,
          requiredSubjectStatus:
              required['status'] as String? ?? kSubjectPending,
        ),
      );
    }
    return links;
  }

  Map<String, dynamic>? _ramoById(String id) {
    for (final list in _semesters.values) {
      for (final r in list) {
        if (r['id'] == id) return r;
      }
    }
    return null;
  }

  String _ramoName(String id) => (_ramoById(id)?['name'] as String?) ?? 'Ramo';

  Map<String, String> get _statusById => {
    for (final r in _semesters.values.expand((l) => l))
      if (r['id'] is String && r['status'] is String)
        r['id'] as String: r['status'] as String,
  };

  /// Por qué no se puede hacer que [dependentId] requiera [requiredId]
  /// (null si se puede).
  String? _linkProblem(String requiredId, String dependentId) {
    if (requiredId == dependentId) {
      return 'Un ramo no puede requerirse a sí mismo.';
    }
    final exists = _prerequisites.any(
      (l) => l.subjectId == dependentId && l.requiredSubjectId == requiredId,
    );
    if (exists) {
      return '"${_ramoName(dependentId)}" ya requiere "${_ramoName(requiredId)}".';
    }
    if (wouldCreateCycle(_prerequisites, dependentId, requiredId)) {
      return 'No se puede: "${_ramoName(requiredId)}" ya depende de '
          '"${_ramoName(dependentId)}" y se formaría un ciclo.';
    }
    return null;
  }

  RenderBox? get _linkCanvas {
    final box = _linkCanvasKey.currentContext?.findRenderObject();
    return box is RenderBox && box.attached && box.hasSize ? box : null;
  }

  void _onLinkDragStart(String fromId, Offset global) {
    final canvas = _linkCanvas;
    if (canvas == null) return;
    _linkDrag.value = LinkDrag(
      fromId: fromId,
      pointer: canvas.globalToLocal(global),
    );
    _linkAutoScroll?.cancel();
    _linkAutoScroll = Timer.periodic(
      const Duration(milliseconds: 16),
      (_) => _linkAutoScrollTick(),
    );
    setState(() {}); // Resalta el conector activo.
  }

  void _onLinkDragUpdate(Offset global) {
    final canvas = _linkCanvas;
    if (canvas == null || _linkDrag.value == null) return;
    _retargetLinkDrag(canvas.globalToLocal(global));
  }

  void _retargetLinkDrag(Offset pointer) {
    final current = _linkDrag.value;
    final canvas = _linkCanvas;
    if (current == null || canvas == null) return;
    final target = _linkAnchors.idAt(
      pointer,
      canvas,
      excluding: current.fromId,
    );
    _linkDrag.value = LinkDrag(
      fromId: current.fromId,
      pointer: pointer,
      targetId: target,
      targetValid:
          target != null && _linkProblem(current.fromId, target) == null,
    );
  }

  /// Al acercar el hilo a un borde de la malla, esta se desplaza sola para
  /// alcanzar semestres fuera de pantalla.
  void _linkAutoScrollTick() {
    final current = _linkDrag.value;
    final canvas = _linkCanvas;
    if (current == null ||
        canvas == null ||
        !_horizontalScrollController.hasClients) {
      return;
    }
    const edge = 56.0;
    const step = 12.0;
    double delta = 0;
    if (current.pointer.dx > canvas.size.width - edge) {
      delta = step;
    } else if (current.pointer.dx < edge) {
      delta = -step;
    }
    if (delta == 0) return;
    final pos = _horizontalScrollController.position;
    final next = (pos.pixels + delta).clamp(
      pos.minScrollExtent,
      pos.maxScrollExtent,
    );
    if (next == pos.pixels) return;
    pos.jumpTo(next);
    _retargetLinkDrag(current.pointer);
  }

  void _stopLinkDrag() {
    _linkAutoScroll?.cancel();
    _linkAutoScroll = null;
    _linkDrag.value = null;
    if (mounted) setState(() {});
  }

  void _onLinkDragEnd() {
    final current = _linkDrag.value;
    _stopLinkDrag();
    final target = current?.targetId;
    if (current == null || target == null) return;
    _createLink(current.fromId, target);
  }

  /// [dependentId] pasa a requerir [requiredId].
  Future<void> _createLink(String requiredId, String dependentId) async {
    final problem = _linkProblem(requiredId, dependentId);
    if (problem != null) {
      _showSnack(problem, error: true);
      return;
    }
    final required = _ramoById(requiredId);
    var linkId = 'local-$dependentId-$requiredId';
    if (_backendMode) {
      try {
        linkId = await _academicApi.createPrerequisite(dependentId, requiredId);
      } on AcademicApiException catch (e) {
        if (!mounted) return;
        _showSnack(
          'No se pudo agregar el requisito: ${e.message}',
          error: true,
        );
        return;
      }
    }
    if (!mounted) return;
    setState(() {
      _prerequisites = [
        ..._prerequisites,
        AcademicPrerequisite(
          id: linkId,
          subjectId: dependentId,
          requiredSubjectId: requiredId,
          requiredSubjectName: required?['name'] as String? ?? '',
          requiredSubjectCode: required?['code'] as String?,
          requiredSubjectStatus:
              required?['status'] as String? ?? kSubjectPending,
        ),
      ];
    });
    _showSnack(
      '"${_ramoName(dependentId)}" ahora requiere "${_ramoName(requiredId)}"',
    );
  }

  Future<void> _onLinksTapUp(TapUpDetails details) async {
    final link = _linksPainter?.linkAt(details.localPosition);
    if (link == null) return;
    final requiredName = _ramoName(link.requiredSubjectId);
    final dependentName = _ramoName(link.subjectId);
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppDimens.radius),
          side: BorderSide(color: AppColors.outline, width: 3),
        ),
        title: Text(
          'QUITAR REQUISITO',
          style: TextStyle(
            fontWeight: FontWeight.w900,
            fontSize: 16,
            color: AppColors.text,
          ),
        ),
        content: Text(
          '"$dependentName" dejará de requerir "$requiredName".',
          style: TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 13,
            color: AppColors.muted,
          ),
        ),
        actions: [
          NeobrutalistButton(
            label: 'Cancelar',
            variant: NeobrutalistButtonVariant.secondary,
            onPressed: () => Navigator.of(ctx).pop(false),
          ),
          NeobrutalistButton(
            label: 'Quitar',
            variant: NeobrutalistButtonVariant.danger,
            onPressed: () => Navigator.of(ctx).pop(true),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    if (_backendMode && !link.id.startsWith('local-')) {
      try {
        await _academicApi.deletePrerequisite(link.id);
      } on AcademicApiException catch (e) {
        if (!mounted) return;
        _showSnack('No se pudo quitar el requisito: ${e.message}', error: true);
        return;
      }
    }
    if (!mounted) return;
    setState(() {
      _prerequisites = _prerequisites.where((l) => l.id != link.id).toList();
    });
    _showSnack('"$dependentName" ya no requiere "$requiredName"');
  }

  /// Texto del chip de requisitos de una tarjeta ("Req: A, B") y si falta
  /// aprobar alguno.
  ({String? label, bool unmet}) _requisiteInfo(Map<String, dynamic> ramo) {
    final id = ramo['id'] as String?;
    if (id == null) return (label: null, unmet: false);
    final statusById = _statusById;
    final reqs = prerequisitesOf(id, _prerequisites, statusById);
    if (reqs.isEmpty) return (label: null, unmet: false);
    final names = [
      for (final r in reqs)
        () {
          final row = _ramoById(r.subjectId);
          final code = (row?['code'] as String?)?.trim() ?? '';
          if (code.isNotEmpty) return code;
          return (row?['name'] as String?) ?? r.label;
        }(),
    ];
    return (
      label: 'Req: ${names.join(', ')}',
      unmet: hasUnmetPrerequisite(ramo['status'] as String? ?? '', reqs),
    );
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.of(context).size.width;
    final isDesktop = width > AppDimens.breakpointDesktop;
    final isMobile = width < _kMobileBreakpoint;
    final canPop = Navigator.of(context).canPop();

    return Scaffold(
      backgroundColor: AppColors.bg,
      body: SafeArea(
        child: _hasError
            ? _buildErrorState()
            : MaxWidthContainer(
                maxWidth: AppDimens.contentMaxWidth,
                padding: EdgeInsets.fromLTRB(
                  isDesktop ? AppDimens.spaceXl : AppDimens.spaceLg,
                  AppDimens.spaceXl,
                  isDesktop ? AppDimens.spaceXl : AppDimens.spaceLg,
                  AppDimens.spaceXxl,
                ),
                child: SingleChildScrollView(
                  physics: const BouncingScrollPhysics(),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildHeader(canPop, isDesktop, isMobile),
                      SizedBox(height: isMobile ? 12 : 18),
                      if (_isLoading)
                        _buildLoadingCard()
                      else
                        _buildMallaContent(isDesktop, isMobile),
                    ],
                  ),
                ),
              ),
      ),
    );
  }

  Widget _buildHeader(bool canPop, bool isDesktop, bool isMobile) {
    final titleBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'MI MALLA CURRICULAR',
          style: TextStyle(
            color: AppColors.title,
            fontWeight: FontWeight.w900,
            fontSize: isDesktop ? 28 : 22,
            letterSpacing: -0.6,
          ),
        ),
        SizedBox(height: isMobile ? 2 : 4),
        Text(
          'Planifica y visualiza tu progreso académico.',
          style: TextStyle(
            color: AppColors.muted,
            fontWeight: FontWeight.w700,
            fontSize: 13,
          ),
        ),
        SizedBox(height: isMobile ? 4 : 6),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: AppColors.accentYellow,
                border: Border.all(color: AppColors.outline, width: 1.5),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                'CRÉDITOS APROBADOS: $_totalCreditsApproved',
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 11,
                  color: AppColors.text,
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: AppColors.surface,
                border: Border.all(color: AppColors.outline, width: 1.5),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                'TOTAL MALLA: $_totalCreditsAll créditos',
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 11,
                  color: AppColors.muted,
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: AppColors.success,
                border: Border.all(color: AppColors.outline, width: 1.5),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                'PROGRESO CARRERA: $_careerProgressPercent%',
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 11,
                  color: AppColors.text,
                ),
              ),
            ),
          ],
        ),
        SizedBox(height: isMobile ? 8 : 12),
        // Progreso dinámico de la carrera: se recalcula según los créditos
        // aprobados de las asignaturas realmente registradas en la malla.
        Container(
          padding: EdgeInsets.symmetric(
            horizontal: isMobile ? 10 : 12,
            vertical: isMobile ? 8 : 10,
          ),
          decoration: BoxDecoration(
            color: AppColors.surface,
            border: Border.all(color: AppColors.outline, width: 2),
            borderRadius: BorderRadius.circular(AppDimens.radius),
            boxShadow: AppShadows.badge,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.trending_up_rounded,
                    size: 16,
                    color: AppColors.text,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'AVANCE DE TU CARRERA',
                      style: TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 11,
                        color: AppColors.text,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ),
                  Text(
                    '$_careerProgressPercent%',
                    style: TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 11,
                      color: AppColors.text,
                    ),
                  ),
                ],
              ),
              SizedBox(height: isMobile ? 6 : 8),
              Container(
                height: 12,
                decoration: BoxDecoration(
                  border: Border.all(color: AppColors.outline, width: 2),
                  color: AppColors.bg,
                ),
                child: FractionallySizedBox(
                  alignment: Alignment.centerLeft,
                  widthFactor: _careerProgressPercent / 100,
                  child: Container(color: AppColors.success),
                ),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Icon(Icons.sync_rounded, size: 13, color: AppColors.muted),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Sincronizado con tus cursos registrados en Mis Cursos',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 10.5,
                        color: AppColors.muted,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );

    final actions = Wrap(
      spacing: AppDimens.spaceSm,
      runSpacing: AppDimens.spaceSm,
      children: [
        NeobrutalistButton(
          label: 'Limpiar todo',
          icon: Icons.delete_sweep_rounded,
          variant: NeobrutalistButtonVariant.secondary,
          onPressed: _handleClearAll,
        ),
      ],
    );

    if (isDesktop) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (canPop) ...[
                NeobrutalistIconButton(
                  icon: Icons.arrow_back_rounded,
                  tooltip: 'Volver',
                  onPressed: () => Navigator.of(context).pop(),
                ),
                const SizedBox(width: 12),
              ],
              Expanded(child: titleBlock),
              const SizedBox(width: 16),
              actions,
            ],
          ),
          const SizedBox(height: 14),
          Container(
            height: 4,
            decoration: BoxDecoration(
              color: AppColors.border,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (canPop)
              NeobrutalistIconButton(
                icon: Icons.arrow_back_rounded,
                tooltip: 'Volver',
                onPressed: () => Navigator.of(context).pop(),
              ),
            if (canPop) const SizedBox(width: 10),
            Expanded(child: titleBlock),
            NeobrutalistIconButton(
              icon: Icons.refresh_rounded,
              tooltip: 'Recargar',
              onPressed: _loadCurriculum,
            ),
          ],
        ),
        SizedBox(height: isMobile ? 10 : 14),
        actions,
        SizedBox(height: isMobile ? 10 : 14),
        Container(
          height: 4,
          decoration: BoxDecoration(
            color: AppColors.border,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
      ],
    );
  }

  Widget _buildMallaContent(bool isDesktop, bool isMobile) {
    // Semestres visibles 1.._semesterCount, siempre con columnas vacías.
    final semesterKeys =
        _semesters.keys.where((s) => s >= 1 && s <= _semesterCount).toList()
          ..sort();
    for (int i = 1; i <= _semesterCount; i++) {
      _semesters.putIfAbsent(i, () => []);
      if (!semesterKeys.contains(i)) semesterKeys.add(i);
    }
    semesterKeys.sort();

    // En móvil la columna se compacta (285 dp, 450 dp de alto) para que
    // quepa cómodamente en pantallas de 360-412 dp de ancho; en desktop
    // conserva los 350 dp de presencia técnica.
    final columnHeight = isMobile ? 450.0 : 520.0;
    final columnWidth = isMobile
        ? _kSemesterColumnWidthMobile
        : _kSemesterColumnWidth;

    // Fila horizontal única con desplazamiento lateral: las columnas conservan
    // presencia técnica (350 dp) en lugar de comprimirse en dos filas.
    final columns = <Widget>[
      for (final semester in semesterKeys)
        SizedBox(width: columnWidth, child: _buildSemesterColumn(semester)),
      SizedBox(
        width: isMobile ? 280 : 300,
        child: _buildSemesterControls(isMobile),
      ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: columnHeight,
          child: Stack(
            key: _linkCanvasKey,
            children: [
              Positioned.fill(
                // Repinta los hilos al desplazar la malla o una columna.
                child: NotificationListener<Notification>(
                  onNotification: (n) {
                    if (n is ScrollNotification ||
                        n is ScrollMetricsNotification) {
                      _linkScrollTick.value++;
                    }
                    return false;
                  },
                  child: _buildSemesterScroller(
                    columns,
                    isDesktop: isDesktop,
                    isMobile: isMobile,
                  ),
                ),
              ),
              Positioned.fill(child: _buildLinksOverlay()),
            ],
          ),
        ),
        SizedBox(height: isMobile ? 8 : 10),
        _buildLegend(isMobile),
      ],
    );
  }

  Widget _buildLinksOverlay() {
    final painter = PrerequisiteLinksPainter(
      links: _prerequisites,
      approvedIds: {
        for (final e in _statusById.entries)
          if (e.value == kSubjectApproved) e.key,
      },
      registry: _linkAnchors,
      canvasKey: _linkCanvasKey,
      drag: _linkDrag,
      repaint: Listenable.merge([_linkScrollTick, _linkDrag]),
    );
    _linksPainter = painter;
    // Solo los hilos reciben toques (fuera de ellos pasan a la malla).
    return MouseRegion(
      opaque: false,
      hitTestBehavior: HitTestBehavior.deferToChild,
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.deferToChild,
        onTapUp: _onLinksTapUp,
        child: CustomPaint(painter: painter, size: Size.infinite),
      ),
    );
  }

  Widget _buildSemesterScroller(
    List<Widget> columns, {
    required bool isDesktop,
    required bool isMobile,
  }) {
    return Scrollbar(
      controller: _horizontalScrollController,
      thumbVisibility: true,
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(
          dragDevices: {
            PointerDeviceKind.touch,
            PointerDeviceKind.mouse,
            PointerDeviceKind.trackpad,
          },
        ),
        child: isDesktop
            ? SingleChildScrollView(
                controller: _horizontalScrollController,
                scrollDirection: Axis.horizontal,
                physics: const BouncingScrollPhysics(),
                padding: const EdgeInsets.only(bottom: 12, top: 4, right: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var i = 0; i < columns.length; i++) ...[
                      columns[i],
                      if (i != columns.length - 1)
                        const SizedBox(width: AppDimens.spaceLg),
                    ],
                  ],
                ),
              )
            : ListView.separated(
                controller: _horizontalScrollController,
                scrollDirection: Axis.horizontal,
                physics: const BouncingScrollPhysics(),
                padding: const EdgeInsets.only(bottom: 12, top: 4, right: 4),
                itemCount: columns.length,
                separatorBuilder: (_, _) => SizedBox(
                  width: isMobile ? AppDimens.spaceMd : AppDimens.spaceLg,
                ),
                itemBuilder: (context, idx) => columns[idx],
              ),
      ),
    );
  }

  Widget _buildLegend(bool isMobile) {
    return Container(
      padding: EdgeInsets.all(isMobile ? 8 : 12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(color: AppColors.outline, width: 2),
        borderRadius: BorderRadius.circular(AppDimens.radius),
      ),
      child: Wrap(
        spacing: 14,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: AppColors.accentYellow,
                  shape: BoxShape.circle,
                  border: Border.fromBorderSide(
                    BorderSide(color: AppColors.outline, width: 1),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                'Aprobado',
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 11,
                  color: AppColors.text,
                ),
              ),
            ],
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: AppColors.bg,
                  border: Border.all(color: AppColors.outline, width: 1),
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                'En Curso / Pendiente',
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 11,
                  color: AppColors.text,
                ),
              ),
            ],
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: AppColors.subjectCoral,
                  shape: BoxShape.circle,
                  border: Border.fromBorderSide(
                    BorderSide(color: AppColors.outline, width: 1),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                'Reprobado',
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 11,
                  color: AppColors.text,
                ),
              ),
            ],
          ),
          _legendThread(AppColors.accentBlue, 'Requisito pendiente'),
          _legendThread(AppColors.success, 'Requisito aprobado'),
          Text(
            'Tap en ícono para cambiar estado · Arrastra el conector ● de '
            'un ramo hasta otro para que lo requiera · Toca un hilo para '
            'quitarlo',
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

  Widget _legendThread(Color color, String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 18,
          height: 6,
          decoration: BoxDecoration(
            color: color,
            border: Border.all(color: AppColors.outline, width: 1.5),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          label,
          style: TextStyle(
            fontWeight: FontWeight.w800,
            fontSize: 11,
            color: AppColors.text,
          ),
        ),
      ],
    );
  }

  Widget _buildSemesterControls(bool isMobile) {
    final lastHasSubjects = (_semesters[_semesterCount] ?? []).isNotEmpty;
    final canRemove = _semesterCount > 1 && !lastHasSubjects;
    final canAdd = _semesterCount < _kMaxSemesters;

    return Container(
      padding: EdgeInsets.all(isMobile ? 10 : 14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(color: AppColors.outline, width: 2),
        borderRadius: BorderRadius.circular(AppDimens.radius),
        boxShadow: AppShadows.badge,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'SEMESTRES',
            style: TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: 12,
              letterSpacing: 0.5,
              color: AppColors.text,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '$_semesterCount de $_kMaxSemesters',
            style: TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: 12,
              color: AppColors.muted,
            ),
          ),
          const SizedBox(height: 14),
          NeobrutalistButton(
            label: 'AGREGAR SEMESTRE',
            icon: Icons.add_rounded,
            variant: NeobrutalistButtonVariant.accent,
            expand: true,
            onPressed: canAdd ? _handleAddSemester : null,
          ),
          const SizedBox(height: 10),
          NeobrutalistButton(
            label: 'ELIMINAR ÚLTIMO SEMESTRE',
            icon: Icons.remove_rounded,
            variant: NeobrutalistButtonVariant.danger,
            expand: true,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
            onPressed: canRemove ? _handleRemoveLastSemester : null,
          ),
          if (_semesterCount > 1 && lastHasSubjects) ...[
            const SizedBox(height: 8),
            Text(
              'Vacía el último semestre antes de eliminarlo.',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 10.5,
                color: AppColors.muted,
              ),
            ),
          ],
          if (!canAdd) ...[
            const SizedBox(height: 8),
            Text(
              'Máximo $_kMaxSemesters semestres.',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 10.5,
                color: AppColors.muted,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSemesterColumn(int semester) {
    return _SemesterColumn(
      semester: semester,
      credits: _creditsForSemester(semester),
      ramos: _semesters[semester] ?? [],
      onAdd: () => _showAddSubjectDialog(semester),
      cardBuilder: (ramo) => _buildLinkedCard(semester, ramo),
    );
  }

  /// Tarjeta de ramo con su conector de requisitos montado en el borde
  /// derecho y registrada como extremo de hilos.
  Widget _buildLinkedCard(int semester, Map<String, dynamic> ramo) {
    final id = ramo['id'] as String;
    final requisite = _requisiteInfo(ramo);
    final dragging = _linkDrag.value?.fromId == id;
    return LinkAnchor(
      id: id,
      registry: _linkAnchors,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Padding(
            padding: const EdgeInsets.only(right: kLinkKnobGutter),
            child: _CurriculumCard(
              ramo: ramo,
              requisiteLabel: requisite.label,
              requisiteUnmet: requisite.unmet,
              onRemove: () => _removeSubject(semester, id),
              onCycle: () => _cycleStatus(semester, id),
            ),
          ),
          Positioned(
            right: 0,
            top: 0,
            bottom: 0,
            width: kLinkKnobSize,
            child: Center(
              child: LinkKnob(
                key: ValueKey('link-knob-$id'),
                active: dragging,
                onStart: (global) => _onLinkDragStart(id, global),
                onUpdate: _onLinkDragUpdate,
                onEnd: _onLinkDragEnd,
                onCancel: _stopLinkDrag,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLoadingCard() {
    return Container(
      height: 420,
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radius),
        boxShadow: [AppShadows.hard4],
      ),
      child: Center(child: CircularProgressIndicator(color: AppColors.text)),
    );
  }

  Widget _buildErrorState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline_rounded, size: 48, color: AppColors.text),
            const SizedBox(height: 12),
            Text(
              'NO SE PUDO CARGAR LA MALLA',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontWeight: FontWeight.w900,
                fontSize: 16,
                color: AppColors.text,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Verifica tu conexión e intenta nuevamente.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 13,
                color: AppColors.muted,
              ),
            ),
            const SizedBox(height: 18),
            NeobrutalistButton(
              label: 'Reintentar',
              icon: Icons.refresh_rounded,
              variant: NeobrutalistButtonVariant.accent,
              onPressed: _loadCurriculum,
            ),
          ],
        ),
      ),
    );
  }
}

class _AddSubjectDialog extends StatefulWidget {
  final int semester;
  final List<AcademicSubject> existing;
  const _AddSubjectDialog({required this.semester, this.existing = const []});

  @override
  State<_AddSubjectDialog> createState() => _AddSubjectDialogState();
}

class _AddSubjectDialogState extends State<_AddSubjectDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameCtrl;
  late final TextEditingController _codeCtrl;
  late final TextEditingController _creditsCtrl;
  String _status = kSubjectPending;

  /// true = elegir existente; false = crear nueva. Sin existentes, crear.
  late bool _pickExisting;
  String? _pickedId;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController();
    _codeCtrl = TextEditingController();
    _creditsCtrl = TextEditingController();
    _pickExisting = widget.existing.isNotEmpty;
    if (_pickExisting) _pickedId = widget.existing.first.id;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _codeCtrl.dispose();
    _creditsCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    if (_pickExisting && widget.existing.isNotEmpty) {
      final found = widget.existing.firstWhere(
        (s) => s.id == _pickedId,
        orElse: () => widget.existing.first,
      );
      Navigator.of(context).pop({
        'existingId': found.id,
        'name': found.name,
        'code': found.code ?? '',
        'credits': found.credits,
        'status': found.status,
      });
      return;
    }
    if (!_formKey.currentState!.validate()) return;
    Navigator.of(context).pop({
      'name': _nameCtrl.text.trim(),
      'code': _codeCtrl.text.trim().toUpperCase(),
      'credits': int.tryParse(_creditsCtrl.text.trim()),
      'status': _status,
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppDimens.radius),
        side: BorderSide(color: AppColors.outline, width: 3),
      ),
      title: Text(
        'AÑADIR RAMO · SEMESTRE ${widget.semester}',
        style: TextStyle(
          fontWeight: FontWeight.w900,
          fontSize: 14,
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
              if (widget.existing.isNotEmpty) ...[
                Row(
                  children: [
                    Expanded(
                      child: NeobrutalistButton(
                        label: 'Existente',
                        variant: _pickExisting
                            ? NeobrutalistButtonVariant.accent
                            : NeobrutalistButtonVariant.secondary,
                        onPressed: () => setState(() => _pickExisting = true),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: NeobrutalistButton(
                        label: 'Crear nueva',
                        variant: !_pickExisting
                            ? NeobrutalistButtonVariant.accent
                            : NeobrutalistButtonVariant.secondary,
                        onPressed: () => setState(() => _pickExisting = false),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
              if (_pickExisting && widget.existing.isNotEmpty) ...[
                const AppFieldLabel('MATERIA CREADA'),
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
                      value: _pickedId,
                      isExpanded: true,
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 13,
                        color: AppColors.text,
                      ),
                      items: [
                        for (final s in widget.existing)
                          DropdownMenuItem(
                            value: s.id,
                            child: Text(
                              subjectOptionLabel(s.code, s.name),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (v) {
                        if (v != null) setState(() => _pickedId = v);
                      },
                    ),
                  ),
                ),
              ],
              if (!_pickExisting || widget.existing.isEmpty) ...[
                const AppFieldLabel('NOMBRE DE LA ASIGNATURA'),
                const SizedBox(height: 6),
                // Recomienda el nombre canónico y similares mientras se escribe.
                SubjectNameField(
                  controller: _nameCtrl,
                  hint: 'Ej. Programación III',
                  fontSize: 13,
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
                            decoration: appInputDecoration('INFO1001'),
                            inputFormatters: [
                              LengthLimitingTextInputFormatter(20),
                            ],
                            validator: (v) {
                              if (v == null || v.trim().isEmpty) {
                                return 'Requerido';
                              }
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
                          const AppFieldLabel('CRÉDITOS (OPCIONAL)'),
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
                            decoration: appInputDecoration('Opcional'),
                            validator: (v) {
                              final text = v?.trim() ?? '';
                              if (text.isEmpty) return null;
                              final n = int.tryParse(text);
                              if (n == null) return 'Inválido';
                              if (n < 1 || n > 10) return '1-10';
                              return null;
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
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
                          value: kSubjectApproved,
                          child: Text('Aprobado'),
                        ),
                        DropdownMenuItem(
                          value: kSubjectInProgress,
                          child: Text('En Curso'),
                        ),
                        DropdownMenuItem(
                          value: kSubjectPending,
                          child: Text('Pendiente'),
                        ),
                        DropdownMenuItem(
                          value: kSubjectFailed,
                          child: Text('Reprobado'),
                        ),
                      ],
                      onChanged: (v) {
                        if (v != null) setState(() => _status = v);
                      },
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        NeobrutalistButton(
          label: 'Cancelar',
          variant: NeobrutalistButtonVariant.secondary,
          onPressed: () => Navigator.of(context).pop(),
        ),
        NeobrutalistButton(
          label: _pickExisting && widget.existing.isNotEmpty
              ? 'Asignar'
              : 'Añadir',
          icon: Icons.add_rounded,
          variant: NeobrutalistButtonVariant.accent,
          onPressed: _submit,
        ),
      ],
    );
  }
}

class _SemesterColumn extends StatelessWidget {
  final int semester;
  final int credits;
  final List<Map<String, dynamic>> ramos;
  final VoidCallback onAdd;
  final Widget Function(Map<String, dynamic> ramo) cardBuilder;

  const _SemesterColumn({
    required this.semester,
    required this.credits,
    required this.ramos,
    required this.onAdd,
    required this.cardBuilder,
  });

  @override
  Widget build(BuildContext context) {
    final isMobile = MediaQuery.of(context).size.width < _kMobileBreakpoint;
    final isEmpty = ramos.isEmpty;
    return Container(
      decoration: BoxDecoration(
        color: isEmpty
            ? AppColors.bg.withValues(alpha: 0.6)
            : AppColors.surface,
        border: Border.all(
          color: AppColors.outline,
          width: isEmpty
              ? AppDimens.borderWidthThick
              : AppDimens.borderWidth + 2,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radius),
        boxShadow: isEmpty ? null : AppShadows.dialog,
      ),
      padding: EdgeInsets.all(isMobile ? 8 : 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header
          Container(
            padding: EdgeInsets.only(bottom: isMobile ? 8 : 10),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: AppColors.outline,
                  width: isEmpty ? 3 : 4,
                  style: isEmpty ? BorderStyle.solid : BorderStyle.solid,
                ),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'SEMESTRE $semester',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 13,
                      color: AppColors.text,
                      letterSpacing: 0.3,
                    ),
                  ),
                ),
                const SizedBox(width: AppDimens.spaceXs + 2),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.border,
                    border: Border.all(color: AppColors.outline, width: 1.5),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    '$credits créditos',
                    style: TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 10,
                      color: AppColors.surface,
                    ),
                  ),
                ),
              ],
            ),
          ),
          SizedBox(height: isMobile ? 8 : 12),
          Expanded(
            child: isEmpty
                ? Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Container(
                        width: 56,
                        height: 56,
                        decoration: BoxDecoration(
                          color: AppColors.surface,
                          border: Border.all(
                            color: AppColors.outline,
                            width: 2,
                            style: BorderStyle.solid,
                          ),
                          borderRadius: BorderRadius.circular(AppDimens.radius),
                        ),
                        child: Icon(
                          Icons.drag_indicator_rounded,
                          size: 28,
                          color: AppColors.muted,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Arrastra ramos aquí o añade nuevos.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 11,
                          color: AppColors.muted,
                        ),
                      ),
                    ],
                  )
                : ListView.separated(
                    itemCount: ramos.length,
                    separatorBuilder: (_, _) =>
                        SizedBox(height: isMobile ? 8 : 10),
                    itemBuilder: (context, i) => cardBuilder(ramos[i]),
                  ),
          ),
          SizedBox(height: isMobile ? 8 : 12),
          InkWell(
            onTap: onAdd,
            borderRadius: BorderRadius.circular(AppDimens.radius),
            child: Container(
              padding: EdgeInsets.symmetric(vertical: isMobile ? 8 : 10),
              decoration: BoxDecoration(
                color: AppColors.surface,
                border: Border.all(
                  color: AppColors.outline,
                  width: 2,
                  style: BorderStyle.solid,
                ),
                borderRadius: BorderRadius.circular(AppDimens.radius),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.add_rounded, size: 16, color: AppColors.text),
                  SizedBox(width: 6),
                  Text(
                    'AÑADIR RAMO',
                    style: TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 12,
                      color: AppColors.text,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CurriculumCard extends StatelessWidget {
  final Map<String, dynamic> ramo;

  /// "Req: A, B" según los hilos de prerrequisitos (null si no tiene).
  final String? requisiteLabel;

  /// Algún requisito aún no está aprobado.
  final bool requisiteUnmet;
  final VoidCallback onRemove;
  final VoidCallback onCycle;
  const _CurriculumCard({
    required this.ramo,
    this.requisiteLabel,
    this.requisiteUnmet = false,
    required this.onRemove,
    required this.onCycle,
  });

  @override
  Widget build(BuildContext context) {
    final isMobile = MediaQuery.of(context).size.width < _kMobileBreakpoint;
    final status = ramo['status'] as String;
    final isApproved = status == kSubjectApproved;
    final isFailed = status == kSubjectFailed;
    final isPending = status == kSubjectPending || status == kSubjectInProgress;

    Color topColor;
    Color cardBg;
    if (isFailed) {
      topColor = AppColors.error;
      cardBg = AppColors.subjectCoral;
    } else if (isApproved) {
      topColor = AppColors.accentYellow;
      cardBg = AppColors.surface;
    } else {
      topColor = AppColors.muted.withValues(alpha: 0.6);
      cardBg = AppColors.surface;
    }

    IconData statusIcon;
    Color statusIconColor;
    switch (status) {
      case kSubjectApproved:
        statusIcon = Icons.check_box_rounded;
        statusIconColor = AppColors.text;
        break;
      case kSubjectFailed:
        statusIcon = Icons.disabled_by_default_rounded;
        statusIconColor = AppColors.error;
        break;
      case kSubjectInProgress:
        statusIcon = Icons.hourglass_bottom_rounded;
        statusIconColor = AppColors.accentBlue;
        break;
      case kSubjectPending:
      default:
        statusIcon = Icons.check_box_outline_blank_rounded;
        statusIconColor = AppColors.muted;
    }

    final requisiteLabel = this.requisiteLabel;

    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        border: Border.all(color: AppColors.outline, width: isFailed ? 3 : 2),
        borderRadius: BorderRadius.circular(AppDimens.radius),
        boxShadow: [AppShadows.hard2],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            height: 6,
            decoration: BoxDecoration(
              color: topColor,
              border: Border(
                bottom: BorderSide(color: AppColors.outline, width: 1),
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(
              isMobile ? 10 : 12,
              isMobile ? 8 : 10,
              isMobile ? 6 : 8,
              isMobile ? 8 : 10,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        ramo['name'] as String,
                        style: TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: isMobile ? 12 : 13,
                          color: isFailed ? AppColors.error : AppColors.text,
                          height: 1.1,
                        ),
                      ),
                      SizedBox(height: isMobile ? 4 : 6),
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.bg,
                              border: Border.all(
                                color: AppColors.outline,
                                width: 1.5,
                              ),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.sell_rounded,
                                  size: 10,
                                  color: AppColors.text,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  ramo['code'] as String,
                                  style: TextStyle(
                                    fontWeight: FontWeight.w900,
                                    fontSize: 10,
                                    color: AppColors.text,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            '${ramo['credits'] ?? '—'} cr.',
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: isMobile ? 10 : 11,
                              color: AppColors.muted,
                            ),
                          ),
                        ],
                      ),
                      if ((isPending || isFailed) &&
                          requisiteLabel != null) ...[
                        SizedBox(height: isMobile ? 4 : 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.accentBlue,
                            border: Border.all(
                              color: AppColors.outline,
                              width: 1.5,
                            ),
                            borderRadius: BorderRadius.circular(
                              AppDimens.radiusChip,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                requisiteUnmet
                                    ? Icons.lock_outline_rounded
                                    : Icons.link_rounded,
                                size: 10,
                                color: AppColors.surface,
                              ),
                              const SizedBox(width: 4),
                              Flexible(
                                child: Text(
                                  requisiteLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontWeight: FontWeight.w900,
                                    fontSize: 9,
                                    color: AppColors.surface,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                SizedBox(width: isMobile ? 6 : 8),
                Column(
                  children: [
                    InkWell(
                      onTap: onCycle,
                      borderRadius: BorderRadius.circular(4),
                      child: Icon(
                        statusIcon,
                        size: isMobile ? 20 : 22,
                        color: statusIconColor,
                      ),
                    ),
                    SizedBox(height: isMobile ? 4 : 6),
                    InkWell(
                      onTap: onRemove,
                      borderRadius: BorderRadius.circular(4),
                      child: Container(
                        padding: const EdgeInsets.all(4),
                        decoration: BoxDecoration(
                          border: Border.all(
                            color: AppColors.outline.withValues(alpha: 0.5),
                            width: 1,
                          ),
                          borderRadius: BorderRadius.circular(
                            AppDimens.radiusChip,
                          ),
                        ),
                        child: Icon(
                          Icons.close_rounded,
                          size: 12,
                          color: AppColors.muted,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
