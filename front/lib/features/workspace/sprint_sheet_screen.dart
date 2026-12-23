import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/common_widgets.dart';
import '../../core/models/social_models.dart';
import '../../core/services/social_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/app_error_dialog.dart';
import '../../core/widgets/neobrutalism.dart';
import '../groups/group_permission_switch.dart';
import 'sprint_burndown_math.dart';
import 'sprint_burndown_widgets.dart';
import 'sprint_editor_dialog.dart';
import 'sprint_excel_import.dart';
import 'sprint_import_dialog.dart';
import 'sprint_template.dart';
import '../groups/group_refresh.dart';

// ---------------------------------------------------------------------------
// Modelo de datos (tipeado + store estático en memoria para aguantar el hot
// reload sin perder el trabajo del usuario).
// ---------------------------------------------------------------------------

String _sprintErrorText(Object error, String fallback) {
  if (error is SocialApiException) {
    if (error.statusCode == 403) {
      return 'No tienes permiso para editar el sprint. Pide a un '
          'administrador del grupo que habilite «Editar kanban» para ti o '
          'para todo el grupo.';
    }
  }
  return fallback;
}

class _SprintTask {
  _SprintTask({
    required this.member,
    required this.task,
    required this.priority,
    required this.status,
    required this.estimate,
    required Map<String, double> days,
    this.description = '',
    this.backendId,
    this.assigneeId,
  }) : days = Map<String, double>.from(days);

  String member;
  String task;
  String priority;
  String status;
  double estimate;
  String description;
  final Map<String, double> days;

  /// Id backend (sprint-sheet task). Null = fila local de vista previa.
  final String? backendId;

  /// Id de usuario del responsable (null en la vista previa local).
  final String? assigneeId;

  /// true si la fila vive en el backend (toda mutación va por HTTP).
  bool get isReal => backendId != null && backendId!.isNotEmpty;

  double get used => days.values.fold(0.0, (a, b) => a + b);
  double get remaining => (estimate - used).clamp(0.0, 999.0);
  // Excedidas: solo presentación (used > estimated). No requiere schema.
  double get exceeded => (used - estimate) > 0 ? used - estimate : 0.0;

  _SprintTask copy() => _SprintTask(
    member: member,
    task: task,
    priority: priority,
    status: status,
    estimate: estimate,
    days: Map<String, double>.from(days),
    description: description,
    backendId: backendId,
    assigneeId: assigneeId,
  );
}

class _Sprint {
  _Sprint({
    required this.name,
    required this.goal,
    required this.start,
    required this.end,
    required this.days,
    required this.dayDates,
    required this.tasks,
    List<String>? dayIsoDates,
  }) : dayIsoDates = dayIsoDates ?? [];

  String name;
  String goal;
  String start;
  String end;
  final List<String> days;
  final List<String> dayDates;

  /// Fechas ISO (YYYY-MM-DD) paralelas a [days], para imputar horas reales.
  /// Vacío en vista previa local.
  final List<String> dayIsoDates;
  final List<_SprintTask> tasks;

  double get totalEstimate => tasks.fold(0.0, (s, t) => s + t.estimate);
  double get totalUsed => tasks.fold(0.0, (s, t) => s + t.used);
  double get totalRemaining => tasks.fold(0.0, (s, t) => s + t.remaining);
  double get totalExceeded => tasks.fold(0.0, (s, t) => s + t.exceeded);
}

enum _SprintSheetAction { edit, delete }

class SprintSheetScreen extends StatefulWidget {
  const SprintSheetScreen({
    super.key,
    this.groupId,
    SocialService? service,
    this.pickSpreadsheet,
    this.templateLoader,
    this.templateSaver,
  }) : _serviceOverride = service;

  final String? groupId;
  final SocialService? _serviceOverride;

  /// Selector de planilla para «Importar Excel». Null = selector nativo.
  final SprintSpreadsheetPicker? pickSpreadsheet;

  /// Carga de la plantilla de ejemplo. Null = asset real (sprint_template).
  final SprintTemplateLoader? templateLoader;

  /// Descarga de la plantilla. Null = descarga real por plataforma.
  final SprintTemplateSaver? templateSaver;

  @override
  State<SprintSheetScreen> createState() => _SprintSheetScreenState();
}

