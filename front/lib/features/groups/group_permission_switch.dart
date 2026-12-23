import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/models/social_models.dart';
import '../../core/services/social_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/app_error_dialog.dart';
import '../../core/widgets/neobrutalism.dart';

/// Qué permiso de grupo controla el switch.
enum GroupPermission { shareNotes, createMeetings, editKanban }

/// Switch SOLO PARA ADMINS que habilita (o retira) un permiso para TODOS los
/// miembros del grupo: compartir notas, agendar reuniones o editar el
/// kanban/sprint. Para miembros comunes no dibuja nada.
///
/// El estado se comparte entre instancias (p. ej. Sprint y Kanban usan el mismo
/// permiso) mediante un notificador por grupo+permiso.
class GroupPermissionSwitch extends StatefulWidget {
  const GroupPermissionSwitch({
    super.key,
    required this.groupId,
    required this.permission,
    required this.label,
    this.defaults,
    SocialService? service,
  }) : _serviceOverride = service;

  final String? groupId;
  final GroupPermission permission;
  final GroupMemberDefaults? defaults;

  /// Texto corto, p. ej. "TODOS PUEDEN AGENDAR".
  final String label;
  final SocialService? _serviceOverride;

  @override
  State<GroupPermissionSwitch> createState() => _GroupPermissionSwitchState();
}

class _GroupPermissionSwitchState extends State<GroupPermissionSwitch> {
  static final Map<String, ValueNotifier<bool>> _shared = {};

  late final SocialService _service;
  ValueNotifier<bool>? _value;
  bool _isAdmin = false;
  bool _saving = false;

  String get _groupId => widget.groupId?.trim() ?? '';

  String get _key => '$_groupId|${widget.permission.name}';

  @override
  void initState() {
    super.initState();
    _service = widget._serviceOverride ?? SocialService();
    _load();
  }

  @override
  void dispose() {
    _value?.removeListener(_onShared);
    if (widget._serviceOverride == null) _service.dispose();
    super.dispose();
  }

  void _onShared() {
    if (mounted) setState(() {});
  }

  bool _read(GroupMemberDefaults d) => switch (widget.permission) {
    GroupPermission.shareNotes => d.canShareNotes,
    GroupPermission.createMeetings => d.canCreateMeetings,
    GroupPermission.editKanban => d.canEditKanban,
  };

  Future<void> _load() async {
    if (_groupId.isEmpty) return;
    try {
      if (widget.defaults == null) {
        final detail = await _service.getGroup(_groupId);
        if (!mounted) return;
        if (detail.role != 'admin') {
          setState(() => _isAdmin = false);
          return;
        }
      }
      final defaults =
          widget.defaults ?? await _service.getGroupPermissions(_groupId);
      if (!mounted) return;
      final notifier = _shared.putIfAbsent(_key, () => ValueNotifier(false));
      notifier.value = _read(defaults);
      if (_value != notifier) {
        _value?.removeListener(_onShared);
        notifier.addListener(_onShared);
      }
      setState(() {
        _isAdmin = true;
        _value = notifier;
      });
    } catch (_) {
      // Sin datos no hay switch: el control solo aparece cuando se pudo
      // confirmar que quien mira es admin y conocer el estado real.
    }
  }

