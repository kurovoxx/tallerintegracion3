// Ruta: front/lib/features/workspace/kanban_screen.dart
//
// 'Tablero Analógico de Taller': placas industriales, fichas técnicas con
// sellos de prioridad, etiquetas engrapadas y arrastre con feedback rígido.
// Consume tokens de core/theme/app_theme.dart y core/widgets/neobrutalism.dart.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MaxLengthEnforcement;

import '../../core/common_widgets.dart';
import '../../core/models/social_models.dart';
import '../../core/services/social_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/app_error_dialog.dart';
import '../../core/widgets/neobrutalism.dart';
import '../../core/widgets/task_title.dart';
import '../../core/widgets/user_avatar.dart';
import '../groups/group_permission_switch.dart';
import '../groups/group_refresh.dart';

const List<String> _kAssignees = ['Tú', 'Sofía', 'Matías', 'Ana'];
const String _kKanbanTitleRequiredError = 'El título es obligatorio.';
const String _kKanbanTitleTooLongError =
    'El título no puede superar los 300 caracteres.';

String? _validateKanbanTitle(String? raw) {
  final title = raw?.trim() ?? '';
  if (title.isEmpty) return _kKanbanTitleRequiredError;
  if (title.runes.length > kTaskTitleMaxLength) {
    return _kKanbanTitleTooLongError;
  }
  return null;
}

String _kanbanErrorText(Object error, String fallback) {
  if (error is SocialApiException) {
    if (error.statusCode == 403) {
      return 'No tienes permiso para editar el tablero. Pide a un '
          'administrador del grupo que habilite «Editar kanban» para ti o '
          'para todo el grupo.';
    }
    if (error.code == 'title_too_long') return _kKanbanTitleTooLongError;
    if (error.code == 'invalid_title') return _kKanbanTitleRequiredError;
  }
  return fallback;
}

enum _TaskPriority {
  alta('Alta'),
  media('Media'),
  baja('Baja');

  const _TaskPriority(this.label);

  final String label;
}

class _KanbanTask {
  const _KanbanTask({
    required this.id,
    required this.title,
    required this.subject,
    required this.assignee,
    required this.priority,
    this.description = '',
    this.backendId,
    this.assigneePhotoUrl,
  });

  final String id;
  final String title;
  final String subject;
  final String assignee;
  final _TaskPriority? priority;

  /// Descripción opcional persistida en el backend (description).
  final String description;

  /// Id backend (todo task). Null = ficha local de vista previa.
  final String? backendId;

  /// Miniatura del responsable (photo_thumb_url del miembro del grupo).
  final String? assigneePhotoUrl;

  bool get isReal => backendId != null && backendId!.isNotEmpty;
}

class _KanbanColumnData {
  _KanbanColumnData({
    required this.title,
    required this.code,
    required this.tasks,
  });

  final String title;
  final String code;
  final List<_KanbanTask> tasks;
}

class _ColumnPlateStyle {
  const _ColumnPlateStyle({
    required this.color,
    required this.foreground,
    required this.icon,
  });

  final Color color;
  final Color foreground;
  final IconData icon;
}

_ColumnPlateStyle _plateStyleFor(String title) {
  switch (title) {
    case 'En Progreso':
      return _ColumnPlateStyle(
        color: AppColors.accentBlue,
        foreground: AppColors.surface,
        icon: Icons.engineering_rounded,
      );
    case 'Finalizado':
      return _ColumnPlateStyle(
        color: AppColors.success,
        foreground: AppColors.text,
        icon: Icons.task_alt_rounded,
      );
    case 'Por Hacer':
    default:
      return _ColumnPlateStyle(
        color: AppColors.accentYellow,
        foreground: AppColors.text,
        icon: Icons.construction_rounded,
      );
  }
}

/// Botones de las fichas en el celular: los 26–30 px de escritorio eran muy
/// chicos para el dedo.
const double _kCompactTouchSize = 40;

class KanbanScreen extends StatefulWidget {
  const KanbanScreen({super.key, this.groupId, SocialService? service})
    : _serviceOverride = service;

  final String? groupId;
  final SocialService? _serviceOverride;

  @override
  State<KanbanScreen> createState() => _KanbanScreenState();
}