class _SprintSheetScreenState extends State<SprintSheetScreen>
    with GroupRefresh<SprintSheetScreen> {
  @override
  Future<void> refreshGroup() async {
    if (!_loadingReal && !_importingReal && !_creatingReal) {
      await _loadReal(silent: true);
    }
  }

  late final SocialService _social;
  bool _loadingReal = false;

  /// Recarga silenciosa tras una mutación: mantiene la tabla visible y solo
  /// muestra una barra fina de progreso (sin pantalla en blanco).
  bool _refreshingReal = false;
  String? _realError;
  List<SprintTask> _realTasks = const [];
  List<SprintSheetInfo> _realSheets = const [];
  bool _creatingReal = false;
  bool _importingReal = false;
  bool _downloadingTemplate = false;

  /// Índice de la hoja real seleccionada en el selector.
  int _realSheetIndex = 0;

  /// Miembros por user_id (nombres) y horas por tarea y fecha ISO.
  Map<String, GroupMember> _memberById = {};
  Map<String, Map<String, double>> _hoursByTask = {};

  /// Participantes seleccionados por sprint y descripciones locales de tareas
  /// (persistidos en SharedPreferences mientras el backend no exponga esos
  /// campos en sprint_sheets / sprint_sheet_tasks).
  Map<String, List<String>> _sheetMemberIds = {};
  Map<String, String> _taskDescriptions = {};

  /// Filas de tarea cuya descripción inline (`tr.detalle` en `hoja-sprint.html`)
  /// está desplegada.
  final Set<String> _expandedTaskKeys = {};

  String _taskRowKey(_SprintTask task) =>
      task.backendId ?? '${task.member}:${task.task}';

  String _sheetMembersKey(String groupId, String sheetId) =>
      'sprint_sheet_members:$groupId:$sheetId';

  String _taskDescKey(String groupId, String taskId) =>
      'sprint_task_desc:$groupId:$taskId';

  Future<void> _loadLocalSprintMetadata(String groupId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final nextMembers = <String, List<String>>{};
      for (final sheet in _realSheets) {
        final saved = prefs.getStringList(_sheetMembersKey(groupId, sheet.id));
        if (saved != null && saved.isNotEmpty) {
          nextMembers[sheet.id] = List<String>.from(saved);
        }
      }
      final nextDescs = <String, String>{};
      for (final task in _realTasks) {
        final saved = prefs.getString(_taskDescKey(groupId, task.id));
        if (saved != null && saved.trim().isNotEmpty) {
          nextDescs[task.id] = saved.trim();
        }
      }
      if (!mounted || groupId != widget.groupId?.trim()) return;
      setState(() {
        _sheetMemberIds = nextMembers;
        _taskDescriptions = nextDescs;
      });
    } catch (_) {}
  }

  Future<void> _saveSheetMemberIds(
    String groupId,
    String sheetId,
    List<String> memberIds,
  ) async {
    if (memberIds.isEmpty) return;
    setState(() => _sheetMemberIds[sheetId] = List<String>.from(memberIds));
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_sheetMembersKey(groupId, sheetId), memberIds);
    } catch (_) {}
  }

  Future<void> _saveTaskDescription(
    String groupId,
    String taskId,
    String description,
  ) async {
    final trimmed = description.trim();
    setState(() {
      if (trimmed.isEmpty) {
        _taskDescriptions.remove(taskId);
      } else {
        _taskDescriptions[taskId] = trimmed;
      }
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = _taskDescKey(groupId, taskId);
      if (trimmed.isEmpty) {
        await prefs.remove(key);
      } else {
        await prefs.setString(key, trimmed);
      }
    } catch (_) {}
  }

  @override
  void initState() {
    super.initState();
    _social = widget._serviceOverride ?? SocialService();
    if (_isRealGroup) _loadReal();
  }

  @override
  void dispose() {
    _tableScroll.dispose();
    if (widget._serviceOverride == null) _social.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(SprintSheetScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Cambio de grupo: limpiar todo lo del anterior y cargar el nuevo.
    // Nunca se mezclan tareas/miembros/horas entre grupos.
    if (oldWidget.groupId?.trim() != widget.groupId?.trim()) {
      _realTasks = const [];
      _realSheets = const [];
      _realSheetIndex = 0;
      _memberById = {};
      _hoursByTask = {};
      _sheetMemberIds = {};
      _taskDescriptions = {};
      _expandedTaskKeys.clear();
      _realError = null;
      _loadingReal = false;
      _creatingReal = false;
      _importingReal = false;
      if (_isRealGroup) _loadReal();
      if (mounted) setState(() {});
    }
  }

  bool get _isRealGroup {
    final id = widget.groupId?.trim() ?? '';
    final uuid = RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
    );
    return id.isNotEmpty && uuid.hasMatch(id);
  }

  // Lectura: GET /groups/:id/workspace (sprint_sheet) con fallback a
  // GET /groups/:id/sprint-sheet. Luego miembros (nombres) y horas por tarea.
  SprintSheetInfo? get _activeSheet => _realSheets.isEmpty
      ? null
      : _realSheets[_realSheetIndex.clamp(0, _realSheets.length - 1)];

  Future<void> _loadReal({String? selectId, bool silent = false}) async {
    if (!_isRealGroup || !mounted) return;
    final groupId = widget.groupId!.trim();
    final selected = selectId ?? _activeSheet?.id;
    setState(() {
      if (silent) {
        // Conserva tareas/hojas actuales mientras llega la respuesta.
        _refreshingReal = true;
      } else {
        _loadingReal = true;
        _realError = null;
      }
    });
    try {
      List<SprintSheetInfo> sheets;
      List<SprintTask> tasks;
      try {
        final ws = await _social.getWorkspace(groupId);
        sheets = ws.sheets;
        tasks = ws.sprintTasks;
      } on SocialApiException {
        sheets = await _social.listSprintSheets(groupId);
        tasks = await _social.listSprintTasks(groupId);
      }
      if (!mounted || groupId != widget.groupId?.trim()) return;
      setState(() {
        _realSheets = sheets;
        _realTasks = tasks;
        final index = sheets.indexWhere((s) => s.id == selected);
        _realSheetIndex = index < 0 ? 0 : index;
        _loadingReal = false;
        _refreshingReal = false;
      });
      await _loadRealSupport();
      await _loadLocalSprintMetadata(groupId);
    } catch (_) {
      if (!mounted || groupId != widget.groupId?.trim()) return;
      setState(() {
        _refreshingReal = false;
        if (!silent) {
          _realError = 'No se pudo cargar la hoja de sprint.';
          _loadingReal = false;
        }
      });
      if (silent) {
        showAppErrorDialog(
          context,
          message: 'No se pudo actualizar la hoja de sprint.',
        );
      }
    }
  }

  Future<void> _loadRealSupport() async {
    final groupId = widget.groupId?.trim();
    if (!_isRealGroup || !mounted) return;
    try {
      final members = await _social.listMembers(groupId!);
      if (!mounted || groupId != widget.groupId?.trim()) return;
      setState(() => _memberById = {for (final m in members) m.userId: m});
    } catch (_) {}
    final results = await Future.wait(
      _realTasks.map((t) async {
        try {
          return MapEntry(t.id, await _social.listHours(t.id));
        } catch (_) {
          return MapEntry<String, SprintHoursList?>(t.id, null);
        }
      }),
    );
    if (!mounted || groupId != widget.groupId?.trim()) return;
    setState(
      () => _hoursByTask = {
        for (final e in results)
          if (e.value != null)
            e.key: {
              for (final h in e.value!.entries)
                if ((h.logDate ?? '').isNotEmpty) h.logDate!: h.hours,
            },
      },
    );
  }

  final _tableScroll = ScrollController();

  Future<void> _manageSprint({bool edit = false}) async {
    final groupId = widget.groupId!.trim();
    final sheet = edit ? _activeSheet : null;
    if (_memberById.isEmpty) {
      final loaded = await _loadMembers();
      if (!mounted || groupId != widget.groupId?.trim()) return;
      if (loaded != null) {
        setState(() => _memberById = {for (final m in loaded) m.userId: m});
      }
    }
    final taskCounts = <String, int>{};
    if (sheet != null) {
      for (final task in _realTasks.where((t) => t.sheetId == sheet.id)) {
        taskCounts[task.assignedTo] = (taskCounts[task.assignedTo] ?? 0) + 1;
      }
    }
    final memberOptions = [
      for (final m in _memberById.values)
        SprintMemberOption(
          id: m.userId,
          label: m.displayLabel,
          taskCount: taskCounts[m.userId] ?? 0,
        ),
    ];
    final activeId = _activeSheet?.id;
    final initialMemberIds = sheet != null
        ? _sheetMemberIds[sheet.id]
        : (activeId != null ? _sheetMemberIds[activeId] : null);

    final result = await showNeobrutalistDialog<SprintDraft>(
      context: context,
      dialog: SprintEditorDialog(
        sheet: sheet,
        suggestedName: 'Sprint ${_realSheets.length + 1}',
        availableMembers: memberOptions,
        initialMemberIds: initialMemberIds,
      ),
    );
    if (result == null || !mounted || groupId != widget.groupId?.trim()) return;
    try {
      final saved = await _social.saveSprintSheet(
        groupId: groupId,
        sheetId: sheet?.id,
        name: result.name,
        start: result.start,
        end: result.end,
      );
      if (!mounted || groupId != widget.groupId?.trim()) return;
      if (result.memberIds.isNotEmpty) {
        await _saveSheetMemberIds(groupId, saved.id, result.memberIds);
      }
      await _loadReal(selectId: saved.id, silent: true);
    } catch (_) {
      if (!mounted || groupId != widget.groupId?.trim()) return;
      showAppErrorDialog(
        context,
        message:
            'No se pudo guardar el sprint. Revisa las fechas e inténtalo de nuevo.',
      );
    }
  }

  Future<void> _deleteRealSheet(SprintSheetInfo sheet) async {
    if (_realSheets.length <= 1 || _loadingReal || _refreshingReal) return;
    final confirmed = await showNeobrutalistDialog<bool>(
      context: context,
      dialog: NeobrutalistDialog(
        title: 'ELIMINAR SPRINT',
        content: Text(
          '¿Eliminar ${sheet.name}? También se eliminarán sus tareas asociadas. '
          'Esta acción no se puede deshacer.',
        ),
        confirmLabel: 'Eliminar',
        cancelLabel: 'Cancelar',
        confirmVariant: NeobrutalistButtonVariant.danger,
        closeOnConfirm: false,
        onConfirm: () => Navigator.of(context).pop(true),
      ),
    );
    if (confirmed != true || !mounted) return;

    final deletedIndex = _realSheets.indexWhere((item) => item.id == sheet.id);
    if (deletedIndex < 0) return;
    final activeId = _activeSheet?.id;
    final remaining = _realSheets.where((item) => item.id != sheet.id).toList();
    final nextIndex = deletedIndex < remaining.length
        ? deletedIndex
        : remaining.length - 1;
    final selectedId = activeId == sheet.id
        ? remaining[nextIndex].id
        : activeId;

    setState(() => _refreshingReal = true);
    try {
      await _social.deleteSprintSheet(
        groupId: widget.groupId!.trim(),
        sheetId: sheet.id,
      );
      if (!mounted) return;
      await _loadReal(selectId: selectedId, silent: true);
    } on SocialApiException catch (error) {
      if (!mounted) return;
      setState(() => _refreshingReal = false);
      showAppErrorDialog(
        context,
        message: _sprintErrorText(error, 'No se pudo eliminar el sprint.'),
      );
    }
  }

  /// Vista rica construida con datos reales (hojas, tareas, horas, nombres).
  /// Siempre retorna carcasa para grupo real (incluso vacío) para mantener
  /// la misma estructura visual: tabla visible + mensaje integrado.
  /// Null solo si no es grupo real o hay error/carga (lo cubre el panel).
  _Sprint? get _realSprintView {
    if (!_isRealGroup) return null;
    if (_realError != null || _loadingReal) return null;
    final sheets = _realSheets;
    final sheet = sheets.isNotEmpty
        ? sheets[_realSheetIndex.clamp(0, sheets.length - 1)]
        : null;
    final sheetId = sheet?.id ?? '';
    final tasks = _realTasks.where((t) => t.sheetId == sheetId).toList();
    if (tasks.isEmpty && sheets.isNotEmpty) {
      // La hoja elegida no tiene tareas: igual se muestra su cabecera.
    }
    final days = _realDayNames(sheet);
    final isoByDay = _realDayIso(sheet);
    return _Sprint(
      name: sheet?.name ?? 'Hoja de sprint',
      goal: '',
      start: _fmtDateLabel(sheet?.periodStart),
      end: _fmtDateLabel(sheet?.periodEnd),
      days: days,
      // Cabecera de fecha (dd/MM) paralela al nombre del día.
      dayDates: [
        for (final iso in isoByDay)
          () {
            final d = DateTime.tryParse(iso);
            if (d == null) return '';
            return '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}';
          }(),
      ],
      dayIsoDates: isoByDay,
      tasks: [
        for (final t in tasks)
          _SprintTask(
            member: _displayFor(t.assignedTo),
            task: t.title,
            priority: _capitalized(t.priority),
            status: _sprintStatusLabel(t.status),
            estimate: t.estimatedHours,
            days: Map<String, double>.from(_hoursByTask[t.id] ?? const {}),
            description:
                (t.description != null && t.description!.trim().isNotEmpty)
                ? t.description!.trim()
                : (_taskDescriptions[t.id] ?? ''),
            backendId: t.id,
            assigneeId: t.assignedTo,
          ),
      ],
    );
  }

  static const _weekdayNames = <int, String>{
    DateTime.monday: 'Lunes',
    DateTime.tuesday: 'Martes',
    DateTime.wednesday: 'Miércoles',
    DateTime.thursday: 'Jueves',
    DateTime.friday: 'Viernes',
    DateTime.saturday: 'Sábado',
    DateTime.sunday: 'Domingo',
  };

  /// Columnas de días corridos del período completo, o semana actual para hojas históricas.
  List<String> _realDayNames(SprintSheetInfo? sheet) =>
      _realDayPairs(sheet).map((p) => p.$1).toList();

  List<String> _realDayIso(SprintSheetInfo? sheet) =>
      _realDayPairs(sheet).map((p) => p.$2).toList();

  List<(String, String)> _realDayPairs(SprintSheetInfo? sheet) {
    final start = DateTime.tryParse(sheet?.periodStart ?? '');
    final end = DateTime.tryParse(sheet?.periodEnd ?? '');
    final out = <(String, String)>[];
    if (start != null && end != null && !end.isBefore(start)) {
      var d = DateTime(start.year, start.month, start.day);
      final last = DateTime(end.year, end.month, end.day);
      while (!d.isAfter(last)) {
        out.add((_weekdayNames[d.weekday] ?? '', _iso(d)));
        d = DateTime(d.year, d.month, d.day + 1);
      }
    }
    if (out.isEmpty) {
      final now = DateTime.now();
      var monday = now.subtract(Duration(days: now.weekday - 1));
      for (var i = 0; i < 5; i++) {
        final d = monday.add(Duration(days: i));
        out.add((_weekdayNames[d.weekday] ?? '', _iso(d)));
      }
    }
    return out;
  }

  static String _iso(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  static String _fmtDateLabel(String? raw) {
    final d = DateTime.tryParse(raw ?? '');
    if (d == null) return '—';
    return '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year.toString().substring(2)}';
  }

  /// Nombre humano del responsable (display_name/email) o id corto.
  String _displayFor(String userId) {
    final m = _memberById[userId];
    if (m != null) return m.displayLabel;
    if (userId.isEmpty) return 'Sin asignar';
    return userId.length > 8 ? '${userId.substring(0, 8)}…' : userId;
  }

  /// userId a partir del nombre visible de la fila (o id corto/UUID).
  String? _memberIdForDisplay(String display) {
    for (final entry in _memberById.entries) {
      if (entry.value.displayLabel == display) return entry.key;
    }
    final t = display.trim();
    if (t.isEmpty || t == 'Sin asignar') return null;
    if (_memberById.containsKey(t)) return t;
    return null;
  }

  static String _capitalized(String v) {
    final t = v.trim();
    if (t.isEmpty) return t;
    return t[0].toUpperCase() + t.substring(1).toLowerCase();
  }

  /// Backend (sin_empezar|pendiente|en_proceso|listo) <-> etiqueta de tabla.
  static String _sprintStatusLabel(String backend) {
    switch (backend.trim().toLowerCase()) {
      case 'pendiente':
        return 'Pendiente';
      case 'en_proceso':
        return 'En proceso';
      case 'listo':
        return 'Listo';
      default:
        return 'Sin empezar';
    }
  }

  static String _sprintStatusBackend(String label) {
    switch (label.trim().toLowerCase()) {
      case 'pendiente':
        return 'pendiente';
      case 'en proceso':
        return 'en_proceso';
      case 'listo':
        return 'listo';
      default:
        return 'sin_empezar';
    }
  }

  /// Miembros del grupo para el selector de responsable.
  /// El backend no entrega nombres: se muestra id corto + rol.
  Future<List<GroupMember>?> _loadMembers() async {
    if (!_isRealGroup) return null;
    try {
      return await _social.listMembers(widget.groupId!.trim());
    } on SocialApiException catch (_) {
      if (!mounted) return null;
      showAppErrorDialog(
        context,
        message: 'No se pudieron cargar los miembros del grupo.',
      );
      return null;
    }
  }

  Future<void> _createRealTask([GroupMember? preselect]) async {
    if (!_isRealGroup || _creatingReal) return;
    final members = await _loadMembers();
    if (!mounted) return;
    if (members == null || members.isEmpty) {
      if (members != null) {
        showAppErrorDialog(
          context,
          message: 'El grupo aún no tiene miembros para asignar.',
        );
      }
      return;
    }
    final titleCtrl = TextEditingController();
    final estimateCtrl = TextEditingController(text: '2.0');
    final descCtrl = TextEditingController();
    // Identificador estable (nunca el objeto): evita el assertion
    // "exactly one item with value" si la lista se reconstruye.
    String? selectedUserId =
        preselect != null && members.any((m) => m.userId == preselect.userId)
        ? preselect.userId
        : null;
    String priority = 'media';
    String status = 'sin_empezar';
    final ok = await showNeobrutalistDialog<bool>(
      context: context,
      controllers: [titleCtrl, estimateCtrl, descCtrl],
      dialog: NeobrutalistDialog(
        title: 'NUEVA TAREA',
        confirmLabel: 'Crear',
        cancelLabel: 'Cancelar',
        closeOnConfirm: false,
        onConfirm: () => Navigator.of(context).pop(true),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const AppFieldLabel('Título (requerido)'),
              const SizedBox(height: 4),
              TextField(
                controller: titleCtrl,
                decoration: appInputDecoration('Título (requerido)'),
              ),
              const SizedBox(height: 8),
              StatefulBuilder(
                builder: (context, setDialogState) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const AppFieldLabel('Responsable (requerido)'),
                    const SizedBox(height: 4),
                    NeobrutalistSelectField<String?>(
                      value: selectedUserId,
                      hint: 'Elige un miembro',
                      dialogTitle: 'Responsable',
                      icon: Icons.person_outline_rounded,
                      options: [
                        for (final m in members)
                          NeobrutalistSelectOption<String?>(
                            value: m.userId,
                            label: m.displayLabel,
                          ),
                      ],
                      onChanged: (v) =>
                          setDialogState(() => selectedUserId = v),
                    ),
                    const SizedBox(height: 8),
                    const AppFieldLabel('Horas estimadas'),
                    const SizedBox(height: 4),
                    TextField(
                      controller: estimateCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: appInputDecoration('Horas estimadas'),
                    ),
                    const SizedBox(height: 8),
                    const AppFieldLabel('Descripción (opcional)'),
                    const SizedBox(height: 4),
                    TextField(
                      controller: descCtrl,
                      minLines: 2,
                      maxLines: 3,
                      maxLength: 400,
                      decoration: appInputDecoration(
                        'Detalle breve de la tarea',
                      ),
                    ),
                    const SizedBox(height: 8),
                    const AppFieldLabel('PRIORIDAD'),
                    const SizedBox(height: 4),
                    _SegmentedPicker(
                      options: const ['alta', 'media', 'baja'],
                      value: priority,
                      onChanged: (v) => setDialogState(() => priority = v),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final title = titleCtrl.text.trim();
    final estimate =
        double.tryParse(estimateCtrl.text.trim().replaceAll(',', '.')) ?? 0.0;
    final description = descCtrl.text.trim();
    if (ok != true || !mounted) return;
    if (title.isEmpty || selectedUserId == null) {
      showAppErrorDialog(
        context,
        message: 'Título y responsable son requeridos.',
      );
      return;
    }
    setState(() => _creatingReal = true);
    try {
      var sheet = _activeSheet;
      if (sheet == null) {
        // La primera tarea conserva la compatibilidad con grupos sin hoja.
        final now = DateTime.now();
        sheet = await _social.saveSprintSheet(
          groupId: widget.groupId!.trim(),
          name: 'Sprint 1',
          start: _iso(now),
          end: _iso(now.add(const Duration(days: 4))),
        );
        _realSheets = [sheet];
        _realSheetIndex = 0;
      }
      final createdTask = await _social.createSprintTask(
        groupId: widget.groupId!.trim(),
        sheetId: sheet.id,
        title: title,
        assignedTo: selectedUserId!,
        priority: priority,
        status: status,
        estimatedHours: estimate,
      );
      if (description.isNotEmpty) {
        await _saveTaskDescription(
          widget.groupId!.trim(),
          createdTask.id,
          description,
        );
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Tarea creada.',
            style: TextStyle(
              color: AppColors.onPrimary,
              fontWeight: FontWeight.w700,
            ),
          ),
          backgroundColor: AppColors.border,
        ),
      );
      await _loadReal(silent: true);
    } on SocialApiException catch (e) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        message: _sprintErrorText(e, 'No se pudo crear la tarea.'),
      );
    } finally {
      if (mounted) setState(() => _creatingReal = false);
    }
  }

  /// Descarga la planilla de ejemplo registrada como asset (ver
  /// sprint_template.dart). Solo lee el bundle y escribe el archivo: no toca
  /// el backend ni crea tareas.
  Future<void> _downloadTemplate() async {
    if (_downloadingTemplate) return;
    setState(() => _downloadingTemplate = true);
    var saved = false;
    try {
      final bytes = await (widget.templateLoader ?? loadSprintTemplate)();
      final name = await (widget.templateSaver ?? saveSprintTemplate)(
        bytes,
        kSprintTemplateFileName,
        kSprintTemplateMimeType,
      );
      saved = name != null;
    } catch (_) {
      saved = false;
    } finally {
      if (mounted) setState(() => _downloadingTemplate = false);
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          saved
              ? 'Planilla de ejemplo descargada: reemplaza los integrantes '
                    'por los de tu grupo antes de importarla.'
              : 'No se pudo descargar la planilla de ejemplo. Inténtalo de '
                    'nuevo.',
          style: TextStyle(
            color: AppColors.onPrimary,
            fontWeight: FontWeight.w700,
          ),
        ),
        backgroundColor: saved ? AppColors.border : AppColors.errorDeep,
      ),
    );
  }

  /// Importa tareas desde un .xlsx/.csv: elegir archivo -> leer filas ->
  /// validar contra los miembros reales -> vista previa -> crear una a una
  /// con el mismo endpoint que «Nueva tarea» (POST /groups/:id/sprint-sheet).
  Future<void> _importRealTasks() async {
    if (!_isRealGroup || _importingReal || _creatingReal) return;
    void snack(String text, {bool error = true}) {
      if (!mounted) return;
      if (error) {
        showAppErrorDialog(context, message: text);
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            text,
            style: TextStyle(
              color: AppColors.onPrimary,
              fontWeight: FontWeight.w700,
            ),
          ),
          backgroundColor: AppColors.border,
        ),
      );
    }

    final PickedSpreadsheet? picked;
    final List<SpreadsheetRow> sheetRows;
    try {
      picked = await (widget.pickSpreadsheet ?? pickSprintSpreadsheet)();
      if (picked == null) return; // Usuario canceló.
      sheetRows = readSpreadsheetRows(picked.bytes, picked.name);
    } on SpreadsheetFormatException catch (e) {
      snack(e.message);
      return;
    } catch (_) {
      snack('No se pudo leer el archivo seleccionado.');
      return;
    }
    final members = await _loadMembers();
    if (!mounted || members == null) return;
    if (members.isEmpty) {
      snack('El grupo aún no tiene miembros para asignar.');
      return;
    }
    final result = parseSprintImport(sheetRows, members);
    final confirmed = await showSprintImportPreview(
      context,
      fileName: picked.name,
      result: result,
    );
    if (!confirmed || !mounted) return;

    setState(() => _importingReal = true);
    var created = 0;
    final failedRows = <int>[];
    String? fatal;
    try {
      var sheet = _activeSheet;
      if (sheet == null) {
        // Igual que «Nueva tarea»: grupos sin hoja reciben «Sprint 1».
        final now = DateTime.now();
        sheet = await _social.saveSprintSheet(
          groupId: widget.groupId!.trim(),
          name: 'Sprint 1',
          start: _iso(now),
          end: _iso(now.add(const Duration(days: 4))),
        );
        _realSheets = [sheet];
        _realSheetIndex = 0;
      }
      for (final row in result.rows) {
        try {
          await _social.createSprintTask(
            groupId: widget.groupId!.trim(),
            sheetId: sheet.id,
            title: row.title,
            assignedTo: row.member.userId,
            priority: row.priority,
            status: row.status,
            estimatedHours: row.estimatedHours,
          );
          created++;
        } on SocialApiException catch (e) {
          // Sin permisos o sesión: el resto fallaría igual, se corta aquí.
          if (e.statusCode == 401 || e.statusCode == 403) {
            fatal = 'No tienes permisos para crear tareas en este sprint.';
            break;
          }
          failedRows.add(row.rowNumber);
        }
      }
    } on SocialApiException catch (_) {
      fatal = 'No se pudo preparar la hoja de sprint para importar.';
    } finally {
      if (mounted) setState(() => _importingReal = false);
    }
    if (!mounted) return;
    final parts = <String>[
      '$created ${created == 1 ? 'tarea importada' : 'tareas importadas'}.',
      if (failedRows.isNotEmpty) 'Fallaron las filas ${failedRows.join(', ')}.',
      ?fatal,
    ];
    snack(parts.join(' '), error: fatal != null || failedRows.isNotEmpty);
    if (created > 0) await _loadReal(silent: true);
  }

  /// Edición de una fila de la tabla rica con persistencia real.
  /// Resuelve el responsable visible a su user_id vía [_memberById].
  Future<void> _editTableRow(_SprintTask row) async {
    if (!_isRealGroup || !row.isReal) return;
    final members = await _loadMembers();
    if (!mounted) return;
    if (members == null) return;
    final titleCtrl = TextEditingController(text: row.task);
    final estimateCtrl = TextEditingController(
      text: row.estimate.toStringAsFixed(1),
    );
    final descCtrl = TextEditingController(text: row.description);
    // userId estable: la lista puede reconstruirse sin romper la selección.
    String? selectedUserId;
    for (final m in members) {
      if (m.userId == _memberIdForDisplay(row.member)) {
        selectedUserId = m.userId;
      }
    }
    String priority = row.priority.trim().toLowerCase();
    String status = row.status;
    final ok = await showNeobrutalistDialog<bool>(
      context: context,
      controllers: [titleCtrl, estimateCtrl, descCtrl],
      dialog: NeobrutalistDialog(
        title: 'EDITAR TAREA',
        confirmLabel: 'Guardar',
        cancelLabel: 'Cancelar',
        closeOnConfirm: false,
        onConfirm: () => Navigator.of(context).pop(true),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const AppFieldLabel('Título (requerido)'),
              const SizedBox(height: 4),
              TextField(
                controller: titleCtrl,
                decoration: appInputDecoration('Título (requerido)'),
              ),
              const SizedBox(height: 8),
              StatefulBuilder(
                builder: (context, setDialogState) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const AppFieldLabel('Responsable (requerido)'),
                    const SizedBox(height: 4),
                    NeobrutalistSelectField<String?>(
                      value: selectedUserId,
                      hint: 'Elige un miembro',
                      dialogTitle: 'Responsable',
                      icon: Icons.person_outline_rounded,
                      options: [
                        for (final m in members)
                          NeobrutalistSelectOption<String?>(
                            value: m.userId,
                            label: m.displayLabel,
                          ),
                      ],
                      onChanged: (v) =>
                          setDialogState(() => selectedUserId = v),
                    ),
                    const SizedBox(height: 8),
                    const AppFieldLabel('Horas asignadas'),
                    const SizedBox(height: 4),
                    TextField(
                      controller: estimateCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: appInputDecoration('Ej: 2.0'),
                    ),
                    const SizedBox(height: 8),
                    const AppFieldLabel('Descripción (opcional)'),
                    const SizedBox(height: 4),
                    TextField(
                      controller: descCtrl,
                      minLines: 2,
                      maxLines: 3,
                      maxLength: 400,
                      decoration: appInputDecoration(
                        'Detalle breve de la tarea',
                      ),
                    ),
                    const SizedBox(height: 8),
                    const AppFieldLabel('PRIORIDAD'),
                    const SizedBox(height: 4),
                    _SegmentedPicker(
                      options: const ['alta', 'media', 'baja'],
                      value: priority,
                      onChanged: (v) => setDialogState(() => priority = v),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final title = titleCtrl.text.trim();
    // Misma regla que al crear: número válido >= 0 (estimated_hours real).
    final estimate = double.tryParse(
      estimateCtrl.text.trim().replaceAll(',', '.'),
    );
    final description = descCtrl.text.trim();
    if (ok != true || !mounted) return;
    if (title.isEmpty || selectedUserId == null) {
      showAppErrorDialog(
        context,
        message: 'Título y responsable son requeridos.',
      );
      return;
    }
    if (estimate == null || !estimate.isFinite || estimate < 0) {
      showAppErrorDialog(context, message: 'Horas asignadas inválidas.');
      return;
    }
    try {
      await _social.updateSprintTask(
        groupId: widget.groupId!.trim(),
        taskId: row.backendId!,
        title: title,
        assignedTo: selectedUserId!,
        priority: priority.toLowerCase(),
        status: _sprintStatusBackend(status),
        estimatedHours: estimate,
      );
      await _saveTaskDescription(
        widget.groupId!.trim(),
        row.backendId!,
        description,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Tarea actualizada.',
            style: TextStyle(
              color: AppColors.onPrimary,
              fontWeight: FontWeight.w700,
            ),
          ),
          backgroundColor: AppColors.border,
        ),
      );
      await _loadReal(silent: true);
    } on SocialApiException catch (e) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        message: _sprintErrorText(e, 'No se pudo actualizar la tarea.'),
      );
    }
  }

  Future<void> _deleteTableRow(_SprintTask row) async {
    if (!_isRealGroup || !row.isReal) return;
    final ok = await showNeobrutalistDialog<bool>(
      context: context,
      dialog: NeobrutalistDialog(
        title: 'ELIMINAR TAREA',
        confirmLabel: 'Eliminar',
        cancelLabel: 'Cancelar',
        confirmVariant: NeobrutalistButtonVariant.danger,
        closeOnConfirm: false,
        onConfirm: () => Navigator.of(context).pop(true),
        content: Text('¿Eliminar "${row.task}"?'),
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await _social.deleteSprintTask(
        groupId: widget.groupId!.trim(),
        taskId: row.backendId!,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Tarea eliminada.',
            style: TextStyle(
              color: AppColors.onPrimary,
              fontWeight: FontWeight.w700,
            ),
          ),
          backgroundColor: AppColors.border,
        ),
      );
      await _loadReal(silent: true);
    } on SocialApiException catch (e) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        message: _sprintErrorText(e, 'No se pudo eliminar la tarea.'),
      );
    }
  }

  static const List<String> _previewMembers = [
    'Sofía • MAT1002',
    'Matías • INF220',
    'Ana • INF-360',
    'Tú • INF-360',
  ];

  static final List<_Sprint> _sprints = _seedSprints();
  static final Map<int, List<String>> _previewSprintMembers = {};
  static int _activeSprint = 0;

  static String _fmt(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year.toString().substring(2)}';

  static DateTime _nextTuesday(DateTime now) {
    var d = DateTime(now.year, now.month, now.day);
    while (d.weekday != DateTime.tuesday) {
      d = DateTime(d.year, d.month, d.day + 1);
    }
    return d;
  }

  static List<String> _weekDatesForSprint(int index) {
    final base = _nextTuesday(DateTime.now()).add(Duration(days: 7 * index));
    return [for (var i = 0; i < 4; i++) _fmt(base.add(Duration(days: i)))];
  }

  static List<_Sprint> _seedSprints() {
    const names = ['Martes', 'Miércoles', 'Jueves', 'Viernes'];

    final sprint1Dates = ['05/11/26', '06/11/26', '07/11/26', '08/11/26'];
    final sprint2Dates = _weekDatesForSprint(1);
    final sprint3Dates = _weekDatesForSprint(2);

    Map<String, double> d(Map<String, double> v) => Map.of(v);

    return [
      _Sprint(
        name: 'Sprint 1',
        goal: 'Avance de proyectos y preparación de evaluaciones.',
        start: sprint1Dates.first,
        end: sprint1Dates.last,
        days: names,
        dayDates: sprint1Dates,
        tasks: [
          _SprintTask(
            member: 'Sofía • MAT1002',
            task: 'Investigar derivadas parciales',
            priority: 'alta',
            status: 'En proceso',
            estimate: 5.0,
            description:
                'Revisar regla de la cadena multivariable y preparar ejercicios resueltos para la ayudantía.',
            days: d({
              'Martes': 2.0,
              'Miércoles': 1.0,
              'Jueves': 0.0,
              'Viernes': 0.5,
            }),
          ),
          _SprintTask(
            member: 'Sofía • MAT1002',
            task: 'Resumen de apuntes SQL',
            priority: 'media',
            status: 'Listo',
            estimate: 3.0,
            description:
                'Consolidar consultas con JOIN, subconsultas e índices en un apunte breve.',
            days: d({
              'Martes': 1.5,
              'Miércoles': 1.5,
              'Jueves': 0.0,
              'Viernes': 0.0,
            }),
          ),
          _SprintTask(
            member: 'Matías • INF220',
            task: 'Mapa OSI - presentación',
            priority: 'alta',
            status: 'Sin empezar',
            estimate: 4.0,
            description:
                'Armar diagrama de las 7 capas del modelo OSI con ejemplos de protocolos reales.',
            days: d({
              'Martes': 0.0,
              'Miércoles': 0.0,
              'Jueves': 2.0,
              'Viernes': 1.0,
            }),
          ),
          _SprintTask(
            member: 'Ana • INF-360',
            task: 'Revisión de ejercicios',
            priority: 'baja',
            status: 'Pendiente',
            estimate: 2.0,
            description:
                'Validar respuestas de la guía práctica antes de subirla al grupo.',
            days: d({
              'Martes': 0.0,
              'Miércoles': 0.0,
              'Jueves': 0.0,
              'Viernes': 1.0,
            }),
          ),
          _SprintTask(
            member: 'Tú • INF-360',
            task: 'Setup Drift FTS5',
            priority: 'alta',
            status: 'En proceso',
            estimate: 6.0,
            description:
                'Configurar búsqueda full-text con FTS5 en Drift y cubrir migraciones locales.',
            days: d({
              'Martes': 2.0,
              'Miércoles': 2.0,
              'Jueves': 1.0,
              'Viernes': 0.0,
            }),
          ),
        ],
      ),
      _Sprint(
        name: 'Sprint 2',
        goal: 'Foco backend y pull requests pendientes.',
        start: sprint2Dates.first,
        end: sprint2Dates.last,
        days: names,
        dayDates: sprint2Dates,
        tasks: [
          _SprintTask(
            member: 'Tú • INF-360',
            task: 'Endpoint POST /notes',
            priority: 'alta',
            status: 'Sin empezar',
            estimate: 4.0,
            days: d({
              'Martes': 0.0,
              'Miércoles': 0.0,
              'Jueves': 0.0,
              'Viernes': 0.0,
            }),
          ),
          _SprintTask(
            member: 'Ana • INF-360',
            task: 'QA de login Google',
            priority: 'media',
            status: 'En proceso',
            estimate: 3.0,
            days: d({
              'Martes': 1.0,
              'Miércoles': 0.5,
              'Jueves': 0.0,
              'Viernes': 0.0,
            }),
          ),
        ],
      ),
      _Sprint(
        name: 'Sprint 3',
        goal: 'Reservado.',
        start: sprint3Dates.first,
        end: sprint3Dates.last,
        days: names,
        dayDates: sprint3Dates,
        tasks: [],
      ),
    ];
  }

  _Sprint get _sprint {
    if (_isRealGroup) return _realSprintView ?? _emptyRealSprint();
    return _sprints[_activeSprint];
  }

  // Carcasa vacía para grupo real sin tareas: misma estructura, sin filas.
  _Sprint _emptyRealSprint() {
    final sheets = _realSheets;
    final sheet = sheets.isNotEmpty
        ? sheets[_realSheetIndex.clamp(0, sheets.length - 1)]
        : null;
    final days = _realDayNames(sheet);
    final isoByDay = _realDayIso(sheet);
    return _Sprint(
      name: sheet?.name ?? 'Hoja de sprint',
      goal: '',
      start: _fmtDateLabel(sheet?.periodStart),
      end: _fmtDateLabel(sheet?.periodEnd),
      days: days,
      dayDates: [
        for (final iso in isoByDay)
          () {
            final d = DateTime.tryParse(iso);
            if (d == null) return '';
            return '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}';
          }(),
      ],
      dayIsoDates: isoByDay,
      tasks: const [],
    );
  }

  /// true cuando la tabla muestra datos del backend (incluye grupo vacío:
  /// la carcasa real siempre se muestra para grupo real sin error).
  bool get _usingRealTable => _isRealGroup && _realError == null;

  /// Miembros visibles en la tabla: respeta los integrantes elegidos para el
  /// sprint activo (las tareas de integrantes desmarcados se ocultan, no se
  /// borran). Si no hay selección explícita, muestra todos los miembros del
  /// grupo (o responsables de tareas).
  List<String> get _members {
    if (_usingRealTable) {
      final sheet = _activeSheet;
      if (sheet == null) return const [];
      final savedIds = _sheetMemberIds[sheet.id];
      final names = <String>[];
      void addName(String name) {
        if (name.trim().isNotEmpty && !names.contains(name)) names.add(name);
      }

      if (savedIds != null && savedIds.isNotEmpty) {
        for (final id in savedIds) {
          if (_memberById.containsKey(id)) addName(_memberById[id]!.displayLabel);
        }
        for (final t in _sprint.tasks) {
          if (t.assigneeId != null && savedIds.contains(t.assigneeId)) {
            addName(t.member);
          }
        }
        return names;
      }

      for (final m in _memberById.values) {
        addName(m.displayLabel);
      }
      for (final t in _sprint.tasks) {
        addName(t.member);
      }
      return names;
    }
    return _previewSprintMembers[_activeSprint] ?? _previewMembers;
  }

  /// Tareas visibles de la hoja respetando los integrantes seleccionados.
  List<_SprintTask> get _visibleTasks {
    final allowed = _members.toSet();
    if (_usingRealTable) {
      final sheet = _activeSheet;
      if (sheet == null) return const [];
      final savedIds = _sheetMemberIds[sheet.id];
      if (savedIds != null && savedIds.isNotEmpty) {
        return [
          for (final t in _sprint.tasks)
            if (t.assigneeId != null && savedIds.contains(t.assigneeId)) t,
        ];
      }
      return _sprint.tasks;
    }
    if (allowed.isEmpty) return const [];
    return [
      for (final t in _sprint.tasks)
        if (allowed.contains(t.member)) t,
    ];
  }

  List<String> get _days => _sprint.days;
  List<String> get _dayKeys => _usingRealTable ? _sprint.dayIsoDates : _days;
  List<String> get _dayDates => _sprint.dayDates;
  List<_SprintTask> get _tasks => _visibleTasks;

  double get totalEst => _tasks.fold(0.0, (s, t) => s + t.estimate);
  double get totalUsed => _tasks.fold(0.0, (s, t) => s + t.used);
  double get totalRemaining => _tasks.fold(0.0, (s, t) => s + t.remaining);
  double get totalExceeded => _tasks.fold(0.0, (s, t) => s + t.exceeded);
  double get progressPercent {
    if (totalEst == 0) return 0;
    return (totalUsed / totalEst * 100).clamp(0.0, 100.0);
  }

  Color _statusColor(String s) => _statusChipColor(s);

  // -------------------------------------------------------------------------
  // ACCIONES
  // -------------------------------------------------------------------------

  Future<void> _showNewSprintDialog({bool edit = false}) async {
    final current = edit ? _sprints[_activeSprint] : null;
    final taskCounts = <String, int>{};
    if (current != null) {
      for (final task in current.tasks) {
        taskCounts[task.member] = (taskCounts[task.member] ?? 0) + 1;
      }
    }
    final result = await showNeobrutalistDialog<SprintDraft>(
      context: context,
      dialog: SprintEditorDialog(
        suggestedName: current?.name ?? 'Sprint ${_sprints.length + 1}',
        initialStart: current != null ? _parseDayDate(current.start) : null,
        initialEnd: current != null ? _parseDayDate(current.end) : null,
        sheet: current != null
            ? SprintSheetInfo(
                id: 'preview-$_activeSprint',
                name: current.name,
                periodStart: _parseDayDate(current.start) != null
                    ? _iso(_parseDayDate(current.start)!)
                    : null,
                periodEnd: _parseDayDate(current.end) != null
                    ? _iso(_parseDayDate(current.end)!)
                    : null,
              )
            : null,
        availableMembers: [
          for (final member in _previewMembers)
            SprintMemberOption(
              id: member,
              label: member,
              taskCount: taskCounts[member] ?? 0,
            ),
        ],
        initialMemberIds: _previewSprintMembers[_activeSprint],
      ),
    );
    if (result == null || !mounted) return;

    final start = DateTime.tryParse(result.start);
    final end = DateTime.tryParse(result.end);
    setState(() {
      if (edit && current != null) {
        current.name = result.name;
        if (start != null) current.start = _fmt(start);
        if (end != null) current.end = _fmt(end);
        _previewSprintMembers[_activeSprint] = List<String>.from(
          result.memberIds,
        );
      } else {
        final index = _sprints.length;
        final dates = _weekDatesForSprint(index);
        _sprints.add(
          _Sprint(
            name: result.name,
            goal: 'Nuevo sprint.',
            start: start != null ? _fmt(start) : dates.first,
            end: end != null ? _fmt(end) : dates.last,
            days: List.of(_sprint.days),
            dayDates: dates,
            tasks: [],
          ),
        );
        _previewSprintMembers[index] = List<String>.from(result.memberIds);
        _activeSprint = index;
      }
    });
  }

  Future<void> _showAddTaskDialog({String? member}) async {
    // En tabla real se crea por backend con selector de miembros.
    // Un solo botón NUEVA TAREA arriba; sin + por usuario.
    if (_isRealGroup) {
      GroupMember? preselect;
      if (member != null) {
        for (final m in _memberById.values) {
          if (m.displayLabel == member) preselect = m;
        }
      }
      await _createRealTask(preselect);
      return;
    }
    final result = await showNeobrutalistDialog<_TaskDraft>(
      context: context,
      dialog: _NewTaskDialog(members: _members, initialMember: member),
    );
    if (result == null || !mounted) return;

    setState(() {
      _tasks.add(
        _SprintTask(
          member: result.member,
          task: result.task,
          priority: result.priority,
          status: result.status,
          estimate: result.estimate,
          description: result.description,
          days: {for (final day in _days) day: 0.0},
        ),
      );
    });
  }

  Future<void> _showImputeHours(_SprintTask task, String day) async {
    // En fila real se imputa por backend con la fecha ISO de la columna.
    if (_usingRealTable && task.isReal) {
      await _imputeRealHours(task, day);
      return;
    }
    final current = task.days[day] ?? 0.0;
    final value = await showNeobrutalistDialog<double>(
      context: context,
      dialog: _ImputeHoursDialog(
        taskTitle: task.task,
        day: day,
        initial: current,
        estimate: task.estimate,
      ),
    );
    if (value == null || !mounted) return;

    setState(() {
      task.days[day] = value.clamp(0.0, 999.0);
    });
  }

  /// Imputa horas reales en la fecha ISO de la columna.
  Future<void> _imputeRealHours(_SprintTask task, String day) async {
    final iso = day;
    if (iso.isEmpty) {
      showAppErrorDialog(
        context,
        message: 'No se pudo determinar la fecha de la columna.',
      );
      return;
    }
    final current = task.days[day] ?? 0.0;
    final value = await showNeobrutalistDialog<double>(
      context: context,
      dialog: _ImputeHoursDialog(
        taskTitle: task.task,
        day: day,
        initial: current,
        estimate: task.estimate,
      ),
    );
    if (value == null || !mounted) return;
    try {
      await _social.logHours(
        taskId: task.backendId!,
        logDate: iso,
        hours: value,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Horas registradas.',
            style: TextStyle(
              color: AppColors.onPrimary,
              fontWeight: FontWeight.w700,
            ),
          ),
          backgroundColor: AppColors.border,
        ),
      );
      await _loadReal(silent: true);
    } on SocialApiException catch (e) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        message: _sprintErrorText(e, 'No se pudieron registrar las horas.'),
      );
    }
  }

  void _changeTaskStatus(_SprintTask task, String status) {
    // En fila real persiste por PATCH (etiqueta -> código backend).
    if (_usingRealTable && task.isReal) {
      _patchTableRow(task, status: _sprintStatusBackend(status));
      return;
    }
    setState(() => task.status = status);
  }

  void _changeTaskPriority(_SprintTask task, String priority) {
    // En fila real persiste por PATCH (minúsculas: alta|media|baja).
    if (_usingRealTable && task.isReal) {
      _patchTableRow(task, priority: priority.toLowerCase());
      return;
    }
    setState(() => task.priority = priority);
  }

  /// PATCH parcial de una fila real + recarga.
  Future<void> _patchTableRow(
    _SprintTask task, {
    String? title,
    String? assignedTo,
    String? priority,
    String? status,
  }) async {
    try {
      await _social.updateSprintTask(
        groupId: widget.groupId!.trim(),
        taskId: task.backendId!,
        title: title,
        assignedTo: assignedTo,
        priority: priority,
        status: status,
      );
      if (!mounted) return;
      await _loadReal(silent: true);
    } on SocialApiException catch (e) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        message: _sprintErrorText(e, 'No se pudo actualizar la tarea.'),
      );
      await _loadReal(silent: true);
    }
  }

  // -------------------------------------------------------------------------
  // BUILD
  // -------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    // Todos los grupos muestran la misma carcasa: con datos o vacía con
    // mensaje integrado. Sin cabecera blanca duplicada cuando vive dentro
    // de la barra del grupo.
    final showRichTable =
        !_isRealGroup || (_isRealGroup && !_loadingReal && _realError == null);
    // Solo estados que necesitan panel: sin grupo, carga o error.
    final showPanel = !_isRealGroup || _loadingReal || _realError != null;
    final pagePadding = context.isCompact
        ? const EdgeInsets.all(AppDimens.spaceMd)
        : const EdgeInsets.all(AppDimens.spaceLg);
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: SingleChildScrollView(
        scrollDirection: Axis.vertical,
        padding: pagePadding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (showPanel) _buildRealPanel(),
            if (showRichTable) ...[
              if (showPanel) const SizedBox(height: 12),
              if (!hasGroupToolbar) ...[
                _buildHeader(),
                const SizedBox(height: 12),
              ],
              _buildSprintTable(),
              // Leyenda de estados solo en vista previa: en grupo real el
              // estado ya se ve y edita por fila (no es filtro ni botón).
              if (!_isRealGroup) ...[
                const SizedBox(height: 12),
                _buildLegendBar(),
                const SizedBox(height: 8),
                Text(
                  'Vista previa local: datos de ejemplo.',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: AppColors.mutedStrong,
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  // Panel mínimo: sin grupo, carga o error. En modo real con datos o vacío
  // no se muestra (la carcasa rica + su mensaje integrado bastan).
  Widget _buildRealPanel() {
    if (!_isRealGroup) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.surface,
          border: Border.all(
            color: AppColors.outline,
            width: AppDimens.borderWidth,
          ),
          borderRadius: BorderRadius.circular(AppDimens.radius),
        ),
        child: Text(
          'Selecciona un grupo para ver su hoja de sprint.',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: AppColors.mutedStrong,
          ),
        ),
      );
    }
    if (_loadingReal) {
      return const Center(
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    return Text(
      'No se pudo cargar la hoja de sprint.',
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w700,
        color: AppColors.error,
      ),
    );
  }

  // -------------------------------------------------------------------------
  // CABECERA Y CONTROLES
  // -------------------------------------------------------------------------

  static const List<String> _monthAbbr = [
    'ENE',
    'FEB',
    'MAR',
    'ABR',
    'MAY',
    'JUN',
    'JUL',
    'AGO',
    'SEP',
    'OCT',
    'NOV',
    'DIC',
  ];

  // Columnas fijas de la planilla (los días se suman aparte).
  static const double _taskColWidth = 300;
  static const double _priorityColWidth = 100;
  static const double _statusColWidth = 130;
  static const double _hoursColWidth = 90;
  static const double _usedColWidth = 110;
  static const double _remainingColWidth = 120;
  static const double _dayColWidth = 90;
  static const double _fixedColsWidth =
      _taskColWidth +
      _priorityColWidth +
      _statusColWidth +
      _hoursColWidth +
      _usedColWidth +
      _remainingColWidth;

  /// Ancho máximo de una columna de día al repartir espacio sobrante.
  static const double _dayColMaxWidth = 190;

  /// Anchos resueltos en cada build: la hoja llena la tarjeta cuando hay
  /// pocos días y se desplaza en horizontal cuando hay muchos.
  double _tableWidth = 1200;

  /// Parte de la hoja que se ve sin desplazarla.
  double _visibleWidth = 1200;
  double _taskColumnWidth = _taskColWidth;
  double _dayColumnWidth = _dayColWidth;

  void _layoutTable(double availableWidth) {
    final days = _days.length;
    // El contenedor dibuja un borde de 2 px por lado.
    final innerWidth = math.max(0.0, availableWidth - 4);
    _visibleWidth = innerWidth;
    final baseWidth = _fixedColsWidth + _dayColWidth * days;
    _tableWidth = math.max(innerWidth, baseWidth);
    var extra = math.max(0.0, _tableWidth - baseWidth);
    var dayWidth = _dayColWidth;
    if (days > 0 && extra > 0) {
      // Reparte el sobrante entre los días sin deformarlos en exceso.
      final perDay = math.min(extra / days, _dayColMaxWidth - _dayColWidth);
      dayWidth += perDay;
      extra -= perDay * days;
    }
    _dayColumnWidth = dayWidth;
    // El resto (pocos días o ninguno) lo absorbe la columna de tareas.
    _taskColumnWidth = _taskColWidth + extra;
  }

  /// Acepta ISO (`2026-10-05`) o el formato corto de la tabla (`05/10/26`).
  static DateTime? _parseDayDate(String? raw) {
    final text = raw?.trim() ?? '';
    if (text.isEmpty) return null;
    final iso = DateTime.tryParse(text);
    if (iso != null) return DateTime(iso.year, iso.month, iso.day);
    final parts = text.split('/');
    if (parts.length < 2) return null;
    final day = int.tryParse(parts[0]);
    final month = int.tryParse(parts[1]);
    if (day == null ||
        month == null ||
        day < 1 ||
        day > 31 ||
        month < 1 ||
        month > 12) {
      return null;
    }
    var year = DateTime.now().year;
    if (parts.length >= 3) {
      final parsed = int.tryParse(parts[2]);
      if (parsed != null) year = parsed < 100 ? 2000 + parsed : parsed;
    }
    return DateTime(year, month, day);
  }

  DateTime? get _sprintStartDate => _parseDayDate(_sprint.start);
  DateTime? get _sprintEndDate => _parseDayDate(_sprint.end);

  String _dayTitle(int index) {
    final raw = index < _days.length ? _days[index].trim() : '';
    if (raw.isEmpty) return '';
    return _capitalized(raw.substring(0, math.min(3, raw.length)));
  }

  String _daySubtitle(int index) {
    final iso = index < _sprint.dayIsoDates.length
        ? _sprint.dayIsoDates[index]
        : null;
    final fallback = index < _sprint.dayDates.length
        ? _sprint.dayDates[index]
        : null;
    final date = _parseDayDate(iso ?? fallback);
    if (date == null) return fallback ?? '';
    final day = date.day.toString().padLeft(2, '0');
    return '$day ${_monthAbbr[date.month - 1]}';
  }

  /// «05–12 OCT 2026» o «28 SEP – 02 OCT 2026» si cruza de mes.
  String _rangeLabel() {
    final start = _sprintStartDate;
    final end = _sprintEndDate;
    if (start == null || end == null) {
      final rawStart = _sprint.start.trim();
      final rawEnd = _sprint.end.trim();
      if ((rawStart.isEmpty || rawStart == '—') &&
          (rawEnd.isEmpty || rawEnd == '—')) {
        return 'SIN FECHAS';
      }
      return '$rawStart – $rawEnd';
    }
    final startMonth = _monthAbbr[start.month - 1];
    final endMonth = _monthAbbr[end.month - 1];
    if (start.year == end.year && start.month == end.month) {
      return '${start.day}–${end.day} $endMonth ${end.year}';
    }
    if (start.year == end.year) {
      return '${start.day} $startMonth – ${end.day} $endMonth ${end.year}';
    }
    return '${start.day} $startMonth ${start.year} – '
        '${end.day} $endMonth ${end.year}';
  }

  /// «EN CURSO» / «PRÓXIMO» / «FINALIZADO» según la fecha de hoy.
  String _sprintPhase() {
    final start = _sprintStartDate;
    final end = _sprintEndDate;
    if (start == null || end == null) return 'SIN FECHAS';
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    if (today.isAfter(end)) return 'FINALIZADO';
    if (today.isBefore(start)) return 'PRÓXIMO';
    return 'EN CURSO';
  }

  /// Grosor de las líneas internas de la planilla: nítidas de 1 px en modo
  /// UCT (fiel a `hoja-sprint.html`) y de 1.5 px en modo neobrutalista.
  double get _gridLineWidth => AppThemeController.isUct ? 1.0 : 1.5;

  /// Fondo sutil para columnas de fin de semana en la cabecera amarilla.
  Color get _weekendHeaderBg => Color.alphaBlend(
    AppColors.surface.withValues(alpha: 0.55),
    AppColors.accentYellow,
  );

  /// Fondo sutil para columnas de fin de semana en el cuerpo de la tabla.
  Color get _weekendCellBg => AppColors.bg;

  bool _isWeekendDay(int index) {
    final iso = index < _sprint.dayIsoDates.length
        ? _sprint.dayIsoDates[index]
        : null;
    final fallback = index < _sprint.dayDates.length
        ? _sprint.dayDates[index]
        : null;
    final parsed = _parseDayDate(iso ?? fallback);
    if (parsed != null) {
      return parsed.weekday == DateTime.saturday ||
          parsed.weekday == DateTime.sunday;
    }
    final label = index < _days.length ? _days[index].toLowerCase() : '';
    return label.startsWith('sáb') ||
        label.startsWith('sab') ||
        label.startsWith('dom');
  }

  /// Rango corto «dd/MM/yy → dd/MM/yy» para las filas del selector de sprint.
  String _sheetRangeShort(SprintSheetInfo sheet) {
    final start = _fmtDateLabel(sheet.periodStart);
    final end = _fmtDateLabel(sheet.periodEnd);
    if (start == '—' && end == '—') return 'Sin fechas';
    return '$start → $end';
  }

  Color _sprintPhaseColor(String phase) {
    switch (phase) {
      case 'EN CURSO':
        return AppColors.successTint;
      case 'PRÓXIMO':
        return AppColors.surface;
      default:
        return AppColors.surfaceLow;
    }
  }

  Widget _buildHeader() {
    final title = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'HOJA DE SPRINT',
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.w900,
            color: AppColors.text,
            letterSpacing: -0.6,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          'Consulta las tareas del equipo y las horas registradas cada día.',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: AppColors.mutedStrong,
          ),
        ),
      ],
    );
    if (!_isRealGroup) return title;
    final permissionSwitch = GroupPermissionSwitch(
      groupId: widget.groupId,
      permission: GroupPermission.editKanban,
      label: 'TODOS PUEDEN MODIFICAR',
      service: widget._serviceOverride,
    );
    if (context.isCompact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [title, const SizedBox(height: 8), permissionSwitch],
      );
    }
    return Row(
      children: [
        Expanded(child: title),
        // Solo admins: habilita a todos los miembros a modificar el sprint.
        Flexible(child: permissionSwitch),
      ],
    );
  }

  /// Banda 1 (`.barra` en `hoja-sprint.html`): fondo amarillo con selector
  /// de sprint, fechas/estado/edición rápida y acciones del sprint.
  Widget _buildControls() {
    final phase = _sprintPhase();
    final dayCount = _days.length;
    final rangeText = '${_rangeLabel()} · $dayCount '
        '${dayCount == 1 ? 'día' : 'días'}';
    final left = <Widget>[
      if (!_usingRealTable) ...[
        NeobrutalistIconButton(
          icon: Icons.chevron_left_rounded,
          tooltip: 'Sprint anterior',
          size: 36,
          iconSize: 18,
          onPressed: _activeSprint > 0
              ? () => setState(() => _activeSprint--)
              : null,
        ),
      ],
      _buildSprintSelectorCard(),
      if (!_usingRealTable) ...[
        NeobrutalistIconButton(
          icon: Icons.chevron_right_rounded,
          tooltip: 'Sprint siguiente',
          size: 36,
          iconSize: 18,
          onPressed: _activeSprint < _sprints.length - 1
              ? () => setState(() => _activeSprint++)
              : null,
        ),
      ],
      _buildRangeCluster(rangeText, phase),
    ];

    final actions = <Widget>[
      NeobrutalistButton(
        label: 'VER GRÁFICO BURNDOWN',
        icon: Icons.show_chart_rounded,
        variant: NeobrutalistButtonVariant.secondary,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        onPressed: _showBurndownDialog,
      ),
      if (_usingRealTable) ...[
        NeobrutalistButton(
          key: const ValueKey('sprint-excel-button'),
          label: 'EXCEL',
          leading: const _ExcelFileIcon(size: 17),
          variant: NeobrutalistButtonVariant.secondary,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          onPressed: _showExcelDialog,
        ),
        if (_activeSheet != null) _buildManageMenu(),
      ],
    ];

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: context.isCompact ? 12 : 20,
        vertical: 14,
      ),
      decoration: BoxDecoration(
        color: AppColors.accentYellow,
        border: Border(
          bottom: BorderSide(
            color: AppColors.outline,
            width: AppDimens.borderWidth,
          ),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final stacked = context.isCompact || constraints.maxWidth < 1040;
          if (stacked) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: left,
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: actions,
                ),
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Wrap(
                  spacing: 20,
                  runSpacing: 10,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: left,
                ),
              ),
              const SizedBox(width: 12),
              Flexible(
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: actions,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// Bloque `.fechas` de la barra amarilla: rango + duración, chip de fase y
  /// acceso directo para editar el sprint activo.
  Widget _buildRangeCluster(String rangeText, String phase) {
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.date_range_rounded,
              size: 15,
              color: AppColors.onAccent,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                rangeText,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  color: AppColors.onAccent,
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                ),
              ),
            ),
          ],
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: _sprintPhaseColor(phase),
            border: Border.all(color: AppColors.outline, width: 1.5),
            borderRadius: BorderRadius.circular(AppDimens.radiusChip),
            boxShadow: AppShadows.badge,
          ),
          child: Text(
            phase,
            style: TextStyle(
              fontSize: 9.5,
              fontWeight: FontWeight.w900,
              color: AppColors.text,
              letterSpacing: 0.5,
            ),
          ),
        ),
        if (!_usingRealTable || _activeSheet != null)
          Tooltip(
            message: 'Editar sprint',
            child: ClickCursor(
              child: InkWell(
                onTap: () => _usingRealTable
                    ? _manageSprint(edit: true)
                    : _showNewSprintDialog(edit: true),
                borderRadius: BorderRadius.circular(AppDimens.radius),
                child: Container(
                  width: 32,
                  height: 32,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: AppColors.surface.withValues(alpha: 0.35),
                    border: Border.all(
                      color: AppColors.onAccent.withValues(alpha: 0.35),
                      width: 1.5,
                    ),
                    borderRadius: BorderRadius.circular(AppDimens.radius),
                  ),
                  child: Icon(
                    Icons.edit_outlined,
                    size: 16,
                    color: AppColors.onAccent,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// Combobox de sprint (`.sel` + `.menu` en `hoja-sprint.html`): integrado
  /// sobre la barra amarilla con menú desplegable tematizado, fechas por
  /// sprint, check de selección y único punto para crear sprint.
  Widget _buildSprintSelectorCard() {
    final sheets = _realSheets;
    final emptyReal = _usingRealTable && sheets.isEmpty;
    final index = emptyReal
        ? 0
        : (_usingRealTable
              ? (_realSheetIndex < sheets.length
                    ? _realSheetIndex
                    : sheets.length - 1)
              : _activeSprint);
    final total = emptyReal
        ? 0
        : (_usingRealTable ? sheets.length : _sprints.length);
    final name = emptyReal
        ? 'SIN SPRINTS CONFIGURADOS'
        : (_usingRealTable ? sheets[index].name : _sprints[index].name)
              .toUpperCase();
    final counter = emptyReal ? 'SPRINTS 0/0' : 'SPRINT ${index + 1}/$total';

    final trigger = _SprintSelectorTrigger(counter: counter, title: name);

    return PopupMenuButton<int>(
      key: _usingRealTable
          ? const ValueKey('real-sprint-selector')
          : const ValueKey('preview-sprint-selector'),
      tooltip: 'Cambiar de sprint',
      initialValue: emptyReal ? null : index,
      elevation: 0,
      color: AppColors.surface,
      surfaceTintColor: Colors.transparent,
      menuPadding: EdgeInsets.zero,
      shape: neobrutalistPopupMenuShape(),
      position: PopupMenuPosition.under,
      offset: const Offset(0, 8),
      constraints: const BoxConstraints(minWidth: 270, maxWidth: 360),
      onSelected: (value) {
        if (value == -1) {
          if (_usingRealTable) {
            _manageSprint();
          } else {
            _showNewSprintDialog();
          }
          return;
        }
        setState(() {
          if (_usingRealTable) {
            _realSheetIndex = value;
          } else {
            _activeSprint = value;
          }
        });
      },
      itemBuilder: (context) => [
        for (var i = 0; i < total; i++)
          PopupMenuItem<int>(
            value: i,
            padding: EdgeInsets.zero,
            child: NeobrutalistPopupRow(
              label: _usingRealTable ? sheets[i].name : _sprints[i].name,
              subtitle: _usingRealTable
                  ? _sheetRangeShort(sheets[i])
                  : '${_sprints[i].start} → ${_sprints[i].end}',
              selected: i == index,
              showDivider: true,
            ),
          ),
        PopupMenuItem<int>(
          key: const ValueKey('create-sprint-option'),
          value: -1,
          padding: EdgeInsets.zero,
          child: NeobrutalistPopupRow(
            label: 'Crear sprint',
            icon: Icons.add_rounded,
            color: AppColors.primary,
          ),
        ),
      ],
      child: trigger,
    );
  }

  /// Menú de 3 puntos: solo editar y eliminar sprint.
  Widget _buildManageMenu() {
    return PopupMenuButton<_SprintSheetAction>(
      key: const ValueKey('manage-sprint-actions'),
      tooltip: 'Gestionar sprint',
      enabled: !_loadingReal,
      elevation: 0,
      color: AppColors.surface,
      surfaceTintColor: Colors.transparent,
      menuPadding: EdgeInsets.zero,
      shape: neobrutalistPopupMenuShape(),
      position: PopupMenuPosition.under,
      offset: const Offset(0, 8),
      constraints: const BoxConstraints(minWidth: 220, maxWidth: 280),
      onSelected: (action) {
        switch (action) {
          case _SprintSheetAction.edit:
            _manageSprint(edit: true);
            break;
          case _SprintSheetAction.delete:
            final sheet = _activeSheet;
            if (sheet != null) _deleteRealSheet(sheet);
            break;
        }
      },
      itemBuilder: (context) => [
        if (_activeSheet != null)
          PopupMenuItem<_SprintSheetAction>(
            value: _SprintSheetAction.edit,
            padding: EdgeInsets.zero,
            child: NeobrutalistPopupRow(
              label: 'EDITAR SPRINT',
              icon: Icons.edit_outlined,
              showDivider: _realSheets.length > 1,
            ),
          ),
        if (_activeSheet != null && _realSheets.length > 1)
          PopupMenuItem<_SprintSheetAction>(
            value: _SprintSheetAction.delete,
            padding: EdgeInsets.zero,
            child: NeobrutalistPopupRow(
              label: 'ELIMINAR SPRINT',
              icon: Icons.delete_outline_rounded,
              color: AppColors.errorDeep,
            ),
          ),
      ],
      child: MouseRegion(
        cursor: _loadingReal
            ? SystemMouseCursors.forbidden
            : SystemMouseCursors.click,
        child: Container(
          width: 40,
          height: 40,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: AppColors.surface,
            border: Border.all(
              color: AppColors.outline,
              width: AppDimens.borderWidth,
            ),
            borderRadius: BorderRadius.circular(AppDimens.radius),
            boxShadow: _loadingReal ? const <BoxShadow>[] : AppShadows.button,
          ),
          child: Icon(
            Icons.more_horiz_rounded,
            size: 20,
            color: AppColors.text,
          ),
        ),
      ),
    );
  }

  /// Pop-up de Excel (referencia `#dlgExcel` de `hoja-sprint.html`):
  /// ofrece importar tareas desde .xlsx/.csv o descargar la plantilla ejemplo.
  Future<void> _showExcelDialog() async {
    final canImport =
        !(_importingReal || _creatingReal || _loadingReal || _refreshingReal);
    final action = await showNeobrutalistDialog<String>(
      context: context,
      dialog: Builder(
        builder: (dialogContext) => NeobrutalistDialog(
          title: 'EXCEL',
          maxWidth: 480,
          cancelLabel: 'Cerrar',
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _ExcelOptionCard(
                key: const ValueKey('import-sprint-tasks'),
                icon: Icons.upload_file_rounded,
                title: _importingReal ? 'Importando...' : 'Importar tareas',
                subtitle: 'Sube un archivo .xlsx o .csv con el formato de ejemplo',
                enabled: canImport,
                onTap: () => Navigator.of(dialogContext).pop('import'),
              ),
              const SizedBox(height: AppDimens.spaceMd),
              _ExcelOptionCard(
                key: const ValueKey('download-sprint-template'),
                icon: Icons.download_rounded,
                title: 'Descargar plantilla de ejemplo',
                subtitle: 'Úsala como base para preparar la importación',
                enabled: !_downloadingTemplate,
                onTap: () => Navigator.of(dialogContext).pop('download'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'import') {
      await _importRealTasks();
    } else if (action == 'download') {
      await _downloadTemplate();
    }
  }

  /// Banda 2 (`.barra2` en `hoja-sprint.html`): resumen de horas con números
  /// tabulares + encabezado compacto de la tabla y progreso del sprint.
  Widget _buildSummaryBar() {
    final taskCount = _tasks.length;
    final memberCount = _tasks.map((t) => t.member).toSet().length;
    final summary =
        '$taskCount ${taskCount == 1 ? 'TAREA' : 'TAREAS'} · '
        '$memberCount ${memberCount == 1 ? 'INTEGRANTE' : 'INTEGRANTES'}';
    final pct = progressPercent.round();

    final stats = NeobrutalistTileGrid(
      runSpacing: 10,
      children: [
        _SummaryStatTile(
          label: 'HORAS ASIGNADAS',
          value: formatBurndownHours(totalEst),
          bg: AppColors.surfaceLow,
          labelColor: AppColors.mutedStrong,
          valueColor: AppColors.text,
        ),
        _SummaryStatTile(
          label: 'HORAS USADAS',
          value: formatBurndownHours(totalUsed),
          bg: AppColors.infoTint,
          labelColor: AppColors.infoInk,
          valueColor: AppColors.text,
        ),
        _SummaryStatTile(
          label: 'HORAS RESTANTES',
          value: totalExceeded > 0
              ? '0h restantes · ${formatBurndownHours(totalExceeded)} excedidas'
              : '${formatBurndownHours(totalRemaining)} restantes',
          bg: totalExceeded > 0
              ? AppColors.errorTintSoft
              : AppColors.warningTint,
          labelColor: totalExceeded > 0
              ? AppColors.errorInk
              : AppColors.mutedStrong,
          valueColor: totalExceeded > 0 ? AppColors.errorDeep : AppColors.text,
        ),
      ],
    );

    Widget buildMeta({required bool alignEnd}) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: alignEnd
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 4,
            alignment: alignEnd ? WrapAlignment.end : WrapAlignment.start,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'REGISTRO DE TAREAS',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.5,
                  color: AppColors.text,
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: AppColors.surfaceLow,
                  border: Border.all(color: AppColors.outline, width: 1),
                  borderRadius: BorderRadius.circular(AppDimens.radiusChip),
                ),
                child: Text(
                  summary,
                  style: TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 0.4,
                    color: AppColors.mutedStrong,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: context.isCompact ? 160 : 180,
                child: Stack(
                  children: [
                    Container(
                      height: 10,
                      decoration: BoxDecoration(
                        color: AppColors.track,
                        border: Border.all(color: AppColors.outline, width: 1),
                      ),
                    ),
                    FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: (progressPercent / 100).clamp(0.0, 1.0),
                      child: Container(
                        height: 10,
                        color: totalExceeded > 0
                            ? AppColors.error
                            : AppColors.accentYellow,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '$pct%',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w900,
                  color: AppColors.text,
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                ),
              ),
            ],
          ),
        ],
      );
    }

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: context.isCompact ? 12 : 20,
        vertical: 14,
      ),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border(
          bottom: BorderSide(
            color: AppColors.outline,
            width: AppDimens.borderWidth,
          ),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final stacked = context.isCompact || constraints.maxWidth < 960;
          if (stacked) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                stats,
                const SizedBox(height: 12),
                buildMeta(alignEnd: false),
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(child: stats),
              const SizedBox(width: 16),
              Flexible(child: buildMeta(alignEnd: true)),
            ],
          );
        },
      ),
    );
  }

  void _showBurndownDialog() {
    final chart = SprintBurndownChart(
      dayLabels: _dayDates,
      cumulativeUsed: _cumulativeUsedByDay(),
      remainingByDay: burndownRemainingByDay(
        estimates: [for (final t in _tasks) t.estimate],
        dailyHours: [
          for (final t in _tasks) [for (final d in _dayKeys) t.days[d] ?? 0.0],
        ],
        dayCount: _dayKeys.length,
      ),
      totalEstimate: totalEst,
      sprintName: _sprint.name,
      goal: _sprint.goal,
      totalUsed: totalUsed,
      totalRemaining: totalRemaining,
      progressPercent: progressPercent,
      members: computeMemberHours([
        for (final t in _tasks)
          BurndownTaskInput(
            memberKey: t.assigneeId ?? t.member,
            memberName: t.member,
            estimate: t.estimate,
            registered: t.used,
          ),
      ]),
    );

    showNeobrutalistDialog<void>(
      context: context,
      insetPadding: const EdgeInsets.all(16),
      dialog: Builder(
        builder: (dialogContext) => NeobrutalistDialog(
          title: 'GRÁFICO BURNDOWN',
          maxWidth: 820,
          onClose: () => Navigator.of(dialogContext).pop(),
          actions: [
            NeobrutalistButton(
              label: 'CERRAR',
              icon: Icons.close_rounded,
              variant: NeobrutalistButtonVariant.secondary,
              onPressed: () => Navigator.of(dialogContext).pop(),
            ),
          ],
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              chart,
              // Sin leyenda en grupo real (redundante con la tabla).
              if (!_isRealGroup) ...[
                const SizedBox(height: 12),
                _buildLegendBar(),
              ],
            ],
          ),
        ),
      ),
    );
  }

  List<double> _cumulativeUsedByDay() {
    final result = <double>[];
    var acc = 0.0;
    for (final day in _dayKeys) {
      acc += _tasks.fold(0.0, (sum, t) => sum + (t.days[day] ?? 0.0));
      result.add(acc);
    }
    return result;
  }

  Widget _buildLegendBar() {
    return _LegendBar(
      items: [
        _LegendChip(color: _statusColor('En proceso'), label: 'En proceso'),
        _LegendChip(color: _statusColor('Sin empezar'), label: 'Sin empezar'),
        _LegendChip(color: _statusColor('Listo'), label: 'Listo'),
        _LegendChip(color: _statusColor('Pendiente'), label: 'Pendiente'),
      ],
    );
  }

  Widget _buildSprintTable() {
    final empty = _tasks.isEmpty;
    final grouped = <String, List<_SprintTask>>{};
    for (final member in _members) {
      grouped[member] = _tasks.where((t) => t.member == member).toList();
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        _layoutTable(constraints.maxWidth);
        return Container(
          width: double.infinity,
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
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildControls(),
              _buildSummaryBar(),
              if (_refreshingReal)
                LinearProgressIndicator(
                  minHeight: 3,
                  color: AppColors.accentYellow,
                  backgroundColor: AppColors.surfaceLow,
                ),
              if (empty && grouped.isEmpty)
                _buildEmptyTableBody()
              else if (empty)
                _buildMembersWithoutTasksBody(grouped)
              else
                Scrollbar(
                  key: const ValueKey('sprint-date-scrollbar'),
                  controller: _tableScroll,
                  thumbVisibility: true,
                  trackVisibility: true,
                  scrollbarOrientation: ScrollbarOrientation.bottom,
                  child: ScrollConfiguration(
                    // Permite arrastrar en horizontal con mouse/trackpad en toda
                    // la hoja, no solo usando la barra inferior.
                    behavior: ScrollConfiguration.of(context).copyWith(
                      dragDevices: {
                        PointerDeviceKind.touch,
                        PointerDeviceKind.mouse,
                        PointerDeviceKind.trackpad,
                        PointerDeviceKind.stylus,
                        PointerDeviceKind.invertedStylus,
                      },
                    ),
                    child: SingleChildScrollView(
                      controller: _tableScroll,
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.only(bottom: 18),
                      child: SizedBox(
                        width: _tableWidth,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _buildTableHeaderRow(),
                            for (var i = 0; i < grouped.length; i++) ...[
                              _buildMemberRow(
                                grouped.keys.elementAt(i),
                                grouped.values.elementAt(i),
                                i,
                              ),
                              for (final task in grouped.values.elementAt(i)) ...[
                                _buildTaskRow(task),
                                if (_expandedTaskKeys.contains(
                                  _taskRowKey(task),
                                ))
                                  _buildTaskDescriptionRow(task),
                              ],
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  /// Sprint sin tareas pero con integrantes visibles: muestra cada fila de
  /// integrante con su botón «Agregar tarea» sin barra horizontal innecesaria.
  Widget _buildMembersWithoutTasksBody(Map<String, List<_SprintTask>> grouped) {
    final message = _isRealGroup && _realSheets.isEmpty
        ? 'Aún no hay sprints configurados.'
        : 'Aún no hay tareas en este sprint.';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 50,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          alignment: Alignment.centerLeft,
          decoration: BoxDecoration(
            color: AppColors.accentYellow,
            border: Border(
              bottom: BorderSide(
                color: AppColors.outline,
                width: _gridLineWidth,
              ),
            ),
          ),
          child: Text(
            'TAREA',
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w900,
              letterSpacing: 0.5,
              color: AppColors.onAccent,
            ),
          ),
        ),
        for (var i = 0; i < grouped.length; i++)
          _buildCompactMemberRow(
            grouped.keys.elementAt(i),
            grouped.values.elementAt(i),
            i,
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.inbox_outlined,
                size: 30,
                color: AppColors.mutedStrong,
              ),
              const SizedBox(height: 8),
              Text(
                message,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: AppColors.mutedStrong,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildCompactMemberRow(
    String member,
    List<_SprintTask> rows,
    int index,
  ) {
    final number = (index + 1).toString().padLeft(2, '0');
    return Container(
      constraints: const BoxConstraints(minHeight: 44),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        border: Border(
          bottom: BorderSide(color: AppColors.outline, width: _gridLineWidth),
        ),
      ),
      child: Wrap(
        spacing: 10,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _buildMemberIdentity(member, rows.length, number),
          _buildMemberAddTaskButton(member),
        ],
      ),
    );
  }

  /// Grupo vacío: misma tarjeta con el «+» junto a TAREA y mensaje centrado.
  Widget _buildEmptyTableBody() {
    final message = _isRealGroup && _realSheets.isEmpty
        ? 'Aún no hay sprints configurados.'
        : 'Aún no hay tareas en este sprint.';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 50,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: AppColors.accentYellow,
            border: Border(
              bottom: BorderSide(
                color: AppColors.outline,
                width: _gridLineWidth,
              ),
            ),
          ),
          child: Row(
            children: [
              Text(
                'TAREA',
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.5,
                  color: AppColors.onAccent,
                ),
              ),
              const SizedBox(width: 10),
              _buildAddTaskButton(),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 36),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.inbox_outlined,
                size: 32,
                color: AppColors.mutedStrong,
              ),
              const SizedBox(height: 8),
              Text(
                message,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: AppColors.mutedStrong,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// Único punto de alta de tareas: el «+» de la cabecera «TAREA».
  Widget _buildAddTaskButton() {
    final disabled =
        _isRealGroup &&
        (_creatingReal || _importingReal || _loadingReal || _refreshingReal);
    return NeobrutalistIconButton(
      key: const ValueKey('create-sprint-task'),
      icon: Icons.add_rounded,
      tooltip: _creatingReal ? 'Creando tarea...' : 'Agregar tarea',
      size: 28,
      iconSize: 16,
      variant: NeobrutalistButtonVariant.primary,
      onPressed: disabled
          ? null
          : () {
              if (_isRealGroup) {
                _createRealTask();
              } else {
                _showAddTaskDialog();
              }
            },
    );
  }

  Widget _buildTableHeaderRow() {
    return Container(
      height: 54,
      decoration: BoxDecoration(
        color: AppColors.accentYellow,
        border: Border(
          bottom: BorderSide(color: AppColors.outline, width: _gridLineWidth),
        ),
      ),
      child: Row(
        children: [
          SizedBox(
            width: _taskColumnWidth,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'TAREA',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 0.5,
                    color: AppColors.onAccent,
                  ),
                ),
              ),
            ),
          ),
          _buildFixedHeaderCell('PRIORIDAD', _priorityColWidth),
          _buildFixedHeaderCell('ESTADO', _statusColWidth),
          _buildFixedHeaderCell('HORAS', _hoursColWidth),
          _buildFixedHeaderCell('HORAS USADAS', _usedColWidth),
          _buildFixedHeaderCell('HORAS RESTANTES', _remainingColWidth),
          for (var i = 0; i < _days.length; i++) _buildDayHeaderCell(i),
        ],
      ),
    );
  }

  Widget _buildFixedHeaderCell(String label, double width) {
    return Container(
      width: width,
      height: 54,
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        border: Border(
          left: BorderSide(
            color: AppColors.outline.withValues(alpha: 0.6),
            width: _gridLineWidth,
          ),
        ),
      ),
      child: Text(
        label,
        textAlign: TextAlign.center,
        maxLines: 2,
        style: TextStyle(
          fontSize: 9.5,
          fontWeight: FontWeight.w900,
          letterSpacing: 0.4,
          color: AppColors.onAccent,
          height: 1.1,
        ),
      ),
    );
  }

  Widget _buildDayHeaderCell(int index) {
    final weekend = _isWeekendDay(index);
    return Container(
      width: _dayColumnWidth,
      height: 54,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: weekend ? _weekendHeaderBg : AppColors.accentYellow,
        border: Border(
          left: BorderSide(
            color: AppColors.outline.withValues(alpha: 0.6),
            width: _gridLineWidth,
          ),
        ),
      ),
      // La altura es fija: con texto ampliado el contenido se ajusta a ella.
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              _dayTitle(index),
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                color: AppColors.onAccent.withValues(alpha: 0.85),
              ),
            ),
            const SizedBox(height: 2),
            Text(
              _daySubtitle(index),
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w900,
                color: AppColors.onAccent,
                letterSpacing: 0.2,
                fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMemberIdentity(String member, int taskCount, String number) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: AppColors.surface,
            border: Border.all(
              color: AppColors.outline,
              width: _gridLineWidth,
            ),
            borderRadius: BorderRadius.circular(AppDimens.radius),
          ),
          child: Text(
            number,
            style: TextStyle(
              fontSize: 9.5,
              fontWeight: FontWeight.w900,
              color: AppColors.text,
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
            ),
          ),
        ),
        const SizedBox(width: 10),
        Flexible(
          child: Text(
            member,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w900,
              color: AppColors.text,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          '· $taskCount ${taskCount == 1 ? 'tarea' : 'tareas'}',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: AppColors.mutedStrong,
          ),
        ),
      ],
    );
  }

  Widget _buildMemberAddTaskButton(String member, {bool iconOnly = false}) {
    final disabled =
        _isRealGroup &&
        (_creatingReal || _importingReal || _loadingReal || _refreshingReal);
    final memberKey = _memberIdForDisplay(member) ?? member;
    return _MemberAddTaskButton(
      key: ValueKey('add-task-member-$memberKey'),
      tooltip: 'Agregar tarea a $member',
      iconOnly: iconOnly,
      onPressed: disabled ? null : () => _showAddTaskDialog(member: member),
    );
  }

  Widget _buildMemberRow(String member, List<_SprintTask> rows, int index) {
    final estimate = rows.fold(0.0, (sum, t) => sum + t.estimate);
    final used = rows.fold(0.0, (sum, t) => sum + t.used);
    final remaining = rows.fold(0.0, (sum, t) => sum + t.remaining);
    final exceeded = rows.fold(0.0, (sum, t) => sum + t.exceeded);
    final number = (index + 1).toString().padLeft(2, '0');
    return Container(
      height: 44,
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        border: Border(
          top: BorderSide(color: AppColors.outline, width: _gridLineWidth),
          bottom: BorderSide(color: AppColors.outline, width: _gridLineWidth),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: _taskColumnWidth + _priorityColWidth + _statusColWidth,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            alignment: Alignment.centerLeft,
            // Nombre y botón caben en la parte visible: en el celular el botón
            // quedaba cortado por el borde.
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: math.max(0.0, _visibleWidth - 28),
              ),
              child: Row(
                children: [
                  Flexible(
                    child: _buildMemberIdentity(member, rows.length, number),
                  ),
                  const SizedBox(width: 10),
                  _buildMemberAddTaskButton(
                    member,
                    iconOnly: context.isCompact,
                  ),
                ],
              ),
            ),
          ),
          _buildMemberStatCell(estimate, _hoursColWidth, AppColors.warningTint),
          _buildMemberStatCell(used, _usedColWidth, AppColors.infoTint),
          _buildMemberStatCell(
            remaining,
            _remainingColWidth,
            exceeded > 0 ? AppColors.errorTintSoft : AppColors.successTint,
            exceeded: exceeded,
          ),
          for (var i = 0; i < _days.length; i++)
            Container(
              width: _dayColumnWidth,
              decoration: BoxDecoration(
                color: _isWeekendDay(i) ? _weekendCellBg : null,
                border: Border(
                  left: BorderSide(
                    color: AppColors.outline,
                    width: _gridLineWidth,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildMemberStatCell(
    double value,
    double width,
    Color bg, {
    double exceeded = 0,
  }) {
    return Container(
      width: width,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bg,
        border: Border(
          left: BorderSide(color: AppColors.outline, width: _gridLineWidth),
        ),
      ),
      child: Text(
        exceeded > 0 ? '0h' : formatBurndownHours(value),
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w900,
          color: exceeded > 0 ? AppColors.errorDeep : AppColors.text,
          fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
        ),
      ),
    );
  }

  Widget _buildTaskRow(_SprintTask task) {
    final descKey = task.backendId ?? task.task;
    final rowKey = _taskRowKey(task);
    final expanded = _expandedTaskKeys.contains(rowKey);
    return _HoverableTaskRow(
      borderWidth: _gridLineWidth,
      child: Row(
        children: [
          SizedBox(
            width: _taskColumnWidth,
            child: Padding(
              padding: const EdgeInsets.only(left: 8, right: 6),
              child: Row(
                children: [
                  _TaskDescButton(
                    key: ValueKey('task-desc-$descKey'),
                    expanded: expanded,
                    taskTitle: task.task,
                    onPressed: () {
                      setState(() {
                        if (!_expandedTaskKeys.add(rowKey)) {
                          _expandedTaskKeys.remove(rowKey);
                        }
                      });
                    },
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: ClickCursor(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => _showTaskDetail(task),
                        child: _ExpandableTaskTitle(text: task.task),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  ClickCursor(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _showTaskDetail(task),
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(
                          Icons.more_vert_rounded,
                          size: 16,
                          color: AppColors.mutedStrong,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          _buildTaskCell(
            _priorityColWidth,
            _PriorityChip(
              priority: task.priority,
              onChanged: (value) => _changeTaskPriority(task, value),
            ),
          ),
          _buildTaskCell(
            _statusColWidth,
            _StatusChip(
              status: task.status,
              color: _statusColor(task.status),
              onChanged: (value) => _changeTaskStatus(task, value),
            ),
          ),
          _buildTaskCell(_hoursColWidth, _hoursText(task.estimate)),
          _buildTaskCell(_usedColWidth, _hoursText(task.used)),
          _buildTaskCell(_remainingColWidth, _remainingText(task)),
          for (var i = 0; i < _dayKeys.length; i++)
            SizedBox(
              width: _dayColumnWidth,
              child: Container(
                decoration: BoxDecoration(
                  border: Border(
                    left: BorderSide(
                      color: AppColors.outline,
                      width: _gridLineWidth,
                    ),
                  ),
                ),
                child: _DayCell(
                  value: task.days[_dayKeys[i]] ?? 0.0,
                  isWeekend: _isWeekendDay(i),
                  onTap: () => _showImputeHours(task, _dayKeys[i]),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildTaskCell(double width, Widget child) {
    return Container(
      width: width,
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        border: Border(
          left: BorderSide(color: AppColors.outline, width: _gridLineWidth),
        ),
      ),
      child: child,
    );
  }

  Widget _hoursText(double value) => Text(
    formatBurndownHours(value),
    style: TextStyle(
      fontSize: 11.5,
      fontWeight: FontWeight.w800,
      color: AppColors.text,
      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
    ),
  );

  Widget _remainingText(_SprintTask task) {
    if (task.exceeded > 0) {
      return Text(
        '0h\n${formatBurndownHours(task.exceeded)} excedidas',
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: 9,
          fontWeight: FontWeight.w900,
          color: AppColors.errorDeep,
          height: 1.15,
          fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
        ),
      );
    }
    return Text(
      formatBurndownHours(task.remaining),
      style: TextStyle(
        fontSize: 11.5,
        fontWeight: FontWeight.w900,
        color: task.remaining == 0 ? AppColors.successDeep : AppColors.text,
        fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
      ),
    );
  }

  /// Fila desplegable `tr.detalle` (referencia `hoja-sprint.html`): se abre
  /// directamente debajo de la tarea al pulsar la flecha limpia.
  Widget _buildTaskDescriptionRow(_SprintTask task) {
    final description = task.description.trim();
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(44, 12, 20, 14),
      decoration: BoxDecoration(
        color: AppColors.warningTint,
        border: Border(
          bottom: BorderSide(color: AppColors.outline, width: _gridLineWidth),
        ),
      ),
      child: Align(
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Text(
            description.isEmpty ? 'Sin descripción' : description,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: description.isEmpty
                  ? FontWeight.w500
                  : FontWeight.w600,
              fontStyle: description.isEmpty
                  ? FontStyle.italic
                  : FontStyle.normal,
              color: description.isEmpty
                  ? AppColors.mutedStrong
                  : AppColors.text,
              height: 1.45,
            ),
          ),
        ),
      ),
    );
  }

  /// Detalle de la tarea al tocar la fila: título completo + horas y, en
  /// filas reales, editar/eliminar.
  Future<void> _showTaskDetail(_SprintTask task) async {
    final index = _usingRealTable ? _realSheetIndex + 1 : _activeSprint + 1;
    final action = await showNeobrutalistDialog<String>(
      context: context,
      dialog: NeobrutalistDialog(
        title: 'SPRINT $index / DETALLE DE TAREA',
        maxWidth: 560,
        onClose: () => Navigator.of(context).pop(),
        actions: task.isReal
            ? [
                NeobrutalistButton(
                  label: 'ELIMINAR',
                  icon: Icons.delete_outline_rounded,
                  variant: NeobrutalistButtonVariant.danger,
                  onPressed: () => Navigator.of(context).pop('delete'),
                ),
                NeobrutalistButton(
                  label: 'EDITAR TAREA',
                  icon: Icons.edit_outlined,
                  variant: NeobrutalistButtonVariant.accent,
                  onPressed: () => Navigator.of(context).pop('edit'),
                ),
              ]
            : null,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              task.task,
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w900,
                color: AppColors.text,
                height: 1.15,
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _StatusChip(
                  status: task.status,
                  color: _statusColor(task.status),
                ),
                _PriorityChip(priority: task.priority),
                Text(
                  task.member,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    color: AppColors.mutedStrong,
                  ),
                ),
              ],
            ),
            if (task.description.trim().isNotEmpty) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.bg,
                  border: Border.all(
                    color: AppColors.outline,
                    width: AppDimens.borderWidth,
                  ),
                  borderRadius: BorderRadius.circular(AppDimens.radius),
                ),
                child: Text(
                  task.description.trim(),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: AppColors.text,
                    height: 1.4,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.surfaceLow,
                border: Border.all(color: AppColors.outline, width: 2),
              ),
              child: Row(
                children: [
                  _buildDetailStat(
                    'HORAS',
                    formatBurndownHours(task.estimate),
                    AppColors.text,
                  ),
                  _buildDetailStat(
                    'HORAS USADAS',
                    formatBurndownHours(task.used),
                    AppColors.text,
                  ),
                  _buildDetailStat(
                    'HORAS RESTANTES',
                    formatBurndownHours(task.remaining),
                    task.exceeded > 0 ? AppColors.error : AppColors.successDeep,
                    note: task.exceeded > 0
                        ? '${formatBurndownHours(task.exceeded)} excedidas'
                        : null,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (action == 'edit') {
      await _editTableRow(task);
    } else if (action == 'delete') {
      await _deleteTableRow(task);
    }
  }

  Widget _buildDetailStat(
    String label,
    String value,
    Color color, {
    String? note,
  }) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 8,
              fontWeight: FontWeight.w900,
              color: AppColors.mutedStrong,
              letterSpacing: 0.5,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            value,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w900,
              color: color,
            ),
          ),
          if (note != null) ...[
            const SizedBox(height: 2),
            Text(
              note,
              style: TextStyle(
                fontSize: 8,
                fontWeight: FontWeight.w800,
                color: AppColors.error,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// DIALOGOS
// ---------------------------------------------------------------------------

class _TaskDraft {
  _TaskDraft({
    required this.member,
    required this.task,
    required this.priority,
    required this.status,
    required this.estimate,
    this.description = '',
  });

  final String member;
  final String task;
  final String priority;
  final String status;
  final double estimate;
  final String description;
}

class _NewTaskDialog extends StatefulWidget {
  const _NewTaskDialog({required this.members, this.initialMember});

  final List<String> members;
  final String? initialMember;

  @override
  State<_NewTaskDialog> createState() => _NewTaskDialogState();
}

class _NewTaskDialogState extends State<_NewTaskDialog> {
  late String _selectedMember;
  final _titleController = TextEditingController();
  final _descController = TextEditingController();
  final _hoursController = TextEditingController(text: '2.0');
  String _priority = 'media';
  String _status = 'Sin empezar';
  String? _hourError;

  @override
  void initState() {
    super.initState();
    _selectedMember = widget.initialMember ?? widget.members.first;
  }

  @override
  void dispose() {
    _titleController.dispose();
    _descController.dispose();
    _hoursController.dispose();
    super.dispose();
  }

  void _submit() {
    final title = _titleController.text.trim();
    final hours = double.tryParse(
      _hoursController.text.trim().replaceAll(',', '.'),
    );
    if (title.isEmpty) return;
    if (hours == null || hours <= 0 || hours > 99) {
      setState(() => _hourError = 'Horas debe ser mayor a 0.');
      return;
    }
    Navigator.pop(
      context,
      _TaskDraft(
        member: _selectedMember,
        task: title,
        priority: _priority,
        status: _status,
        estimate: hours,
        description: _descController.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return NeobrutalistDialog(
      title: 'NUEVA TAREA',
      confirmLabel: 'Agregar',
      cancelLabel: 'Cancelar',
      closeOnConfirm: false,
      onConfirm: _submit,
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const AppFieldLabel('INTEGRANTE'),
            const SizedBox(height: 4),
            NeobrutalistSelectField<String>(
              value: _selectedMember,
              hint: 'Elige un integrante',
              dialogTitle: 'Integrante',
              icon: Icons.person_outline_rounded,
              options: [
                for (final member in widget.members)
                  NeobrutalistSelectOption<String>(
                    value: member,
                    label: member,
                  ),
              ],
              onChanged: (value) => setState(() => _selectedMember = value),
            ),
            const SizedBox(height: 12),
            const AppFieldLabel('TÍTULO'),
            const SizedBox(height: 4),
            TextField(
              controller: _titleController,
              autofocus: true,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 13,
                color: AppColors.text,
              ),
              decoration: appInputDecoration('Ej: Endpoint POST /notes'),
            ),
            const SizedBox(height: 12),
            const AppFieldLabel('DESCRIPCIÓN (OPCIONAL)'),
            const SizedBox(height: 4),
            TextField(
              controller: _descController,
              minLines: 2,
              maxLines: 3,
              maxLength: 400,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 13,
                color: AppColors.text,
              ),
              decoration: appInputDecoration('Detalle breve de la tarea'),
            ),
            const SizedBox(height: 12),
            const AppFieldLabel('PRIORIDAD'),
            const SizedBox(height: 4),
            _SegmentedPicker(
              options: const ['alta', 'media', 'baja'],
              value: _priority,
              onChanged: (v) => setState(() => _priority = v),
            ),
            const SizedBox(height: 12),
            const AppFieldLabel('HORAS ESTIMADAS'),
            const SizedBox(height: 4),
            TextField(
              controller: _hoursController,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              inputFormatters: [FilteringTextInputFormatter.allow(_hoursRegex)],
              style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 13,
                color: AppColors.text,
              ),
              decoration: appInputDecoration(
                'Ej: 4.0',
              ).copyWith(errorText: _hourError),
            ),
            const SizedBox(height: 12),
            const AppFieldLabel('ESTADO'),
            const SizedBox(height: 4),
            _SegmentedPicker(
              options: const [
                'Sin empezar',
                'En proceso',
                'Pendiente',
                'Listo',
              ],
              value: _status,
              onChanged: (v) => setState(() => _status = v),
            ),
          ],
        ),
      ),
    );
  }
}

class _ImputeHoursDialog extends StatefulWidget {
  const _ImputeHoursDialog({
    required this.taskTitle,
    required this.day,
    required this.initial,
    required this.estimate,
  });

  final String taskTitle;
  final String day;
  final double initial;
  final double estimate;

  @override
  State<_ImputeHoursDialog> createState() => _ImputeHoursDialogState();
}

class _ImputeHoursDialogState extends State<_ImputeHoursDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial.toStringAsFixed(1),
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _quick(double hours) {
    setState(() => _controller.text = hours.toStringAsFixed(1));
  }

  void _submit() {
    final hours = double.tryParse(_controller.text.trim().replaceAll(',', '.'));
    if (hours == null || hours < 0) return;
    Navigator.pop(context, hours.clamp(0.0, 999.0));
  }

  @override
  Widget build(BuildContext context) {
    return NeobrutalistDialog(
      title: 'IMPUTAR HORAS REALES',
      confirmLabel: 'Guardar',
      cancelLabel: 'Cancelar',
      closeOnConfirm: false,
      onConfirm: _submit,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${widget.taskTitle.toUpperCase()} • ${widget.day.toUpperCase()}',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w900,
              color: AppColors.muted,
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _controller,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [FilteringTextInputFormatter.allow(_hoursRegex)],
            style: TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: 15,
              color: AppColors.text,
            ),
            decoration: appInputDecoration('Horas'),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              _QuickHourChip(label: '0', onTap: () => _quick(0)),
              _QuickHourChip(label: '0.5', onTap: () => _quick(0.5)),
              _QuickHourChip(label: '1', onTap: () => _quick(1)),
              _QuickHourChip(label: '2', onTap: () => _quick(2)),
              _QuickHourChip(label: '4', onTap: () => _quick(4)),
            ],
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// WIDGETS DE LA PLANILLA
// ---------------------------------------------------------------------------

class _SprintSelectorTrigger extends StatefulWidget {
  const _SprintSelectorTrigger({required this.counter, required this.title});

  final String counter;
  final String title;

  @override
  State<_SprintSelectorTrigger> createState() => _SprintSelectorTriggerState();
}

class _SprintSelectorTriggerState extends State<_SprintSelectorTrigger> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: AppMotion.fast,
        curve: AppMotion.standard,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: _hovered
              ? AppColors.surface.withValues(alpha: 0.45)
              : Colors.transparent,
          border: Border.all(
            color: _hovered
                ? AppColors.onAccent.withValues(alpha: 0.5)
                : AppColors.onAccent.withValues(alpha: 0.2),
            width: 1.5,
          ),
          borderRadius: BorderRadius.circular(AppDimens.radius),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 30,
              height: 30,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: AppColors.surface,
                border: Border.all(color: AppColors.outline, width: 1.5),
                borderRadius: BorderRadius.circular(AppDimens.radius),
              ),
              child: Icon(
                Icons.calendar_month_rounded,
                size: 16,
                color: AppColors.text,
              ),
            ),
            const SizedBox(width: 10),
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 210),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.counter,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 9.5,
                        fontWeight: FontWeight.w900,
                        color: AppColors.onAccent.withValues(alpha: 0.78),
                        letterSpacing: 0.6,
                        fontFeatures: const <FontFeature>[
                          FontFeature.tabularFigures(),
                        ],
                      ),
                    ),
                    Text(
                      widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w900,
                        color: AppColors.onAccent,
                        height: 1.15,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 6),
            Icon(
              Icons.expand_more_rounded,
              size: 20,
              color: AppColors.onAccent,
            ),
          ],
        ),
      ),
    );
  }
}