  Future<void> _toggle(bool next) async {
    final notifier = _value;
    if (notifier == null || _saving) return;
    final previous = notifier.value;
    setState(() => _saving = true);
    notifier.value = next;
    try {
      await _service.setGroupPermissions(
        groupId: _groupId,
        canShareNotes: widget.permission == GroupPermission.shareNotes
            ? next
            : null,
        canCreateMeetings: widget.permission == GroupPermission.createMeetings
            ? next
            : null,
        canEditKanban: widget.permission == GroupPermission.editKanban
            ? next
            : null,
      );
    } catch (e) {
      notifier.value = previous;
      if (mounted) {
        showAppErrorDialog(
          context,
          message: e is SocialApiException
              ? e.message
              : 'No se pudo cambiar el permiso.',
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final notifier = _value;
    if (!_isAdmin || notifier == null) return const SizedBox.shrink();
    final on = notifier.value;
    return Semantics(
      container: true,
      label: widget.label,
      toggled: on,
      child: Container(
        padding: const EdgeInsets.only(
          left: AppDimens.spaceMd,
          right: AppDimens.spaceXs,
        ),
        decoration: BoxDecoration(
          color: on ? AppColors.accentYellow : AppColors.surface,
          border: Border.all(
            color: AppColors.outline,
            width: AppDimens.borderWidth,
          ),
          boxShadow: AppShadows.badge,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          // En el menú, que los estira a lo ancho, los switch quedan alineados.
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(
              child: Text(
                widget.label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 11,
                  letterSpacing: 0.5,
                  color: AppColors.text,
                ),
              ),
            ),
            const SizedBox(width: AppDimens.spaceXs),
            Switch(
              value: on,
              activeThumbColor: AppColors.text,
              activeTrackColor: AppColors.surface,
              inactiveThumbColor: AppColors.text,
              inactiveTrackColor: AppColors.surfaceLow,
              trackOutlineColor: WidgetStatePropertyAll(AppColors.border),
              onChanged: _saving ? null : _toggle,
            ),
          ],
        ),
      ),
    );
  }
}

/// Una consulta por apertura para los tres permisos del grupo.
class GroupPermissionsMenu extends StatelessWidget {
  const GroupPermissionsMenu({
    super.key,
    required this.groupId,
    required this.service,
  });
  final String groupId;
  final SocialService service;

  @override
  Widget build(BuildContext context) {
    return MenuAnchor(
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(AppColors.surface),
        elevation: const WidgetStatePropertyAll(0),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            side: BorderSide(
              color: AppColors.outline,
              width: AppDimens.borderWidth,
            ),
          ),
        ),
        padding: const WidgetStatePropertyAll(
          EdgeInsets.all(AppDimens.spaceMd),
        ),
      ),
      builder: (context, controller, child) => NeobrutalistButton(
        label: 'Permisos globales',
        icon: Icons.admin_panel_settings_outlined,
        trailing: Icon(
          Icons.arrow_drop_down_rounded,
          size: 18,
          color: AppColors.onPrimary,
        ),
        padding: const EdgeInsets.symmetric(
          horizontal: AppDimens.spaceSm,
          vertical: AppDimens.spaceMd,
        ),
        onPressed: controller.isOpen
            ? controller.close
            : () => controller.open(),
      ),
      menuChildren: [_PermissionsPanel(groupId: groupId, service: service)],
    );
  }
}

class _PermissionsPanel extends StatefulWidget {
  const _PermissionsPanel({required this.groupId, required this.service});
  final String groupId;
  final SocialService service;
  @override
  State<_PermissionsPanel> createState() => _PermissionsPanelState();
}

class _PermissionsPanelState extends State<_PermissionsPanel> {
  late final _defaults = widget.service.getGroupPermissions(widget.groupId);

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      // En pantallas de 320 px el menú no debe salirse por la derecha.
      width: math.min(300, MediaQuery.sizeOf(context).width - 56),
      child: FutureBuilder<GroupMemberDefaults>(
        future: _defaults,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Text(
              'No se pudieron cargar los permisos. Vuelve a abrir el menú.',
              style: TextStyle(
                color: AppColors.errorDeep,
                fontWeight: FontWeight.w700,
              ),
            );
          }
          if (!snapshot.hasData) return const LinearProgressIndicator();
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Todos los integrantes pueden',
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  color: AppColors.text,
                ),
              ),
              for (final (permission, label) in const [
                (
                  GroupPermission.editKanban,
                  'Editar tareas de Sprint y Kanban',
                ),
                (GroupPermission.createMeetings, 'Agendar reuniones'),
                (GroupPermission.shareNotes, 'Compartir apuntes'),
              ]) ...[
                const SizedBox(height: AppDimens.spaceMd),
                GroupPermissionSwitch(
                  groupId: widget.groupId,
                  service: widget.service,
                  permission: permission,
                  label: label,
                  defaults: snapshot.requireData,
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}
