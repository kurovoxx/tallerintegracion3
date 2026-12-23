// Ruta: front/lib/features/academic/schedule_screen.dart
//
// "Ficha de Matriz Universitaria Retro": papel técnico, divisiones de tinta,
// etiquetas de laboratorio, sellos y regla de "AHORA". Consume los tokens
// canónicos de core/theme/app_theme.dart y el catálogo core/widgets/neobrutalism.dart.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/common_widgets.dart';
import '../../core/models/social_models.dart';
import '../../core/services/social_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/neobrutalism.dart';
import '../../core/widgets/section_header.dart';
import 'academic_api.dart';
import 'academic_mappers.dart';
import 'academic_models.dart';
import 'evaluation_dates.dart';

const String kSubjectApproved = 'approved';
const String kSubjectInProgress = 'in_progress';
const String kSubjectFailed = 'failed';
const String kSubjectPending = 'pending';

enum _ViewMode { byDay, fullWeek, month }

const List<String> _kWeekDayLabels = [
  'DOM',
  'LUN',
  'MAR',
  'MIÉ',
  'JUE',
  'VIE',
  'SÁB',
];
const List<String> _kWeekDayFullLabels = [
  'Domingo',
  'Lunes',
  'Martes',
  'Miércoles',
  'Jueves',
  'Viernes',
  'Sábado',
];
const List<String> _kMonthWeekDayLabels = [
  'Lun',
  'Mar',
  'Mié',
  'Jue',
  'Vie',
  'Sáb',
  'Dom',
];
const List<String> _kMonthNames = [
  'enero',
  'febrero',
  'marzo',
  'abril',
  'mayo',
  'junio',
  'julio',
  'agosto',
  'septiembre',
  'octubre',
  'noviembre',
  'diciembre',
];

const List<int> _kBaseWeekdays = [1, 2, 3, 4, 5];
const int _kStartHour = 8;
const int _kEndHour = 20;
const double _kHourHeight = 64;
const double _kWeekDayColumnWidth = 152;
const double _kMinWeekDayColumnWidth = 152;
const double _kHourLabelColumnWidth = 64;
const double _kDayHeaderHeight = 40;
const double _kMinZoom = 0.55;
const double _kMaxZoom = 1.80;
const double _kZoomStep = 0.15;

List<Color> get _kSubjectPalette => [
  AppColors.accentYellow,
  AppColors.subjectBlue,
  AppColors.subjectMint,
  AppColors.subjectPeach,
  AppColors.subjectCoral,
];

Color get _kSoftInk => AppColors.border.withValues(alpha: 0.22);

String _formatTime(int minutes) {
  final hour = (minutes ~/ 60).toString().padLeft(2, '0');
  final minute = (minutes % 60).toString().padLeft(2, '0');
  return '$hour:$minute';
}

String _formatClock(DateTime value) =>
    '${value.hour.toString().padLeft(2, '0')}:${value.minute.toString().padLeft(2, '0')}';

class _ClassSession {
  const _ClassSession({
    required this.id,
    required this.subjectId,
    required this.subjectName,
    required this.code,
    required this.dayOfWeek,
    required this.startMinutes,
    required this.endMinutes,
    required this.room,
    required this.professor,
    required this.modality,
    this.isCustomized = false,
    this.isCompleted = false,
  });

  final String id;
  final String subjectId;
  final String subjectName;
  final String code;
  final int dayOfWeek;
  final int startMinutes;
  final int endMinutes;
  final String room;
  final String professor;
  final String modality;
  final bool isCustomized;
  final bool isCompleted;

  String get timeLabel =>
      '${_formatTime(startMinutes)} - ${_formatTime(endMinutes)}';
}

List<_ClassSession> _buildMockSessions() => const [
  _ClassSession(
    id: 'sch-1',
    subjectId: 'calc-3',
    subjectName: 'Cálculo III',
    code: 'MAT-301',
    dayOfWeek: 1,
    startMinutes: 600,
    endMinutes: 690,
    room: 'CJP11-204',
    professor: 'M. Soto',
    modality: 'Cátedra',
  ),
  _ClassSession(
    id: 'sch-2',
    subjectId: 'calc-3',
    subjectName: 'Cálculo III',
    code: 'MAT-301',
    dayOfWeek: 3,
    startMinutes: 600,
    endMinutes: 690,
    room: 'CJP11-204',
    professor: 'M. Soto',
    modality: 'Cátedra',
  ),
  _ClassSession(
    id: 'sch-3',
    subjectId: 'taller-3',
    subjectName: 'Taller de Integración III',
    code: 'ING-311',
    dayOfWeek: 2,
    startMinutes: 510,
    endMinutes: 600,
    room: 'CJP11-102',
    professor: 'P. Rojas',
    modality: 'Taller',
  ),
  _ClassSession(
    id: 'sch-4',
    subjectId: 'prog-estructurada',
    subjectName: 'Programación Estructurada',
    code: 'ING-322',
    dayOfWeek: 4,
    startMinutes: 510,
    endMinutes: 600,
    room: 'CJP11-102',
    professor: 'L. Muñoz',
    modality: 'Laboratorio',
  ),
  _ClassSession(
    id: 'sch-5',
    subjectId: 'redes',
    subjectName: 'Redes de Computadores',
    code: 'INF-340',
    dayOfWeek: 4,
    startMinutes: 690,
    endMinutes: 780,
    room: 'CJP11-101',
    professor: 'J. Díaz',
    modality: 'Cátedra',
  ),
  _ClassSession(
    id: 'sch-5b',
    subjectId: 'ayudantia-redes',
    subjectName: 'Ayudantía Redes',
    code: 'INF-340A',
    dayOfWeek: 4,
    startMinutes: 720,
    endMinutes: 780,
    room: 'Lab-3',
    professor: 'C. Vera',
    modality: 'Ayudantía',
    isCustomized: true,
  ),
  _ClassSession(
    id: 'sch-6',
    subjectId: 'seginf',
    subjectName: 'Seguridad Informática',
    code: 'INF-360',
    dayOfWeek: 5,
    startMinutes: 840,
    endMinutes: 1020,
    room: 'CJP11-102',
    professor: 'A. Silva',
    modality: 'Cátedra',
    isCustomized: true,
  ),
  _ClassSession(
    id: 'sch-7',
    subjectId: 'lab-redes-sab',
    subjectName: 'Laboratorio de Redes',
    code: 'INF-341',
    dayOfWeek: 6,
    startMinutes: 540,
    endMinutes: 660,
    room: 'Lab-Redes',
    professor: 'J. Díaz',
    modality: 'Laboratorio',
    isCustomized: true,
  ),
];

// ---------------------------------------------------------------------------
// Eventos del calendario mensual
// ---------------------------------------------------------------------------

// `evaluation` es una evaluación académica real (academic.grades con fecha,
// la misma fuente que el calendario del curso y los recordatorios por
// correo, 5_4_4); `personal` es un evento que el usuario agregó a mano (que
// puede ser de tipo "exam", pero no es una evaluación del ramo).
enum _CalendarEventType { evaluation, meeting, sprintEnd, personal }

const List<_CalendarEventType> _kCalendarLegend = [
  _CalendarEventType.evaluation,
  _CalendarEventType.meeting,
  _CalendarEventType.sprintEnd,
  _CalendarEventType.personal,
];

// Colores saturados de la paleta (mismo token en Neobrutalist y UCT): rojo,
// azul, verde y amarillo se distinguen entre sí y del fondo. Los tonos
// pastel anteriores (coral/durazno) casi desaparecían sobre las celdas
// blancas, sobre todo en la paleta UCT.
Color _calendarTypeColor(_CalendarEventType type) => switch (type) {
  _CalendarEventType.evaluation => AppColors.error,
  _CalendarEventType.meeting => AppColors.accentBlue,
  _CalendarEventType.sprintEnd => AppColors.success,
  _CalendarEventType.personal => AppColors.accentYellow,
};

String _calendarTypeCount(_CalendarEventType type, int n) => switch (type) {
  _CalendarEventType.evaluation => n == 1 ? '1 evaluación' : '$n evaluaciones',
  _CalendarEventType.meeting => n == 1 ? '1 reunión' : '$n reuniones',
  _CalendarEventType.sprintEnd =>
    n == 1 ? '1 fin de sprint' : '$n fines de sprint',
  _CalendarEventType.personal =>
    n == 1 ? '1 evento personal' : '$n eventos personales',
};

/// Indicador de un tipo de evento: cuadrado de color con contorno oscuro
/// (borde de la marca), visible sobre fondo blanco y sobre el amarillo del
/// día seleccionado. Lo usan las celdas del mes y la leyenda.
class _CalendarTypeMarker extends StatelessWidget {
  const _CalendarTypeMarker({super.key, required this.type, this.size = 10});

  final _CalendarEventType type;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: _calendarTypeColor(type),
        border: Border.all(color: AppColors.text, width: 1.5),
      ),
    );
  }
}

String _calendarTypeName(_CalendarEventType type) => switch (type) {
  _CalendarEventType.evaluation => 'Evaluación',
  _CalendarEventType.meeting => 'Reunión',
  _CalendarEventType.sprintEnd => 'Fin de sprint',
  _CalendarEventType.personal => 'Personal',
};

class _CalendarEvent {
  const _CalendarEvent({
    required this.dateTime,
    required this.title,
    required this.groupName,
    required this.type,
    this.personalEvent,
    this.evaluation,
    this.colorOverride,
  });

  final DateTime dateTime;
  final String title;
  final String groupName;
  final _CalendarEventType type;
  final AcademicCalendarEvent? personalEvent;
  final _AcademicEvaluation? evaluation;

  /// Color del ramo (Development, PR #155): solo para la franja de la
  /// tarjeta de una evaluación en el detalle del día.
  final Color? colorOverride;

  /// Color del tipo de evento: indicadores de cada día y leyenda. Es fijo
  /// por tipo para que los cuatro tipos se distingan a simple vista.
  Color get color => _calendarTypeColor(type);

  /// Franja lateral de la tarjeta: color del ramo si lo hay, si no el tipo.
  Color get stripeColor => colorOverride ?? color;

  String get typeLabel => switch (type) {
    _CalendarEventType.evaluation =>
      evaluation?.isFinalExam == true
          ? 'Evaluación académica · Examen'
          : 'Evaluación académica',
    _CalendarEventType.meeting => 'Reunión',
    _CalendarEventType.sprintEnd => 'Fin de sprint',
    _CalendarEventType.personal =>
      'Personal · ${_calendarEventTypeLabel(personalEvent?.type ?? 'other')}',
  };
}

String _calendarEventTypeLabel(String type) => switch (type) {
  'delivery' => 'Entrega',
  'exam' => 'Prueba (personal)',
  'reminder' => 'Recordatorio',
  _ => 'Otro',
};

/// Evaluación académica con fecha (nota o subnota) de una materia.
class _AcademicEvaluation {
  const _AcademicEvaluation({
    required this.date,
    required this.name,
    required this.subjectId,
    required this.subjectName,
    this.parentName,
    required this.isFinalExam,
    required this.status,
    this.score,
  });

  final DateTime date;
  final String name;
  final String subjectId;
  final String subjectName;
  final String? parentName;
  final bool isFinalExam;
  final String status;
  final int? score;

  /// Pendiente de rendir: sin nota y en estado pendiente (misma regla que
  /// los recordatorios por correo).
  bool get isPending => score == null && status == 'pending';

  String get label => parentName == null || parentName!.trim().isEmpty
      ? name
      : '${parentName!.trim()} › $name';

  String get statusLabel {
    if (score != null) {
      final grade = gradeRawToUi(score);
      return grade == null ? 'Calificada' : 'Nota ${grade.toStringAsFixed(1)}';
    }
    return switch (status) {
      'excused' => 'Justificada',
      'missing' => 'No rendida',
      _ => 'Pendiente',
    };
  }
}

class _CalendarGroupEvents {
  const _CalendarGroupEvents({
    required this.group,
    required this.meetings,
    required this.sprintSheets,
    required this.errors,
  });

  final MyGroup group;
  final List<MeetingItem> meetings;
  final List<SprintSheetInfo> sprintSheets;
  final List<String> errors;
}

class ScheduleScreen extends StatefulWidget {
  const ScheduleScreen({
    super.key,
    this.socialService,
    this.academicApi,
    @visibleForTesting this.clock,
  });

  final SocialService? socialService;
  final AcademicApi? academicApi;

  /// Reloj (solo pruebas): fija "hoy" y la semana visible. Por defecto,
  /// DateTime.now.
  final DateTime Function()? clock;

  @override
  State<ScheduleScreen> createState() => _ScheduleScreenState();
}

class _ScheduleScreenState extends State<ScheduleScreen> {
  bool _isLoading = true;
  bool _hasError = false;
  bool _didInitViewMode = false;
  List<_ClassSession> _sessions = const [];
  int _selectedDay = 1;
  _ViewMode _viewMode = _ViewMode.fullWeek;
  double _weekZoom = 1.0;
  double? _measuredGridWidth;
  late DateTime _now = _clockNow();

  DateTime _clockNow() => (widget.clock ?? DateTime.now)();
  late DateTime _displayedMonth;
  late DateTime _selectedCalendarDate;
  // Fuente única de eventos de las tres vistas (mes, semana y día):
  //  - evaluaciones académicas: _evaluations (todas las fechas);
  //  - reuniones, fines de sprint y eventos personales: caché por mes
  //    (clave = primer día del mes), cargado con _fetchMonthEvents.
  // _eventsForCalendarDate combina ambas; ninguna vista tiene su propia
  // copia, así que un cambio se ve igual en las tres.
  final Map<DateTime, List<_CalendarEvent>> _monthEvents = {};
  final Map<DateTime, String> _monthEventErrors = {};
  final Set<DateTime> _monthsLoading = {};
  // Token por mes: una respuesta vieja de un mes no pisa una más nueva.
  final Map<DateTime, int> _monthRequests = {};
  bool _calendarLoading = false;
  bool _calendarLoaded = false;
  String? _calendarError;
  // Cada carga del mes lleva un número: si el usuario cambia de mes antes de
  // que termine, la respuesta vieja se descarta.
  int _calendarRequest = 0;
  // Evaluaciones académicas con fecha (todas las materias). Las usan la vista
  // mensual y la advertencia de la vista semanal.
  List<_AcademicEvaluation> _evaluations = const [];
  String? _evaluationsError;
  Timer? _clock;