class _SummaryStatTile extends StatelessWidget {
  const _SummaryStatTile({
    required this.label,
    required this.value,
    required this.bg,
    required this.labelColor,
    required this.valueColor,
  });

  final String label;
  final String value;
  final Color bg;
  final Color labelColor;
  final Color valueColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minWidth: 150),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      decoration: BoxDecoration(
        color: bg,
        border: Border.all(
          color: AppColors.outline,
          width: AppThemeController.isUct ? 1.0 : 1.5,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radius),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              color: labelColor,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w900,
              color: valueColor,
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _MemberAddTaskButton extends StatefulWidget {
  const _MemberAddTaskButton({
    super.key,
    required this.tooltip,
    required this.onPressed,
    this.iconOnly = false,
  });

  final String tooltip;
  final VoidCallback? onPressed;

  /// Solo «+», más alto y cómodo para el dedo (celular).
  final bool iconOnly;

  @override
  State<_MemberAddTaskButton> createState() => _MemberAddTaskButtonState();
}

class _MemberAddTaskButtonState extends State<_MemberAddTaskButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onPressed != null;
    final fg = enabled ? AppColors.primary : AppColors.muted;
    final bg = !enabled
        ? AppColors.surfaceLow
        : (_hovered ? AppColors.infoTint : AppColors.surface);

    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.forbidden,
        onEnter: enabled ? (_) => setState(() => _hovered = true) : null,
        onExit: enabled ? (_) => setState(() => _hovered = false) : null,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          child: Container(
            height: widget.iconOnly ? 36 : 28,
            padding: EdgeInsets.symmetric(horizontal: widget.iconOnly ? 12 : 10),
            decoration: BoxDecoration(
              color: bg,
              border: Border.all(
                color: enabled ? AppColors.outline : AppColors.muted,
                width: 1.5,
              ),
              borderRadius: BorderRadius.circular(AppDimens.radius),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.add_rounded,
                  size: widget.iconOnly ? 18 : 15,
                  color: fg,
                ),
                if (!widget.iconOnly) ...[
                  const SizedBox(width: 4),
                  Text(
                    'Agregar tarea',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                      color: fg,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Flecha limpia (`.chev` de `hoja-sprint.html`) sin borde ni caja: rota
/// 180° al expandir la descripción inline de la tarea.
class _TaskDescButton extends StatefulWidget {
  const _TaskDescButton({
    super.key,
    required this.expanded,
    required this.taskTitle,
    required this.onPressed,
  });

  final bool expanded;
  final String taskTitle;
  final VoidCallback onPressed;

  @override
  State<_TaskDescButton> createState() => _TaskDescButtonState();
}

class _TaskDescButtonState extends State<_TaskDescButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final fg = (_hovered || widget.expanded)
        ? AppColors.text
        : AppColors.mutedStrong;

    return Semantics(
      button: true,
      expanded: widget.expanded,
      label: 'Ver descripción de ${widget.taskTitle}',
      child: Tooltip(
        message: widget.expanded ? 'Ocultar descripción' : 'Ver descripción',
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onPressed,
            child: Container(
              width: 28,
              height: 28,
              alignment: Alignment.center,
              color: _hovered ? AppColors.surfaceLow : Colors.transparent,
              child: AnimatedRotation(
                turns: widget.expanded ? 0.5 : 0.0,
                duration: AppMotion.fast,
                curve: AppMotion.standard,
                child: _ChevronDownIcon(size: 20, color: fg),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Triángulo vectorial `down` (`M7 10l5 5 5-5z` de `hoja-sprint.html`).
class _ChevronDownIcon extends StatelessWidget {
  const _ChevronDownIcon({required this.size, required this.color});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size.square(size),
      painter: _ChevronDownPainter(color),
    );
  }
}

class _ChevronDownPainter extends CustomPainter {
  const _ChevronDownPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final sx = size.width / 24.0;
    final sy = size.height / 24.0;
    final path = Path()
      ..moveTo(7 * sx, 10 * sy)
      ..lineTo(12 * sx, 15 * sy)
      ..lineTo(17 * sx, 10 * sy)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_ChevronDownPainter oldDelegate) =>
      oldDelegate.color != color;
}

/// Ícono vectorial de Excel (mismo path SVG de `hoja-sprint.html`), inmune al
/// tree-shaking de fuentes en Flutter Web y respetando el color del tema.
class _ExcelFileIcon extends StatelessWidget {
  const _ExcelFileIcon({required this.size});

  final double size;

  @override
  Widget build(BuildContext context) {
    final color = IconTheme.of(context).color ?? AppColors.text;
    return CustomPaint(
      size: Size.square(size),
      painter: _ExcelFilePainter(color),
    );
  }
}

class _ExcelFilePainter extends CustomPainter {
  const _ExcelFilePainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final sx = size.width / 24.0;
    final sy = size.height / 24.0;

    final path = Path()
      ..fillType = PathFillType.evenOdd
      // Contorno de hoja con esquina doblada (24x24).
      ..moveTo(14 * sx, 2 * sy)
      ..lineTo(6 * sx, 2 * sy)
      ..quadraticBezierTo(4 * sx, 2 * sy, 4 * sx, 4 * sy)
      ..lineTo(4 * sx, 20 * sy)
      ..quadraticBezierTo(4 * sx, 22 * sy, 6 * sx, 22 * sy)
      ..lineTo(18 * sx, 22 * sy)
      ..quadraticBezierTo(20 * sx, 22 * sy, 20 * sx, 20 * sy)
      ..lineTo(20 * sx, 8 * sy)
      ..close()
      // Pliegue superior derecho (hueco).
      ..moveTo(13 * sx, 9 * sy)
      ..lineTo(13 * sx, 3.5 * sy)
      ..lineTo(18.5 * sx, 9 * sy)
      ..close()
      // Marca "X" interior (hueco).
      ..moveTo(8 * sx, 13 * sy)
      ..lineTo(10 * sx, 13 * sy)
      ..lineTo(11 * sx, 15 * sy)
      ..lineTo(12 * sx, 13 * sy)
      ..lineTo(14 * sx, 13 * sy)
      ..lineTo(12 * sx, 16 * sy)
      ..lineTo(14 * sx, 19 * sy)
      ..lineTo(12 * sx, 19 * sy)
      ..lineTo(11 * sx, 17 * sy)
      ..lineTo(10 * sx, 19 * sy)
      ..lineTo(8 * sx, 19 * sy)
      ..lineTo(10 * sx, 16 * sy)
      ..close();

    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_ExcelFilePainter oldDelegate) =>
      oldDelegate.color != color;
}

/// Título de tarea que se trunca en reposo y se expande en un recuadro
/// rectangular flotante al pasar el cursor si no cabe en una línea.
class _ExpandableTaskTitle extends StatefulWidget {
  const _ExpandableTaskTitle({required this.text});

  final String text;

  @override
  State<_ExpandableTaskTitle> createState() => _ExpandableTaskTitleState();
}

class _ExpandableTaskTitleState extends State<_ExpandableTaskTitle> {
  final _portalController = OverlayPortalController();
  final _layerLink = LayerLink();
  bool _hovered = false;

  void _setHovered(bool value, bool shouldExpand) {
    if (_hovered == value && (value && shouldExpand) == _portalController.isShowing) {
      return;
    }
    setState(() => _hovered = value);
    if (value && shouldExpand) {
      if (!_portalController.isShowing) _portalController.show();
    } else {
      if (_portalController.isShowing) _portalController.hide();
    }
  }

  @override
  void dispose() {
    if (_portalController.isShowing) _portalController.hide();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      fontSize: 12.5,
      fontWeight: FontWeight.w700,
      color: AppColors.text,
      height: 1.25,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 240.0;
        final painter = TextPainter(
          text: TextSpan(text: widget.text, style: style),
          maxLines: 1,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: maxWidth);
        final isTruncated = painter.didExceedMaxLines;
        painter.dispose();

        return OverlayPortal(
          controller: _portalController,
          overlayChildBuilder: (overlayContext) => Positioned(
            width: math.max(maxWidth + 48, 280),
            child: CompositedTransformFollower(
              link: _layerLink,
              showWhenUnlinked: false,
              targetAnchor: Alignment.centerLeft,
              followerAnchor: Alignment.centerLeft,
              offset: const Offset(-6, 0),
              child: IgnorePointer(
                child: Material(
                  color: Colors.transparent,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.surface,
                      border: Border.all(
                        color: AppColors.outline,
                        width: AppDimens.borderWidth,
                      ),
                      borderRadius: BorderRadius.circular(AppDimens.radius),
                      boxShadow: AppShadows.card,
                    ),
                    child: Text(widget.text, style: style),
                  ),
                ),
              ),
            ),
          ),
          child: CompositedTransformTarget(
            link: _layerLink,
            child: MouseRegion(
              onEnter: (_) => _setHovered(true, isTruncated),
              onExit: (_) => _setHovered(false, false),
              child: Text(
                widget.text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: style,
              ),
            ),
          ),
        );
      },
    );
  }
}

