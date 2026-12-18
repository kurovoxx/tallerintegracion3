import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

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
    this.backendId,
    this.assigneeId,
  }) : days = Map<String, double>.from(days);

  String member;
  String task;
  String priority;
  String status;
  double estimate;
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

enum _SprintSheetAction { edit, delete, import, download, reload }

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
    final result = await showNeobrutalistDialog<SprintDraft>(
      context: context,
      dialog: SprintEditorDialog(
        sheet: sheet,
        suggestedName: 'Sprint ${_realSheets.length + 1}',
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
    titleCtrl.dispose();
    estimateCtrl.dispose();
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
      await _social.createSprintTask(
        groupId: widget.groupId!.trim(),
        sheetId: sheet.id,
        title: title,
        assignedTo: selectedUserId!,
        priority: priority,
        status: status,
        estimatedHours: estimate,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Tarea creada.'),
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
        ),
        backgroundColor: saved ? AppColors.border : AppColors.error,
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
        SnackBar(content: Text(text), backgroundColor: AppColors.border),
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
    titleCtrl.dispose();
    // Misma regla que al crear: número válido >= 0 (estimated_hours real).
    final estimate = double.tryParse(
      estimateCtrl.text.trim().replaceAll(',', '.'),
    );
    estimateCtrl.dispose();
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
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Tarea actualizada.'),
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
          content: Text('Tarea eliminada.'),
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

  /// Miembros para agrupar la tabla: nombres reales con grupo, mocks solo
  /// en vista previa local.
  List<String> get _members {
    if (_usingRealTable) {
      final names = <String>[];
      for (final t in _sprint.tasks) {
        if (!names.contains(t.member)) names.add(t.member);
      }
      if (names.isEmpty) {
        // Grupo vacío: carcasa visible sin filas (mensaje integrado abajo).
        return const [];
      }
      return names;
    }
    return _previewMembers;
  }

  List<String> get _days => _sprint.days;
  List<String> get _dayKeys => _usingRealTable ? _sprint.dayIsoDates : _days;
  List<String> get _dayDates => _sprint.dayDates;
  List<_SprintTask> get _tasks => _sprint.tasks;

  double get totalEst => _sprint.totalEstimate;
  double get totalUsed => _sprint.totalUsed;
  double get totalRemaining => _sprint.totalRemaining;
  double get progressPercent {
    if (totalEst == 0) return 0;
    return (totalUsed / totalEst * 100).clamp(0.0, 100.0);
  }

  Color _statusColor(String s) => _statusChipColor(s);

  // -------------------------------------------------------------------------
  // ACCIONES
  // -------------------------------------------------------------------------

  Future<void> _showNewSprintDialog() async {
    final nameCtrl = TextEditingController(
      text: 'Sprint ${_sprints.length + 1}',
    );
    final goalCtrl = TextEditingController();

    await showNeobrutalistDialog<void>(
      context: context,
      dialog: _NewSprintDialog(
        nameController: nameCtrl,
        goalController: goalCtrl,
      ),
    );

    if (!mounted) return;
    final name = nameCtrl.text.trim();
    if (name.isEmpty) return;
    final goal = goalCtrl.text.trim();

    final index = _sprints.length;
    final dates = _weekDatesForSprint(index);
    setState(() {
      _sprints.add(
        _Sprint(
          name: name,
          goal: goal.isEmpty ? 'Nuevo sprint.' : goal,
          start: dates.first,
          end: dates.last,
          days: List.of(_sprint.days),
          dayDates: dates,
          tasks: [],
        ),
      );
      _activeSprint = index;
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
          content: Text('Horas registradas.'),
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
    // mensaje integrado. Sin cabecera blanca duplicada en modo real:
    // Las acciones y el selector viven juntos debajo del encabezado.
    final showRichTable =
        !_isRealGroup || (_isRealGroup && !_loadingReal && _realError == null);
    // Solo estados que necesitan panel: sin grupo, carga o error.
    final showPanel = !_isRealGroup || _loadingReal || _realError != null;
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: SingleChildScrollView(
        scrollDirection: Axis.vertical,
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (showPanel) _buildRealPanel(),
            if (showRichTable) ...[
              // Con grupo: tabla rica con datos reales. Sin grupo: la misma
              // tabla como vista previa local de ejemplo, rotulada.
              if (showPanel) const SizedBox(height: 12),
              if (!hasGroupToolbar) ...[
                _buildHeader(),
                const SizedBox(height: 14),
              ],
              _buildControls(),
              const SizedBox(height: 12),
              _buildMetricsBar(),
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
              const SizedBox(height: 8),
              _buildSprintTable(),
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
  double _taskColumnWidth = _taskColWidth;
  double _dayColumnWidth = _dayColWidth;

  void _layoutTable(double availableWidth) {
    final days = _days.length;
    // El contenedor dibuja un borde de 2 px por lado.
    final innerWidth = math.max(0.0, availableWidth - 4);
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

  Color _sprintPhaseColor(String phase) {
    switch (phase) {
      case 'EN CURSO':
        return AppColors.successTint;
      case 'PRÓXIMO':
        return AppColors.warningTint;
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

  /// Fila superior: selector de sprint, menú de 3 puntos, alta de sprint y
  /// el rango de fechas con su estado.
  Widget _buildControls() {
    final left = <Widget>[
      if (!_usingRealTable) ...[
        NeobrutalistIconButton(
          icon: Icons.chevron_left_rounded,
          tooltip: 'Sprint anterior',
          size: 40,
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
          size: 40,
          onPressed: _activeSprint < _sprints.length - 1
              ? () => setState(() => _activeSprint++)
              : null,
        ),
      ],
      if (_usingRealTable) _buildManageMenu(),
      NeobrutalistButton(
        label: 'AGREGAR SPRINT',
        icon: Icons.add_rounded,
        variant: NeobrutalistButtonVariant.accent,
        onPressed: _usingRealTable
            ? () => _manageSprint()
            : _showNewSprintDialog,
      ),
    ];
    final phase = _sprintPhase();
    final right = <Widget>[
      _buildRangeChip(_rangeLabel()),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: _sprintPhaseColor(phase),
          border: Border.all(color: AppColors.outline, width: 1.5),
          borderRadius: BorderRadius.circular(AppDimens.radiusChip),
          boxShadow: AppShadows.badge,
        ),
        child: Text(
          phase,
          style: TextStyle(
            fontSize: 9,
            fontWeight: FontWeight.w900,
            color: AppColors.text,
            letterSpacing: 0.5,
          ),
        ),
      ),
    ];
    if (context.isCompact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: left,
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: right,
          ),
        ],
      );
    }
    return Row(
      children: [
        Expanded(
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: left,
          ),
        ),
        const SizedBox(width: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: right,
        ),
      ],
    );
  }

  /// Combobox de sprint: caja blanca con calendario, nombre y desplegable.
  Widget _buildSprintSelectorCard() {
    final sheets = _realSheets;
    if (_usingRealTable && sheets.isEmpty) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          color: AppColors.surfaceLow,
          border: Border.all(color: AppColors.outline, width: 2),
        ),
        child: Text(
          'SIN SPRINTS CONFIGURADOS',
          style: TextStyle(
            fontWeight: FontWeight.w900,
            fontSize: 10,
            color: AppColors.text,
          ),
        ),
      );
    }
    final index = _usingRealTable
        ? (_realSheetIndex < sheets.length
              ? _realSheetIndex
              : sheets.length - 1)
        : _activeSprint;
    final total = _usingRealTable ? sheets.length : _sprints.length;
    final name = _usingRealTable ? sheets[index].name : _sprints[index].name;
    final card = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(color: AppColors.outline, width: 2),
        borderRadius: BorderRadius.circular(AppDimens.radius),
        boxShadow: AppShadows.button,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 28,
            height: 28,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AppColors.accentYellow,
              border: Border.all(color: AppColors.outline, width: 1.5),
            ),
            child: Icon(
              Icons.calendar_month_rounded,
              size: 15,
              color: AppColors.text,
            ),
          ),
          const SizedBox(width: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 200),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'SPRINT ${index + 1}/$total',
                  style: TextStyle(
                    fontSize: 8.5,
                    fontWeight: FontWeight.w900,
                    color: AppColors.mutedStrong,
                    letterSpacing: 0.6,
                  ),
                ),
                Text(
                  name.toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w900,
                    color: AppColors.text,
                  ),
                ),
              ],
            ),
          ),
          if (_usingRealTable) ...[
            const SizedBox(width: 6),
            Icon(Icons.expand_more_rounded, size: 18, color: AppColors.text),
          ],
        ],
      ),
    );
    if (!_usingRealTable) return card;
    return PopupMenuButton<int>(
      key: const ValueKey('real-sprint-selector'),
      tooltip: 'Seleccionar sprint',
      initialValue: _realSheetIndex,
      onSelected: (value) => setState(() => _realSheetIndex = value),
      itemBuilder: (context) => [
        for (var i = 0; i < sheets.length; i++)
          PopupMenuItem<int>(
            value: i,
            child: Text(
              sheets[i].name.toUpperCase(),
              style: TextStyle(
                fontWeight: FontWeight.w900,
                color: AppColors.text,
              ),
            ),
          ),
      ],
      child: card,
    );
  }

  /// Menú de 3 puntos: editar/eliminar sprint, importar/descargar Excel y
  /// recargar. El alta de sprint queda como botón visible.
  Widget _buildManageMenu() {
    return PopupMenuButton<_SprintSheetAction>(
      key: const ValueKey('manage-sprint-actions'),
      tooltip: 'Gestionar sprint',
      enabled: !_loadingReal,
      onSelected: (action) {
        switch (action) {
          case _SprintSheetAction.edit:
            _manageSprint(edit: true);
            break;
          case _SprintSheetAction.delete:
            final sheet = _activeSheet;
            if (sheet != null) _deleteRealSheet(sheet);
            break;
          case _SprintSheetAction.import:
            _importRealTasks();
            break;
          case _SprintSheetAction.download:
            _downloadTemplate();
            break;
          case _SprintSheetAction.reload:
            _loadReal(silent: true);
            break;
        }
      },
      itemBuilder: (context) => [
        if (_activeSheet != null)
          PopupMenuItem<_SprintSheetAction>(
            value: _SprintSheetAction.edit,
            child: const ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.edit_outlined),
              title: Text('EDITAR SPRINT'),
            ),
          ),
        if (_activeSheet != null && _realSheets.length > 1)
          PopupMenuItem<_SprintSheetAction>(
            value: _SprintSheetAction.delete,
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                Icons.delete_outline_rounded,
                color: AppColors.error,
              ),
              title: Text(
                'ELIMINAR SPRINT',
                style: TextStyle(color: AppColors.error),
              ),
            ),
          ),
        const PopupMenuDivider(),
        PopupMenuItem<_SprintSheetAction>(
          key: const ValueKey('import-sprint-tasks'),
          value: _SprintSheetAction.import,
          enabled:
              !(_importingReal ||
                  _creatingReal ||
                  _loadingReal ||
                  _refreshingReal),
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.upload_file_rounded),
            title: Text(_importingReal ? 'IMPORTANDO...' : 'IMPORTAR EXCEL'),
          ),
        ),
        PopupMenuItem<_SprintSheetAction>(
          key: const ValueKey('download-sprint-template'),
          value: _SprintSheetAction.download,
          enabled: !_downloadingTemplate,
          child: const ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.download_rounded),
            title: Text('DESCARGAR EXCEL EJEMPLO'),
          ),
        ),
        const PopupMenuDivider(),
        PopupMenuItem<_SprintSheetAction>(
          value: _SprintSheetAction.reload,
          enabled: !_loadingReal && !_refreshingReal,
          child: const ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.refresh_rounded),
            title: Text('RECARGAR'),
          ),
        ),
      ],
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Container(
          width: 42,
          height: 42,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: AppColors.surface,
            border: Border.all(color: AppColors.outline, width: 2),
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

  Widget _buildRangeChip(String range) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(color: AppColors.outline, width: 2),
        borderRadius: BorderRadius.circular(AppDimens.radius),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.date_range_rounded,
            size: 13,
            color: AppColors.mutedStrong,
          ),
          const SizedBox(width: 6),
          Text(
            range,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w900,
              color: AppColors.text,
              letterSpacing: 0.3,
            ),
          ),
        ],
      ),
    );
  }

  double get totalExceeded => _sprint.totalExceeded;

  Widget _buildMetricsBar() {
    // HORAS ASIGNADAS/ESTIMADAS + USADAS + RESTANTES. Si used > estimated se
    // muestra "0h restantes" + "Xh excedidas" (solo presentación).
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(color: AppColors.outline, width: 2),
        boxShadow: AppShadows.card,
      ),
      child: Wrap(
        spacing: 10,
        runSpacing: 10,
        children: [
          SprintMetricTile(
            label: 'CONFIGURACIÓN',
            value: '${_sprint.name} • ${_days.length} días',
            bg: AppColors.accentYellow,
          ),
          SprintMetricTile(
            label: 'HORAS ASIGNADAS',
            value: '${totalEst.toStringAsFixed(1)}h',
            bg: AppColors.surfaceLow,
          ),
          SprintMetricTile(
            label: 'HORAS USADAS',
            value: '${totalUsed.toStringAsFixed(1)}h',
            bg: AppColors.infoTint,
          ),
          SprintMetricTile(
            label: 'HORAS RESTANTES',
            value: totalExceeded > 0
                ? '0.0h restantes · ${totalExceeded.toStringAsFixed(1)}h excedidas'
                : '${totalRemaining.toStringAsFixed(1)}h restantes',
            bg: AppColors.subjectPeach,
          ),
        ],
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

    showDialog<void>(
      context: context,
      barrierColor: AppColors.scrim,
      builder: (dialogContext) => Dialog(
        backgroundColor: AppColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.zero,
          side: BorderSide(
            color: AppColors.outline,
            width: AppDimens.borderWidthThick,
          ),
        ),
        insetPadding: const EdgeInsets.all(16),
        child: SingleChildScrollView(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'GRÁFICO BURNDOWN',
                          style: TextStyle(
                            fontWeight: FontWeight.w900,
                            fontSize: 13,
                            color: AppColors.text,
                            letterSpacing: 0.3,
                          ),
                        ),
                      ),
                      NeobrutalistIconButton(
                        icon: Icons.close_rounded,
                        tooltip: 'Cerrar',
                        onPressed: () => Navigator.of(dialogContext).pop(),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Divider(color: AppColors.border, thickness: 2),
                  const SizedBox(height: 10),
                  chart,
                  // Sin leyenda en grupo real (redundante con la tabla).
                  if (!_isRealGroup) ...[
                    const SizedBox(height: 12),
                    _buildLegendBar(),
                  ],
                  const SizedBox(height: 14),
                  Center(
                    child: NeobrutalistButton(
                      label: 'CERRAR',
                      icon: Icons.close_rounded,
                      variant: NeobrutalistButtonVariant.secondary,
                      onPressed: () => Navigator.of(dialogContext).pop(),
                    ),
                  ),
                ],
              ),
            ),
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
      final rows = _tasks.where((t) => t.member == member).toList();
      if (rows.isNotEmpty) grouped[member] = rows;
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        _layoutTable(constraints.maxWidth);
        return Container(
          width: double.infinity,
          decoration: BoxDecoration(
            color: AppColors.surface,
            border: Border.all(color: AppColors.outline, width: 2),
            boxShadow: AppShadows.card,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildCardHeader(),
              if (_refreshingReal)
                LinearProgressIndicator(
                  minHeight: 3,
                  color: AppColors.accentYellow,
                  backgroundColor: AppColors.surfaceLow,
                ),
              if (empty)
                _buildEmptyTableBody()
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
                              for (final task in grouped.values.elementAt(i))
                                _buildTaskRow(task),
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

  /// Cabecera oscura de la tarjeta: título, conteos y gráfico burndown.
  Widget _buildCardHeader() {
    final taskCount = _tasks.length;
    final memberCount = _tasks.map((t) => t.member).toSet().length;
    final summary =
        '$taskCount ${taskCount == 1 ? 'TAREA' : 'TAREAS'} / '
        '$memberCount ${memberCount == 1 ? 'INTEGRANTE' : 'INTEGRANTES'}';
    final title = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 32,
          height: 32,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: AppColors.accentYellow,
            border: Border.all(color: AppColors.onAccent, width: 1.5),
          ),
          child: Icon(
            Icons.table_chart_outlined,
            size: 18,
            color: AppColors.onAccent,
          ),
        ),
        const SizedBox(width: 10),
        Flexible(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'REGISTRO DE TAREAS',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w900,
                  color: AppColors.surface,
                  letterSpacing: 0.4,
                ),
              ),
              const SizedBox(height: 1),
              Text(
                summary,
                style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.w900,
                  color: AppColors.accentYellow,
                  letterSpacing: 0.6,
                ),
              ),
            ],
          ),
        ),
      ],
    );
    final burndown = NeobrutalistButton(
      label: 'VER GRÁFICO BURNDOWN',
      icon: Icons.show_chart_rounded,
      variant: NeobrutalistButtonVariant.secondary,
      expand: context.isCompact,
      onPressed: _showBurndownDialog,
    );
    if (context.isCompact) {
      return Container(
        color: AppColors.border,
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [title, const SizedBox(height: 10), burndown],
        ),
      );
    }
    return Container(
      color: AppColors.border,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: [
          Expanded(child: title),
          const SizedBox(width: 12),
          burndown,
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
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: AppColors.accentYellow,
            border: Border(
              bottom: BorderSide(color: AppColors.outline, width: 2),
            ),
          ),
          child: Row(
            children: [
              Text(
                'TAREA',
                style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.4,
                  color: AppColors.text,
                ),
              ),
              const SizedBox(width: 8),
              _buildAddTaskButton(),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(20),
          child: Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: AppColors.mutedStrong,
            ),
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
      size: 26,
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
      height: 46,
      decoration: BoxDecoration(
        color: AppColors.accentYellow,
        border: Border(bottom: BorderSide(color: AppColors.outline, width: 2)),
      ),
      child: Row(
        children: [
          SizedBox(
            width: _taskColumnWidth,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Row(
                children: [
                  Text(
                    'TAREA',
                    style: TextStyle(
                      fontSize: 9,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.4,
                      color: AppColors.text,
                    ),
                  ),
                  const SizedBox(width: 8),
                  _buildAddTaskButton(),
                ],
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
      height: 46,
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(
        border: Border(left: BorderSide(color: AppColors.outline, width: 1.5)),
      ),
      child: Text(
        label,
        textAlign: TextAlign.center,
        maxLines: 2,
        style: TextStyle(
          fontSize: 8.5,
          fontWeight: FontWeight.w900,
          letterSpacing: 0.4,
          color: AppColors.text,
          height: 1.05,
        ),
      ),
    );
  }

  Widget _buildDayHeaderCell(int index) {
    return Container(
      width: _dayColumnWidth,
      height: 46,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        border: Border(left: BorderSide(color: AppColors.outline, width: 1.5)),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            _dayTitle(index),
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w900,
              color: AppColors.text,
            ),
          ),
          const SizedBox(height: 1),
          Text(
            _daySubtitle(index),
            style: TextStyle(
              fontSize: 8,
              fontWeight: FontWeight.w800,
              color: AppColors.mutedStrong,
              letterSpacing: 0.3,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMemberRow(String member, List<_SprintTask> rows, int index) {
    final estimate = rows.fold(0.0, (sum, t) => sum + t.estimate);
    final used = rows.fold(0.0, (sum, t) => sum + t.used);
    final remaining = rows.fold(0.0, (sum, t) => sum + t.remaining);
    final exceeded = rows.fold(0.0, (sum, t) => sum + t.exceeded);
    final number = (index + 1).toString().padLeft(2, '0');
    return Container(
      height: 36,
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        border: Border(
          top: BorderSide(color: AppColors.outline, width: 2),
          bottom: BorderSide(color: AppColors.outline, width: 1.5),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: _taskColumnWidth + _priorityColWidth + _statusColWidth,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    border: Border.all(color: AppColors.outline, width: 1.5),
                    boxShadow: AppShadows.badge,
                  ),
                  child: Text(
                    number,
                    style: TextStyle(
                      fontSize: 9,
                      fontWeight: FontWeight.w900,
                      color: AppColors.text,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    member,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w900,
                      color: AppColors.text,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  '· ${rows.length} ${rows.length == 1 ? 'tarea' : 'tareas'}',
                  style: TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.w700,
                    color: AppColors.mutedStrong,
                  ),
                ),
              ],
            ),
          ),
          _buildMemberStatCell(estimate, _hoursColWidth, AppColors.warningTint),
          _buildMemberStatCell(used, _usedColWidth, AppColors.infoTint),
          _buildMemberStatCell(
            remaining,
            _remainingColWidth,
            AppColors.successTint,
            exceeded: exceeded,
          ),
          for (var i = 0; i < _days.length; i++)
            Container(
              width: _dayColumnWidth,
              decoration: BoxDecoration(
                border: Border(
                  left: BorderSide(color: AppColors.outline, width: 1.5),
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
        border: Border(left: BorderSide(color: AppColors.outline, width: 1.5)),
      ),
      child: Text(
        exceeded > 0 ? '0h' : formatBurndownHours(value),
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w900,
          color: exceeded > 0 ? AppColors.error : AppColors.text,
        ),
      ),
    );
  }

  Widget _buildTaskRow(_SprintTask task) {
    return Container(
      height: 46,
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border(
          bottom: BorderSide(color: AppColors.outline, width: 1.5),
        ),
      ),
      child: Row(
        children: [
          SizedBox(
            width: _taskColumnWidth,
            child: ClickCursor(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _showTaskDetail(task),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          task.task,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: AppColors.text,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 16,
                        color: AppColors.mutedStrong,
                      ),
                    ],
                  ),
                ),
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
          for (final day in _dayKeys)
            SizedBox(
              width: _dayColumnWidth,
              child: Container(
                decoration: BoxDecoration(
                  border: Border(
                    left: BorderSide(color: AppColors.outline, width: 1.5),
                  ),
                ),
                child: _DayCell(
                  value: task.days[day] ?? 0.0,
                  onTap: () => _showImputeHours(task, day),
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
      padding: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(
        border: Border(left: BorderSide(color: AppColors.outline, width: 1.5)),
      ),
      child: child,
    );
  }

  Widget _hoursText(double value) => Text(
    formatBurndownHours(value),
    style: TextStyle(
      fontSize: 10.5,
      fontWeight: FontWeight.w800,
      color: AppColors.text,
    ),
  );

  Widget _remainingText(_SprintTask task) {
    if (task.exceeded > 0) {
      return Text(
        '0h\n${formatBurndownHours(task.exceeded)} excedidas',
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: 8,
          fontWeight: FontWeight.w900,
          color: AppColors.error,
          height: 1.1,
        ),
      );
    }
    return Text(
      formatBurndownHours(task.remaining),
      style: TextStyle(
        fontSize: 10.5,
        fontWeight: FontWeight.w900,
        color: task.remaining == 0 ? AppColors.successDeep : AppColors.text,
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
  });

  final String member;
  final String task;
  final String priority;
  final String status;
  final double estimate;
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

class _NewSprintDialog extends StatefulWidget {
  const _NewSprintDialog({
    required this.nameController,
    required this.goalController,
  });

  final TextEditingController nameController;
  final TextEditingController goalController;

  @override
  State<_NewSprintDialog> createState() => _NewSprintDialogState();
}

class _NewSprintDialogState extends State<_NewSprintDialog> {
  String? _nameError;

  void _submit() {
    if (widget.nameController.text.trim().isEmpty) {
      setState(() => _nameError = 'El nombre es obligatorio.');
      return;
    }
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return NeobrutalistDialog(
      title: 'NUEVO SPRINT',
      confirmLabel: 'Crear',
      cancelLabel: 'Cancelar',
      closeOnConfirm: false,
      onConfirm: _submit,
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const AppFieldLabel('NOMBRE'),
            const SizedBox(height: 4),
            TextField(
              controller: widget.nameController,
              autofocus: true,
              style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 13,
                color: AppColors.text,
              ),
              decoration: appInputDecoration(
                'Ej: Sprint 4',
              ).copyWith(errorText: _nameError),
            ),
            const SizedBox(height: 12),
            const AppFieldLabel('OBJETIVO (OPCIONAL)'),
            const SizedBox(height: 4),
            TextField(
              controller: widget.goalController,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 13,
                color: AppColors.text,
              ),
              decoration: appInputDecoration('Ej: Terminar módulo de notas'),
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

class _DayCell extends StatelessWidget {
  const _DayCell({required this.value, required this.onTap});

  final double value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final hasHours = value > 0;
    return ClickCursor(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          height: double.infinity,
          alignment: Alignment.center,
          color: hasHours ? AppColors.accentYellow : Colors.transparent,
          child: Text(
            hasHours ? formatBurndownHours(value) : '–',
            style: TextStyle(
              fontWeight: hasHours ? FontWeight.w900 : FontWeight.w600,
              fontSize: hasHours ? 10.5 : 10,
              color: hasHours ? AppColors.text : AppColors.muted,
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
          color: AppColors.text,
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

  Color get _fg => priority.trim().toLowerCase() == 'alta'
      ? AppColors.surface
      : AppColors.text;

  @override
  Widget build(BuildContext context) {
    final chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: _bg,
        border: Border.all(color: AppColors.outline, width: 1.5),
        borderRadius: BorderRadius.circular(AppDimens.radiusChip),
        boxShadow: AppShadows.badge,
      ),
      child: Text(
        priority.toUpperCase(),
        style: TextStyle(fontSize: 9, fontWeight: FontWeight.w900, color: _fg),
        textAlign: TextAlign.center,
      ),
    );

    if (onChanged == null) return chip;

    return PopupMenuButton<String>(
      onSelected: onChanged,
      itemBuilder: (context) => [
        for (final p in const ['alta', 'media', 'baja'])
          PopupMenuItem<String>(
            value: p,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: switch (p) {
                      'alta' => AppColors.errorDeep,
                      'media' => AppColors.accentYellow,
                      _ => AppColors.surfaceLow,
                    },
                    border: Border.all(color: AppColors.outline, width: 1),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  p.toUpperCase(),
                  style: TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 11,
                    color: AppColors.text,
                  ),
                ),
              ],
            ),
          ),
      ],
      child: chip,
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

  @override
  Widget build(BuildContext context) {
    final chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      decoration: BoxDecoration(
        color: color,
        border: Border.all(color: AppColors.outline, width: 1.5),
        borderRadius: BorderRadius.circular(AppDimens.radiusChip),
        boxShadow: AppShadows.badge,
      ),
      child: Text(
        status.toUpperCase(),
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: 9,
          fontWeight: FontWeight.w900,
          color: AppColors.text,
        ),
      ),
    );

    if (onChanged == null) return chip;

    return PopupMenuButton<String>(
      onSelected: onChanged,
      itemBuilder: (context) => [
        for (final s in const [
          'Sin empezar',
          'En proceso',
          'Pendiente',
          'Listo',
        ])
          PopupMenuItem<String>(
            value: s,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: _statusChipColor(s),
                    border: Border.all(color: AppColors.outline, width: 1),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  s.toUpperCase(),
                  style: TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 11,
                    color: AppColors.text,
                  ),
                ),
              ],
            ),
          ),
      ],
      child: chip,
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
          GestureDetector(
            onTap: () => onChanged(option),
            child: AnimatedContainer(
              duration: AppMotion.fast,
              curve: AppMotion.standard,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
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
                  color: value == option ? AppColors.surface : AppColors.text,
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
