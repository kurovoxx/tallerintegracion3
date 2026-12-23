import 'package:flutter/material.dart';
import '../../core/common_widgets.dart';
import '../../core/models/social_models.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/neobrutalism.dart';

/// Opción de integrante para el selector múltiple al crear o editar un sprint.
class SprintMemberOption {
  const SprintMemberOption({
    required this.id,
    required this.label,
    this.taskCount = 0,
  });

  final String id;
  final String label;
  final int taskCount;
}

class SprintDraft {
  const SprintDraft(
    this.name,
    this.start,
    this.end, {
    this.memberIds = const <String>[],
  });

  final String name;
  final String start;
  final String end;
  final List<String> memberIds;
}

class SprintEditorDialog extends StatefulWidget {
  const SprintEditorDialog({
    super.key,
    this.sheet,
    required this.suggestedName,
    this.initialStart,
    this.initialEnd,
    this.availableMembers = const <SprintMemberOption>[],
    this.initialMemberIds,
  });

  final SprintSheetInfo? sheet;
  final String suggestedName;
  final DateTime? initialStart;
  final DateTime? initialEnd;
  final List<SprintMemberOption> availableMembers;

  /// Null = todos los integrantes disponibles quedan preseleccionados.
  final Iterable<String>? initialMemberIds;

  @override
  State<SprintEditorDialog> createState() => _SprintEditorDialogState();
}

class _SprintEditorDialogState extends State<SprintEditorDialog> {
  late final TextEditingController _name;
  late final TextEditingController _memberSearch;
  late DateTime _start;
  late DateTime _end;
  late final Set<String> _selectedIds;
  String? _error;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(
      text: widget.sheet?.name ?? widget.suggestedName,
    );
    _memberSearch = TextEditingController();
    _start =
        DateTime.tryParse(widget.sheet?.periodStart ?? '') ??
        widget.initialStart ??
        DateTime.now();
    _end =
        DateTime.tryParse(widget.sheet?.periodEnd ?? '') ??
        widget.initialEnd ??
        _start.add(const Duration(days: 4));

    final validIds = widget.availableMembers.map((m) => m.id).toSet();
    if (widget.initialMemberIds != null) {
      _selectedIds = widget.initialMemberIds!
          .where((id) => validIds.contains(id))
          .toSet();
    } else {
      _selectedIds = Set<String>.from(validIds);
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _memberSearch.dispose();
    super.dispose();
  }