class _ExcelOptionCard extends StatefulWidget {
  const _ExcelOptionCard({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.enabled,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool enabled;
  final VoidCallback onTap;

  @override
  State<_ExcelOptionCard> createState() => _ExcelOptionCardState();
}

class _ExcelOptionCardState extends State<_ExcelOptionCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final active = widget.enabled && _hovered;
    return MouseRegion(
      cursor: widget.enabled
          ? SystemMouseCursors.click
          : SystemMouseCursors.forbidden,
      onEnter: widget.enabled ? (_) => setState(() => _hovered = true) : null,
      onExit: widget.enabled ? (_) => setState(() => _hovered = false) : null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.enabled ? widget.onTap : null,
        child: AnimatedContainer(
          duration: AppMotion.fast,
          curve: AppMotion.standard,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            color: !widget.enabled
                ? AppColors.surfaceLow
                : (active ? AppColors.infoTint : AppColors.surface),
            border: Border.all(
              color: active ? AppColors.border : AppColors.outline,
              width: AppDimens.borderWidth,
            ),
            borderRadius: BorderRadius.circular(AppDimens.radius),
            boxShadow: active || !widget.enabled
                ? const <BoxShadow>[]
                : AppShadows.badge,
          ),
          child: Row(
            children: [
              Icon(
                widget.icon,
                size: 24,
                color: widget.enabled ? AppColors.primary : AppColors.muted,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.title,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w900,
                        color: widget.enabled
                            ? AppColors.text
                            : AppColors.muted,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      widget.subtitle,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: AppColors.mutedStrong,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: widget.enabled ? AppColors.text : AppColors.muted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HoverableTaskRow extends StatefulWidget {
  const _HoverableTaskRow({required this.borderWidth, required this.child});

  final double borderWidth;
  final Widget child;

  @override
  State<_HoverableTaskRow> createState() => _HoverableTaskRowState();
}

class _HoverableTaskRowState extends State<_HoverableTaskRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Container(
        height: 52,
        decoration: BoxDecoration(
          color: _hovered ? AppColors.bg : AppColors.surface,
          border: Border(
            bottom: BorderSide(
              color: AppColors.outline,
              width: widget.borderWidth,
            ),
          ),
        ),
        child: widget.child,
      ),
    );
  }
}

class _DayCell extends StatefulWidget {
  const _DayCell({
    required this.value,
    required this.onTap,
    this.isWeekend = false,
  });

  final double value;
  final VoidCallback onTap;
  final bool isWeekend;

  @override
  State<_DayCell> createState() => _DayCellState();
}

class _DayCellState extends State<_DayCell> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final hasHours = widget.value > 0;
    final bg = hasHours
        ? AppColors.accentYellow
        : (_hovered
              ? AppColors.surfaceLow
              : (widget.isWeekend ? AppColors.bg : Colors.transparent));
    final fg = hasHours ? AppColors.onAccent : AppColors.mutedStrong;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          height: double.infinity,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: bg,
            border: _hovered && !hasHours
                ? Border.all(color: AppColors.outline, width: 1)
                : null,
          ),
          child: Text(
            hasHours ? formatBurndownHours(widget.value) : '–',
            style: TextStyle(
              fontWeight: hasHours ? FontWeight.w900 : FontWeight.w600,
              fontSize: hasHours ? 11.5 : 11,
              color: fg,
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
            ),
          ),
        ),
      ),
    );
  }
}