class _KanbanScreenState extends State<KanbanScreen>
    with GroupRefresh<KanbanScreen> {
  @override
  Future<void> refreshGroup() async {
    if (!_loadingReal) await _loadReal();
  }

  late final SocialService _social;
  bool _loadingReal = false;
  String? _realError;
  List<TodoTask> _realTodo = const [];
  List<TodoTask> _realDoing = const [];
  List<TodoTask> _realDone = const [];
  bool _creatingReal = false;

  PageController _pageController = PageController();
  int _selectedColumn = 0;

  @override
  void initState() {
    super.initState();
    _social = widget._serviceOverride ?? SocialService();
    if (_isRealGroup) _loadReal();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Al girar el celular se desarman las páginas: las próximas parten en la
    // columna elegida y no en la primera.
    if (!context.isCompact && _pageController.hasClients) {
      final previous = _pageController;
      WidgetsBinding.instance.addPostFrameCallback((_) => previous.dispose());
      _pageController = PageController(initialPage: _selectedColumn);
    }
  }

  bool get _isRealGroup {
    final id = widget.groupId?.trim() ?? '';
    final uuid = RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
    );
    return id.isNotEmpty && uuid.hasMatch(id);
  }

  // Lectura: GET /groups/:id/workspace.kanban (todo/in_progress/done).
  //
  // silent=true (tras crear/editar/mover/eliminar): el tablero se queda en
  // pantalla y solo se reemplazan los datos. Antes cada acción ponía el
  // spinner, el tablero se destruía y se perdía scroll y columna visible
  // ("se reinicia todo el kanban").
  Future<void> _loadReal({bool silent = false}) async {
    if (!_isRealGroup) return;
    if (!mounted) return;
    final keepBoard = silent && _realError == null;
    if (!keepBoard) {
      setState(() {
        _loadingReal = true;
        _realError = null;
      });
    }
    try {
      final ws = await _social.getWorkspace(widget.groupId!.trim());
      if (!mounted) return;
      setState(() {
        _realTodo = ws.todo;
        _realDoing = ws.inProgress;
        _realDone = ws.done;
        _loadingReal = false;
      });
      // Nombres de responsables (best-effort; sin ellos, id corto).
      try {
        final members = await _social.listMembers(widget.groupId!.trim());
        if (!mounted) return;
        setState(() {
          _memberById = {for (final m in members) m.userId: m};
        });
      } catch (_) {}
    } catch (_) {
      if (!mounted) return;
      if (keepBoard) {
        // Refresco en segundo plano: se conserva el tablero ya visible.
        showAppErrorDialog(
          context,
          message: 'No se pudo actualizar el tablero.',
        );
        return;
      }
      setState(() {
        _realError = 'No se pudo cargar el tablero.';
        _loadingReal = false;
      });
    }
  }

  /// Copia de la tarea con otro estado (el modelo es inmutable).
  TodoTask _withStatus(TodoTask t, String status) => TodoTask(
    id: t.id,
    groupId: t.groupId,
    boardId: t.boardId,
    boardName: t.boardName,
    title: t.title,
    status: status,
    assignedTo: t.assignedTo,
    dueDate: t.dueDate,
    description: t.description,
    createdAt: t.createdAt,
    updatedAt: t.updatedAt,
  );

  /// Mueve la tarea entre columnas solo en memoria (cambio optimista).
  void _moveLocally(String taskId, String status) {
    final all = [..._realTodo, ..._realDoing, ..._realDone];
    final idx = all.indexWhere((t) => t.id == taskId);
    if (idx < 0) return;
    final updated = _withStatus(all[idx], status);
    bool keep(TodoTask t) => t.id != taskId;
    _realTodo = _realTodo.where(keep).toList();
    _realDoing = _realDoing.where(keep).toList();
    _realDone = _realDone.where(keep).toList();
    switch (status) {
      case 'in_progress':
        _realDoing = [..._realDoing, updated];
      case 'done':
        _realDone = [..._realDone, updated];
      default:
        _realTodo = [..._realTodo, updated];
    }
  }

  /// Miembros del grupo para el selector de responsable.
  /// El backend enriquece con display_name/email cuando puede.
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

  Future<void> _createRealTodo(String status) async {
    if (!_isRealGroup || _creatingReal) return;
    final members = await _loadMembers();
    if (!mounted) return;
    if (members == null) return;
    var newTitle = '';
    var newDescription = '';
    GroupMember? selected;
    final formKey = GlobalKey<FormState>();
    final ok = await showNeobrutalistDialog<bool>(
      context: context,
      dialog: NeobrutalistDialog(
        title: 'NUEVA TAREA',
        confirmLabel: 'Crear',
        cancelLabel: 'Cancelar',
        closeOnConfirm: false,
        onConfirm: () {
          if (formKey.currentState?.validate() ?? false) {
            Navigator.of(context).pop(true);
          }
        },
        content: StatefulBuilder(
          builder: (context, setDialogState) => Form(
            key: formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const AppFieldLabel('Título (requerido)'),
                const SizedBox(height: 4),
                TextFormField(
                  key: const ValueKey('kanban-create-title'),
                  initialValue: newTitle,
                  maxLength: kTaskTitleMaxLength,
                  maxLengthEnforcement: MaxLengthEnforcement.none,
                  inputFormatters: const [
                    RuneLengthLimitingTextInputFormatter(kTaskTitleMaxLength),
                  ],
                  buildCounter:
                      (
                        context, {
                        required currentLength,
                        required isFocused,
                        required maxLength,
                      }) {
                        final count = newTitle.runes.length;
                        final limit = maxLength ?? kTaskTitleMaxLength;
                        return Text(
                          '$count/$limit',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: count > limit
                                ? AppColors.error
                                : AppColors.mutedStrong,
                          ),
                        );
                      },
                  autovalidateMode: AutovalidateMode.onUserInteraction,
                  validator: _validateKanbanTitle,
                  onChanged: (v) => newTitle = v,
                  decoration: appInputDecoration(
                    'Título (requerido)',
                  ).copyWith(errorMaxLines: 2),
                ),
                const SizedBox(height: 8),
                const AppFieldLabel('Responsable (opcional)'),
                const SizedBox(height: 4),
                NeobrutalistSelectField<String?>(
                  // userId estable (no el objeto) para comparar la selección.
                  value: selected?.userId,
                  hint: 'Sin asignar',
                  dialogTitle: 'Responsable',
                  icon: Icons.person_outline_rounded,
                  options: [
                    const NeobrutalistSelectOption<String?>(
                      value: null,
                      label: 'Sin asignar',
                      icon: Icons.person_off_outlined,
                    ),
                    for (final m in members)
                      NeobrutalistSelectOption<String?>(
                        value: m.userId,
                        label: m.displayLabel,
                      ),
                  ],
                  onChanged: (id) => setDialogState(() {
                    selected = null;
                    for (final m in members) {
                      if (m.userId == id) selected = m;
                    }
                  }),
                ),
                const SizedBox(height: 8),
                const AppFieldLabel('Descripción (opcional)'),
                const SizedBox(height: 4),
                TextFormField(
                  key: const ValueKey('kanban-create-description'),
                  initialValue: newDescription,
                  onChanged: (v) => newDescription = v,
                  minLines: 2,
                  maxLines: 3,
                  maxLength: 400,
                  decoration: appInputDecoration('Detalle breve de la tarea'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final title = newTitle.trim();
    final description = newDescription.trim();
    if (ok != true || !mounted) return;
    if (title.isEmpty) return;
    setState(() => _creatingReal = true);
    try {
      await _social.createTodo(
        groupId: widget.groupId!.trim(),
        title: title,
        status: status,
        assignedTo: selected?.userId,
        description: description,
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
        message: _kanbanErrorText(e, 'No se pudo crear la tarea.'),
      );
    } finally {
      if (mounted) setState(() => _creatingReal = false);
    }
  }

  Future<void> _editRealTodo({
    required String taskId,
    required String title,
    required String status,
    required String description,
  }) async {
    if (!_isRealGroup) return;
    var newTitle = title;
    var newDescription = description;
    String next = status;
    final formKey = GlobalKey<FormState>();
    final ok = await showNeobrutalistDialog<bool>(
      context: context,
      dialog: NeobrutalistDialog(
        title: 'EDITAR TAREA',
        confirmLabel: 'Guardar',
        cancelLabel: 'Cancelar',
        closeOnConfirm: false,
        onConfirm: () {
          if (formKey.currentState?.validate() ?? false) {
            Navigator.of(context).pop(true);
          }
        },
        content: StatefulBuilder(
          builder: (context, setDialogState) => Form(
            key: formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const AppFieldLabel('Título (requerido)'),
                const SizedBox(height: 4),
                TextFormField(
                  key: const ValueKey('kanban-edit-title'),
                  initialValue: newTitle,
                  maxLength: kTaskTitleMaxLength,
                  maxLengthEnforcement: MaxLengthEnforcement.none,
                  inputFormatters: const [
                    RuneLengthLimitingTextInputFormatter(kTaskTitleMaxLength),
                  ],
                  buildCounter:
                      (
                        context, {
                        required currentLength,
                        required isFocused,
                        required maxLength,
                      }) {
                        final count = newTitle.runes.length;
                        final limit = maxLength ?? kTaskTitleMaxLength;
                        return Text(
                          '$count/$limit',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: count > limit
                                ? AppColors.error
                                : AppColors.mutedStrong,
                          ),
                        );
                      },
                  autovalidateMode: AutovalidateMode.onUserInteraction,
                  validator: _validateKanbanTitle,
                  onChanged: (v) => newTitle = v,
                  decoration: appInputDecoration(
                    'Título (requerido)',
                  ).copyWith(errorMaxLines: 2),
                ),
                const SizedBox(height: 8),
                const AppFieldLabel('Estado'),
                const SizedBox(height: 4),
                NeobrutalistSelectField<String>(
                  value: const ['todo', 'in_progress', 'done'].contains(next)
                      ? next
                      : 'todo',
                  dialogTitle: 'Estado',
                  options: const [
                    NeobrutalistSelectOption(value: 'todo', label: 'Por hacer'),
                    NeobrutalistSelectOption(
                      value: 'in_progress',
                      label: 'En progreso',
                    ),
                    NeobrutalistSelectOption(
                      value: 'done',
                      label: 'Finalizada',
                    ),
                  ],
                  onChanged: (v) => setDialogState(() => next = v),
                ),
                const SizedBox(height: 8),
                const AppFieldLabel('Descripción (opcional)'),
                const SizedBox(height: 4),
                TextFormField(
                  key: const ValueKey('kanban-edit-description'),
                  initialValue: newDescription,
                  onChanged: (v) => newDescription = v,
                  minLines: 2,
                  maxLines: 3,
                  maxLength: 400,
                  decoration: appInputDecoration('Detalle breve de la tarea'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final trimmedTitle = newTitle.trim();
    final trimmedDescription = newDescription.trim();
    if (ok != true || !mounted) return;
    if (trimmedTitle.isEmpty) return;
    try {
      await _social.updateTodo(
        groupId: widget.groupId!.trim(),
        taskId: taskId,
        title: trimmedTitle,
        status: next,
        description: trimmedDescription,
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
        message: _kanbanErrorText(e, 'No se pudo actualizar la tarea.'),
      );
    }
  }

  Future<void> _deleteRealTodo({
    required String taskId,
    required String title,
  }) async {
    if (!_isRealGroup) return;
    final ok = await showNeobrutalistDialog<bool>(
      context: context,
      dialog: NeobrutalistDialog(
        title: 'ELIMINAR TAREA',
        confirmLabel: 'Eliminar',
        cancelLabel: 'Cancelar',
        confirmVariant: NeobrutalistButtonVariant.danger,
        closeOnConfirm: false,
        onConfirm: () => Navigator.of(context).pop(true),
        content: Text('¿Eliminar "$title"?'),
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await _social.deleteTodo(groupId: widget.groupId!.trim(), taskId: taskId);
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
        message: _kanbanErrorText(e, 'No se pudo eliminar la tarea.'),
      );
    }
  }

  Future<void> _moveRealTodo({
    required String taskId,
    required String currentStatus,
    required String status,
  }) async {
    if (!_isRealGroup) return;
    if (currentStatus == status) return;
    // Optimista: la ficha cambia de columna al instante; si falla se revierte.
    final before = (_realTodo, _realDoing, _realDone);
    setState(() => _moveLocally(taskId, status));
    try {
      await _social.updateTodo(
        groupId: widget.groupId!.trim(),
        taskId: taskId,
        status: status,
      );
      if (!mounted) return;
      await _loadReal(silent: true);
    } on SocialApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _realTodo = before.$1;
        _realDoing = before.$2;
        _realDone = before.$3;
      });
      showAppErrorDialog(
        context,
        message: _kanbanErrorText(e, 'No se pudo mover la tarea.'),
      );
      await _loadReal(silent: true);
    }
  }

  final List<_KanbanColumnData> _previewColumns = [
    _KanbanColumnData(
      title: 'Por Hacer',
      code: 'PLC-01',
      tasks: [
        const _KanbanTask(
          id: 't1',
          title: 'Investigar derivadas',
          subject: 'MAT1002',
          assignee: 'Sofía',
          priority: _TaskPriority.alta,
        ),
        const _KanbanTask(
          id: 't2',
          title: 'Resumen de apuntes',
          subject: 'MAT1002',
          assignee: 'Tú',
          priority: _TaskPriority.media,
        ),
      ],
    ),
    _KanbanColumnData(
      title: 'En Progreso',
      code: 'PLC-02',
      tasks: [
        const _KanbanTask(
          id: 't3',
          title: 'Ejercicios capítulo 3',
          subject: 'MAT1002',
          assignee: 'Matías',
          priority: _TaskPriority.alta,
        ),
      ],
    ),
    _KanbanColumnData(
      title: 'Finalizado',
      code: 'PLC-03',
      tasks: [
        const _KanbanTask(
          id: 't4',
          title: 'Mapa conceptual',
          subject: 'MAT1002',
          assignee: 'Ana',
          priority: _TaskPriority.baja,
        ),
      ],
    ),
  ];

  /// Columnas del tablero: con grupo (cargado y sin error) siempre son las
  /// fichas reales del backend, aunque estén vacías; sin grupo, vista
  /// previa local de ejemplo.
  List<_KanbanColumnData> get _columns {
    if (_showingRealBoard) {
      return [
        _KanbanColumnData(
          title: 'Por Hacer',
          code: 'PLC-01',
          tasks: _realCards('todo'),
        ),
        _KanbanColumnData(
          title: 'En Progreso',
          code: 'PLC-02',
          tasks: _realCards('in_progress'),
        ),
        _KanbanColumnData(
          title: 'Finalizado',
          code: 'PLC-03',
          tasks: _realCards('done'),
        ),
      ];
    }
    return _previewColumns;
  }

  /// Nombre visible del responsable (display_name/email) o id corto.
  Map<String, GroupMember> _memberById = {};

  List<_KanbanTask> _realCards(String status) {
    final all = [..._realTodo, ..._realDoing, ..._realDone];
    return [
      for (final t in all.where((t) => t.status == status))
        _KanbanTask(
          id: t.id,
          title: t.title,
          // Sin "GENERAL" falso: solo se muestra si el backend trae un
          // board_name significativo (no vacío ni "general" por defecto).
          subject: _realBoardLabel(t.boardName),
          assignee: _displayForTodo(t.assignedTo),
          assigneePhotoUrl: _assigneePhotoFor(t.assignedTo),
          priority: null,
          description: t.description?.trim() ?? '',
          backendId: t.id,
        ),
    ];
  }

  String? _assigneePhotoFor(String? userId) {
    if (userId == null || userId.isEmpty) return null;
    return _memberById[userId]?.photoThumbUrl;
  }

  static String _realBoardLabel(String raw) {
    final t = raw.trim();
    if (t.isEmpty) return '';
    if (t.toLowerCase() == 'general') return '';
    return t;
  }

  String _displayForTodo(String? userId) {
    if (userId == null || userId.isEmpty) return 'Sin asignar';
    final m = _memberById[userId];
    if (m != null) return m.displayLabel;
    return userId.length > 8 ? '${userId.substring(0, 8)}…' : userId;
  }

  static String _statusForColumn(String title) {
    switch (title) {
      case 'En Progreso':
        return 'in_progress';
      case 'Finalizado':
        return 'done';
      default:
        return 'todo';
    }
  }

  /// Menú contextual de una ficha real: ver detalle, editar o eliminar.
  Future<void> _cardMenu(_KanbanTask task) async {
    if (task.backendId == null) return;
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      barrierColor: AppColors.scrim,
      builder: (_) => _CardMenuSheet(title: task.title),
    );
    if (action == null || !mounted) return;
    final repo = [
      ..._realTodo,
      ..._realDoing,
      ..._realDone,
    ].where((t) => t.id == task.backendId).toList();
    if (repo.isEmpty) return;
    if (action == 'detail') {
      await _showRealTodoDetail(repo.first);
    } else if (action == 'edit') {
      await _editRealTodo(
        taskId: repo.first.id,
        title: repo.first.title,
        status: repo.first.status,
        description: repo.first.description ?? '',
      );
    } else if (action == 'delete') {
      await _deleteRealTodo(taskId: repo.first.id, title: repo.first.title);
    }
  }

  static String _todoStatusLabel(String status) {
    switch (status) {
      case 'in_progress':
        return 'En progreso';
      case 'done':
        return 'Finalizado';
      default:
        return 'Por hacer';
    }
  }

  /// Detalle real de una ficha: título, estado, responsable y descripción
  /// completa (o «Sin descripción» en tareas antiguas), con editar/eliminar.
  Future<void> _showRealTodoDetail(TodoTask task) async {
    final description = task.description?.trim() ?? '';
    final action = await showNeobrutalistDialog<String>(
      context: context,
      dialog: NeobrutalistDialog(
        title: 'KANBAN / DETALLE DE TAREA',
        maxWidth: 560,
        onClose: () => Navigator.of(context).pop(),
        actions: [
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
        ],
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              task.title,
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
                _PlateCodeTag(
                  code: _todoStatusLabel(task.status).toUpperCase(),
                  background: AppColors.warningTint,
                ),
                _AssigneeSticker(
                  name: _displayForTodo(task.assignedTo),
                  photoUrl: _assigneePhotoFor(task.assignedTo),
                ),
                if (_realBoardLabel(task.boardName).isNotEmpty)
                  _PlateCodeTag(
                    code: _realBoardLabel(task.boardName),
                    background: AppColors.bg,
                  ),
              ],
            ),
            const SizedBox(height: 14),
            const AppFieldLabel('DESCRIPCIÓN'),
            const SizedBox(height: 6),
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
                description.isEmpty ? 'Sin descripción' : description,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: description.isEmpty
                      ? FontWeight.w500
                      : FontWeight.w700,
                  fontStyle: description.isEmpty
                      ? FontStyle.italic
                      : FontStyle.normal,
                  color: description.isEmpty
                      ? AppColors.mutedStrong
                      : AppColors.text,
                  height: 1.4,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (action == 'edit') {
      await _editRealTodo(
        taskId: task.id,
        title: task.title,
        status: task.status,
        description: description,
      );
    } else if (action == 'delete') {
      await _deleteRealTodo(taskId: task.id, title: task.title);
    }
  }

  @override
  void dispose() {
    _pageController.dispose();
    if (widget._serviceOverride == null) _social.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(KanbanScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Cambio de grupo: limpiar todo lo del anterior y cargar el nuevo.
    if (oldWidget.groupId?.trim() != widget.groupId?.trim()) {
      _realTodo = const [];
      _realDoing = const [];
      _realDone = const [];
      _memberById = {};
      _realError = null;
      _loadingReal = false;
      _creatingReal = false;
      if (_isRealGroup) _loadReal();
      if (mounted) setState(() {});
    }
  }

  _KanbanColumnData _columnOf(_KanbanTask task) =>
      _columns.firstWhere((column) => column.tasks.contains(task));

  void _moveTask(
    _KanbanTask task,
    _KanbanColumnData from,
    _KanbanColumnData to,
  ) {
    if (identical(from, to)) return;
    // Ficha real: el movimiento persiste por PATCH.
    if (task.isReal) {
      _moveRealTodo(
        taskId: task.backendId!,
        currentStatus: _statusForColumn(from.title),
        status: _statusForColumn(to.title),
      );
      return;
    }
    // Sin grupo solo se permite movimiento local en la vista previa.
    if (_isRealGroup) return;
    setState(() {
      from.tasks.remove(task);
      to.tasks.add(task);
    });
  }

  Future<void> _openNewTaskSheet(_KanbanColumnData column) async {
    // Con grupo se crea por backend con selector de responsable.
    if (_isRealGroup) {
      await _createRealTodo(_statusForColumn(column.title));
      return;
    }
    final task = await showModalBottomSheet<_KanbanTask>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: AppColors.scrim,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.zero),
      builder: (_) => _NewTaskSheet(columnTitle: column.title),
    );
    if (task == null || !mounted) return;
    setState(() => column.tasks.add(task));
  }

  /// true cuando el tablero rico muestra fichas del backend (incluso vacío:
  /// las tres columnas siguen visibles con su estado vacío).
  bool get _showingRealBoard =>
      _isRealGroup && !_loadingReal && _realError == null;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!_isRealGroup) ...[
              _buildRealPanel(),
              Expanded(child: _buildBoard()),
            ] else ...[
              Expanded(
                child: _loadingReal || _realError != null
                    ? _buildRealLists()
                    : _buildBoard(),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Recargar integrado al encabezado rico (sin caja blanca duplicada).
  Widget _buildReloadButton() {
    if (!_isRealGroup) return const SizedBox.shrink();
    return NeobrutalistButton(
      label: 'Recargar',
      icon: Icons.refresh_rounded,
      variant: NeobrutalistButtonVariant.secondary,
      onPressed: _loadingReal ? null : _loadReal,
    );
  }

  // Carga / error / vacío del grupo. Con datos se muestra el tablero rico.
  Widget _buildRealLists() {
    if (_loadingReal) {
      return const Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    if (_realError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'NO SE PUDO CARGAR EL TABLERO',
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 13,
                  color: AppColors.text,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'No se pudo cargar el tablero.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: AppColors.mutedStrong,
                ),
              ),
              const SizedBox(height: 12),
              NeobrutalistButton(
                label: 'Reintentar',
                icon: Icons.refresh_rounded,
                variant: NeobrutalistButtonVariant.accent,
                onPressed: _loadReal,
              ),
            ],
          ),
        ),
      );
    }
    if (_realTodo.isEmpty && _realDoing.isEmpty && _realDone.isEmpty) {
      return Center(
        child: Padding(
          padding: EdgeInsets.all(16),
          child: Text(
            'Aún no hay tareas.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: AppColors.mutedStrong,
            ),
          ),
        ),
      );
    }
    // Con datos se muestra el tablero rico (ver build()).
    return const SizedBox.shrink();
  }

  /// Aviso de vista previa (solo sin grupo). En modo real se usa
  /// [_buildRealHeader] + tablero.
  Widget _buildRealPanel() {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radius),
      ),
      child: Text(
        'Selecciona un grupo para ver su tablero. '
        'Abajo: vista previa local de ejemplo.',
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: AppColors.mutedStrong,
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Layout
  // ---------------------------------------------------------------------------

  Widget _buildBoard() {
    if (context.isCompact) return _buildCompactBoard();
    if (context.isShort) return _buildShortBoard();
    return _buildWideBoard(expanded: context.isExpanded);
  }

  /// Celular acostado: se desplaza la página completa y cada columna mide lo
  /// que ocupan sus fichas. Con el título fijo no quedaba lugar para ninguna.
  Widget _buildShortBoard() {
    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(vertical: AppDimens.spaceLg),
      physics: const BouncingScrollPhysics(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppDimens.spaceLg),
            child: _buildBoardHeader(compact: true),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            // El margen va dentro del scroll: así no recorta las sombras.
            padding: const EdgeInsets.all(AppDimens.spaceLg),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: AppDimens.spaceMd,
              children: [
                for (var i = 0; i < _columns.length; i++)
                  SizedBox(
                    width: 328,
                    child: _buildColumn(i, fitsContent: true),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWideBoard({required bool expanded}) {
    return MaxWidthContainer(
      maxWidth: AppDimens.contentMaxWidth,
      padding: EdgeInsets.fromLTRB(
        expanded ? AppDimens.spaceXl : AppDimens.spaceLg,
        AppDimens.spaceXl,
        expanded ? AppDimens.spaceXl : AppDimens.spaceLg,
        AppDimens.spaceXxl,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildBoardHeader(compact: false),
          const SizedBox(height: AppDimens.spaceXl),
          Expanded(
            child: expanded
                ? _buildExpandedColumns()
                : _buildScrollableColumns(),
          ),
        ],
      ),
    );
  }

  /// Al bajar por las fichas primero se va el título, y la columna gana ese
  /// alto: fijo, en un celular bajo dejaba una sola ficha a la vista.
  Widget _buildCompactBoard() {
    const side = EdgeInsets.symmetric(horizontal: AppDimens.spaceLg);
    const gap = SizedBox(height: AppDimens.spaceLg);
    const halfGap = SizedBox(height: AppDimens.spaceSm);
    // Con texto ampliado las pestañas ocupan varias filas: se van con el título.
    final large = context.hasLargeText;
    final tabs = Padding(padding: side, child: _buildCompactTabs());
    // Alto para la placa y parte de una ficha aunque el título llene la vista.
    final minHeight = 120 * MediaQuery.textScalerOf(context).scale(1);
    return NestedScrollView(
      headerSliverBuilder: (context, _) => [
        SliverToBoxAdapter(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: AppDimens.spaceXl),
              Padding(padding: side, child: _buildBoardHeader(compact: true)),
              halfGap,
              if (large) ...[halfGap, tabs, halfGap],
            ],
          ),
        ),
      ],
      body: LayoutBuilder(
        builder: (context, box) {
          final height = math.max(box.maxHeight, minHeight);
          return OverflowBox(
            alignment: Alignment.topCenter,
            minHeight: height,
            maxHeight: height,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                halfGap,
                if (!large) ...[tabs, gap],
                Expanded(child: _buildColumnPages()),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildColumnPages() {
    return PageView.builder(
      controller: _pageController,
      physics: const BouncingScrollPhysics(),
      onPageChanged: (index) => setState(() => _selectedColumn = index),
      itemCount: _columns.length,
      itemBuilder: (context, index) {
        return Padding(
          // Margen por página: el PageView recortaba la sombra.
          padding: const EdgeInsets.fromLTRB(
            AppDimens.spaceLg,
            0,
            AppDimens.spaceLg,
            AppDimens.spaceLg,
          ),
          child: _buildColumn(index),
        );
      },
    );
  }

  Widget _buildColumn(int index, {bool fitsContent = false}) {
    final column = _columns[index];
    return _KanbanColumn(
      column: column,
      onAdd: () => _openNewTaskSheet(column),
      onAcceptTask: (task) => _moveTask(task, _columnOf(task), column),
      onMoveLeft: index > 0
          ? (task) => _moveTask(task, column, _columns[index - 1])
          : null,
      onMoveRight: index < _columns.length - 1
          ? (task) => _moveTask(task, column, _columns[index + 1])
          : null,
      onMenu: _cardMenu,
      dragEnabled: !_showingRealBoard,
      fitsContent: fitsContent,
    );
  }

  Widget _buildExpandedColumns() {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < _columns.length; i++)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppDimens.spaceXs + 2,
              ),
              child: _buildColumn(i),
            ),
          ),
      ],
    );
  }

  Widget _buildScrollableColumns() {
    return ListView(
      scrollDirection: Axis.horizontal,
      physics: const BouncingScrollPhysics(),
      children: [
        for (var i = 0; i < _columns.length; i++)
          SizedBox(
            width: 320,
            child: Padding(
              padding: EdgeInsets.only(
                right: i == _columns.length - 1 ? 0 : AppDimens.spaceMd,
              ),
              child: _buildColumn(i),
            ),
          ),
      ],
    );
  }

  Widget _buildBoardHeader({required bool compact}) {
    // Sin SPRINT 3 hardcodeado: Kanban y Sprint son módulos separados.
    // Recargar vive aquí en modo real (sin caja TABLERO duplicada).
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const _PlateStamp(
                label: 'Tablero analógico de taller',
                icon: Icons.precision_manufacturing_rounded,
              ),
              const SizedBox(height: AppDimens.spaceSm),
              Text(
                'TABLERO KANBAN',
                style: TextStyle(
                  color: AppColors.title,
                  fontWeight: FontWeight.w900,
                  fontSize: compact ? 22 : 28,
                  letterSpacing: -0.5,
                  height: 1.0,
                ),
              ),
              const SizedBox(height: AppDimens.spaceSm),
              Text(
                'Organiza las tareas según su estado.',
                style: TextStyle(
                  color: AppColors.mutedStrong,
                  fontWeight: FontWeight.w700,
                  fontSize: compact ? 12 : 13,
                  height: 1.3,
                ),
              ),
            ],
          ),
        ),
        if (_isRealGroup && !hasGroupToolbar) ...[
          const SizedBox(width: AppDimens.spaceMd),
          // Solo admins: habilita a todos los miembros a modificar el kanban.
          Flexible(
            child: GroupPermissionSwitch(
              groupId: widget.groupId,
              permission: GroupPermission.editKanban,
              label: 'TODOS PUEDEN MODIFICAR',
              service: widget._serviceOverride,
            ),
          ),
          const SizedBox(width: AppDimens.spaceSm),
          _buildReloadButton(),
        ],
      ],
    );
  }

  Widget _buildCompactTabs() {
    // Las tres columnas en una fila; con texto ampliado, en las que hagan falta.
    final large = context.hasLargeText;
    final chips = [
      for (var i = 0; i < _columns.length; i++)
        _BoardTabChip(
          label: '${_columns[i].title} (${_columns[i].tasks.length})',
          style: _plateStyleFor(_columns[i].title),
          active: _selectedColumn == i,
          fill: !large,
          onTap: () {
            setState(() => _selectedColumn = i);
            _pageController.animateToPage(
              i,
              duration: AppMotion.expand,
              curve: AppMotion.standard,
            );
          },
        ),
    ];
    if (large) {
      return Wrap(
        spacing: AppDimens.spaceSm,
        runSpacing: AppDimens.spaceSm,
        children: chips,
      );
    }
    return Row(
      children: [
        for (var i = 0; i < chips.length; i++) ...[
          if (i > 0) const SizedBox(width: AppDimens.spaceSm),
          // Ancho según el largo de la etiqueta, para no achicar ninguna.
          Expanded(flex: chips[i].label.length, child: chips[i]),
        ],
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Placa / columna
// ---------------------------------------------------------------------------

class _KanbanColumn extends StatelessWidget {
  const _KanbanColumn({
    required this.column,
    required this.onAdd,
    required this.onAcceptTask,
    this.onMoveLeft,
    this.onMoveRight,
    this.onMenu,
    this.dragEnabled = true,
    this.fitsContent = false,
  });

  final _KanbanColumnData column;
  final VoidCallback onAdd;
  final ValueChanged<_KanbanTask> onAcceptTask;
  final ValueChanged<_KanbanTask>? onMoveLeft;
  final ValueChanged<_KanbanTask>? onMoveRight;
  final ValueChanged<_KanbanTask>? onMenu;

  /// Sin drag en modo real (el movimiento es explícito por flechas/menú
  /// con PATCH): evita duplicados y fichas flotantes.
  final bool dragEnabled;

  /// Mide lo que ocupan sus fichas, sin scroll propio.
  final bool fitsContent;

  @override
  Widget build(BuildContext context) {
    final style = _plateStyleFor(column.title);
    return Container(
      key: ValueKey('column-${column.title}'),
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
          _buildPlateHeader(
            style,
            showCode: !context.hasLargeText,
            compact: context.scrollsWholePage,
          ),
          if (fitsContent)
            _buildDropZone(context)
          else
            Expanded(child: _buildDropZone(context)),
        ],
      ),
    );
  }

  /// Con texto ampliado se omite el código: el nombre de la columna va antes.
  Widget _buildPlateHeader(
    _ColumnPlateStyle style, {
    required bool showCode,
    required bool compact,
  }) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: AppDimens.spaceMd,
        vertical: compact ? 6 : 10,
      ),
      decoration: BoxDecoration(
        color: style.color,
        border: Border(
          bottom: BorderSide(
            color: AppColors.outline,
            width: AppDimens.borderWidth,
          ),
        ),
      ),
      child: Row(
        children: [
          Icon(style.icon, size: 16, color: style.foreground),
          const SizedBox(width: AppDimens.spaceSm),
          if (showCode) ...[
            _PlateCodeTag(code: column.code, background: AppColors.surface),
            const SizedBox(width: AppDimens.spaceSm),
          ],
          Expanded(
            child: Text(
              column.title.toUpperCase(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight: FontWeight.w900,
                fontSize: 12.5,
                letterSpacing: 0.8,
                color: style.foreground,
              ),
            ),
          ),
          const SizedBox(width: AppDimens.spaceSm),
          _PlateCountBadge(count: column.tasks.length),
          const SizedBox(width: AppDimens.spaceSm),
          NeobrutalistIconButton(
            icon: Icons.add_rounded,
            tooltip: 'Agregar ficha',
            size: compact ? _kCompactTouchSize : 30,
            onPressed: onAdd,
          ),
        ],
      ),
    );
  }

  Widget _buildDropZone(BuildContext context) {
    final content = Stack(
      children: [
        if (column.tasks.isEmpty)
          fitsContent
              ? const Padding(
                  padding: EdgeInsets.symmetric(vertical: AppDimens.spaceXl),
                  child: _EmptyPlate(),
                )
              : const Positioned.fill(child: _EmptyPlate())
        else
          ListView.builder(
            shrinkWrap: fitsContent,
            physics: fitsContent ? const NeverScrollableScrollPhysics() : null,
            padding: const EdgeInsets.fromLTRB(
              AppDimens.spaceSm + 2,
              AppDimens.spaceSm + 2,
              AppDimens.spaceSm + 5,
              AppDimens.spaceXs,
            ),
            itemCount: column.tasks.length,
            itemBuilder: (context, index) {
              final task = column.tasks[index];
              return Padding(
                key: ValueKey(task.id),
                padding: const EdgeInsets.only(bottom: AppDimens.spaceMd),
                child: _buildDraggable(context, task),
              );
            },
          ),
      ],
    );
    if (!dragEnabled) return content;
    return DragTarget<_KanbanTask>(
      onWillAcceptWithDetails: (_) => true,
      onAcceptWithDetails: (details) => onAcceptTask(details.data),
      builder: (context, candidate, rejected) {
        final active = candidate.isNotEmpty;
        return AnimatedContainer(
          duration: AppMotion.fast,
          curve: AppMotion.standard,
          decoration: BoxDecoration(
            color: active ? AppColors.bg : AppColors.surface,
            border: Border.all(
              color: active ? AppColors.border : Colors.transparent,
              width: AppDimens.borderWidth,
            ),
          ),
          child: content,
        );
      },
    );
  }

  Widget _buildDraggable(BuildContext context, _KanbanTask task) {
    // Sin drag (modo real): la ficha es estática; el movimiento es
    // explícito por flechas/menú con PATCH.
    if (!dragEnabled) return _buildCard(task);
    final feedback = Transform.rotate(
      angle: 0.02,
      child: Transform.scale(
        scale: 1.02,
        child: Material(
          color: Colors.transparent,
          child: SizedBox(
            width: 270,
            child: _TaskCard(task: task, dragging: true),
          ),
        ),
      ),
    );

    final placeholder = _TaskGhost(title: task.title);

    if (context.isExpanded) {
      return Draggable<_KanbanTask>(
        data: task,
        feedback: feedback,
        childWhenDragging: placeholder,
        child: _buildCard(task),
      );
    }
    return LongPressDraggable<_KanbanTask>(
      data: task,
      feedback: feedback,
      childWhenDragging: placeholder,
      child: _buildCard(task),
    );
  }

  Widget _buildCard(_KanbanTask task) {
    return _TaskCard(
      task: task,
      onMoveLeft: onMoveLeft == null ? null : () => onMoveLeft!(task),
      onMoveRight: onMoveRight == null ? null : () => onMoveRight!(task),
      onMenu: onMenu == null ? null : () => onMenu!(task),
    );
  }
}