  String _iso(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  String _normalize(String s) {
    const from = 'áàäâãéèëêíìïîóòöôõúùüûñç';
    const to = 'aaaaaeeeeiiiiooooouuuunc';
    final lower = s.toLowerCase();
    final buf = StringBuffer();
    for (var i = 0; i < lower.length; i++) {
      final ch = lower[i];
      final idx = from.indexOf(ch);
      buf.write(idx >= 0 ? to[idx] : ch);
    }
    return buf.toString();
  }

  List<SprintMemberOption> get _filteredMembers {
    final q = _normalize(_memberSearch.text.trim());
    if (q.isEmpty) return widget.availableMembers;
    return [
      for (final m in widget.availableMembers)
        if (_normalize(m.label).contains(q)) m,
    ];
  }

  Future<void> _pick(bool start) async {
    final selected = await showNeobrutalistDatePicker(
      context: context,
      initialDate: start ? _start : _end,
      firstDate: DateTime(1900),
      lastDate: DateTime(2200),
    );
    if (selected == null || !mounted) return;
    setState(() {
      if (start) {
        _start = selected;
      } else {
        _end = selected;
      }
      _error = null;
    });
  }

  void _selectVisible(bool select) {
    setState(() {
      for (final m in _filteredMembers) {
        if (select) {
          _selectedIds.add(m.id);
        } else {
          _selectedIds.remove(m.id);
        }
      }
      _error = null;
    });
  }

  void _toggleMember(String id) {
    setState(() {
      if (_selectedIds.contains(id)) {
        _selectedIds.remove(id);
      } else {
        _selectedIds.add(id);
      }
      _error = null;
    });
  }

  void _submit() {
    if (_name.text.trim().isEmpty || _iso(_end).compareTo(_iso(_start)) < 0) {
      setState(
        () => _error =
            'Escribe un nombre y una fecha fin igual o posterior al inicio.',
      );
      return;
    }
    if (widget.availableMembers.isNotEmpty && _selectedIds.isEmpty) {
      setState(() => _error = 'Selecciona al menos un integrante.');
      return;
    }
    final orderedIds = [
      for (final m in widget.availableMembers)
        if (_selectedIds.contains(m.id)) m.id,
    ];
    Navigator.pop(
      context,
      SprintDraft(
        _name.text.trim(),
        _iso(_start),
        _iso(_end),
        memberIds: orderedIds,
      ),
    );
  }

  Widget _buildDateFields() {
    final startField = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const AppFieldLabel('FECHA INICIO'),
        const SizedBox(height: 4),
        NeobrutalistFieldBox(
          key: const Key('sprint-start-date'),
          text: _iso(_start),
          icon: Icons.event_rounded,
          trailingIcon: Icons.edit_calendar_rounded,
          semanticLabel: 'Fecha inicio ${_iso(_start)}',
          onTap: () => _pick(true),
        ),
      ],
    );
    final endField = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const AppFieldLabel('FECHA FIN'),
        const SizedBox(height: 4),
        NeobrutalistFieldBox(
          key: const Key('sprint-end-date'),
          text: _iso(_end),
          icon: Icons.event_available_rounded,
          trailingIcon: Icons.edit_calendar_rounded,
          semanticLabel: 'Fecha fin ${_iso(_end)}',
          onTap: () => _pick(false),
        ),
      ],
    );
    if (context.isCompact) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          startField,
          const SizedBox(height: AppDimens.spaceMd),
          endField,
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: startField),
        const SizedBox(width: AppDimens.spaceMd),
        Expanded(child: endField),
      ],
    );
  }

  Widget _buildMemberPicker() {
    final filtered = _filteredMembers;
    final total = widget.availableMembers.length;
    final selectedCount = _selectedIds.length;
    final search = TextField(
      key: const Key('sprint-member-search'),
      controller: _memberSearch,
      onChanged: (_) => setState(() {}),
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w700,
        color: AppColors.text,
      ),
      decoration: appInputDecoration('Buscar integrante').copyWith(
        fillColor: AppColors.surface,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 10,
          vertical: 10,
        ),
        prefixIcon: Icon(
          Icons.search_rounded,
          size: 17,
          color: AppColors.mutedStrong,
        ),
      ),
    );
    final selectAll = _PickerActionButton(
      key: const Key('sprint-members-all'),
      label: 'TODOS',
      onTap: () => _selectVisible(true),
    );
    final selectNone = _PickerActionButton(
      key: const Key('sprint-members-none'),
      label: 'NINGUNO',
      onTap: () => _selectVisible(false),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const AppFieldLabel('INTEGRANTES'),
        const SizedBox(height: 4),
        Container(
          key: const ValueKey('sprint-member-picker'),
          decoration: BoxDecoration(
            color: AppColors.surface,
            border: Border.all(
              color: AppColors.outline,
              width: AppDimens.borderWidth,
            ),
            borderRadius: BorderRadius.circular(AppDimens.radius),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.bg,
                  border: Border(
                    bottom: BorderSide(color: AppColors.outline, width: 1.5),
                  ),
                ),
                // En el celular el buscador va arriba: junto a los dos botones
                // quedaba en «Busc…».
                child: context.isCompact
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          search,
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(child: selectAll),
                              const SizedBox(width: 8),
                              Expanded(child: selectNone),
                            ],
                          ),
                        ],
                      )
                    : Row(
                        children: [
                          Expanded(child: search),
                          const SizedBox(width: 8),
                          selectAll,
                          const SizedBox(width: 4),
                          selectNone,
                        ],
                      ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 220),
                child: filtered.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(14),
                        child: Text(
                          'Sin resultados',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: AppColors.mutedStrong,
                          ),
                        ),
                      )
                    : ListView.builder(
                        shrinkWrap: true,
                        itemCount: filtered.length,
                        itemBuilder: (context, index) {
                          final m = filtered[index];
                          final checked = _selectedIds.contains(m.id);
                          return _MemberCheckRow(
                            key: ValueKey('sprint-member-option-${m.id}'),
                            label: m.label,
                            taskCount: m.taskCount,
                            checked: checked,
                            showDivider: index < filtered.length - 1,
                            onTap: () => _toggleMember(m.id),
                          );
                        },
                      ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: AppColors.surfaceLow,
                  border: Border(
                    top: BorderSide(color: AppColors.outline, width: 1.5),
                  ),
                ),
                child: Text(
                  '$selectedCount de $total integrantes en este sprint',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: AppColors.mutedStrong,
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => NeobrutalistDialog(
    title: widget.sheet == null ? 'NUEVO SPRINT' : 'EDITAR SPRINT',
    confirmLabel: widget.sheet == null ? 'CREAR SPRINT' : 'GUARDAR CAMBIOS',
    cancelLabel: 'CANCELAR',
    maxWidth: 560,
    closeOnConfirm: false,
    onConfirm: _submit,
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const AppFieldLabel('Nombre del Sprint'),
          const SizedBox(height: 4),
          TextField(
            key: const Key('sprint-name-field'),
            controller: _name,
            style: TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: 13.5,
              color: AppColors.text,
            ),
            decoration: appInputDecoration('Nombre del Sprint'),
          ),
          const SizedBox(height: AppDimens.spaceMd),
          _buildDateFields(),
          if (widget.availableMembers.isNotEmpty) ...[
            const SizedBox(height: AppDimens.spaceMd),
            _buildMemberPicker(),
          ],
          if (widget.sheet != null) ...[
            const SizedBox(height: AppDimens.spaceSm + 2),
            Text(
              widget.availableMembers.isNotEmpty
                  ? 'Las tareas de un integrante desmarcado se ocultan en este '
                        'sprint, no se borran. Cambiar el rango no elimina las '
                        'horas registradas.'
                  : 'Cambiar el rango no elimina las horas registradas.',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: AppColors.mutedStrong,
              ),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: AppDimens.spaceSm),
            Text(
              _error!,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                color: AppColors.errorDeep,
              ),
            ),
          ],
        ],
      ),
    ),
  );
}