class _LegendBar extends StatelessWidget {
  const _LegendBar({required this.items});

  final List<_LegendChip> items;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(color: AppColors.outline, width: 2),
        boxShadow: AppShadows.card,
      ),
      child: Wrap(spacing: 10, runSpacing: 6, children: items),
    );
  }
}

class _LegendChip extends StatelessWidget {
  final Color color;
  final String label;
  const _LegendChip({required this.color, required this.label});

  @override
  Widget build(BuildContext context) {
    final fg = (color == AppColors.accentYellow || color == AppColors.success)
        ? AppColors.onAccent
        : AppColors.text;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color,
        border: Border.all(color: AppColors.outline, width: 1.5),
        borderRadius: BorderRadius.circular(AppDimens.radiusChip),
        boxShadow: AppShadows.badge,
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w900,
          color: fg,
        ),
      ),
    );
  }
}

class _PriorityChip extends StatelessWidget {
  final String priority;
  final ValueChanged<String>? onChanged;
  const _PriorityChip({required this.priority, this.onChanged});

  Color get _bg {
    final p = priority.trim().toLowerCase();
    switch (p) {
      case 'alta':
        return AppColors.errorDeep;
      case 'media':
        return AppColors.accentYellow;
      default:
        return AppColors.surfaceLow;
    }
  }