  // Backend Academic: con sesión agrega horarios por materia (GET por
  // materia); sin sesión rige el mock local.
  late final AcademicApi _academicApi;
  late final SocialService _socialService;

  @override
  void initState() {
    super.initState();
    _academicApi = widget.academicApi ?? AcademicApi();
    _socialService = widget.socialService ?? SocialService();
    _displayedMonth = DateTime(_now.year, _now.month);
    _selectedCalendarDate = _dateOnly(_now);
    _clock = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() => _now = _clockNow());
    });
    _loadSchedule();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_didInitViewMode) {
      _didInitViewMode = true;
      if (context.isCompact) _viewMode = _ViewMode.byDay;
    }
  }

  @override
  void dispose() {
    _clock?.cancel();
    if (widget.academicApi == null) _academicApi.dispose();
    if (widget.socialService == null) _socialService.dispose();
    super.dispose();
  }

  Future<void> _loadSchedule() async {
    if (_isLoading && _sessions.isNotEmpty) return;

    setState(() {
      _isLoading = true;
      _hasError = false;
      _now = _clockNow();
    });

    try {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      final sessions = await _loadFromBackend() ?? _buildMockSessions();
      await _loadAcademicEvaluations();
      final displayed = _displayedDaysFor(sessions);
      final today = _todayPostgres;
      if (!mounted) return;
      setState(() {
        _sessions = sessions;
        _selectedDay = displayed.contains(today) ? today : displayed.first;
        _isLoading = false;
      });
      // Eventos de la semana visible (vistas semanal y diaria).
      unawaited(_ensureWeekEvents());
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _hasError = true;
      });
    }
  }

  /// Agregado backend: malla -> materias -> GET horarios por materia.
  /// Retorna null si no hay sesión/backend (se usa el mock local).
  Future<List<_ClassSession>?> _loadFromBackend() async {
    try {
      final malla = await _academicApi.ensureCurriculum();
      final subjects = await _academicApi.listSubjects(malla.id);
      final out = <_ClassSession>[];
      for (final s in subjects) {
        // Un curso completado (aprobado/reprobado) no debe mostrar su horario
        // en la matriz semestral.
        final status = s.status;
        if (status == kSubjectApproved || status == kSubjectFailed) continue;

        final slots = await _academicApi.listSchedules(s.id);
        for (final slot in slots) {
          final start = hhMmToMinutes(slot.startTime);
          final end = hhMmToMinutes(slot.endTime);
          if (start == null || end == null || end <= start) continue;
          out.add(
            _ClassSession(
              id: slot.id,
              subjectId: s.id,
              subjectName: s.name,
              code: s.code ?? '',
              dayOfWeek: slot.dayOfWeek,
              startMinutes: start,
              endMinutes: end,
              room: slot.room ?? s.room ?? 'Por asignar',
              professor: s.professor ?? 'Por asignar',
              modality: slot.modality ?? 'Cátedra',
              isCompleted: status == kSubjectApproved || status == kSubjectFailed,
            ),
          );
        }
      }
      return out;
    } on AcademicApiException {
      return null;
    }
  }

  /// Evaluaciones académicas reales: malla -> materias -> notas con fecha
  /// (tops y subnotas). Sin sesión/backend queda vacío con un aviso.
  Future<void> _loadAcademicEvaluations() async {
    final out = <_AcademicEvaluation>[];
    final errors = <String>[];
    try {
      // listCurricula (como en Development, PR #155): leer el horario no
      // crea una malla como efecto secundario.
      final curricula = await _academicApi.listCurricula();
      if (curricula.isNotEmpty) {
        final subjects = await _academicApi.listSubjects(curricula.first.id);
        // Ramos en paralelo; si uno falla, los demás se muestran igual.
        final results = await Future.wait(
          subjects.map((subject) async {
            try {
              return (
                subject: subject,
                nodes: await _academicApi.listGrades(subject.id),
                error: null as Object?,
              );
            } catch (error) {
              return (
                subject: subject,
                nodes: const <AcademicGradeNode>[],
                error: error as Object?,
              );
            }
          }),
        );
        for (final result in results) {
          final subject = result.subject;
          if (result.error != null) {
            final error = result.error;
            errors.add(
              '${subject.name}: no se pudieron cargar las evaluaciones '
              '(${error is AcademicApiException ? error.message : error}).',
            );
            continue;
          }
          void add(AcademicGrade grade, String? parentName) {
            final date = parseScheduledDate(grade.scheduledDate);
            if (date == null) return;
            out.add(
              _AcademicEvaluation(
                date: date,
                name: grade.name,
                subjectId: subject.id,
                subjectName: subject.name,
                parentName: parentName,
                isFinalExam: grade.isFinalExam,
                status: grade.status,
                score: grade.score,
              ),
            );
          }

          for (final node in result.nodes) {
            add(node.grade, null);
            for (final child in node.children) {
              add(child, node.grade.name);
            }
          }
        }
      }
    } on AcademicApiException catch (e) {
      errors.add('No se pudieron cargar tus evaluaciones: ${e.message}');
    } catch (e) {
      errors.add('No se pudieron cargar tus evaluaciones: $e');
    }
    out.sort((a, b) => a.date.compareTo(b.date));
    if (!mounted) return;
    setState(() {
      _evaluations = out;
      _evaluationsError = errors.isEmpty ? null : errors.join('\n');
    });
  }

  DateTime _monthKey(DateTime date) => DateTime(date.year, date.month);

  /// Carga reuniones (también las pasadas, con from/to), fines de sprint y
  /// eventos personales de un mes en el caché compartido. Las evaluaciones
  /// no van aquí: salen de _evaluations. Devuelve false si la respuesta
  /// quedó obsoleta (hubo otra carga más nueva del mismo mes).
  Future<bool> _fetchMonthEvents(DateTime month) async {
    final key = _monthKey(month);
    final request = (_monthRequests[key] ?? 0) + 1;
    _monthRequests[key] = request;
    _monthsLoading.add(key);
    final monthStart = key;
    final monthEnd = DateTime(key.year, key.month + 1);
    bool inMonth(DateTime date) {
      final day = _dateOnly(date);
      return !day.isBefore(monthStart) && day.isBefore(monthEnd);
    }

    final events = <_CalendarEvent>[];
    final errors = <String>[];

    try {
      final personalEvents = await _academicApi.listCalendarEvents(
        from: monthStart,
      );
      for (final event in personalEvents) {
        final date = _parseCalendarDate(event.eventDate);
        if (date == null) {
          errors.add('Fecha inválida en el evento personal "${event.title}".');
          continue;
        }
        if (!inMonth(date)) continue;
        events.add(
          _CalendarEvent(
            dateTime: date,
            title: event.title,
            groupName: 'Personal',
            type: _CalendarEventType.personal,
            personalEvent: event,
          ),
        );
      }
    } catch (error) {
      errors.add('No se pudieron cargar tus eventos personales: $error');
    }

    try {
      final groups = await _socialService.listMyGroups();
      final groupEvents = await Future.wait(
        groups.map((group) async {
          final errors = <String>[];
          var meetings = <MeetingItem>[];
          var sprintSheets = <SprintSheetInfo>[];
          try {
            meetings = await _socialService.listMeetings(
              group.groupId,
              from: monthStart,
              to: monthEnd,
            );
          } catch (error) {
            errors.add(
              '${group.name}: no se pudieron cargar las reuniones ($error).',
            );
          }
          try {
            sprintSheets = await _socialService.listSprintSheets(group.groupId);
          } catch (error) {
            errors.add(
              '${group.name}: no se pudieron cargar los sprints ($error).',
            );
          }
          return _CalendarGroupEvents(
            group: group,
            meetings: meetings,
            sprintSheets: sprintSheets,
            errors: errors,
          );
        }),
      );

      for (final result in groupEvents) {
        errors.addAll(result.errors);
        for (final meeting in result.meetings) {
          final scheduledAt = meeting.scheduledAt.toLocal();
          if (!inMonth(scheduledAt)) continue;
          events.add(
            _CalendarEvent(
              dateTime: scheduledAt,
              title: meeting.title,
              groupName: result.group.name,
              type: _CalendarEventType.meeting,
            ),
          );
        }
        for (final sprint in result.sprintSheets) {
          final rawEnd = sprint.periodEnd;
          if (rawEnd == null || rawEnd.trim().isEmpty) continue;
          final periodEnd = _parseCalendarDate(rawEnd);
          if (periodEnd == null) {
            errors.add(
              '${result.group.name}: fecha de fin inválida en ${sprint.name}.',
            );
            continue;
          }
          if (!inMonth(periodEnd)) continue;
          events.add(
            _CalendarEvent(
              dateTime: periodEnd,
              title: 'Fin de ${sprint.name}',
              groupName: result.group.name,
              type: _CalendarEventType.sprintEnd,
            ),
          );
        }
      }
    } catch (error) {
      errors.add('No se pudieron cargar las reuniones y sprints: $error');
    }

    events.sort((a, b) => a.dateTime.compareTo(b.dateTime));
    if (!mounted || _monthRequests[key] != request) return false;
    setState(() {
      _monthEvents[key] = events;
      if (errors.isEmpty) {
        _monthEventErrors.remove(key);
      } else {
        _monthEventErrors[key] = errors.join('\n');
      }
      _monthsLoading.remove(key);
    });
    return true;
  }

  /// Meses que cubre la semana visible (una semana puede cruzar dos).
  List<DateTime> get _weekMonths {
    final first = _monthKey(_weekStart);
    final last = _monthKey(_weekEnd);
    return first == last ? [first] : [first, last];
  }

  /// Carga (solo si falta) los eventos de la semana visible. Cambiar entre
  /// semana, día y mes no repite solicitudes de meses ya cargados.
  Future<void> _ensureWeekEvents() async {
    for (final month in _weekMonths) {
      if (_monthEvents.containsKey(month) || _monthsLoading.contains(month)) {
        continue;
      }
      unawaited(_fetchMonthEvents(month));
    }
  }

  /// Recarga el mes mostrado en la vista mensual (al abrirla, al cambiar de
  /// mes y tras crear o borrar un evento personal) y las evaluaciones.
  Future<void> _loadCalendarEvents() async {
    final request = ++_calendarRequest;
    setState(() {
      _calendarLoading = true;
      _calendarError = null;
    });
    await Future.wait([
      _loadAcademicEvaluations(),
      _fetchMonthEvents(_displayedMonth),
    ]);
    if (!mounted || request != _calendarRequest) return;
    final errors = [
      ?_evaluationsError,
      ?_monthEventErrors[_monthKey(_displayedMonth)],
    ];
    setState(() {
      _calendarError = errors.isEmpty ? null : errors.join('\n');
      _calendarLoading = false;
      _calendarLoaded = true;
    });
  }

  Future<void> _openCalendarEventEditor({_CalendarEvent? event}) async {
    final personalEvent = event?.personalEvent;
    final initialDate = personalEvent == null
        ? _selectedCalendarDate
        : _parseCalendarDate(personalEvent.eventDate) ?? _selectedCalendarDate;
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      barrierColor: AppColors.scrim,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.zero),
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(sheetContext).bottom,
        ),
        child: Container(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.9,
          ),
          decoration: BoxDecoration(
            color: AppColors.surface,
            border: Border.all(
              color: AppColors.outline,
              width: AppDimens.borderWidthThick,
            ),
            boxShadow: AppShadows.dialog,
          ),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      personalEvent == null
                          ? 'NUEVO EVENTO PERSONAL'
                          : 'EDITAR EVENTO',
                      style: TextStyle(
                        color: AppColors.text,
                        fontSize: 15,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0.6,
                      ),
                    ),
                  ),
                ),
                Divider(
                  color: AppColors.outline,
                  thickness: AppDimens.borderWidth,
                  height: 1,
                ),
                Flexible(
                  child: SingleChildScrollView(
                    physics: const BouncingScrollPhysics(),
                    padding: const EdgeInsets.all(AppDimens.spaceLg),
                    child: _CalendarEventEditor(
                      initialTitle: personalEvent?.title ?? '',
                      initialType: personalEvent?.type ?? 'delivery',
                      initialDate: initialDate,
                      initialDescription: personalEvent?.description ?? '',
                      onSave: (title, type, date, description) async {
                        if (personalEvent == null) {
                          await _academicApi.createCalendarEvent(
                            title: title,
                            type: type,
                            eventDate: date,
                            description: description,
                          );
                        } else {
                          await _academicApi.patchCalendarEvent(
                            eventId: personalEvent.id,
                            title: title,
                            type: type,
                            eventDate: date,
                            description: description,
                          );
                        }
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (saved == true && mounted) await _loadCalendarEvents();
  }

  Future<void> _deleteCalendarEvent(_CalendarEvent event) async {
    final personalEvent = event.personalEvent;
    if (personalEvent == null) return;
    final confirmed = await showNeobrutalistDialog<bool>(
      context: context,
      dialog: NeobrutalistDialog(
        title: 'Eliminar evento',
        content: Text(
          '¿Quieres eliminar "${personalEvent.title}"? Esta acción no se puede deshacer.',
          style: TextStyle(
            color: AppColors.text,
            fontSize: 13,
            fontWeight: FontWeight.w700,
          ),
        ),
        actions: [
          NeobrutalistButton(
            label: 'Cancelar',
            variant: NeobrutalistButtonVariant.secondary,
            onPressed: () => Navigator.of(context).pop(false),
          ),
          NeobrutalistButton(
            label: 'Eliminar',
            icon: Icons.delete_outline_rounded,
            variant: NeobrutalistButtonVariant.danger,
            onPressed: () => Navigator.of(context).pop(true),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      await _academicApi.deleteCalendarEvent(personalEvent.id);
      if (mounted) await _loadCalendarEvents();
    } catch (error) {
      if (!mounted) return;
      setState(() => _calendarError = 'No se pudo eliminar el evento: $error');
    }
  }

  DateTime? _parseCalendarDate(String value) {
    final parsed = DateTime.tryParse(value.trim());
    if (parsed == null) return null;
    final local = value.trim().length == 10 ? parsed : parsed.toLocal();
    return _dateOnly(local);
  }

  // ---------------------------------------------------------------------------
  // Derivados de datos / tiempo
  // ---------------------------------------------------------------------------

  DateTime _dateOnly(DateTime value) =>
      DateTime(value.year, value.month, value.day);

  /// yyyy-MM-dd (claves de prueba y de widgets por día).
  String _isoDate(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  bool _isSameDate(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  /// Evento de calendario de una evaluación académica (misma identidad en
  /// las tres vistas: tipo evaluación, título, ramo y color del ramo).
  _CalendarEvent _evaluationEvent(_AcademicEvaluation evaluation) =>
      _CalendarEvent(
        dateTime: evaluation.date,
        title: evaluation.label,
        groupName: evaluation.subjectName,
        type: _CalendarEventType.evaluation,
        evaluation: evaluation,
        colorOverride: _colorForSubject(evaluation.subjectId),
      );

  /// Eventos de un día, de la fuente compartida: evaluaciones (todas, también
  /// las calificadas) + reuniones, sprints y eventos personales del caché del
  /// mes. Orden: el de la leyenda y, dentro de cada tipo, la hora.
  List<_CalendarEvent> _eventsForCalendarDate(DateTime date) {
    final day = _dateOnly(date);
    final events = <_CalendarEvent>[
      for (final evaluation in _evaluations)
        if (_isSameDate(evaluation.date, day)) _evaluationEvent(evaluation),
      for (final event
          in _monthEvents[_monthKey(day)] ?? const <_CalendarEvent>[])
        if (_isSameDate(event.dateTime, day)) event,
    ];
    events.sort((a, b) {
      final byType = _kCalendarLegend
          .indexOf(a.type)
          .compareTo(_kCalendarLegend.indexOf(b.type));
      return byType != 0 ? byType : a.dateTime.compareTo(b.dateTime);
    });
    return events;
  }

  /// Índice (0 = domingo) del día de la semana visible que corresponde a
  /// `date`, o null si la fecha está fuera de esa semana.
  int? _weekDayOf(DateTime date) {
    for (var day = 0; day < 7; day++) {
      if (_isSameDate(_dateForDay(day), date)) return day;
    }
    return null;
  }

  /// Eventos del día `day` (0 = domingo) de la semana visible.
  List<_CalendarEvent> _eventsOnDay(int day) =>
      _eventsForCalendarDate(_dateForDay(day));

  /// Tipos presentes en una lista de eventos, en el orden de la leyenda.
  List<_CalendarEventType> _typesIn(List<_CalendarEvent> events) => [
    for (final type in _kCalendarLegend)
      if (events.any((e) => e.type == type)) type,
  ];

  /// Eventos con hora real: solo las reuniones (scheduled_at). Evaluaciones,
  /// fines de sprint y eventos personales son de día completo: no se les
  /// inventa hora.
  List<_CalendarEvent> _timedEvents(List<_CalendarEvent> events) =>
      events.where((e) => e.type == _CalendarEventType.meeting).toList();

  // Eventos del mes mostrado (incluidos los días pasados: la vista mensual
  // sirve también para revisar reuniones y evaluaciones anteriores).
  List<_CalendarEvent> get _visibleCalendarEvents {
    final month = _monthKey(_displayedMonth);
    return [
      for (final evaluation in _evaluations)
        if (_monthKey(evaluation.date) == month) _evaluationEvent(evaluation),
      ...?_monthEvents[month],
    ]..sort((a, b) => a.dateTime.compareTo(b.dateTime));
  }

  /// Primer y último día (domingo a sábado) de la semana que muestra la
  /// vista semanal, en la misma convención que _dateForDay.
  DateTime get _weekStart => _dateForDay(0);
  DateTime get _weekEnd => _dateForDay(6);

  /// Evaluaciones académicas pendientes de la semana mostrada.
  List<_AcademicEvaluation> get _weekPendingEvaluations => _evaluations
      .where(
        (e) =>
            e.isPending &&
            !e.date.isBefore(_weekStart) &&
            !e.date.isAfter(_weekEnd),
      )
      .toList();

  /// Advertencia semanal, caso A: pendientes (sin nota) cuya fecha todavía
  /// no pasó (desde hoy hasta el fin de la semana visible). Hoy cuenta como
  /// pendiente, no como atrasada.
  List<_AcademicEvaluation> get _weekUpcomingEvaluations {
    final today = _dateOnly(_now);
    return _evaluations
        .where(
          (e) =>
              e.isPending &&
              !e.date.isBefore(today) &&
              !e.date.isAfter(_weekEnd),
        )
        .toList();
  }

  /// Advertencia semanal, caso B: pendientes (sin nota) cuya fecha ya pasó,
  /// de esta semana o de semanas anteriores. Antes desaparecían en silencio
  /// al empezar una semana nueva. Una evaluación nunca está en ambos casos.
  List<_AcademicEvaluation> get _overdueEvaluations {
    final today = _dateOnly(_now);
    return _evaluations
        .where((e) => e.isPending && e.date.isBefore(today))
        .toList()
      ..sort((a, b) => a.date.compareTo(b.date));
  }

  bool get _hasEvaluationWarnings =>
      _weekUpcomingEvaluations.isNotEmpty || _overdueEvaluations.isNotEmpty;

  int _pendingEvaluationsOn(int day) {
    final date = _dateForDay(day);
    return _weekPendingEvaluations
        .where((e) => _isSameDate(e.date, date))
        .length;
  }

  String _monthLabel(DateTime date) =>
      '${_kMonthNames[date.month - 1]} ${date.year}';

  String _fullDateLabel(DateTime date) =>
      '${date.day} de ${_kMonthNames[date.month - 1]} de ${date.year}';

  int get _todayPostgres => _now.weekday % 7;

  List<int> _displayedDaysFor(List<_ClassSession> sessions) {
    final extra = sessions
        .map((s) => s.dayOfWeek)
        .where((d) => d == 0 || d == 6)
        .toSet();
    return ({..._kBaseWeekdays, ...extra}.toList()..sort());
  }

  List<int> get _displayedDays => _displayedDaysFor(_sessions);

  List<_ClassSession> _sessionsForDay(int day) {
    final list = _sessions.where((s) => s.dayOfWeek == day).toList()
      ..sort((a, b) => a.startMinutes.compareTo(b.startMinutes));
    return list;
  }

  Color _colorForSubject(String subjectId) =>
      _kSubjectPalette[subjectId.hashCode.abs() % _kSubjectPalette.length];

  DateTime _dateForDay(int day) {
    final base = DateTime(_now.year, _now.month, _now.day);
    return base.add(Duration(days: day - _todayPostgres));
  }

  String _dateLabelFor(int day) =>
      _dateForDay(day).day.toString().padLeft(2, '0');

  String get _academicTermLabel =>
      'Semestre ${_now.year}-${_now.month >= 7 ? 2 : 1}';

  double? _nowOffsetInGrid(double hourHeight) {
    final minutes = _now.hour * 60 + _now.minute;
    final start = _kStartHour * 60;
    final end = _kEndHour * 60;
    if (minutes < start || minutes > end) return null;
    return (minutes - start) / 60 * hourHeight;
  }

  // ---------------------------------------------------------------------------
  // Acciones
  // ---------------------------------------------------------------------------

  void _changeZoom(double delta) {
    setState(() => _weekZoom = (_weekZoom + delta).clamp(_kMinZoom, _kMaxZoom));
  }

  void _fitToScreen() {
    final days = _displayedDays.length;
    final width = _measuredGridWidth;
    final scrollable = _viewMode == _ViewMode.fullWeek && !context.isExpanded;
    if (!scrollable || days == 0 || width == null || width <= 0) {
      setState(() => _weekZoom = 1.0);
      return;
    }
    final naturalWidth =
        days * _kWeekDayColumnWidth +
        math.max(0, days - 1) * AppDimens.borderWidth;
    setState(
      () => _weekZoom = (width / naturalWidth).clamp(_kMinZoom, _kMaxZoom),
    );
  }

  void _handleDaySwipe(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    if (velocity.abs() < 120) return;
    final days = _displayedDays;
    final index = days.indexOf(_selectedDay);
    if (index == -1) return;
    final next = (index + (velocity < 0 ? 1 : -1)).clamp(0, days.length - 1);
    if (next != index) setState(() => _selectedDay = days[next]);
  }

  void _selectDay(int day) => setState(() => _selectedDay = day);

  void _setViewMode(_ViewMode mode) {
    setState(() => _viewMode = mode);
    if (mode == _ViewMode.month) {
      // Solo si el mes no está en el caché (p. ej. ya lo cargó la semana).
      final cached = _monthEvents.containsKey(_monthKey(_displayedMonth));
      if (!_calendarLoading && (!_calendarLoaded || !cached)) {
        unawaited(_loadCalendarEvents());
      }
    } else {
      unawaited(_ensureWeekEvents());
    }
  }

  void _selectCalendarDate(DateTime date) =>
      setState(() => _selectedCalendarDate = _dateOnly(date));

  void _changeCalendarMonth(int amount) {
    setState(() {
      _displayedMonth = DateTime(
        _displayedMonth.year,
        _displayedMonth.month + amount,
      );
      // El día seleccionado pasa al mismo mes que se muestra.
      _selectedCalendarDate = DateTime(
        _displayedMonth.year,
        _displayedMonth.month,
      );
    });
    unawaited(_loadCalendarEvents());
  }

  void _showCalendarToday() {
    final today = _dateOnly(_now);
    final monthChanged =
        _displayedMonth.year != today.year ||
        _displayedMonth.month != today.month;
    setState(() {
      _displayedMonth = DateTime(today.year, today.month);
      _selectedCalendarDate = today;
    });
    if (monthChanged) unawaited(_loadCalendarEvents());
  }

  Future<void> _openClassDetail(_ClassSession session) {
    return showDialog<void>(
      context: context,
      barrierColor: AppColors.scrim,
      builder: (_) => _ClassDetailDialog(
        session: session,
        color: _colorForSubject(session.subjectId),
        dayLabel: _kWeekDayFullLabels[session.dayOfWeek],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: SafeArea(child: _hasError ? _buildErrorState() : _buildContent()),
    );
  }

  Widget _buildContent() {
    final breakpoint = context.breakpoint;
    final compact = breakpoint == AppBreakpoint.compact;
    final scrollsAll = context.scrollsWholePage;
    final padding = EdgeInsets.fromLTRB(
      compact ? AppDimens.spaceLg : AppDimens.spaceXl,
      AppDimens.spaceXl,
      compact ? AppDimens.spaceLg : AppDimens.spaceXl,
      AppDimens.spaceHero,
    );
    return MaxWidthContainer(
      maxWidth: AppDimens.contentMaxWidth,
      // En el celular el margen va dentro del scroll: el contenido llega al
      // borde inferior y no se recortan las sombras.
      padding: scrollsAll ? EdgeInsets.zero : padding,
      child: SingleChildScrollView(
        padding: scrollsAll ? padding : EdgeInsets.zero,
        physics: const BouncingScrollPhysics(),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildHeader(breakpoint),
            SizedBox(height: compact ? AppDimens.spaceLg : AppDimens.spaceSm),
            _buildControlDeck(breakpoint),
            const SizedBox(height: AppDimens.spaceLg),
            if (_isLoading)
              _buildLoadingCard()
            else if (_viewMode == _ViewMode.fullWeek)
              _buildWeekPanel()
            else if (_viewMode == _ViewMode.month)
              _buildMonthPanel()
            else
              _buildDayPanel(),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(AppBreakpoint breakpoint) {
    final canPop = Navigator.of(context).canPop();
    final days = _displayedDays.length;
    return SectionHeroHeader(
      tag: 'MÓDULO ACADÉMICO',
      title: 'HORARIO SEMESTRAL',
      leading: canPop
          ? NeobrutalistIconButton(
              icon: Icons.arrow_back_rounded,
              tooltip: 'Volver',
              onPressed: () => Navigator.of(context).pop(),
            )
          : null,
      trailing: NeobrutalistIconButton(
        icon: Icons.refresh_rounded,
        tooltip: 'Actualizar horario',
        onPressed: _loadSchedule,
      ),
      stats: [
        SectionHeroStat(
          icon: Icons.calendar_view_week_rounded,
          label: _sessions.length == 1
              ? '1 bloque'
              : '${_sessions.length} bloques',
        ),
        SectionHeroStat(
          icon: Icons.view_week_rounded,
          label: days == 1 ? '1 día' : '$days días',
        ),
        SectionHeroStat(
          icon: Icons.verified_rounded,
          label: _academicTermLabel,
        ),
      ],
    );
  }

  Widget _buildControlDeck(AppBreakpoint breakpoint) {
    final compact = breakpoint == AppBreakpoint.compact;
    return Container(
      decoration: _panelDecoration,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SheetHeader(
            index: 'CTRL',
            title: 'Panel de control',
            icon: Icons.tune_rounded,
            trailing: _SheetStamp(label: '${_displayedDays.length} días'),
          ),
          Padding(
            padding: const EdgeInsets.all(AppDimens.spaceMd),
            child: LayoutBuilder(
              builder: (context, box) {
                // Lo que miden los botones de vista y zoom, más el texto o al
                // menos tres días por fila. Con menos, todo en una columna.
                final minWidth = _viewMode == _ViewMode.byDay ? 780 : 620;
                final stacked =
                    compact ||
                    (breakpoint == AppBreakpoint.medium &&
                        (context.hasLargeText || box.maxWidth < minWidth));
                return stacked ? _buildCompactControls() : _buildWideControls();
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWideControls() {
    return Row(
      children: [
        _buildViewChips(),
        const SizedBox(width: AppDimens.spaceLg),
        Container(
          width: AppDimens.borderWidth,
          height: 34,
          color: AppColors.border,
        ),
        const SizedBox(width: AppDimens.spaceLg),
        Expanded(
          child: _viewMode == _ViewMode.byDay
              ? _buildDaySelector(compact: false)
              : Text(
                  _viewMode == _ViewMode.month
                      ? 'Calendario · ${_monthLabel(_displayedMonth)}'
                      : 'Matriz completa · ${_displayedDays.length} columnas',
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.5,
                    color: AppColors.mutedStrong,
                  ),
                ),
        ),
        if (_viewMode != _ViewMode.month) ...[
          const SizedBox(width: AppDimens.spaceLg),
          _buildZoomBar(),
        ],
      ],
    );
  }

  Widget _buildCompactControls() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _chipRow([
          _buildViewChip(
            _ViewMode.fullWeek,
            'Semana',
            Icons.calendar_view_week_rounded,
            compact: true,
          ),
          _buildViewChip(
            _ViewMode.byDay,
            'Por día',
            Icons.calendar_today_rounded,
            compact: true,
          ),
          _buildViewChip(
            _ViewMode.month,
            'Mes',
            Icons.calendar_month_rounded,
            compact: true,
          ),
        ]),
        const SizedBox(height: AppDimens.spaceMd),
        if (_viewMode == _ViewMode.byDay) ...[
          _buildDaySelector(compact: true),
          const SizedBox(height: AppDimens.spaceMd),
        ],
        if (_viewMode != _ViewMode.month) _buildZoomBar(expand: true),
      ],
    );
  }

  Widget _buildViewChips() {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _buildViewChip(
          _ViewMode.fullWeek,
          'Semana',
          Icons.calendar_view_week_rounded,
        ),
        const SizedBox(width: AppDimens.spaceSm),
        _buildViewChip(
          _ViewMode.byDay,
          'Por día',
          Icons.calendar_today_rounded,
        ),
        const SizedBox(width: AppDimens.spaceSm),
        _buildViewChip(_ViewMode.month, 'Mes', Icons.calendar_month_rounded),
      ],
    );
  }

  Widget _buildViewChip(
    _ViewMode mode,
    String label,
    IconData icon, {
    bool compact = false,
  }) {
    return _MatrixChip(
      label: label,
      icon: icon,
      active: _viewMode == mode,
      compact: compact,
      onTap: () => _setViewMode(mode),
    );
  }

  /// En compacto, toda la semana a la vista en una fila de celdas iguales (día
  /// arriba, fecha abajo): antes el día activo podía quedar fuera de pantalla.
  Widget _buildDaySelector({required bool compact}) {
    final twoLines = compact && !context.hasLargeText;
    final chips = <Widget>[
      for (final day in _displayedDays)
        _MatrixChip(
          key: ValueKey('schedule-day-$day'),
          label: twoLines
              ? _kWeekDayLabels[day]
              : '${_kWeekDayLabels[day]} ${_dateLabelFor(day)}',
          caption: twoLines ? _dateLabelFor(day) : null,
          active: _selectedDay == day,
          compact: compact,
          highlight: day == _todayPostgres,
          onTap: () => _selectDay(day),
        ),
    ];
    return compact
        ? _chipRow(chips, spacing: AppDimens.spaceXs)
        : _chipWrap(chips);
  }

  Widget _chipWrap(List<Widget> chips) => Wrap(
    spacing: AppDimens.spaceSm,
    runSpacing: AppDimens.spaceSm,
    children: chips,
  );

  /// Chips de igual ancho en una fila; con texto ampliado, en varias.
  Widget _chipRow(List<Widget> chips, {double spacing = AppDimens.spaceSm}) {
    if (context.hasLargeText) return _chipWrap(chips);
    return Row(
      children: [
        for (var i = 0; i < chips.length; i++) ...[
          if (i > 0) SizedBox(width: spacing),
          Expanded(child: chips[i]),
        ],
      ],
    );
  }

  Widget _buildZoomBar({bool expand = false}) {
    final percentage = (_weekZoom * 100).round();
    return Row(
      mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
      children: [
        if (expand) ...[
          Icon(Icons.zoom_in_rounded, size: 16, color: AppColors.text),
          const SizedBox(width: AppDimens.spaceSm),
          Text(
            'ZOOM',
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w900,
              letterSpacing: 0.6,
              color: AppColors.text,
            ),
          ),
          const Spacer(),
        ],
        NeobrutalistIconButton(
          icon: Icons.remove_rounded,
          tooltip: 'Alejar',
          size: 34,
          onPressed: _weekZoom > _kMinZoom
              ? () => _changeZoom(-_kZoomStep)
              : null,
        ),
        const SizedBox(width: AppDimens.spaceSm),
        Container(
          width: 60,
          padding: const EdgeInsets.symmetric(vertical: 9),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: AppColors.bg,
            border: Border.all(
              color: AppColors.outline,
              width: AppDimens.borderWidth,
            ),
            borderRadius: BorderRadius.circular(AppDimens.radius),
            boxShadow: AppShadows.badge,
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              '$percentage%',
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 11.5,
                fontWeight: FontWeight.w900,
                color: AppColors.text,
              ),
            ),
          ),
        ),
        const SizedBox(width: AppDimens.spaceSm),
        NeobrutalistIconButton(
          icon: Icons.add_rounded,
          tooltip: 'Acercar',
          size: 34,
          onPressed: _weekZoom < _kMaxZoom
              ? () => _changeZoom(_kZoomStep)
              : null,
        ),
        const SizedBox(width: AppDimens.spaceSm),
        NeobrutalistIconButton(
          icon: Icons.fit_screen_rounded,
          tooltip: 'Ajustar a pantalla',
          size: 34,
          onPressed: _fitToScreen,
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Matriz
  // ---------------------------------------------------------------------------

  BoxDecoration get _panelDecoration => BoxDecoration(
    color: AppColors.surface,
    border: Border.all(color: AppColors.outline, width: AppDimens.borderWidth),
    borderRadius: BorderRadius.circular(AppDimens.radius),
    boxShadow: AppShadows.card,
  );

  BoxDecoration get _matrixFrame => BoxDecoration(
    border: Border.all(color: AppColors.outline, width: AppDimens.borderWidth),
  );

  Widget _buildWeekPanel() {
    final days = _displayedDays;
    final expanded = context.isExpanded;
    final hourHeight = _kHourHeight * _weekZoom;
    final gridHeight = (_kEndHour - _kStartHour) * hourHeight;
    final nowOffset = _nowOffsetInGrid(hourHeight);
    final showNow = nowOffset != null && days.contains(_todayPostgres);
    final percentage = (_weekZoom * 100).round();

    return Container(
      decoration: _panelDecoration,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SheetHeader(
            index: 'MTZ',
            title: 'Matriz semanal',
            icon: Icons.table_chart_rounded,
            trailing: _SheetStamp(
              label: expanded
                  ? '${_hourRangeLabel()} · escala $percentage%'
                  : '${days.length} columnas',
            ),
          ),
          if (_hasEvaluationWarnings)
            Padding(
              padding: EdgeInsets.fromLTRB(
                expanded ? AppDimens.spaceLg : AppDimens.spaceMd,
                expanded ? AppDimens.spaceLg : AppDimens.spaceMd,
                expanded ? AppDimens.spaceLg : AppDimens.spaceMd,
                0,
              ),
              child: _buildWeekEvaluationWarning(),
            ),
          Padding(
            padding: EdgeInsets.all(
              expanded ? AppDimens.spaceLg : AppDimens.spaceMd,
            ),
            child: Container(
              decoration: _matrixFrame,
              child: expanded
                  ? _buildExpandedWeekGrid(
                      days,
                      hourHeight,
                      gridHeight,
                      showNow ? nowOffset : null,
                    )
                  : _buildScrollableWeekGrid(
                      days,
                      hourHeight,
                      gridHeight,
                      showNow ? nowOffset : null,
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDayPanel() {
    final hourHeight = _kHourHeight * _weekZoom;
    final gridHeight = (_kEndHour - _kStartHour) * hourHeight;
    final nowOffset = _nowOffsetInGrid(hourHeight);
    final sessions = _sessionsForDay(_selectedDay);
    final isToday = _selectedDay == _todayPostgres;
    final showNow = nowOffset != null && isToday;
    final dayEvents = _eventsOnDay(_selectedDay);

    return GestureDetector(
      onHorizontalDragEnd: _handleDaySwipe,
      child: Container(
        decoration: _panelDecoration,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _SheetHeader(
              index: 'DÍA',
              title:
                  '${_kWeekDayFullLabels[_selectedDay]} ${_dateLabelFor(_selectedDay)}',
              icon: Icons.today_rounded,
              trailing: _SheetStamp(
                label: sessions.isEmpty
                    ? 'día libre'
                    : '${sessions.length} bloques',
              ),
            ),
            if (_hasEvaluationWarnings)
              Padding(
                padding: EdgeInsets.fromLTRB(
                  context.isCompact ? AppDimens.spaceMd : AppDimens.spaceLg,
                  context.isCompact ? AppDimens.spaceMd : AppDimens.spaceLg,
                  context.isCompact ? AppDimens.spaceMd : AppDimens.spaceLg,
                  0,
                ),
                child: _buildWeekEvaluationWarning(),
              ),
            Padding(
              padding: EdgeInsets.all(
                context.isCompact ? AppDimens.spaceMd : AppDimens.spaceLg,
              ),
              child: Container(
                decoration: _matrixFrame,
                child: SizedBox(
                  height: _kDayHeaderHeight + gridHeight,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                        width: _kHourLabelColumnWidth,
                        child: _HourRail(
                          hourHeight: hourHeight,
                          gridHeight: gridHeight,
                        ),
                      ),
                      Container(
                        width: AppDimens.borderWidth,
                        color: AppColors.border,
                      ),
                      Expanded(
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _DayHeaderCell(
                                  label: _kWeekDayLabels[_selectedDay],
                                  dateLabel: _dateLabelFor(_selectedDay),
                                  isToday: isToday,
                                  active: true,
                                  evaluationCount: _pendingEvaluationsOn(
                                    _selectedDay,
                                  ),
                                  eventTypes: _typesIn(dayEvents),
                                  dateKey: _isoDate(_dateForDay(_selectedDay)),
                                ),
                                _DayGrid(
                                  sessions: sessions,
                                  hourHeight: hourHeight,
                                  gridHeight: gridHeight,
                                  detailed: true,
                                  colorResolver: _colorForSubject,
                                  onBlockTap: _openClassDetail,
                                  timedEvents: _timedEvents(dayEvents),
                                  dateKey: _isoDate(_dateForDay(_selectedDay)),
                                ),
                              ],
                            ),
                            if (showNow) ...[
                              Positioned(
                                top: _kDayHeaderHeight + nowOffset,
                                left: 0,
                                right: 0,
                                child: const _NowRule(),
                              ),
                              Positioned(
                                top: (_kDayHeaderHeight + nowOffset - 12).clamp(
                                  0.0,
                                  _kDayHeaderHeight + gridHeight - 24,
                                ),
                                left: 0,
                                child: _NowBadge(time: _formatClock(_now)),
                              ),
                            ],
                            if (sessions.isEmpty &&
                                _timedEvents(dayEvents).isEmpty)
                              Positioned(
                                top: _kDayHeaderHeight,
                                left: 0,
                                right: 0,
                                bottom: 0,
                                child: const _EmptyDayStamp(),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            _buildDayActivities(dayEvents),
          ],
        ),
      ),
    );
  }

  /// Actividades del día seleccionado (vista diaria), de la misma fuente que
  /// la vista mensual: primero las que tienen hora real (reuniones, que
  /// además se marcan en la grilla) y luego "Actividades sin horario"
  /// (evaluaciones, fines de sprint y eventos personales). Usa las mismas
  /// tarjetas que la lista del día en la vista mensual.
  Widget _buildDayActivities(List<_CalendarEvent> events) {
    final date = _dateForDay(_selectedDay);
    final timed = _timedEvents(events);
    final untimed = events
        .where((e) => e.type != _CalendarEventType.meeting)
        .toList();
    final loading = _weekMonths.any(_monthsLoading.contains);
    final errors = [
      for (final month in _weekMonths) ?_monthEventErrors[month],
      ?_evaluationsError,
    ];
    final padding = context.isCompact ? AppDimens.spaceMd : AppDimens.spaceLg;
    Widget subtitle(String text) => Padding(
      padding: const EdgeInsets.only(
        top: AppDimens.spaceSm,
        bottom: AppDimens.spaceXs,
      ),
      child: Text(
        text.toUpperCase(),
        style: TextStyle(
          color: AppColors.mutedStrong,
          fontSize: 11,
          fontWeight: FontWeight.w900,
          letterSpacing: 0.6,
        ),
      ),
    );
    return Padding(
      key: const ValueKey('day-activities'),
      padding: EdgeInsets.fromLTRB(padding, 0, padding, padding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'ACTIVIDADES DEL DÍA · ${_fullDateLabel(date).toUpperCase()}',
                  style: TextStyle(
                    color: AppColors.text,
                    fontSize: 13,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 0.6,
                  ),
                ),
              ),
              for (final type in _typesIn(events)) ...[
                const SizedBox(width: 4),
                _CalendarTypeMarker(type: type),
              ],
            ],
          ),
          if (errors.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: AppDimens.spaceSm),
              child: Text(
                errors.join('\n'),
                style: TextStyle(
                  color: AppColors.errorDeep,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          if (loading && events.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: AppDimens.spaceSm),
              child: Text(
                'Cargando actividades...',
                style: TextStyle(
                  color: AppColors.text,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            )
          else if (events.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: AppDimens.spaceSm),
              child: Text(
                'Sin evaluaciones, reuniones ni otras actividades este día.',
                style: TextStyle(
                  color: AppColors.mutedStrong,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          if (timed.isNotEmpty) ...[
            subtitle('Con horario'),
            for (final event in timed) ...[
              _buildCalendarEventTile(event),
              const SizedBox(height: AppDimens.spaceSm),
            ],
          ],
          if (untimed.isNotEmpty) ...[
            subtitle('Actividades sin horario'),
            for (final event in untimed) ...[
              _buildCalendarEventTile(event),
              const SizedBox(height: AppDimens.spaceSm),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildMonthPanel() {
    final firstDay = DateTime(_displayedMonth.year, _displayedMonth.month);
    final daysInMonth = DateTime(
      _displayedMonth.year,
      _displayedMonth.month + 1,
      0,
    ).day;
    final leadingDays = firstDay.weekday - 1;
    final cellCount = ((leadingDays + daysInMonth + 6) ~/ 7) * 7;
    final rows = <TableRow>[];
    for (var start = 0; start < cellCount; start += 7) {
      rows.add(
        TableRow(
          children: List<Widget>.generate(7, (column) {
            final day = start + column - leadingDays + 1;
            return day < 1 || day > daysInMonth
                ? SizedBox(height: context.isCompact ? 56 : 72)
                : _buildCalendarDayCell(
                    DateTime(_displayedMonth.year, _displayedMonth.month, day),
                  );
          }),
        ),
      );
    }

    final selectedEvents = _eventsForCalendarDate(_selectedCalendarDate);
    // En el celular el calendario llega a los bordes del panel: así caben los
    // 7 días (46 × 56 en 360 px) sin dejar el domingo fuera de la vista.
    final compact = context.isCompact;
    final gridLine = BorderSide(color: AppColors.outline, width: 1.5);
    return Container(
      decoration: _panelDecoration,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SheetHeader(
            index: 'MES',
            title: 'Calendario mensual',
            icon: Icons.calendar_month_rounded,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _SheetStamp(label: '${_visibleCalendarEvents.length} eventos'),
                const SizedBox(width: AppDimens.spaceSm),
                NeobrutalistIconButton(
                  icon: Icons.refresh_rounded,
                  tooltip: 'Actualizar eventos',
                  size: 38,
                  onPressed: _calendarLoading
                      ? null
                      : () => unawaited(_loadCalendarEvents()),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(AppDimens.spaceMd),
            child: Row(
              children: [
                NeobrutalistIconButton(
                  icon: Icons.chevron_left_rounded,
                  tooltip: 'Mes anterior',
                  onPressed: () => _changeCalendarMonth(-1),
                ),
                Expanded(
                  child: Text(
                    _monthLabel(_displayedMonth).toUpperCase(),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: AppColors.text,
                      fontSize: 16,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.6,
                    ),
                  ),
                ),
                NeobrutalistButton(
                  label: 'Hoy',
                  variant: NeobrutalistButtonVariant.accent,
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppDimens.spaceMd,
                    vertical: AppDimens.spaceSm,
                  ),
                  onPressed: _showCalendarToday,
                ),
                const SizedBox(width: AppDimens.spaceSm),
                NeobrutalistIconButton(
                  icon: Icons.chevron_right_rounded,
                  tooltip: 'Mes siguiente',
                  onPressed: () => _changeCalendarMonth(1),
                ),
              ],
            ),
          ),
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 0 : AppDimens.spaceMd,
            ),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final calendarWidth = math.max(
                  constraints.maxWidth,
                  7 * (compact ? 40.0 : 48.0),
                );
                return SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  physics: const BouncingScrollPhysics(),
                  child: SizedBox(
                    width: calendarWidth,
                    child: Column(
                      children: [
                        // Siete columnas angostas: con texto más grande los
                        // días se tocarían o quedarían de tamaños distintos.
                        MediaQuery.withClampedTextScaling(
                          maxScaleFactor: 1.4,
                          child: Row(
                            children: [
                              for (final label in _kMonthWeekDayLabels)
                                Expanded(
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 6,
                                    ),
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      child: Text(
                                        label.toUpperCase(),
                                        style: TextStyle(
                                          color: AppColors.text,
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w900,
                                          letterSpacing: 0.4,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        Table(
                          defaultColumnWidth: const FlexColumnWidth(),
                          border: TableBorder(
                            top: gridLine,
                            bottom: gridLine,
                            left: compact ? BorderSide.none : gridLine,
                            right: compact ? BorderSide.none : gridLine,
                            horizontalInside: gridLine,
                            verticalInside: gridLine,
                          ),
                          children: rows,
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(AppDimens.spaceMd),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildCalendarLegend(),
                const SizedBox(height: AppDimens.spaceLg),
                Divider(
                  color: AppColors.outline,
                  thickness: AppDimens.borderWidth,
                  height: 1,
                ),
                const SizedBox(height: AppDimens.spaceLg),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _fullDateLabel(_selectedCalendarDate).toUpperCase(),
                        style: TextStyle(
                          color: AppColors.text,
                          fontSize: 13,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 0.4,
                        ),
                      ),
                    ),
                    _SheetStamp(label: '${selectedEvents.length} eventos'),
                  ],
                ),
                // La vista diaria muestra la semana visible: el atajo solo
                // aparece si el día seleccionado está en ella.
                if (_weekDayOf(_selectedCalendarDate) case final day?) ...[
                  const SizedBox(height: AppDimens.spaceSm),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: NeobrutalistButton(
                      key: const ValueKey('month-open-day-view'),
                      label: 'Ver en vista día',
                      icon: Icons.today_rounded,
                      onPressed: () {
                        _selectDay(day);
                        _setViewMode(_ViewMode.byDay);
                      },
                    ),
                  ),
                ],
                const SizedBox(height: AppDimens.spaceMd),
                if (_calendarError != null) ...[
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(AppDimens.spaceMd),
                    decoration: BoxDecoration(
                      color: AppColors.errorTint,
                      border: Border.all(
                        color: AppColors.error,
                        width: AppDimens.borderWidth,
                      ),
                    ),
                    child: Text(
                      _calendarError!,
                      style: TextStyle(
                        color: AppColors.errorInk,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(height: AppDimens.spaceMd),
                ],
                if (_calendarLoading)
                  Padding(
                    padding: const EdgeInsets.all(AppDimens.spaceLg),
                    child: Center(
                      child: CircularProgressIndicator(color: AppColors.border),
                    ),
                  )
                else if (selectedEvents.isEmpty)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(AppDimens.spaceLg),
                    decoration: BoxDecoration(
                      color: AppColors.surfaceLow,
                      border: Border.all(
                        color: AppColors.outline,
                        width: AppDimens.borderWidth,
                      ),
                    ),
                    child: Text(
                      'No hay eventos para este día.',
                      style: TextStyle(
                        color: AppColors.mutedStrong,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  )
                else
                  SizedBox(
                    height: context.isCompact ? 240 : 300,
                    child: ListView.separated(
                      physics: const BouncingScrollPhysics(),
                      itemCount: selectedEvents.length,
                      separatorBuilder: (_, _) =>
                          const SizedBox(height: AppDimens.spaceSm),
                      itemBuilder: (_, index) =>
                          _buildCalendarEventTile(selectedEvents[index]),
                    ),
                  ),
                const SizedBox(height: AppDimens.spaceMd),
                NeobrutalistButton(
                  label: 'Agregar evento personal',
                  icon: Icons.add_rounded,
                  variant: NeobrutalistButtonVariant.accent,
                  expand: true,
                  onPressed:
                      _dateOnly(_selectedCalendarDate).isBefore(_dateOnly(_now))
                      ? null
                      : () => _openCalendarEventEditor(),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCalendarLegend() {
    return Wrap(
      spacing: AppDimens.spaceMd,
      runSpacing: AppDimens.spaceXs,
      children: [
        for (final type in _kCalendarLegend)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _CalendarTypeMarker(
                key: ValueKey('calendar-legend-marker-${type.name}'),
                type: type,
              ),
              const SizedBox(width: 5),
              Text(
                _calendarTypeName(type),
                style: TextStyle(
                  color: AppColors.text,
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
      ],
    );
  }

  /// Advertencia de la vista semanal (misma fuente que la vista mensual y
  /// que los recordatorios por correo), con dos casos que no se mezclan:
  ///  - pendientes de esta semana cuya fecha todavía no pasó;
  ///  - atrasadas: su fecha ya pasó y siguen sin nota (de cualquier semana).
  /// No se muestra si no hay ninguna.
  Widget _buildWeekEvaluationWarning() {
    final upcoming = _weekUpcomingEvaluations;
    final overdue = _overdueEvaluations;
    if (upcoming.isEmpty && overdue.isEmpty) return const SizedBox.shrink();
    const maxShown = 4;
    final today = _dateOnly(_now);
    TextStyle itemStyle(Color color) =>
        TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w700);
    Widget title(String text, Key key) => Text(
      text,
      key: key,
      style: TextStyle(
        color: AppColors.text,
        fontSize: 13,
        fontWeight: FontWeight.w900,
      ),
    );
    List<Widget> items(
      List<_AcademicEvaluation> list,
      String Function(_AcademicEvaluation) when,
    ) => [
      for (final e in list.take(maxShown))
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Text(
            '${when(e)} · ${e.subjectName}: ${e.label}',
            style: itemStyle(AppColors.text),
          ),
        ),
      if (list.length > maxShown)
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Text(
            'y ${list.length - maxShown} más (ver vista Mes)',
            style: itemStyle(AppColors.mutedStrong),
          ),
        ),
    ];
    final upcomingTitle = upcoming.length == 1
        ? 'Tienes 1 evaluación pendiente esta semana.'
        : 'Tienes ${upcoming.length} evaluaciones pendientes esta semana.';
    final overdueTitle = overdue.length == 1
        ? 'Tienes 1 evaluación atrasada sin calificar.'
        : 'Tienes ${overdue.length} evaluaciones atrasadas sin calificar.';
    return Semantics(
      container: true,
      label: [
        if (upcoming.isNotEmpty) upcomingTitle,
        if (overdue.isNotEmpty) overdueTitle,
      ].join(' '),
      child: Container(
        key: const ValueKey('week-evaluation-warning'),
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: AppDimens.spaceMd),
        padding: const EdgeInsets.all(AppDimens.spaceMd),
        decoration: BoxDecoration(
          color: AppColors.warningTint,
          border: Border.all(
            color: AppColors.border,
            width: AppDimens.borderWidth,
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.warning_amber_rounded, color: AppColors.text, size: 22),
            const SizedBox(width: AppDimens.spaceSm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (upcoming.isNotEmpty) ...[
                    title(upcomingTitle, const ValueKey('week-upcoming-title')),
                    const SizedBox(height: AppDimens.spaceXs),
                    ...items(
                      upcoming,
                      (e) =>
                          '${_kWeekDayFullLabels[e.date.weekday % 7]} ${e.date.day}'
                          '${_isSameDate(e.date, today) ? ' (hoy)' : ''}',
                    ),
                  ],
                  if (upcoming.isNotEmpty && overdue.isNotEmpty)
                    const SizedBox(height: AppDimens.spaceSm),
                  if (overdue.isNotEmpty) ...[
                    title(overdueTitle, const ValueKey('week-overdue-title')),
                    const SizedBox(height: AppDimens.spaceXs),
                    ...items(
                      overdue,
                      (e) =>
                          '${_kWeekDayFullLabels[e.date.weekday % 7]} ${e.date.day} de ${_kMonthNames[e.date.month - 1]}',
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCalendarDayCell(DateTime date) {
    final events = _eventsForCalendarDate(date);
    final isSelected = _isSameDate(date, _selectedCalendarDate);
    final isToday = _isSameDate(date, _now);
    final isPast = _dateOnly(date).isBefore(_dateOnly(_now));
    final cellColor = isSelected
        ? AppColors.accentYellow
        : isToday
        ? AppColors.surfaceLow
        : AppColors.surface;
    // Un indicador por tipo presente, en el orden de la leyenda: ningún
    // tipo queda oculto y como máximo hay cuatro (no desborda la celda).
    final counts = <_CalendarEventType, int>{
      for (final type in _kCalendarLegend)
        type: events.where((e) => e.type == type).length,
    };
    final presentTypes = [
      for (final type in _kCalendarLegend)
        if (counts[type]! > 0) type,
    ];
    final markerSize = context.isCompact ? 8.0 : 10.0;
    final eventsLabel = presentTypes.isEmpty
        ? 'sin eventos'
        : presentTypes.map((t) => _calendarTypeCount(t, counts[t]!)).join(', ');

    return Semantics(
      button: true,
      selected: isSelected,
      label: '${_fullDateLabel(date)}, $eventsLabel',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _selectCalendarDate(date),
          child: Container(
            height: context.isCompact ? 56 : 72,
            color: cellColor,
            padding: const EdgeInsets.all(4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${date.day}',
                  style: TextStyle(
                    color: isPast ? AppColors.muted : AppColors.text,
                    fontSize: 11,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const Spacer(),
                Wrap(
                  spacing: 3,
                  runSpacing: 3,
                  children: [
                    for (final type in presentTypes)
                      _CalendarTypeMarker(
                        key: ValueKey(
                          'calendar-day-marker-${_dateOnly(date).toIso8601String().substring(0, 10)}-${type.name}',
                        ),
                        type: type,
                        size: markerSize,
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCalendarEventTile(_CalendarEvent event) {
    final detail = switch (event.type) {
      _CalendarEventType.meeting =>
        '${_formatClock(event.dateTime)} · ${event.groupName}',
      _CalendarEventType.evaluation =>
        '${event.groupName} · ${event.evaluation?.statusLabel ?? 'Pendiente'}',
      _ => event.personalEvent?.description ?? event.groupName,
    };
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppDimens.spaceMd),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            key: ValueKey(
              'calendar-event-color-${event.type.name}-${event.groupName}-${event.title}',
            ),
            width: 8,
            height: 36,
            color: event.stripeColor,
          ),
          const SizedBox(width: AppDimens.spaceMd),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  event.typeLabel.toUpperCase(),
                  style: TextStyle(
                    color: AppColors.mutedStrong,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 0.5,
                  ),
                ),
                const SizedBox(height: AppDimens.spaceXs),
                Text(
                  event.title,
                  style: TextStyle(
                    color: AppColors.text,
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: AppDimens.spaceXs),
                Text(
                  detail,
                  style: TextStyle(
                    color: AppColors.mutedStrong,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (event.personalEvent != null) ...[
                  const SizedBox(height: AppDimens.spaceSm),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      NeobrutalistIconButton(
                        icon: Icons.edit_outlined,
                        tooltip: 'Editar evento',
                        size: 38,
                        onPressed: () => _openCalendarEventEditor(event: event),
                      ),
                      const SizedBox(width: AppDimens.spaceSm),
                      NeobrutalistIconButton(
                        icon: Icons.delete_outline_rounded,
                        tooltip: 'Eliminar evento',
                        size: 38,
                        variant: NeobrutalistButtonVariant.danger,
                        onPressed: () => _deleteCalendarEvent(event),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildExpandedWeekGrid(
    List<int> days,
    double hourHeight,
    double gridHeight,
    double? nowOffset,
  ) {
    return SizedBox(
      height: _kDayHeaderHeight + gridHeight,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: _kHourLabelColumnWidth,
            child: _HourRail(hourHeight: hourHeight, gridHeight: gridHeight),
          ),
          Container(width: AppDimens.borderWidth, color: AppColors.border),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                // Nunca comprimir los días a anchos ilegibles: si el ancho
                // disponible no alcanza el mínimo por columna, la fila lo
                // conserva y se recorre con scroll horizontal.
                final minWidth = days.length * _kMinWeekDayColumnWidth;
                final needsScroll = constraints.maxWidth < minWidth;
                if (needsScroll) {
                  return SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    physics: const BouncingScrollPhysics(),
                    child: SizedBox(
                      width: minWidth,
                      child: _buildWeekColumnsStack(
                        days: days,
                        hourHeight: hourHeight,
                        gridHeight: gridHeight,
                        nowOffset: nowOffset,
                        expandColumns: false,
                      ),
                    ),
                  );
                }
                return _buildWeekColumnsStack(
                  days: days,
                  hourHeight: hourHeight,
                  gridHeight: gridHeight,
                  nowOffset: nowOffset,
                  expandColumns: true,
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWeekColumnsStack({
    required List<int> days,
    required double hourHeight,
    required double gridHeight,
    required double? nowOffset,
    required bool expandColumns,
  }) {
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (int i = 0; i < days.length; i++)
              if (expandColumns)
                Expanded(
                  child: _buildDayColumn(
                    days[i],
                    hourHeight,
                    gridHeight,
                    withLeftBorder: i > 0,
                  ),
                )
              else
                SizedBox(
                  width: _kMinWeekDayColumnWidth,
                  child: _buildDayColumn(
                    days[i],
                    hourHeight,
                    gridHeight,
                    withLeftBorder: i > 0,
                  ),
                ),
          ],
        ),
        if (nowOffset != null) ...[
          Positioned(
            top: _kDayHeaderHeight + nowOffset,
            left: 0,
            right: 0,
            child: const _NowRule(),
          ),
          Positioned(
            top: (_kDayHeaderHeight + nowOffset - 12).clamp(
              0.0,
              _kDayHeaderHeight + gridHeight - 24,
            ),
            left: 0,
            child: _NowBadge(time: _formatClock(_now)),
          ),
        ],
      ],
    );
  }

  Widget _buildDayColumn(
    int day,
    double hourHeight,
    double gridHeight, {
    required bool withLeftBorder,
  }) {
    return Container(
      decoration: withLeftBorder
          ? BoxDecoration(
              border: Border(
                left: BorderSide(
                  color: AppColors.outline,
                  width: AppDimens.borderWidth,
                ),
              ),
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _DayHeaderCell(
            label: _kWeekDayLabels[day],
            dateLabel: _dateLabelFor(day),
            isToday: day == _todayPostgres,
            active: _selectedDay == day,
            evaluationCount: _pendingEvaluationsOn(day),
            eventTypes: _typesIn(_eventsOnDay(day)),
            dateKey: _isoDate(_dateForDay(day)),
            onTap: () {
              _selectDay(day);
              _setViewMode(_ViewMode.byDay);
            },
          ),
          _DayGrid(
            sessions: _sessionsForDay(day),
            hourHeight: hourHeight,
            gridHeight: gridHeight,
            detailed: false,
            colorResolver: _colorForSubject,
            onBlockTap: _openClassDetail,
            timedEvents: _timedEvents(_eventsOnDay(day)),
            dateKey: _isoDate(_dateForDay(day)),
          ),
        ],
      ),
    );
  }

  Widget _buildScrollableWeekGrid(
    List<int> days,
    double hourHeight,
    double gridHeight,
    double? nowOffset,
  ) {
    final dayWidth = _kWeekDayColumnWidth * _weekZoom;
    final divider = AppDimens.borderWidth;
    final totalWidth =
        days.length * dayWidth + math.max(0, days.length - 1) * divider;

    return SizedBox(
      height: _kDayHeaderHeight + gridHeight,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: _kHourLabelColumnWidth,
            child: _HourRail(hourHeight: hourHeight, gridHeight: gridHeight),
          ),
          Container(width: divider, color: AppColors.border),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                _measuredGridWidth = constraints.maxWidth;
                return SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  physics: const BouncingScrollPhysics(),
                  child: SizedBox(
                    width: totalWidth,
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (int i = 0; i < days.length; i++) ...[
                              SizedBox(
                                width: dayWidth,
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    _DayHeaderCell(
                                      label: _kWeekDayLabels[days[i]],
                                      dateLabel: _dateLabelFor(days[i]),
                                      isToday: days[i] == _todayPostgres,
                                      active: _selectedDay == days[i],
                                      evaluationCount: _pendingEvaluationsOn(
                                        days[i],
                                      ),
                                      eventTypes: _typesIn(
                                        _eventsOnDay(days[i]),
                                      ),
                                      dateKey: _isoDate(_dateForDay(days[i])),
                                      onTap: () {
                                        _selectDay(days[i]);
                                        _setViewMode(_ViewMode.byDay);
                                      },
                                    ),
                                    _DayGrid(
                                      sessions: _sessionsForDay(days[i]),
                                      hourHeight: hourHeight,
                                      gridHeight: gridHeight,
                                      detailed: dayWidth >= 170,
                                      colorResolver: _colorForSubject,
                                      onBlockTap: _openClassDetail,
                                      timedEvents: _timedEvents(
                                        _eventsOnDay(days[i]),
                                      ),
                                      dateKey: _isoDate(_dateForDay(days[i])),
                                    ),
                                  ],
                                ),
                              ),
                              if (i != days.length - 1)
                                Container(
                                  width: divider,
                                  color: AppColors.border,
                                ),
                            ],
                          ],
                        ),
                        if (nowOffset != null) ...[
                          Positioned(
                            top: _kDayHeaderHeight + nowOffset,
                            left: 0,
                            right: 0,
                            child: const _NowRule(),
                          ),
                          Positioned(
                            top: (_kDayHeaderHeight + nowOffset - 12).clamp(
                              0.0,
                              _kDayHeaderHeight + gridHeight - 24,
                            ),
                            left: 0,
                            child: _NowBadge(time: _formatClock(_now)),
                          ),
                        ],
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  String _hourRangeLabel() =>
      '${_kStartHour.toString().padLeft(2, '0')}:00–${_kEndHour.toString().padLeft(2, '0')}:00';

  // ---------------------------------------------------------------------------
  // Estados
  // ---------------------------------------------------------------------------

  Widget _buildLoadingCard() {
    return Container(
      height: 300,
      decoration: _panelDecoration,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 34,
              height: 34,
              child: CircularProgressIndicator(
                color: AppColors.text,
                strokeWidth: 3,
              ),
            ),
            SizedBox(height: AppDimens.spaceLg),
            Text(
              'CARGANDO MATRIZ…',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w900,
                letterSpacing: 0.8,
                color: AppColors.text,
              ),
            ),
            SizedBox(height: AppDimens.spaceXs),
            Text(
              'Leyendo bloques del semestre',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: AppColors.mutedStrong,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildErrorState() {
    return MaxWidthContainer(
      padding: const EdgeInsets.all(AppDimens.spaceXl),
      child: Center(
        child: Container(
          padding: const EdgeInsets.all(AppDimens.spaceXxl),
          decoration: _panelDecoration,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.error_outline_rounded,
                size: 44,
                color: AppColors.error,
              ),
              const SizedBox(height: AppDimens.spaceMd),
              Text(
                'NO SE PUDO CARGAR TU HORARIO',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w900,
                  letterSpacing: -0.2,
                  color: AppColors.text,
                ),
              ),
              const SizedBox(height: AppDimens.spaceSm),
              Text(
                'Revisa tu conexión e inténtalo nuevamente.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: AppColors.mutedStrong,
                ),
              ),
              const SizedBox(height: AppDimens.spaceXl),
              NeobrutalistButton(
                label: 'Reintentar',
                icon: Icons.refresh_rounded,
                variant: NeobrutalistButtonVariant.accent,
                onPressed: _loadSchedule,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Resolución de choques (carriles)
// ---------------------------------------------------------------------------

class _LaneSession {
  const _LaneSession({
    required this.session,
    required this.lane,
    required this.laneCount,
  });

  final _ClassSession session;
  final int lane;
  final int laneCount;
}

List<_LaneSession> _resolveLanes(List<_ClassSession> sessions) {
  final sorted = [...sessions]
    ..sort((a, b) => a.startMinutes.compareTo(b.startMinutes));
  final result = <_LaneSession>[];
  var cluster = <_ClassSession>[];
  var clusterEnd = -1;

  void flush() {
    if (cluster.isEmpty) return;
    final laneEndTimes = <int>[];
    final laneOf = <_ClassSession, int>{};
    for (final session in cluster) {
      int? freeLane;
      for (var i = 0; i < laneEndTimes.length; i++) {
        if (laneEndTimes[i] <= session.startMinutes) {
          freeLane = i;
          break;
        }
      }
      if (freeLane == null) {
        freeLane = laneEndTimes.length;
        laneEndTimes.add(session.endMinutes);
      } else {
        laneEndTimes[freeLane] = session.endMinutes;
      }
      laneOf[session] = freeLane;
    }
    for (final session in cluster) {
      result.add(
        _LaneSession(
          session: session,
          lane: laneOf[session]!,
          laneCount: laneEndTimes.length,
        ),
      );
    }
    cluster = <_ClassSession>[];
    clusterEnd = -1;
  }

  for (final session in sorted) {
    if (cluster.isEmpty || session.startMinutes < clusterEnd) {
      cluster.add(session);
      clusterEnd = math.max(clusterEnd, session.endMinutes);
    } else {
      flush();
      cluster.add(session);
      clusterEnd = session.endMinutes;
    }
  }
  flush();
  return result;
}

// ---------------------------------------------------------------------------
// Grilla diaria
// ---------------------------------------------------------------------------

class _DayGrid extends StatelessWidget {
  const _DayGrid({
    required this.sessions,
    required this.hourHeight,
    required this.gridHeight,
    required this.detailed,
    required this.colorResolver,
    required this.onBlockTap,
    this.timedEvents = const [],
    this.dateKey = '',
  });

  final List<_ClassSession> sessions;
  // Eventos con hora real (reuniones): marca fina en su hora de inicio, sin
  // duración inventada. Fuera del rango visible no se dibujan (siguen en la
  // lista del día).
  final List<_CalendarEvent> timedEvents;
  final String dateKey;
  final double hourHeight;
  final double gridHeight;
  final bool detailed;
  final Color Function(String subjectId) colorResolver;
  final ValueChanged<_ClassSession> onBlockTap;

  @override
  Widget build(BuildContext context) {
    final totalHours = _kEndHour - _kStartHour;
    final positioned = _resolveLanes(sessions);

    return LayoutBuilder(
      builder: (context, constraints) {
        final columnWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : _kWeekDayColumnWidth;
        return SizedBox(
          height: gridHeight,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              for (int i = 1; i < totalHours; i++)
                Positioned(
                  top: i * hourHeight - AppDimens.borderWidth / 2,
                  left: 0,
                  right: 0,
                  height: AppDimens.borderWidth,
                  child: ColoredBox(color: AppColors.border),
                ),
              for (int i = 0; i < totalHours; i++)
                Positioned(
                  top: (i + 0.5) * hourHeight - 0.75,
                  left: 0,
                  right: 0,
                  height: 1.5,
                  child: ColoredBox(color: _kSoftInk),
                ),
              for (final lane in positioned) _buildBlock(lane, columnWidth),
              for (final event in timedEvents) ?_buildTimedPin(event),
            ],
          ),
        );
      },
    );
  }

  Widget? _buildTimedPin(_CalendarEvent event) {
    final minutes = event.dateTime.hour * 60 + event.dateTime.minute;
    if (minutes < _kStartHour * 60 || minutes >= _kEndHour * 60) return null;
    final top = ((minutes - _kStartHour * 60) / 60) * hourHeight;
    final clock =
        '${event.dateTime.hour.toString().padLeft(2, '0')}:${event.dateTime.minute.toString().padLeft(2, '0')}';
    return Positioned(
      key: ValueKey('timed-event-$dateKey-$clock-${event.title}'),
      top: (top - 1).clamp(0.0, math.max(0.0, gridHeight - 16)),
      left: 0,
      right: 0,
      child: Tooltip(
        message: '${event.typeLabel} · ${event.groupName} · $clock',
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
              decoration: BoxDecoration(
                color: event.color,
                border: Border.all(color: AppColors.text, width: 1),
              ),
              child: Text(
                detailed ? '$clock ${event.title}' : clock,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: AppColors.surface,
                  fontSize: 9.5,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
            Expanded(child: Container(height: 2, color: event.color)),
          ],
        ),
      ),
    );
  }

  Widget _buildBlock(_LaneSession lane, double columnWidth) {
    final session = lane.session;
    final top = ((session.startMinutes - _kStartHour * 60) / 60) * hourHeight;
    final height =
        ((session.endMinutes - session.startMinutes) / 60) * hourHeight;
    final laneWidth = columnWidth / lane.laneCount;
    final left = lane.lane * laneWidth;

    final maxWidth = math.max(6.0, laneWidth);
    final maxHeight = math.max(6.0, gridHeight - top - 1);
    return Positioned(
      top: top + 1,
      left: left + 1,
      width: (laneWidth - 5).clamp(6.0, maxWidth),
      height: (height - 5).clamp(6.0, maxHeight),
      child: _ClassBlock(
        session: session,
        color: colorResolver(session.subjectId),
        collision: lane.laneCount > 1,
        detailed: detailed,
        zoom: hourHeight / _kHourHeight,
        onTap: () => onBlockTap(session),
      ),
    );
  }
}

class _ClassBlock extends StatefulWidget {
  const _ClassBlock({
    required this.session,
    required this.color,
    required this.collision,
    required this.detailed,
    required this.zoom,
    required this.onTap,
  });

  final _ClassSession session;
  final Color color;
  final bool collision;
  final bool detailed;
  final double zoom;
  final VoidCallback onTap;

  @override
  State<_ClassBlock> createState() => _ClassBlockState();
}

class _ClassBlockState extends State<_ClassBlock> {
  bool _pressed = false;
  bool _hovered = false;

  void _setPressed(bool value) {
    if (_pressed != value) setState(() => _pressed = value);
  }

  void _setHovered(bool value) {
    if (_hovered != value) setState(() => _hovered = value);
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final shadow = _pressed
        ? const <BoxShadow>[]
        : (_hovered
              ? AppShadows.card
              : (widget.collision ? AppShadows.badge : AppShadows.button));

    return Semantics(
      button: true,
      label:
          '${session.subjectName}, ${session.timeLabel}, sala ${session.room}',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => _setHovered(true),
        onExit: (_) => _setHovered(false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => _setPressed(true),
          onTapUp: (_) => _setPressed(false),
          onTapCancel: () => _setPressed(false),
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: AppMotion.press,
            curve: AppMotion.standard,
            transform: Matrix4.translationValues(
              _pressed ? AppShadows.offsetButton.dx : 0,
              _pressed ? AppShadows.offsetButton.dy : 0,
              0,
            ),
            decoration: BoxDecoration(
              color: widget.color,
              border: Border.all(
                color: AppColors.outline,
                width: AppDimens.borderWidth,
              ),
              borderRadius: BorderRadius.circular(AppDimens.radiusChip),
              boxShadow: shadow,
            ),
            child: ClipRect(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final height = constraints.maxHeight;
                    final width = constraints.maxWidth;
                    final showCode = height >= 30;
                    final showTime = height >= 46;
                    final showTags = height >= 64 && width >= 110;
                    final showProfessor =
                        widget.detailed && showTags && width >= 170;
                    final nameSize = ((showTags ? 11.0 : 10.0) * widget.zoom)
                        .clamp(6.5, 15.0);
                    final codeSize = (9.0 * widget.zoom).clamp(6.0, 11.5);
                    final timeSize = (9.5 * widget.zoom).clamp(6.0, 12.0);

                    return ClipRect(
                      child: OverflowBox(
                        alignment: Alignment.topLeft,
                        minWidth: 0,
                        maxWidth: constraints.maxWidth,
                        minHeight: 0,
                        maxHeight: double.infinity,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              session.subjectName.toUpperCase(),
                              maxLines: showCode ? 2 : 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontWeight: FontWeight.w900,
                                fontSize: nameSize,
                                height: 1.05,
                                letterSpacing: -0.2,
                                color: AppColors.text,
                              ),
                            ),
                            if (showCode) ...[
                              const SizedBox(height: 2),
                              Text(
                                session.code.toUpperCase(),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontFamily: 'monospace',
                                  fontWeight: FontWeight.w900,
                                  fontSize: codeSize,
                                  letterSpacing: 0.4,
                                  color: AppColors.text.withValues(alpha: 0.78),
                                ),
                              ),
                            ],
                            if (showTime) ...[
                              const SizedBox(height: 3),
                              Text(
                                session.timeLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontFamily: 'monospace',
                                  fontWeight: FontWeight.w700,
                                  fontSize: timeSize,
                                  letterSpacing: 0.2,
                                  color: AppColors.text.withValues(alpha: 0.85),
                                ),
                              ),
                            ],
                            if (showTags) ...[
                              const SizedBox(height: 4),
                              Wrap(
                                spacing: 4,
                                runSpacing: 3,
                                children: [
                                  _MiniTag(label: session.room),
                                  _MiniTag(label: session.modality),
                                  if (showProfessor)
                                    _MiniTag(label: session.professor),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MiniTag extends StatelessWidget {
  const _MiniTag({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(color: AppColors.outline, width: 1.5),
        borderRadius: BorderRadius.circular(AppDimens.radiusChip),
        boxShadow: AppShadows.badge,
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Text(
          label.toUpperCase(),
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 9,
            fontWeight: FontWeight.w900,
            letterSpacing: 0.4,
            color: AppColors.text,
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Regla y etiquetas de tiempo
// ---------------------------------------------------------------------------

class _NowRule extends StatelessWidget {
  const _NowRule();

  @override
  Widget build(BuildContext context) {
    return SizedBox(height: 3, child: ColoredBox(color: AppColors.error));
  }
}

class _NowBadge extends StatelessWidget {
  const _NowBadge({required this.time});

  final String time;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: AppColors.error,
        border: Border.all(color: AppColors.outline, width: 1.5),
        borderRadius: BorderRadius.circular(AppDimens.radiusChip),
        boxShadow: AppShadows.badge,
      ),
      child: Text(
        'AHORA $time',
        style: TextStyle(
          fontFamily: 'monospace',
          fontSize: 9.5,
          fontWeight: FontWeight.w900,
          letterSpacing: 0.6,
          color: AppColors.surface,
        ),
      ),
    );
  }
}

class _HourRail extends StatelessWidget {
  const _HourRail({required this.hourHeight, required this.gridHeight});

  final double hourHeight;
  final double gridHeight;

  @override
  Widget build(BuildContext context) {
    final totalHours = _kEndHour - _kStartHour;
    final labelSize = (10.5 * (hourHeight / _kHourHeight)).clamp(8.0, 12.5);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: _kDayHeaderHeight,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: AppColors.surfaceLow,
            border: Border(
              bottom: BorderSide(
                color: AppColors.outline,
                width: AppDimens.borderWidth,
              ),
            ),
          ),
          child: Text(
            'HRS',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w900,
              letterSpacing: 0.6,
              color: AppColors.text,
            ),
          ),
        ),
        SizedBox(
          height: gridHeight,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              for (int i = 0; i < totalHours; i++)
                Positioned(
                  top: (i + 0.5) * hourHeight - 0.75,
                  right: 0,
                  width: 16,
                  child: Container(height: 1.5, color: _kSoftInk),
                ),
              for (int i = 1; i < totalHours; i++)
                Positioned(
                  top: i * hourHeight - AppDimens.borderWidth / 2,
                  left: 0,
                  right: 0,
                  height: AppDimens.borderWidth,
                  child: ColoredBox(color: AppColors.border),
                ),
              for (int i = 0; i < totalHours; i++)
                Positioned(
                  top: math.max(0.0, i * hourHeight - 10),
                  right: 5,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.surface,
                      border: Border.all(color: AppColors.outline, width: 1.5),
                      borderRadius: BorderRadius.circular(AppDimens.radiusChip),
                      boxShadow: AppShadows.badge,
                    ),
                    child: Text(
                      '${(_kStartHour + i).toString().padLeft(2, '0')}:00',
                      style: TextStyle(
                        fontFamily: 'monospace',
                        fontSize: labelSize,
                        fontWeight: FontWeight.w900,
                        height: 1.0,
                        color: AppColors.text,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _DayHeaderCell extends StatelessWidget {
  const _DayHeaderCell({
    required this.label,
    required this.dateLabel,
    required this.isToday,
    required this.active,
    this.evaluationCount = 0,
    this.eventTypes = const [],
    this.dateKey = '',
    this.onTap,
  });

  final String label;
  final String dateLabel;
  final bool isToday;
  final bool active;
  // Evaluaciones académicas pendientes ese día (advertencia semanal).
  final int evaluationCount;
  // Tipos de evento del día (mismos marcadores y orden que la vista mensual).
  final List<_CalendarEventType> eventTypes;
  final String dateKey;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final cell = Container(
      height: _kDayHeaderHeight,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: isToday
            ? AppColors.accentYellow
            : (active ? AppColors.surfaceLow : AppColors.surface),
        border: Border(
          bottom: BorderSide(
            color: AppColors.outline,
            width: AppDimens.borderWidth,
          ),
        ),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w900,
                letterSpacing: 0.5,
                color: AppColors.text,
              ),
            ),
          ),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              dateLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 10.5,
                fontWeight: FontWeight.w800,
                color: AppColors.text,
              ),
            ),
          ),
          if (eventTypes.isNotEmpty) ...[
            const SizedBox(width: 4),
            // FittedBox: en columnas angostas los marcadores se achican en
            // vez de desbordar el alto fijo del encabezado.
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Semantics(
                  label: eventTypes.map(_calendarTypeName).join(', '),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final type in eventTypes)
                        Padding(
                          padding: const EdgeInsets.only(right: 2),
                          child: _CalendarTypeMarker(
                            key: ValueKey(
                              'week-day-marker-$dateKey-${type.name}',
                            ),
                            type: type,
                            size: 8,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ],
          if (evaluationCount > 0) ...[
            const SizedBox(width: 4),
            Tooltip(
              message: evaluationCount == 1
                  ? '1 evaluación pendiente'
                  : '$evaluationCount evaluaciones pendientes',
              child: Icon(
                Icons.warning_amber_rounded,
                key: const ValueKey('day-evaluation-marker'),
                size: 14,
                color: AppColors.errorDeep,
              ),
            ),
          ],
          if (isToday) ...[
            const SizedBox(width: 4),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
              decoration: BoxDecoration(
                color: AppColors.errorDeep,
                borderRadius: BorderRadius.circular(AppDimens.radiusChip),
              ),
              child: Text(
                'HOY',
                style: TextStyle(
                  fontSize: 7.5,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.4,
                  color: AppColors.surface,
                ),
              ),
            ),
          ],
        ],
      ),
    );

    if (onTap == null) return cell;
    return ClickCursor(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: cell,
      ),
    );
  }
}

class _EmptyDayStamp extends StatelessWidget {
  const _EmptyDayStamp();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppDimens.spaceXl,
          vertical: AppDimens.spaceLg,
        ),
        decoration: BoxDecoration(
          color: AppColors.surface,
          border: Border.all(
            color: AppColors.outline,
            width: AppDimens.borderWidth,
          ),
          borderRadius: BorderRadius.circular(AppDimens.radius),
          boxShadow: AppShadows.button,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.event_available_rounded,
              size: 30,
              color: AppColors.text,
            ),
            const SizedBox(height: AppDimens.spaceSm),
            Text(
              'SIN CLASES PROGRAMADAS',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w900,
                letterSpacing: 0.4,
                color: AppColors.text,
              ),
            ),
            const SizedBox(height: AppDimens.spaceXs),
            Text(
              'Día libre en la matriz',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: AppColors.mutedStrong,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Piezas de la ficha técnica
// ---------------------------------------------------------------------------

class _SheetHeader extends StatelessWidget {
  const _SheetHeader({
    required this.index,
    required this.title,
    this.icon,
    this.trailing,
  });

  final String index;
  final String title;
  final IconData? icon;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppDimens.spaceLg,
        vertical: AppDimens.spaceMd,
      ),
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        border: Border(
          bottom: BorderSide(
            color: AppColors.outline,
            width: AppDimens.borderWidth,
          ),
        ),
      ),
      child: Row(
        children: [
          // Con texto ampliado se omite el código: el título va antes.
          if (!(context.isCompact && context.hasLargeText)) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              decoration: BoxDecoration(
                color: AppColors.surface,
                border: Border.all(color: AppColors.outline, width: 1.5),
                borderRadius: BorderRadius.circular(AppDimens.radiusChip),
              ),
              child: Text(
                index.toUpperCase(),
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 9.5,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.8,
                  color: AppColors.text,
                ),
              ),
            ),
            const SizedBox(width: AppDimens.spaceSm),
          ],
          if (icon != null) ...[
            Icon(icon, size: 15, color: AppColors.text),
            const SizedBox(width: AppDimens.spaceXs),
          ],
          Expanded(
            child: Text(
              title.toUpperCase(),
              maxLines: context.isCompact ? 2 : 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w900,
                letterSpacing: 0.6,
                color: AppColors.text,
              ),
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: AppDimens.spaceSm),
            trailing!,
          ],
        ],
      ),
    );
  }
}

class _StampTag extends StatelessWidget {
  const _StampTag({required this.label, this.icon});

  final String label;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Transform.rotate(
      angle: -0.02,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
        decoration: BoxDecoration(
          color: AppColors.surface,
          border: Border.all(
            color: AppColors.outline,
            width: AppDimens.borderWidth,
          ),
          borderRadius: BorderRadius.circular(AppDimens.radiusChip),
          boxShadow: AppShadows.badge,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 12, color: AppColors.text),
              const SizedBox(width: AppDimens.spaceXs),
            ],
            Flexible(
              child: Text(
                label.toUpperCase(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 9.5,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.8,
                  color: AppColors.text,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SheetStamp extends StatelessWidget {
  const _SheetStamp({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(color: AppColors.outline, width: 1.5),
        borderRadius: BorderRadius.circular(AppDimens.radiusChip),
        boxShadow: AppShadows.badge,
      ),
      child: Text(
        label.toUpperCase(),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontFamily: 'monospace',
          fontSize: 9.5,
          fontWeight: FontWeight.w900,
          letterSpacing: 0.6,
          color: AppColors.text,
        ),
      ),
    );
  }
}

// _MatrixChip es el chip neobrutalista de selección (vista y días): borde de
// 2 px, sombra 'hard2' y estado activo en AppColors.accentYellow.
class _MatrixChip extends StatefulWidget {
  const _MatrixChip({
    super.key,
    required this.label,
    required this.active,
    this.caption,
    this.icon,
    this.onTap,
    this.compact = false,
    this.highlight = false,
  });

  final String label;

  /// Segunda línea bajo la etiqueta (la fecha, en las celdas de día).
  final String? caption;
  final bool active;
  final IconData? icon;
  final VoidCallback? onTap;
  final bool compact;
  final bool highlight;

  @override
  State<_MatrixChip> createState() => _MatrixChipState();
}

class _MatrixChipState extends State<_MatrixChip> {
  bool _pressed = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final interactive = widget.onTap != null;
    final pressed = _pressed && interactive;
    final dot = Container(
      width: 7,
      height: 7,
      decoration: BoxDecoration(
        color: widget.active ? AppColors.errorDeep : AppColors.error,
        border: Border.all(color: AppColors.outline, width: 1),
        borderRadius: BorderRadius.circular(2),
      ),
    );

    return Semantics(
      button: true,
      selected: widget.active,
      child: MouseRegion(
        cursor: interactive ? SystemMouseCursors.click : MouseCursor.defer,
        onEnter: interactive ? (_) => setState(() => _hovered = true) : null,
        onExit: interactive ? (_) => setState(() => _hovered = false) : null,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: interactive
              ? (_) => setState(() => _pressed = true)
              : null,
          onTapUp: interactive ? (_) => setState(() => _pressed = false) : null,
          onTapCancel: interactive
              ? () => setState(() => _pressed = false)
              : null,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: AppMotion.press,
            curve: AppMotion.standard,
            transform: Matrix4.translationValues(
              pressed ? AppShadows.offsetBadge.dx : 0,
              pressed ? AppShadows.offsetBadge.dy : 0,
              0,
            ),
            // En compacto el alto es cómodo para el dedo.
            constraints: BoxConstraints(minHeight: widget.compact ? 44 : 0),
            padding: EdgeInsets.symmetric(
              horizontal: widget.caption != null
                  ? 2
                  : (widget.compact ? 5 : 13),
              vertical: widget.compact ? 6 : 10,
            ),
            decoration: BoxDecoration(
              color: widget.active
                  ? AppColors.accentYellow
                  : (_hovered ? AppColors.surfaceLow : AppColors.surface),
              border: Border.all(
                color: AppColors.outline,
                width: AppDimens.borderWidth,
              ),
              borderRadius: BorderRadius.circular(AppDimens.radiusChip),
              boxShadow: pressed ? const <BoxShadow>[] : AppShadows.badge,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (widget.highlight && widget.caption == null) ...[
                  dot,
                  const SizedBox(width: 5),
                ],
                if (widget.icon != null) ...[
                  Icon(widget.icon, size: 14, color: AppColors.text),
                  const SizedBox(width: 6),
                ],
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          widget.label.toUpperCase(),
                          maxLines: 1,
                          style: TextStyle(
                            fontSize: widget.compact ? 10.5 : 11.5,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 0.6,
                            color: AppColors.text,
                          ),
                        ),
                        if (widget.caption != null)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (widget.highlight) ...[
                                dot,
                                const SizedBox(width: 3),
                              ],
                              Text(
                                widget.caption!,
                                maxLines: 1,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w900,
                                  color: AppColors.text,
                                ),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Detalle modal de clase
// ---------------------------------------------------------------------------

class _ClassDetailDialog extends StatelessWidget {
  const _ClassDetailDialog({
    required this.session,
    required this.color,
    required this.dayLabel,
  });

  final _ClassSession session;
  final Color color;
  final String dayLabel;

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.all(AppDimens.spaceXl),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Container(
          decoration: BoxDecoration(
            color: AppColors.surface,
            border: Border.all(
              color: AppColors.outline,
              width: AppDimens.borderWidthThick,
            ),
            borderRadius: BorderRadius.circular(AppDimens.radius),
            boxShadow: AppShadows.dialog,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.fromLTRB(18, 16, 12, 16),
                decoration: BoxDecoration(
                  color: color,
                  border: Border(
                    bottom: BorderSide(
                      color: AppColors.outline,
                      width: AppDimens.borderWidth,
                    ),
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            session.code.toUpperCase(),
                            style: TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 10.5,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 1,
                              color: AppColors.text,
                            ),
                          ),
                          const SizedBox(height: AppDimens.spaceXs),
                          Text(
                            session.subjectName.toUpperCase(),
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w900,
                              letterSpacing: -0.3,
                              height: 1.05,
                              color: AppColors.text,
                            ),
                          ),
                        ],
                      ),
                    ),
                    NeobrutalistIconButton(
                      icon: Icons.close_rounded,
                      tooltip: 'Cerrar',
                      size: 34,
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(AppDimens.spaceXl),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _DetailRow(
                        label: 'Día',
                        value: dayLabel,
                        icon: Icons.calendar_today_rounded,
                      ),
                      _DetailRow(
                        label: 'Horario',
                        value: session.timeLabel,
                        icon: Icons.schedule_rounded,
                        mono: true,
                      ),
                      _DetailRow(
                        label: 'Sala',
                        value: session.room,
                        icon: Icons.meeting_room_rounded,
                      ),
                      _DetailRow(
                        label: 'Profesor',
                        value: session.professor,
                        icon: Icons.person_rounded,
                      ),
                      const SizedBox(height: AppDimens.spaceSm),
                      Wrap(
                        spacing: AppDimens.spaceSm,
                        runSpacing: AppDimens.spaceSm,
                        children: [
                          NeobrutalistBadge(
                            label: session.modality,
                            tone: NeobrutalistTone.accent,
                            icon: Icons.category_rounded,
                          ),
                          NeobrutalistBadge(
                            label: session.room,
                            tone: NeobrutalistTone.info,
                            icon: Icons.meeting_room_rounded,
                          ),
                          if (session.isCustomized)
                            const NeobrutalistBadge(
                              label: 'Personalizado',
                              tone: NeobrutalistTone.pending,
                              icon: Icons.edit_rounded,
                            ),
                        ],
                      ),
                      const SizedBox(height: AppDimens.spaceXl),
                      Divider(
                        color: AppColors.border,
                        thickness: AppDimens.borderWidth,
                        height: AppDimens.borderWidth,
                      ),
                      const SizedBox(height: AppDimens.spaceMd),
                      const _StampTag(
                        label: 'Registro de matriz · Sigma Academy',
                        icon: Icons.verified_rounded,
                      ),
                    ],
                  ),
                ),
              ),
              Divider(
                color: AppColors.border,
                thickness: AppDimens.borderWidth,
                height: AppDimens.borderWidth,
              ),
              Padding(
                padding: const EdgeInsets.all(AppDimens.spaceLg),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    NeobrutalistButton(
                      label: 'Cerrar ficha',
                      icon: Icons.check_rounded,
                      variant: NeobrutalistButtonVariant.accent,
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({
    required this.label,
    required this.value,
    this.icon,
    this.mono = false,
  });

  final String label;
  final String value;
  final IconData? icon;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppDimens.spaceMd),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            icon ?? Icons.label_rounded,
            size: 15,
            color: AppColors.mutedStrong,
          ),
          const SizedBox(width: AppDimens.spaceSm),
          SizedBox(
            width: 74,
            child: Text(
              label.toUpperCase(),
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 10,
                fontWeight: FontWeight.w900,
                letterSpacing: 0.5,
                color: AppColors.mutedStrong,
              ),
            ),
          ),
          const SizedBox(width: AppDimens.spaceSm),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                fontFamily: mono ? 'monospace' : null,
                letterSpacing: mono ? 0.5 : 0,
                color: AppColors.text,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CalendarEventEditor extends StatefulWidget {
  const _CalendarEventEditor({
    required this.initialTitle,
    required this.initialType,
    required this.initialDate,
    required this.initialDescription,
    required this.onSave,
  });

  final String initialTitle;
  final String initialType;
  final DateTime initialDate;
  final String initialDescription;
  final Future<void> Function(
    String title,
    String type,
    DateTime date,
    String description,
  )
  onSave;

  @override
  State<_CalendarEventEditor> createState() => _CalendarEventEditorState();
}

class _CalendarEventEditorState extends State<_CalendarEventEditor> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _titleController;
  late final TextEditingController _descriptionController;
  late DateTime _date;
  late String _type;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _titleController = TextEditingController(text: widget.initialTitle);
    _descriptionController = TextEditingController(
      text: widget.initialDescription,
    );
    _date = DateTime(
      widget.initialDate.year,
      widget.initialDate.month,
      widget.initialDate.day,
    );
    _type = widget.initialType;
  }

  @override
  void dispose() {
    _titleController.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  String get _formattedDate =>
      '${_date.day.toString().padLeft(2, '0')}/'
      '${_date.month.toString().padLeft(2, '0')}/${_date.year}';

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final picked = await showNeobrutalistDatePicker(
      context: context,
      initialDate: _date.isBefore(today) ? today : _date,
      firstDate: today,
      lastDate: DateTime(2100),
      helpText: 'FECHA DEL EVENTO',
      confirmText: 'CONFIRMAR',
      cancelText: 'CANCELAR',
    );
    if (picked != null && mounted) {
      setState(() => _date = DateTime(picked.year, picked.month, picked.day));
    }
  }

  Future<void> _save() async {
    if (_saving || !(_formKey.currentState?.validate() ?? false)) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.onSave(
        _titleController.text.trim(),
        _type,
        _date,
        _descriptionController.text.trim(),
      );
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = 'No se pudo guardar el evento: $error';
          _saving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const AppFieldLabel('Título'),
          const SizedBox(height: AppDimens.spaceSm),
          TextFormField(
            controller: _titleController,
            maxLength: 200,
            textCapitalization: TextCapitalization.sentences,
            decoration: appInputDecoration('Ej. Entregar informe'),
            validator: (value) {
              final title = value?.trim() ?? '';
              if (title.isEmpty) return 'El título es obligatorio.';
              if (title.runes.length > 200) return 'Máximo 200 caracteres.';
              return null;
            },
          ),
          const SizedBox(height: AppDimens.spaceMd),
          const AppFieldLabel('Tipo de evento'),
          const SizedBox(height: AppDimens.spaceSm),
          NeobrutalistSelectField<String>(
            value: _type,
            hint: 'Seleccionar tipo',
            dialogTitle: 'Tipo de evento',
            options: const [
              NeobrutalistSelectOption<String>(
                value: 'delivery',
                label: 'Entrega',
                icon: Icons.assignment_turned_in_outlined,
              ),
              NeobrutalistSelectOption<String>(
                value: 'exam',
                label: 'Evaluación',
                icon: Icons.fact_check_outlined,
              ),
              NeobrutalistSelectOption<String>(
                value: 'reminder',
                label: 'Recordatorio',
                icon: Icons.notifications_active_outlined,
              ),
              NeobrutalistSelectOption<String>(
                value: 'other',
                label: 'Otro',
                icon: Icons.event_note_outlined,
              ),
            ],
            onChanged: _saving ? null : (value) => setState(() => _type = value),
          ),
          const SizedBox(height: AppDimens.spaceMd),
          const AppFieldLabel('Fecha'),
          const SizedBox(height: AppDimens.spaceSm),
          NeobrutalistButton(
            label: _formattedDate,
            icon: Icons.calendar_today_rounded,
            variant: NeobrutalistButtonVariant.secondary,
            expand: true,
            onPressed: _saving ? null : _pickDate,
          ),
          const SizedBox(height: AppDimens.spaceMd),
          const AppFieldLabel('Descripción opcional'),
          const SizedBox(height: AppDimens.spaceSm),
          TextFormField(
            controller: _descriptionController,
            maxLength: 2000,
            minLines: 3,
            maxLines: 5,
            textCapitalization: TextCapitalization.sentences,
            decoration: appInputDecoration('Detalles del evento'),
            validator: (value) => (value?.runes.length ?? 0) > 2000
                ? 'Máximo 2000 caracteres.'
                : null,
          ),
          if (_error != null) ...[
            const SizedBox(height: AppDimens.spaceSm),
            Container(
              padding: const EdgeInsets.all(AppDimens.spaceMd),
              decoration: BoxDecoration(
                color: AppColors.errorTint,
                border: Border.all(
                  color: AppColors.error,
                  width: AppDimens.borderWidth,
                ),
              ),
              child: Text(
                _error!,
                style: TextStyle(
                  color: AppColors.errorInk,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
          const SizedBox(height: AppDimens.spaceLg),
          NeobrutalistButton(
            label: _saving ? 'Guardando…' : 'Guardar evento',
            icon: Icons.save_rounded,
            variant: NeobrutalistButtonVariant.accent,
            expand: true,
            onPressed: _saving ? null : _save,
          ),
        ],
      ),
    );
  }
}