class _PickerActionButton extends StatefulWidget {
  const _PickerActionButton({
    super.key,
    required this.label,
    required this.onTap,
  });

  final String label;
  final VoidCallback onTap;

  @override
  State<_PickerActionButton> createState() => _PickerActionButtonState();
}

class _PickerActionButtonState extends State<_PickerActionButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: 8,
            vertical: context.isCompact ? 13 : 8,
          ),
          decoration: BoxDecoration(
            color: _hovered ? AppColors.surfaceLow : AppColors.surface,
            border: Border.all(color: AppColors.outline, width: 1.5),
            borderRadius: BorderRadius.circular(AppDimens.radius),
          ),
          child: Text(
            widget.label,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w900,
              letterSpacing: 0.3,
              color: AppColors.primary,
            ),
          ),
        ),
      ),
    );
  }
}

class _MemberCheckRow extends StatefulWidget {
  const _MemberCheckRow({
    super.key,
    required this.label,
    required this.taskCount,
    required this.checked,
    required this.showDivider,
    required this.onTap,
  });

  final String label;
  final int taskCount;
  final bool checked;
  final bool showDivider;
  final VoidCallback onTap;

  @override
  State<_MemberCheckRow> createState() => _MemberCheckRowState();
}

class _MemberCheckRowState extends State<_MemberCheckRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final bg = widget.checked
        ? AppColors.navSelectedBg
        : (_hovered ? AppColors.surfaceLow : AppColors.surface);
    final fg = widget.checked ? AppColors.navSelectedFg : AppColors.text;

    return Semantics(
      checked: widget.checked,
      label: widget.label,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: bg,
              border: widget.showDivider
                  ? Border(
                      bottom: BorderSide(color: AppColors.outline, width: 1),
                    )
                  : null,
            ),
            child: Row(
              children: [
                Container(
                  width: 18,
                  height: 18,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: widget.checked
                        ? AppColors.primary
                        : AppColors.surface,
                    border: Border.all(
                      color: widget.checked
                          ? AppColors.primary
                          : AppColors.outline,
                      width: 1.5,
                    ),
                    borderRadius: BorderRadius.circular(AppDimens.radius),
                  ),
                  child: widget.checked
                      ? Icon(
                          Icons.check_rounded,
                          size: 13,
                          color: AppColors.onPrimary,
                        )
                      : null,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: widget.checked
                          ? FontWeight.w800
                          : FontWeight.w700,
                      color: fg,
                    ),
                  ),
                ),
                if (widget.taskCount > 0) ...[
                  const SizedBox(width: 8),
                  Text(
                    '${widget.taskCount} '
                    '${widget.taskCount == 1 ? 'tarea' : 'tareas'}',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: widget.checked
                          ? fg.withValues(alpha: 0.85)
                          : AppColors.mutedStrong,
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