  Color get _fg {
    final p = priority.trim().toLowerCase();
    switch (p) {
      case 'alta':
        return AppColors.onPrimary;
      case 'media':
        return AppColors.onAccent;
      default:
        return AppColors.text;
    }
  }

  Color get _dotColor {
    final p = priority.trim().toLowerCase();
    switch (p) {
      case 'alta':
        return AppColors.onPrimary;
      case 'media':
        return AppColors.onAccent;
      default:
        return AppColors.mutedStrong;
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = priority.trim().toLowerCase();
    final chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: _bg,
        border: Border.all(color: AppColors.outline, width: 1.5),
        borderRadius: BorderRadius.circular(AppDimens.radiusChip),
        boxShadow: AppShadows.badge,
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: _dotColor,
                borderRadius: BorderRadius.circular(AppDimens.radius),
              ),
            ),
            const SizedBox(width: 5),
            Text(
              priority.toUpperCase(),
              style: TextStyle(
                fontSize: 9.5,
                fontWeight: FontWeight.w900,
                color: _fg,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );

    if (onChanged == null) return chip;

    return PopupMenuButton<String>(
      tooltip: 'Cambiar prioridad',
      elevation: 0,
      color: AppColors.surface,
      surfaceTintColor: Colors.transparent,
      menuPadding: EdgeInsets.zero,
      shape: neobrutalistPopupMenuShape(),
      position: PopupMenuPosition.under,
      offset: const Offset(0, 6),
      constraints: const BoxConstraints(minWidth: 165, maxWidth: 200),
      onSelected: onChanged,
      itemBuilder: (context) => [
        for (var i = 0; i < 3; i++)
          () {
            final p = const ['alta', 'media', 'baja'][i];
            final swatch = switch (p) {
              'alta' => AppColors.errorDeep,
              'media' => AppColors.accentYellow,
              _ => AppColors.surfaceLow,
            };
            return PopupMenuItem<String>(
              value: p,
              padding: EdgeInsets.zero,
              child: NeobrutalistPopupRow(
                label: p,
                selected: p == current,
                showDivider: i < 2,
                leading: Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: swatch,
                    border: Border.all(color: AppColors.outline, width: 1.5),
                    borderRadius: BorderRadius.circular(AppDimens.radius),
                  ),
                ),
              ),
            );
          }(),
      ],
      child: ClickCursor(child: chip),
    );
  }
}