// ---------------------------------------------------------------------------
// Ficha técnica (tarjeta)
// ---------------------------------------------------------------------------

class _TaskCard extends StatefulWidget {
  const _TaskCard({
    required this.task,
    this.dragging = false,
    this.onMoveLeft,
    this.onMoveRight,
    this.onMenu,
  });

  final _KanbanTask task;
  final bool dragging;
  final VoidCallback? onMoveLeft;
  final VoidCallback? onMoveRight;

  /// Menú contextual (editar/eliminar) para fichas reales.
  final VoidCallback? onMenu;

  @override
  State<_TaskCard> createState() => _TaskCardState();
}

class _TaskCardState extends State<_TaskCard> {
  bool _pressed = false;
  bool _hovered = false;
  bool _descOpen = false;

  /// Menú de la ficha real o, si solo se puede arrastrar, su indicador.
  Widget _buildMenu({required bool compact}) {
    if (!widget.task.isReal || widget.onMenu == null) {
      return Icon(
        Icons.drag_indicator_rounded,
        size: 15,
        color: AppColors.muted,
      );
    }
    final icon = Icon(
      Icons.more_vert_rounded,
      size: compact ? 20 : 15,
      color: AppColors.mutedStrong,
    );
    return InkWell(
      onTap: widget.onMenu,
      borderRadius: BorderRadius.circular(12),
      child: compact
          ? SizedBox(
              width: _kCompactTouchSize,
              height: _kCompactTouchSize,
              child: Align(alignment: Alignment.centerRight, child: icon),
            )
          : Padding(padding: const EdgeInsets.all(2), child: icon),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dragging = widget.dragging;
    final pressed = _pressed && !dragging;
    final description = widget.task.description.trim();
    final compact = context.scrollsWholePage;
    final menu = _buildMenu(compact: compact);
    // En el celular, sin etiquetas, el menú comparte la fila del título en vez
    // de gastar una casi vacía.
    final menuBesideTitle =
        compact &&
        widget.task.priority == null &&
        widget.task.subject.trim().isEmpty;
    final title = ExpandableTaskTitle(
      key: ValueKey('kanban-title-${widget.task.id}'),
      text: widget.task.title,
      maxLines: 2,
      style: TextStyle(
        fontWeight: FontWeight.w900,
        fontSize: 13.5,
        height: 1.28,
        color: AppColors.text,
      ),
    );

    final List<BoxShadow> shadow;
    if (dragging) {
      shadow = AppShadows.dialog;
    } else if (pressed) {
      shadow = const <BoxShadow>[];
    } else if (_hovered) {
      shadow = AppShadows.card;
    } else {
      shadow = AppShadows.button;
    }

    return MouseRegion(
      cursor: dragging ? SystemMouseCursors.grabbing : SystemMouseCursors.grab,
      onEnter: dragging ? null : (_) => setState(() => _hovered = true),
      onExit: dragging ? null : (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: dragging ? null : (_) => setState(() => _pressed = true),
        onTapUp: dragging ? null : (_) => setState(() => _pressed = false),
        onTapCancel: dragging ? null : () => setState(() => _pressed = false),
        child: AnimatedContainer(
          duration: AppMotion.press,
          curve: AppMotion.standard,
          transform: Matrix4.translationValues(
            pressed ? AppShadows.offsetButton.dx : 0,
            pressed ? AppShadows.offsetButton.dy : 0,
            0,
          ),
          // En el celular los botones de 40 px ya separan del borde: con el
          // margen completo no cabían dos fichas a la vez.
          padding: compact
              ? const EdgeInsets.symmetric(
                  horizontal: AppDimens.spaceMd,
                  vertical: AppDimens.spaceSm,
                )
              : const EdgeInsets.all(AppDimens.spaceMd),
          decoration: BoxDecoration(
            color: AppColors.surface,
            border: Border.all(
              color: AppColors.outline,
              width: AppDimens.borderWidth,
            ),
            borderRadius: BorderRadius.circular(AppDimens.radius),
            boxShadow: shadow,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!menuBesideTitle) ...[
                Row(
                  children: [
                    if (widget.task.priority != null) ...[
                      _PrioritySticker(priority: widget.task.priority!),
                      const SizedBox(width: AppDimens.spaceSm),
                    ],
                    Expanded(
                      child: widget.task.subject.trim().isEmpty
                          ? const SizedBox.shrink()
                          : Align(
                              alignment: Alignment.centerLeft,
                              child: _PlateCodeTag(
                                code: widget.task.subject,
                                background: AppColors.bg,
                              ),
                            ),
                    ),
                    const SizedBox(width: AppDimens.spaceXs),
                    menu,
                  ],
                ),
                if (!compact) const SizedBox(height: AppDimens.spaceSm),
              ],
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (!dragging) ...[
                    _CardDescToggle(
                      key: ValueKey('kanban-desc-${widget.task.id}'),
                      expanded: _descOpen,
                      hasDescription: description.isNotEmpty,
                      taskTitle: widget.task.title,
                      compact: compact,
                      onPressed: () => setState(() => _descOpen = !_descOpen),
                    ),
                    if (!compact) const SizedBox(width: 4),
                  ],
                  Expanded(
                    child: compact
                        // Centrado con los botones de sus lados.
                        ? ConstrainedBox(
                            constraints: const BoxConstraints(
                              minHeight: _kCompactTouchSize,
                            ),
                            child: Align(
                              alignment: Alignment.centerLeft,
                              heightFactor: 1,
                              child: title,
                            ),
                          )
                        : title,
                  ),
                  if (menuBesideTitle) menu,
                ],
              ),
              if (_descOpen && !dragging) ...[
                SizedBox(height: compact ? AppDimens.spaceXs : 8),
                Container(
                  key: ValueKey('kanban-desc-body-${widget.task.id}'),
                  width: double.infinity,
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AppColors.warningTint,
                    border: Border.all(color: AppColors.outline, width: 1.5),
                    borderRadius: BorderRadius.circular(AppDimens.radius),
                  ),
                  child: Text(
                    description.isEmpty ? 'Sin descripción' : description,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: description.isEmpty
                          ? FontWeight.w500
                          : FontWeight.w600,
                      fontStyle: description.isEmpty
                          ? FontStyle.italic
                          : FontStyle.normal,
                      color: description.isEmpty
                          ? AppColors.mutedStrong
                          : AppColors.text,
                      height: 1.35,
                    ),
                  ),
                ),
              ],
              SizedBox(height: compact && !_descOpen ? AppDimens.spaceXs : 10),
              Container(
                height: 1,
                color: AppColors.outline.withValues(alpha: 0.2),
              ),
              SizedBox(height: compact ? AppDimens.spaceSm : 10),
              Row(
                children: [
                  Expanded(
                    child: _AssigneeSticker(
                      name: widget.task.assignee,
                      photoUrl: widget.task.assigneePhotoUrl,
                      nameMaxLines: compact ? 2 : 1,
                    ),
                  ),
                  if (widget.onMoveLeft != null ||
                      widget.onMoveRight != null) ...[
                    const SizedBox(width: AppDimens.spaceSm),
                    _KanbanMoveControls(
                      taskId: widget.task.id,
                      compact: compact,
                      onMoveLeft: widget.onMoveLeft,
                      onMoveRight: widget.onMoveRight,
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Flechas agrupadas de una ficha: mismo tamaño, separación y alineación a la
/// derecha. Solo se muestran las direcciones permitidas por la columna.
class _KanbanMoveControls extends StatelessWidget {
  const _KanbanMoveControls({
    required this.taskId,
    this.compact = false,
    this.onMoveLeft,
    this.onMoveRight,
  });

  final String taskId;

  /// Botones del tamaño de un dedo, sin el marco que los agrupa.
  final bool compact;
  final VoidCallback? onMoveLeft;
  final VoidCallback? onMoveRight;

  @override
  Widget build(BuildContext context) {
    final size = compact ? _kCompactTouchSize : 26.0;
    final iconSize = compact ? 20.0 : 15.0;
    return Container(
      key: ValueKey('kanban-move-$taskId'),
      padding: compact ? null : const EdgeInsets.all(AppDimens.spaceXs),
      decoration: compact
          ? null
          : BoxDecoration(
              color: AppColors.surfaceLow,
              border: Border.all(color: AppColors.outline, width: 1.5),
              borderRadius: BorderRadius.circular(AppDimens.radiusChip),
            ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (onMoveLeft != null)
            NeobrutalistIconButton(
              icon: Icons.arrow_back_rounded,
              tooltip: 'Mover a columna anterior',
              size: size,
              iconSize: iconSize,
              borderWidth: 1.5,
              onPressed: onMoveLeft,
            ),
          if (onMoveLeft != null && onMoveRight != null)
            SizedBox(width: compact ? AppDimens.spaceSm : 6),
          if (onMoveRight != null)
            NeobrutalistIconButton(
              icon: Icons.arrow_forward_rounded,
              tooltip: 'Mover a columna siguiente',
              size: size,
              iconSize: iconSize,
              borderWidth: 1.5,
              onPressed: onMoveRight,
            ),
        ],
      ),
    );
  }
}

/// Botón discreto para desplegar la descripción inline en la ficha.
class _CardDescToggle extends StatefulWidget {
  const _CardDescToggle({
    super.key,
    required this.expanded,
    required this.hasDescription,
    required this.taskTitle,
    required this.onPressed,
    this.compact = false,
  });

  final bool expanded;
  final bool hasDescription;
  final String taskTitle;

  /// Mismo dibujo, con un área del tamaño de un dedo.
  final bool compact;
  final VoidCallback onPressed;

  @override
  State<_CardDescToggle> createState() => _CardDescToggleState();
}

class _CardDescToggleState extends State<_CardDescToggle> {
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
              width: widget.compact ? 32 : null,
              height: widget.compact ? _kCompactTouchSize : 20,
              constraints: const BoxConstraints(minWidth: 24),
              padding: const EdgeInsets.symmetric(horizontal: 2),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: _hovered ? AppColors.surfaceLow : Colors.transparent,
                borderRadius: BorderRadius.circular(4),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.hasDescription && !widget.expanded) ...[
                    Icon(Icons.notes_rounded, size: 11, color: fg),
                    const SizedBox(width: 1),
                  ],
                  AnimatedRotation(
                    turns: widget.expanded ? 0.5 : 0.0,
                    duration: AppMotion.fast,
                    curve: AppMotion.standard,
                    child: Icon(Icons.expand_more_rounded, size: 16, color: fg),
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

class _TaskGhost extends StatelessWidget {
  const _TaskGhost({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppDimens.spaceMd),
      decoration: BoxDecoration(
        color: AppColors.bg,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radius),
      ),
      child: Row(
        children: [
          Icon(Icons.drag_indicator_rounded, size: 15, color: AppColors.muted),
          const SizedBox(width: AppDimens.spaceSm),
          Expanded(
            child: Text(
              'ARRASTRANDO · $title',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w900,
                letterSpacing: 0.5,
                color: AppColors.mutedStrong,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Sellos, etiquetas y badges
// ---------------------------------------------------------------------------

class _PrioritySticker extends StatelessWidget {
  const _PrioritySticker({required this.priority});

  final _TaskPriority priority;

  @override
  Widget build(BuildContext context) {
    final Color background;
    final Color foreground;
    switch (priority) {
      case _TaskPriority.alta:
        background = AppColors.error;
        foreground = AppColors.surface;
      case _TaskPriority.media:
        background = AppColors.accentYellow;
        foreground = AppColors.text;
      case _TaskPriority.baja:
        background = AppColors.surfaceLow;
        foreground = AppColors.mutedStrong;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: background,
        border: Border.all(color: AppColors.outline, width: 1.5),
        borderRadius: BorderRadius.circular(AppDimens.radiusChip),
        boxShadow: AppShadows.badge,
      ),
      child: Text(
        priority.label.toUpperCase(),
        style: TextStyle(
          fontSize: 9,
          fontWeight: FontWeight.w900,
          letterSpacing: 0.6,
          color: foreground,
        ),
      ),
    );
  }
}

class _AssigneeSticker extends StatelessWidget {
  const _AssigneeSticker({
    required this.name,
    this.photoUrl,
    this.nameMaxLines = 1,
  });

  final String name;
  final String? photoUrl;
  final int nameMaxLines;

  @override
  Widget build(BuildContext context) {
    final label = name.trim().isEmpty ? 'Sin asignar' : name.trim();
    return Container(
      padding: const EdgeInsets.fromLTRB(5, 4, 8, 4),
      decoration: BoxDecoration(
        color: AppColors.bg,
        border: Border.all(color: AppColors.outline, width: 1.5),
        borderRadius: BorderRadius.circular(AppDimens.radiusChip),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Con texto ampliado las iniciales no cabían en el recuadro.
          MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.2,
            child: UserAvatar(
              name: label,
              photoUrl: photoUrl,
              size: 24,
              fontSize: 9.5,
              backgroundColor: AppColors.accentYellow,
              foregroundColor: AppColors.text,
              borderRadius: BorderRadius.circular(3),
              border: Border.all(color: AppColors.outline, width: 1.5),
            ),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'RESPONSABLE',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 8,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.5,
                    height: 1.1,
                    color: AppColors.mutedStrong,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  label,
                  maxLines: nameMaxLines,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 0.2,
                    height: 1.15,
                    color: AppColors.text,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PlateCodeTag extends StatelessWidget {
  const _PlateCodeTag({required this.code, required this.background});

  final String code;
  final Color background;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        color: background,
        border: Border.all(color: AppColors.outline, width: 1.5),
        borderRadius: BorderRadius.circular(AppDimens.radiusChip),
      ),
      child: Text(
        code.toUpperCase(),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontFamily: 'monospace',
          fontSize: 9.5,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.4,
          color: AppColors.text,
        ),
      ),
    );
  }
}

class _PlateCountBadge extends StatelessWidget {
  const _PlateCountBadge({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(color: AppColors.outline, width: 1.5),
        borderRadius: BorderRadius.circular(AppDimens.radiusChip),
        boxShadow: AppShadows.badge,
      ),
      child: Text(
        '$count',
        style: TextStyle(
          fontFamily: 'monospace',
          fontSize: 11,
          fontWeight: FontWeight.w900,
          color: AppColors.text,
        ),
      ),
    );
  }
}

class _PlateStamp extends StatelessWidget {
  const _PlateStamp({required this.label, this.icon});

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

class _BoardTabChip extends StatefulWidget {
  const _BoardTabChip({
    required this.label,
    required this.style,
    required this.active,
    required this.onTap,
    this.fill = false,
  });

  final String label;
  final _ColumnPlateStyle style;
  final bool active;
  final VoidCallback onTap;

  /// Ocupa el ancho asignado, sin ícono y con alto cómodo para el dedo.
  final bool fill;

  @override
  State<_BoardTabChip> createState() => _BoardTabChipState();
}

class _BoardTabChipState extends State<_BoardTabChip> {
  bool _pressed = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final background = widget.active
        ? widget.style.color
        : (_hovered ? AppColors.surfaceLow : AppColors.surface);
    final foreground = widget.active ? widget.style.foreground : AppColors.text;

    return Semantics(
      button: true,
      selected: widget.active,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => setState(() => _pressed = true),
          onTapUp: (_) => setState(() => _pressed = false),
          onTapCancel: () => setState(() => _pressed = false),
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: AppMotion.press,
            curve: AppMotion.standard,
            transform: Matrix4.translationValues(
              _pressed ? AppShadows.offsetBadge.dx : 0,
              _pressed ? AppShadows.offsetBadge.dy : 0,
              0,
            ),
            constraints: BoxConstraints(minHeight: widget.fill ? 44 : 0),
            padding: EdgeInsets.symmetric(
              horizontal: widget.fill ? 5 : 10,
              vertical: 7,
            ),
            decoration: BoxDecoration(
              color: background,
              border: Border.all(
                color: AppColors.outline,
                width: AppDimens.borderWidth,
              ),
              borderRadius: BorderRadius.circular(AppDimens.radiusChip),
              boxShadow: _pressed ? const <BoxShadow>[] : AppShadows.badge,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (widget.active && !widget.fill) ...[
                  Icon(widget.style.icon, size: 13, color: foreground),
                  const SizedBox(width: AppDimens.spaceXs + 2),
                ],
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      widget.label.toUpperCase(),
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0.6,
                        color: foreground,
                      ),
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

class _EmptyPlate extends StatelessWidget {
  const _EmptyPlate();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.layers_clear_rounded, size: 26, color: AppColors.muted),
          const SizedBox(height: AppDimens.spaceSm),
          Text(
            'PLACA LIBRE',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w900,
              letterSpacing: 0.6,
              color: AppColors.mutedStrong,
            ),
          ),
          const SizedBox(height: AppDimens.spaceXs),
          Text(
            'Sin fichas técnicas',
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              color: AppColors.muted,
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Formulario modal de nueva ficha
// ---------------------------------------------------------------------------

class _NewTaskSheet extends StatefulWidget {
  const _NewTaskSheet({required this.columnTitle});

  final String columnTitle;

  @override
  State<_NewTaskSheet> createState() => _NewTaskSheetState();
}

class _NewTaskSheetState extends State<_NewTaskSheet> {
  final TextEditingController _titleController = TextEditingController();
  final TextEditingController _subjectController = TextEditingController(
    text: 'MAT1002',
  );
  final TextEditingController _descriptionController = TextEditingController();
  _TaskPriority _priority = _TaskPriority.media;
  String _assignee = _kAssignees.first;

  @override
  void dispose() {
    _titleController.dispose();
    _subjectController.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  void _submit() {
    final title = _titleController.text.trim();
    if (title.isEmpty) return;
    final subject = _subjectController.text.trim();
    final description = _descriptionController.text.trim();
    Navigator.of(context).pop(
      _KanbanTask(
        id: DateTime.now().microsecondsSinceEpoch.toString(),
        title: title,
        subject: subject.isEmpty ? 'MAT1002' : subject,
        assignee: _assignee,
        priority: _priority,
        description: description,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Container(
          decoration: BoxDecoration(
            color: AppColors.surface,
            border: Border(
              top: BorderSide(
                color: AppColors.outline,
                width: AppDimens.borderWidthThick,
              ),
            ),
          ),
          padding: const EdgeInsets.fromLTRB(
            AppDimens.spaceXl,
            AppDimens.spaceLg,
            AppDimens.spaceXl,
            AppDimens.spaceXl,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Flexible(
                      child: _PlateStamp(
                        label: 'Orden de trabajo',
                        icon: Icons.assignment_rounded,
                      ),
                    ),
                    const Spacer(),
                    NeobrutalistIconButton(
                      icon: Icons.close_rounded,
                      tooltip: 'Cerrar',
                      size: 32,
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
                const SizedBox(height: AppDimens.spaceMd),
                Text(
                  'NUEVA FICHA TÉCNICA',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 0.4,
                    color: AppColors.text,
                  ),
                ),
                const SizedBox(height: AppDimens.spaceLg),
                const AppFieldLabel('Título'),
                const SizedBox(height: AppDimens.spaceSm),
                TextField(
                  key: const ValueKey('kanban-local-create-title'),
                  controller: _titleController,
                  inputFormatters: const [
                    RuneLengthLimitingTextInputFormatter(kTaskTitleMaxLength),
                  ],
                  textInputAction: TextInputAction.next,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 13.5,
                    color: AppColors.text,
                  ),
                  decoration: appInputDecoration(
                    'Ej: Resolver guía de límites',
                  ),
                ),
                const SizedBox(height: AppDimens.spaceMd),
                const AppFieldLabel('Código / curso'),
                const SizedBox(height: AppDimens.spaceSm),
                TextField(
                  controller: _subjectController,
                  textInputAction: TextInputAction.done,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.w800,
                    fontSize: 13,
                    color: AppColors.text,
                  ),
                  decoration: appInputDecoration('MAT1002'),
                ),
                const SizedBox(height: AppDimens.spaceMd),
                const AppFieldLabel('Descripción (opcional)'),
                const SizedBox(height: AppDimens.spaceSm),
                TextField(
                  controller: _descriptionController,
                  minLines: 2,
                  maxLines: 3,
                  maxLength: 400,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 12.5,
                    color: AppColors.text,
                  ),
                  decoration: appInputDecoration('Detalle breve de la tarea'),
                ),
                const SizedBox(height: AppDimens.spaceMd),
                Row(
                  children: [
                    Expanded(
                      child: NeobrutalistSelectField<_TaskPriority>(
                        value: _priority,
                        hint: 'Prioridad',
                        dialogTitle: 'Prioridad',
                        options: [
                          for (final priority in _TaskPriority.values)
                            NeobrutalistSelectOption(
                              value: priority,
                              label: priority.label.toUpperCase(),
                            ),
                        ],
                        onChanged: (value) => setState(() => _priority = value),
                      ),
                    ),
                    const SizedBox(width: AppDimens.spaceMd),
                    Expanded(
                      child: NeobrutalistSelectField<String>(
                        value: _assignee,
                        hint: 'Responsable',
                        dialogTitle: 'Responsable',
                        options: [
                          for (final assignee in _kAssignees)
                            NeobrutalistSelectOption(
                              value: assignee,
                              label: assignee,
                            ),
                        ],
                        onChanged: (value) => setState(() => _assignee = value),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppDimens.spaceXl),
                NeobrutalistButton(
                  label: 'Agregar a ${widget.columnTitle}',
                  icon: Icons.add_task_rounded,
                  variant: NeobrutalistButtonVariant.accent,
                  expand: true,
                  onPressed: _submit,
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
// Menú contextual de ficha real (editar / eliminar).
// ---------------------------------------------------------------------------

class _CardMenuSheet extends StatelessWidget {
  const _CardMenuSheet({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Container(
          decoration: BoxDecoration(
            color: AppColors.surface,
            border: Border(
              top: BorderSide(
                color: AppColors.outline,
                width: AppDimens.borderWidthThick,
              ),
            ),
          ),
          padding: const EdgeInsets.fromLTRB(
            AppDimens.spaceXl,
            AppDimens.spaceMd,
            AppDimens.spaceXl,
            AppDimens.spaceXl,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 14,
                  color: AppColors.text,
                ),
              ),
              const SizedBox(height: AppDimens.spaceMd),
              NeobrutalistButton(
                label: 'Ver detalle',
                icon: Icons.notes_rounded,
                variant: NeobrutalistButtonVariant.secondary,
                expand: true,
                onPressed: () => Navigator.of(context).pop('detail'),
              ),
              const SizedBox(height: AppDimens.spaceSm),
              NeobrutalistButton(
                label: 'Editar',
                icon: Icons.edit_rounded,
                variant: NeobrutalistButtonVariant.primary,
                expand: true,
                onPressed: () => Navigator.of(context).pop('edit'),
              ),
              const SizedBox(height: AppDimens.spaceSm),
              NeobrutalistButton(
                label: 'Eliminar',
                icon: Icons.delete_rounded,
                variant: NeobrutalistButtonVariant.secondary,
                expand: true,
                onPressed: () => Navigator.of(context).pop('delete'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