class _StatusChip extends StatelessWidget {
  final String status;
  final Color color;
  final ValueChanged<String>? onChanged;
  const _StatusChip({
    required this.status,
    required this.color,
    this.onChanged,
  });

  Color get _fg =>
      (color == AppColors.accentYellow || color == AppColors.success)
      ? AppColors.onAccent
      : AppColors.text;

  @override
  Widget build(BuildContext context) {
    const statuses = ['Sin empezar', 'En proceso', 'Pendiente', 'Listo'];
    final chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color,
        border: Border.all(color: AppColors.outline, width: 1.5),
        borderRadius: BorderRadius.circular(AppDimens.radiusChip),
        boxShadow: AppShadows.badge,
      ),
      child: Text(
        status.toUpperCase(),
        textAlign: TextAlign.center,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 9.5,
          fontWeight: FontWeight.w900,
          color: _fg,
        ),
      ),
    );

    if (onChanged == null) return chip;

    return PopupMenuButton<String>(
      tooltip: 'Cambiar estado',
      elevation: 0,
      color: AppColors.surface,
      surfaceTintColor: Colors.transparent,
      menuPadding: EdgeInsets.zero,
      shape: neobrutalistPopupMenuShape(),
      position: PopupMenuPosition.under,
      offset: const Offset(0, 6),
      constraints: const BoxConstraints(minWidth: 195, maxWidth: 230),
      onSelected: onChanged,
      itemBuilder: (context) => [
        for (var i = 0; i < statuses.length; i++)
          PopupMenuItem<String>(
            value: statuses[i],
            padding: EdgeInsets.zero,
            child: NeobrutalistPopupRow(
              label: statuses[i],
              selected: statuses[i] == status,
              showDivider: i < statuses.length - 1,
              leading: Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: _statusChipColor(statuses[i]),
                  border: Border.all(color: AppColors.outline, width: 1.5),
                  borderRadius: BorderRadius.circular(AppDimens.radius),
                ),
              ),
            ),
          ),
      ],
      child: ClickCursor(child: chip),
    );
  }
}

class _SegmentedPicker extends StatelessWidget {
  const _SegmentedPicker({
    required this.options,
    required this.value,
    required this.onChanged,
  });

  final List<String> options;
  final String value;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final option in options)
          ClickCursor(
            child: GestureDetector(
              onTap: () => onChanged(option),
              child: AnimatedContainer(
                duration: AppMotion.fast,
                curve: AppMotion.standard,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color: value == option
                      ? AppColors.accentBlueDeep
                      : AppColors.bg,
                  border: Border.all(color: AppColors.outline, width: 1.5),
                  borderRadius: BorderRadius.circular(AppDimens.radius),
                  boxShadow: value == option
                      ? AppShadows.badge
                      : const <BoxShadow>[],
                ),
                child: Text(
                  option.toUpperCase(),
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                    color: value == option
                        ? AppColors.onPrimary
                        : AppColors.text,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _QuickHourChip extends StatelessWidget {
  const _QuickHourChip({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ClickCursor(
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 44,
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: AppColors.surfaceLow,
            border: Border.all(color: AppColors.outline, width: 1.5),
            borderRadius: BorderRadius.circular(AppDimens.radius),
            boxShadow: AppShadows.badge,
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w900,
              color: AppColors.text,
            ),
          ),
        ),
      ),
    );
  }
}

final RegExp _hoursRegex = RegExp(r'^\d{0,3}([.,]\d{0,2})?$');

Color _statusChipColor(String status) {
  switch (status) {
    case 'En proceso':
      return AppColors.accentYellow;
    case 'Sin empezar':
      return AppColors.pendingLight;
    case 'Listo':
      return AppColors.success;
    case 'Pendiente':
      return AppColors.subjectPeach;
    default:
      return AppColors.surfaceLow;
  }
}
