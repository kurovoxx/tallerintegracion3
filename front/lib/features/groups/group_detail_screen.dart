import 'package:flutter/services.dart';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/common_widgets.dart';
import '../../core/models/social_models.dart';
import '../../core/services/social_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/app_error_dialog.dart';
import '../../core/widgets/neobrutalism.dart';
import '../../core/widgets/user_avatar.dart';
import '../academic/profile_photo_crop.dart';
import '../chat/group_chat_screen.dart';
import '../workspace/kanban_screen.dart';
import '../workspace/schedule_meeting_screen.dart';
import '../workspace/sprint_sheet_screen.dart';
import 'group_github_tab.dart';
import 'group_members_tab.dart';
import 'group_notes_tab.dart';
import 'group_permission_switch.dart';
import 'group_refresh.dart';

class GroupDetailScreen extends StatefulWidget {
  final Map<String, dynamic> group;

  const GroupDetailScreen({
    super.key,
    required this.group,
    SocialService? service,
  }) : _serviceOverride = service;

  final SocialService? _serviceOverride;

  @override
  State<GroupDetailScreen> createState() => _GroupDetailScreenState();
}

class _GroupDetailScreenState extends State<GroupDetailScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  final _refresh = GroupRefreshController();
  bool _refreshing = false;

  Future<void> _reloadGroup() async {
    if (_refreshing || _loadingHeader) return;
    setState(() => _refreshing = true);
    try {
      await Future.wait([_loadHeader(), _refresh.refresh()]);
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  int _currentIndex = 0;

  // Mismo orden que los hijos del TabBarView.
  static const _tabs = <(String, IconData)>[
    ('CHAT', Icons.chat_bubble_rounded),
    ('HOJA SPRINT', Icons.assignment_rounded),
    ('KANBAN', Icons.view_kanban_rounded),
    ('AGENDAR', Icons.event_rounded),
    ('APUNTES', Icons.description_rounded),
    ('DISCORD', Icons.forum_rounded),
    ('GITHUB', Icons.hub_rounded),
    ('MIEMBROS', Icons.group_rounded),
  ];

  late final SocialService _service;
  bool _loadingHeader = false;
  String? _headerError;
  GroupDetail? _detail;
  String? _loadedForId;

  /// Conteo real de integrantes: inicia con el de navegación (overview) y
  /// se confirma con GET members. Sin requests extra si ya se conoce.
  int? _memberCount;

  static int? _countOf(Map<String, dynamic> group) {
    final raw = group['members'];
    if (raw is int && raw >= 0) return raw;
    if (raw is num) return raw.toInt();
    return null;
  }

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: _tabs.length, vsync: this);
    _tabController.addListener(() {
      if (_tabController.indexIsChanging) {
        setState(() => _currentIndex = _tabController.index);
      } else if (_tabController.index != _currentIndex) {
        setState(() => _currentIndex = _tabController.index);
      }
    });
    _service = widget._serviceOverride ?? SocialService();
    _memberCount = _countOf(widget.group);
    _maybeLoadHeader();
  }

  @override
  void didUpdateWidget(GroupDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.group['id']?.toString() != widget.group['id']?.toString()) {
      _detail = null;
      _memberCount = _countOf(widget.group);
      _maybeLoadHeader();
    }
  }

  @override
  void dispose() {
    _tabController.dispose();
    if (widget._serviceOverride == null) _service.dispose();
    super.dispose();
  }

  String? _realGroupId() {
    final raw = widget.group['id']?.toString().trim() ?? '';
    // El backend usa UUID (36 con guiones). Los mocks viejos (g1/g2) no son
    // reales: se tratan como sin grupo para no llamar con ID inválido.
    final uuid = RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
    );
    if (uuid.hasMatch(raw)) return raw;
    return null;
  }

  // Cabecera del grupo con los datos del backend.
  // Ver back/social/internal/handler/http/group_handler.go:119 Get.
  Future<void> _loadHeader() async {
    final id = _realGroupId();
    if (id == null) return;
    if (!mounted) return;
    setState(() {
      _loadingHeader = true;
      _headerError = null;
    });
    try {
      final d = await _service.getGroup(id);
      if (!mounted || id != _realGroupId()) return;
      setState(() {
        _detail = d;
        _loadedForId = id;
        _loadingHeader = false;
        // El conteo viene en GET /groups/:id; no hace falta traer la lista
        // completa (ni sus miniaturas) solo para la cabecera.
        _memberCount = d.memberCount;
      });
    } on SocialApiException catch (_) {
      if (!mounted || id != _realGroupId()) return;
      setState(() {
        _headerError = 'No se pudo cargar el grupo.';
        _loadingHeader = false;
      });
    } catch (_) {
      if (!mounted || id != _realGroupId()) return;
      setState(() {
        _headerError = 'No se pudo cargar el grupo.';
        _loadingHeader = false;
      });
    }
  }

  // Abre el diálogo para editar nombre, descripción y foto (solo admin).
  Future<void> _openEditGroupDialog() async {
    if (!_isAdmin || !_hasGroup) return;
    final detail = _detail!;

    final nameCtrl = TextEditingController(text: detail.name);
    final descCtrl = TextEditingController(text: detail.description ?? '');
    var photoUrl = detail.photoUrl;
    var photoThumbUrl = detail.photoThumbUrl;
    var photoChanged = false;
    var picking = false;
    var saving = false;

    final saved = await showNeobrutalistDialog<bool>(
      context: context,
      controllers: [nameCtrl, descCtrl],
      // Mientras guarda no se cierra tocando fuera (evita perder el estado).
      barrierDismissible: false,
      dialog: StatefulBuilder(
        builder: (context, setD) {
          Future<void> pickPhoto() async {
            if (saving || picking) return;
            setD(() => picking = true);
            try {
              final bytes = await pickProfilePhotoBytes();
              if (!context.mounted) return;
              if (bytes == null) {
                setD(() => picking = false);
                return;
              }
              if (bytes.length > 12 * 1024 * 1024) {
                showAppErrorDialog(
                  context,
                  message:
                      'La imagen supera 12 MB. Elige una foto más liviana.',
                );
                setD(() => picking = false);
                return;
              }
              final cropped = await showProfilePhotoCropDialog(context, bytes);
              if (!context.mounted) return;
              if (cropped == null) {
                setD(() => picking = false);
                return;
              }
              setD(() {
                photoUrl = profilePhotoToDataUrl(cropped.fullPng);
                photoThumbUrl = profilePhotoToDataUrl(cropped.thumbPng);
                photoChanged = true;
                picking = false;
              });
            } catch (_) {
              if (!context.mounted) return;
              showAppErrorDialog(
                context,
                message: 'No se pudo procesar la imagen. Prueba con otra foto.',
              );
              setD(() => picking = false);
            }
          }

          final photoProvider = userAvatarProvider(photoThumbUrl ?? photoUrl);
          final hasPhoto = photoProvider != null;
          final busy = saving || picking;
          Future<void> save() async {
            final newName = nameCtrl.text.trim();
            if (newName.isEmpty) {
              showAppErrorDialog(
                context,
                message: 'El nombre no puede estar vacío.',
              );
              return;
            }
            setD(() => saving = true);
            try {
              final updated = await _service.updateGroup(
                groupId: detail.id,
                name: newName,
                description: descCtrl.text.trim().isEmpty
                    ? null
                    : descCtrl.text.trim(),
                photoUrl: photoChanged ? photoUrl : null,
                photoThumbUrl: photoChanged ? photoThumbUrl : null,
                updatePhoto: photoChanged,
              );
              if (!mounted) return;
              setState(() => _detail = updated);
              if (context.mounted) Navigator.of(context).pop(true);
            } on SocialApiException catch (_) {
              if (!mounted) return;
              showAppErrorDialog(
                this.context,
                message: 'No se pudo editar el grupo.',
              );
              setD(() => saving = false);
            }
          }

          final groupIcon = Icon(
            Icons.groups_rounded,
            size: 42,
            color: AppColors.text,
          );
          final fieldStyle = TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 14,
            color: AppColors.text,
          );
          const compactPadding = EdgeInsets.symmetric(
            horizontal: AppDimens.spaceMd,
            vertical: AppDimens.spaceSm,
          );
          return NeobrutalistDialog(
            title: 'EDITAR GRUPO',
            // Pie propio: los botones se bloquean mientras se procesa la foto
            // o se guarda, cosa que cancel/confirm estándar no permite.
            actions: [
              NeobrutalistButton(
                key: const Key('group-edit-cancel'),
                label: 'Cancelar',
                variant: NeobrutalistButtonVariant.secondary,
                onPressed: busy ? null : () => Navigator.of(context).pop(false),
              ),
              NeobrutalistButton(
                key: const Key('group-edit-save'),
                label: saving ? 'Guardando...' : 'Guardar',
                icon: Icons.save_rounded,
                variant: NeobrutalistButtonVariant.accent,
                onPressed: busy ? null : save,
              ),
            ],
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const AppFieldLabel('FOTO DEL GRUPO'),
                const SizedBox(height: AppDimens.spaceSm),
                Center(
                  child: Container(
                    width: 96,
                    height: 96,
                    clipBehavior: Clip.hardEdge,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: AppColors.accentYellow,
                      border: Border.all(
                        color: AppColors.outline,
                        width: AppDimens.borderWidth,
                      ),
                      borderRadius: BorderRadius.circular(AppDimens.radius),
                      boxShadow: AppShadows.button,
                    ),
                    child: hasPhoto
                        ? Image(
                            image: photoProvider,
                            fit: BoxFit.cover,
                            width: 96,
                            height: 96,
                            errorBuilder: (_, _, _) => groupIcon,
                          )
                        : groupIcon,
                  ),
                ),
                const SizedBox(height: AppDimens.spaceMd),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: AppDimens.spaceSm,
                  runSpacing: AppDimens.spaceSm,
                  children: [
                    NeobrutalistButton(
                      key: const Key('group-photo-change'),
                      label: picking ? 'Procesando...' : 'Cambiar foto',
                      icon: Icons.photo_camera_rounded,
                      variant: NeobrutalistButtonVariant.secondary,
                      padding: compactPadding,
                      onPressed: busy ? null : pickPhoto,
                    ),
                    if (hasPhoto)
                      NeobrutalistButton(
                        key: const Key('group-photo-remove'),
                        label: 'Quitar',
                        icon: Icons.delete_rounded,
                        variant: NeobrutalistButtonVariant.danger,
                        padding: compactPadding,
                        onPressed: busy
                            ? null
                            : () => setD(() {
                                photoUrl = null;
                                photoThumbUrl = null;
                                photoChanged = true;
                              }),
                      ),
                  ],
                ),
                const SizedBox(height: AppDimens.spaceLg),
                const AppFieldLabel('NOMBRE'),
                const SizedBox(height: 4),
                TextField(
                  controller: nameCtrl,
                  enabled: !saving,
                  style: fieldStyle,
                  decoration: appInputDecoration('Nombre del grupo'),
                  maxLength: 200,
                ),
                const SizedBox(height: AppDimens.spaceSm),
                const AppFieldLabel('DESCRIPCIÓN'),
                const SizedBox(height: 4),
                TextField(
                  controller: descCtrl,
                  enabled: !saving,
                  style: fieldStyle,
                  decoration: appInputDecoration('Descripción (opcional)'),
                  maxLines: 3,
                  maxLength: 500,
                ),
              ],
            ),
          );
        },
      ),
    );
    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Grupo actualizado.'),
          backgroundColor: AppColors.border,
        ),
      );
      // Forzar recarga del header para mostrar los nuevos datos.
      _loadedForId = null;
      _detail = null;
      _loadHeader();
      SocialService.notifyGroupsChanged();
    }
  }

  bool get _isAdmin => _headerError == null && _detail?.role == 'admin';

  bool get _hasGroup {
    final id = widget.group['id']?.toString().trim() ?? '';
    return id.isNotEmpty;
  }

  void _maybeLoadHeader() {
    final id = _realGroupId();
    if (id == null) return;
    if (_loadedForId == id && _detail != null) return;
    _detail = null;
    _loadHeader();
  }

  /// Texto secundario de la cabecera (sobre marino en modo UCT).
  Color get _headerMuted =>
      AppThemeController.isUct ? AppColors.onPrimaryMuted : AppColors.muted;

  Widget _buildHeaderTitle(String? groupId) {
    // Sin UUID: solo datos de navegación.
    if (groupId == null) {
      final navName = (widget.group['name']?.toString() ?? 'Grupo')
          .toUpperCase();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            navName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w900,
              color: AppColors.appBarFg,
              letterSpacing: -0.3,
            ),
          ),
          Text(
            'Datos de navegación',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: _headerMuted,
            ),
          ),
        ],
      );
    }
    if (_loadingHeader && _detail == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'CARGANDO GRUPO...',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w900,
              color: AppColors.appBarFg,
              letterSpacing: -0.3,
            ),
          ),
          SizedBox(height: 4),
          SizedBox(
            width: 120,
            height: 4,
            child: LinearProgressIndicator(
              color: AppColors.appBarFg,
              backgroundColor: AppColors.bg,
            ),
          ),
        ],
      );
    }
    if (_headerError != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'NO SE PUDO CARGAR EL GRUPO',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w900,
              color: AppColors.appBarFg,
            ),
          ),
          Text(
            _headerError!,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w700,
              color: _headerMuted,
            ),
          ),
          InkWell(
            onTap: _loadHeader,
            child: Text(
              'REINTENTAR',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w900,
                color: AppColors.appBarFg,
                decoration: TextDecoration.underline,
              ),
            ),
          ),
        ],
      );
    }
    final d = _detail;
    if (d == null) {
      return Text(
        'GRUPO',
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w900,
          color: AppColors.appBarFg,
        ),
      );
    }
    // Cabecera: foto + nombre + conteo real. Descripción y rol viven en INFO.
    final count = _memberCount;
    final photoUrl = d.photoThumbUrl ?? d.photoUrl;
    final title = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          d.name.toUpperCase(),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w900,
            color: AppColors.appBarFg,
            letterSpacing: -0.3,
          ),
        ),
        if (count != null)
          Text(
            '$count ${count == 1 ? 'integrante' : 'integrantes'}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: _headerMuted,
            ),
          ),
      ],
    );
    if (photoUrl == null) return title;
    return Row(
      children: [
        UserAvatar(name: d.name, size: 34, photoUrl: photoUrl, fontSize: 12),
        const SizedBox(width: 8),
        Flexible(child: title),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final groupId = _realGroupId();
    final screen = _buildScreen(context, groupId);
    if (groupId == null) return screen;
    return GroupRefreshScope(
      key: ValueKey(groupId),
      controller: _refresh,
      child: screen,
    );
  }

  Widget _buildScreen(BuildContext context, String? groupId) {
    final uct = AppThemeController.isUct;
    final compact = context.isCompact || context.hasLargeText;
    final typing = context.keyboardLeavesNoRoom;
    final secondRow = groupId != null && compact && _isAdmin;
    final controls = Row(
      mainAxisSize: secondRow ? MainAxisSize.max : MainAxisSize.min,
      children: [
        if (_isAdmin && groupId != null) ...[
          Flexible(
            // En su propia fila el menú ocupa todo el ancho libre.
            fit: secondRow ? FlexFit.tight : FlexFit.loose,
            child: GroupPermissionsMenu(groupId: groupId, service: _service),
          ),
          const SizedBox(width: AppDimens.spaceMd),
        ],
        if (compact)
          NeobrutalistIconButton(
            icon: Icons.refresh_rounded,
            tooltip: 'Recargar grupo',
            size: kMinInteractiveDimension,
            onPressed: _refreshing || _loadingHeader ? null : _reloadGroup,
          )
        else
          NeobrutalistButton(
            label: _refreshing ? 'Recargando…' : 'Recargar',
            icon: Icons.refresh_rounded,
            variant: NeobrutalistButtonVariant.secondary,
            onPressed: _refreshing || _loadingHeader ? null : _reloadGroup,
          ),
      ],
    );
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: typing && context.isShort
          ? null
          : AppBar(
              backgroundColor: AppColors.appBarBg,
              foregroundColor: AppColors.appBarFg,
              elevation: 0,
              scrolledUnderElevation: 0,
              shape: Border(
                bottom: BorderSide(
                  color: AppColors.appBarBorder,
                  width: uct ? 3 : 2,
                ),
              ),
              leading: IconButton(
                icon: Icon(Icons.arrow_back_rounded, color: AppColors.appBarFg),
                onPressed: () => Navigator.of(context).pop(),
              ),
              title: _buildHeaderTitle(groupId),
              toolbarHeight: 64,
              bottom: secondRow && !typing
                  ? PreferredSize(
                      preferredSize: const Size.fromHeight(64),
                      child: Padding(
                        padding: const EdgeInsets.only(
                          left: AppDimens.spaceMd,
                          right: AppDimens.spaceMd,
                          bottom: AppDimens.spaceSm,
                        ),
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: controls,
                        ),
                      ),
                    )
                  : null,
              actions: [
                if (groupId != null && !secondRow)
                  Padding(
                    padding: const EdgeInsets.only(right: AppDimens.spaceMd),
                    child: controls,
                  ),
                if (_isAdmin)
                  IconButton(
                    icon: Icon(Icons.edit_rounded, color: AppColors.appBarFg),
                    onPressed: _openEditGroupDialog,
                    tooltip: 'Editar grupo',
                  ),
              ],
            ),
      body: Column(
        children: [
          if (!typing) ...[
            _GroupTabBar(
              tabs: _tabs,
              selected: _currentIndex,
              onSelected: (i) {
                _tabController.animateTo(i);
                setState(() => _currentIndex = i);
              },
            ),
            if (!uct) Container(height: 2, color: AppColors.outline),
          ],
          Expanded(
            // La barra del sistema tapaba el final de las pestañas (con la de
            // tres botones de Android, el botón «Compartir un apunte»).
            child: SafeArea(
              child: TabBarView(
                controller: _tabController,
                children: [
                  GroupChatTab(groupId: groupId, service: _service),
                  SprintSheetScreen(groupId: groupId, service: _service),
                  KanbanScreen(groupId: groupId, service: _service),
                  ScheduleMeetingScreen(groupId: groupId, service: _service),
                  GroupNotesTab(groupId: groupId),
                  GroupDiscordTab(groupId: groupId, service: _service),
                  GroupGitHubTab(groupId: groupId),
                  GroupMembersTab(groupId: groupId, service: _service),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Barra de pestañas del grupo. Se desplaza en horizontal y siempre deja a la
/// vista la pestaña activa, también al cambiarla deslizando el contenido.
class _GroupTabBar extends StatefulWidget {
  const _GroupTabBar({
    required this.tabs,
    required this.selected,
    required this.onSelected,
  });

  final List<(String, IconData)> tabs;
  final int selected;
  final ValueChanged<int> onSelected;

  @override
  State<_GroupTabBar> createState() => _GroupTabBarState();
}

class _GroupTabBarState extends State<_GroupTabBar> {
  late final _keys = [for (final _ in widget.tabs) GlobalKey()];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // También al girar el celular y cuando la barra vuelve después de escribir.
    MediaQuery.sizeOf(context);
    _showSelected(Duration.zero);
  }

  @override
  void didUpdateWidget(_GroupTabBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected == widget.selected) return;
    _showSelected(
      MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : AppMotion.expand,
    );
  }

  void _showSelected(Duration duration) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final tab = _keys[widget.selected].currentContext;
      if (tab == null) return;
      // Centrada: así asoman las vecinas y se nota que hay más pestañas.
      Scrollable.ensureVisible(
        tab,
        alignment: 0.5,
        duration: duration,
        curve: AppMotion.standard,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final uct = AppThemeController.isUct;
    return ColoredBox(
      // UCT: franja azul como el menú principal del portal.
      color: uct ? AppColors.primary : AppColors.surface,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        // El margen va dentro del scroll: las pestañas llegan al borde de la
        // pantalla en vez de cortarse antes.
        padding: const EdgeInsets.symmetric(
          horizontal: AppDimens.spaceMd,
          vertical: AppDimens.spaceXs,
        ),
        child: Row(
          children: [
            for (var i = 0; i < widget.tabs.length; i++) ...[
              if (i > 0) const SizedBox(width: AppDimens.spaceSm),
              KeyedSubtree(key: _keys[i], child: _tab(i, uct)),
            ],
          ],
        ),
      ),
    );
  }

  Widget _tab(int i, bool uct) {
    final (label, icon) = widget.tabs[i];
    final selected = i == widget.selected;
    final foreground = selected
        ? AppColors.onAccent
        : (uct ? AppColors.onPrimary : AppColors.text);
    return Semantics(
      button: true,
      selected: selected,
      child: ClickCursor(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => widget.onSelected(i),
          // La pieza mide menos que su área táctil (48 dp, guía 5.4).
          child: Container(
            constraints: const BoxConstraints(
              minHeight: kMinInteractiveDimension,
            ),
            alignment: Alignment.center,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              decoration: BoxDecoration(
                color: selected
                    ? AppColors.accentYellow
                    : (uct ? Colors.transparent : AppColors.surface),
                border: Border.all(
                  color: !uct
                      ? AppColors.outline
                      : (selected
                            ? AppColors.accentYellow
                            : AppColors.onPrimaryMuted),
                  width: uct ? 1 : 2,
                ),
                borderRadius: BorderRadius.circular(
                  uct ? AppDimens.radiusSoft : 0,
                ),
                boxShadow: uct
                    ? null
                    : (selected ? [AppShadows.hard3] : [AppShadows.hard2]),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 14, color: foreground),
                  const SizedBox(width: 6),
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w900,
                      color: foreground,
                      letterSpacing: 0.3,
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
}

class GroupChatTab extends StatelessWidget {
  const GroupChatTab({super.key, this.groupId, SocialService? service})
    : _serviceOverride = service;

  final String? groupId;
  final SocialService? _serviceOverride;

  @override
  Widget build(BuildContext context) {
    return GroupChatScreen(groupId: groupId, service: _serviceOverride);
  }
}

class GroupDiscordTab extends StatefulWidget {
  const GroupDiscordTab({super.key, this.groupId, SocialService? service})
    : _serviceOverride = service;

  final String? groupId;
  final SocialService? _serviceOverride;

  @override
  State<GroupDiscordTab> createState() => _GroupDiscordTabState();
}

class _GroupDiscordTabState extends State<GroupDiscordTab>
    with GroupRefresh<GroupDiscordTab> {
  @override
  Future<void> refreshGroup() async {
    if (!_loadingRole && !_loadingConfig) await _loadRole();
  }

  late final SocialService _social;
  bool _loadingRole = false;
  bool _isAdmin = false;
  bool _loadingConfig = false;
  DiscordConfig? _config;

  @override
  void initState() {
    super.initState();
    _social = widget._serviceOverride ?? SocialService();
    _loadRole();
  }

  @override
  void dispose() {
    if (widget._serviceOverride == null) _social.dispose();
    super.dispose();
  }

  bool get _hasGroup {
    final id = widget.groupId?.trim() ?? '';
    return id.isNotEmpty;
  }

  Future<void> _loadRole() async {
    if (!_hasGroup) return;
    if (!mounted) return;
    setState(() {
      _isAdmin = false;
      _config = null;
      _loadingRole = true;
      _loadingConfig = true;
    });
    try {
      final detail = await _social.getGroup(widget.groupId!.trim());
      if (!mounted) return;
      setState(() => _isAdmin = detail.role == 'admin');
    } catch (_) {
      // Sin rol se muestra estado neutro.
    } finally {
      if (mounted) setState(() => _loadingRole = false);
    }
    // Configuración guardada (si existe): habilita ABRIR DISCORD real.
    try {
      final cfg = await _social.getDiscordConfig(widget.groupId!.trim());
      if (!mounted) return;
      setState(() => _config = cfg);
    } catch (_) {
      // Sin config legible se mantiene el estado neutro.
    } finally {
      if (mounted) setState(() => _loadingConfig = false);
    }
  }

  Future<void> _openInvite() async {
    final url = _config?.inviteUrl.trim() ?? '';
    if (url.isEmpty) return;

    final inviteCode = _extractDiscordInviteCode(url);
    if (inviteCode == null) {
      // Si no se pudo extraer el código, abrir el enlace web directamente.
      final webUri = Uri.tryParse(url);
      if (webUri != null && mounted) {
        await _launchUrlOrSnackbar(webUri);
      }
      return;
    }

    // Intentar abrir directamente en la app de Discord con varios deep links.
    final candidates = <Uri>[
      Uri.parse('discord://discord.com/invite/$inviteCode'), // URL completa
      Uri.parse('discord://invite/$inviteCode'), // formato corto
    ];

    for (final uri in candidates) {
      try {
        final opened = await launchUrl(uri, mode: LaunchMode.platformDefault);
        if (opened) return; // Se abrió en la app
      } catch (_) {
        // Sigue al siguiente intento.
      }
      if (!mounted) return;
    }

    // Fallback: abrir en navegador web. El usuario puede usar el enlace
    // para unirse manualmente si la app no se abrió.
    final webUri = Uri.parse('https://discord.com/invite/$inviteCode');
    await _launchUrlOrSnackbar(webUri);
  }

  /// Lanza una URL o muestra snackbar si falla. Retorna true si se lanzó.
  Future<bool> _launchUrlOrSnackbar(Uri uri) async {
    if (!mounted) return false;
    try {
      final opened = await launchUrl(uri, mode: LaunchMode.platformDefault);
      if (!opened) {
        showAppErrorDialog(context, message: 'No se pudo abrir la invitación.');
      }
      return opened;
    } catch (_) {
      showAppErrorDialog(context, message: 'No se pudo abrir la invitación.');
      return false;
    }
  }

  /// Copia el enlace de invitación de Discord al portapapeles.
  Future<void> _copyInvite() async {
    final url = _config?.inviteUrl.trim() ?? '';
    if (url.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: url));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Enlace de Discord copiado al portapapeles.'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  // Extrae el código de invitación de una URL de Discord.
  // Soporta https://discord.com/invite/XXXX y https://discord.gg/XXXX.
  String? _extractDiscordInviteCode(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return null;

    final host = uri.host.toLowerCase();
    final path = uri.path;

    if (host == 'discord.com' && path.startsWith('/invite/')) {
      return path
          .substring('/invite/'.length)
          .split('/')
          .first
          .split('?')
          .first;
    }
    if (host == 'discord.gg' && path.isNotEmpty) {
      return path.substring(1).split('/').first.split('?').first;
    }
    return null;
  }

  // Solo admin: abre diálogo "Configurar Discord" (invite_url + webhook
  // opcional + nombre si el backend lo usa). No ocupa la pestaña.
  Future<void> _openConfigDialog() async {
    if (!_isAdmin || !_hasGroup) return;
    final serverCtrl = TextEditingController(text: _config?.serverName ?? '');
    final inviteCtrl = TextEditingController(text: _config?.inviteUrl ?? '');
    final webhookCtrl = TextEditingController(text: _config?.webhookUrl ?? '');
    var saving = false;
    final saved = await showNeobrutalistDialog<bool>(
      context: context,
      controllers: [serverCtrl, inviteCtrl, webhookCtrl],
      dialog: StatefulBuilder(
        builder: (ctx, setD) => NeobrutalistDialog(
          title: 'CONFIGURAR DISCORD',
          cancelLabel: 'Cancelar',
          confirmLabel: saving ? 'Guardando...' : 'Guardar',
          closeOnConfirm: false,
          onConfirm: saving
              ? null
              : () async {
                  final server = serverCtrl.text.trim();
                  final invite = inviteCtrl.text.trim();
                  if (server.isEmpty || invite.isEmpty) {
                    showAppErrorDialog(
                      context,
                      message:
                          'Completa el nombre del servidor y la invitación.',
                    );
                    return;
                  }
                  setD(() => saving = true);
                  try {
                    final webhook = webhookCtrl.text.trim().isEmpty
                        ? null
                        : webhookCtrl.text.trim();
                    await _social.updateDiscordConfig(
                      groupId: widget.groupId!.trim(),
                      serverName: server,
                      inviteUrl: invite,
                      webhookUrl: webhook,
                    );
                    if (!mounted) return;
                    setState(() {
                      _config = DiscordConfig(
                        serverName: server,
                        inviteUrl: invite,
                        webhookUrl: webhook,
                      );
                    });
                    if (ctx.mounted) Navigator.of(ctx).pop(true);
                  } on SocialApiException catch (_) {
                    if (!mounted) return;
                    showAppErrorDialog(
                      context,
                      message: 'No se pudo guardar la integración.',
                    );
                    setD(() => saving = false);
                  }
                },
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const AppFieldLabel('NOMBRE DEL SERVIDOR'),
              const SizedBox(height: 4),
              TextField(
                controller: serverCtrl,
                decoration: appInputDecoration('Nombre del servidor'),
              ),
              const SizedBox(height: 8),
              const AppFieldLabel('ENLACE DE INVITACIÓN'),
              const SizedBox(height: 4),
              TextField(
                controller: inviteCtrl,
                decoration: appInputDecoration('Enlace de invitación'),
              ),
              const SizedBox(height: 8),
              const AppFieldLabel('WEBHOOK (OPCIONAL)'),
              const SizedBox(height: 4),
              TextField(
                controller: webhookCtrl,
                decoration: appInputDecoration('Webhook (opcional)'),
              ),
            ],
          ),
        ),
      ),
    );
    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Integración guardada.'),
          backgroundColor: AppColors.border,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasInvite = (_config?.inviteUrl.trim().isNotEmpty ?? false);
    final serverName = _config?.serverName.trim() ?? '';
    return Container(
      color: AppColors.bg,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              // Tarjeta histórica: DISCORD DEL GRUPO + explicativo + ABRIR.
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 20,
                ),
                decoration: BoxDecoration(
                  color: AppColors.discord,
                  border: Border.all(color: AppColors.outline, width: 3),
                  boxShadow: [AppShadows.hard6],
                ),
                child: Column(
                  children: [
                    Container(
                      width: 64,
                      height: 64,
                      decoration: BoxDecoration(
                        color: AppColors.surface,
                        border: Border.all(color: AppColors.outline, width: 2),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.forum_rounded,
                        size: 32,
                        color: AppColors.discord,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'DISCORD DEL GRUPO',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                        color: AppColors.surface,
                        letterSpacing: -0.5,
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (_loadingRole || _loadingConfig)
                      Center(
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: AppColors.surface,
                        ),
                      )
                    else ...[
                      if (serverName.isNotEmpty)
                        Text(
                          serverName,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                            color: AppColors.surface,
                          ),
                        ),
                      const SizedBox(height: 4),
                      Text(
                        hasInvite
                            ? 'Entra al servidor para voz y avisos de reuniones.'
                            : (_isAdmin
                                  ? 'Aún no hay Discord configurado. Configúralo para habilitar avisos.'
                                  : 'El servidor lo configura el equipo administrador.'),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: AppColors.surface,
                          height: 1.3,
                        ),
                      ),
                      const SizedBox(height: 20),
                      if (hasInvite)
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: InkWell(
                                onTap: _openInvite,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 20,
                                    vertical: 12,
                                  ),
                                  decoration: BoxDecoration(
                                    color: AppColors.surface,
                                    border: Border.all(
                                      color: AppColors.outline,
                                      width: 2,
                                    ),
                                    boxShadow: [AppShadows.hard3],
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.forum_rounded,
                                        size: 18,
                                        color: AppColors.discord,
                                      ),
                                      SizedBox(width: 8),
                                      Flexible(
                                        child: FittedBox(
                                          fit: BoxFit.scaleDown,
                                          child: Text(
                                            'ABRIR DISCORD',
                                            style: TextStyle(
                                              fontWeight: FontWeight.w900,
                                              fontSize: 12,
                                              color: AppColors.discord,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            InkWell(
                              onTap: _copyInvite,
                              child: Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: AppColors.surface,
                                  border: Border.all(
                                    color: AppColors.outline,
                                    width: 2,
                                  ),
                                  boxShadow: [AppShadows.hard3],
                                ),
                                child: Icon(
                                  Icons.copy_rounded,
                                  size: 18,
                                  color: AppColors.discord,
                                ),
                              ),
                            ),
                          ],
                        ),
                      // Solo admin: acción secundaria que abre el formulario.
                      if (_isAdmin) ...[
                        const SizedBox(height: 12),
                        OutlinedButton.icon(
                          onPressed: _openConfigDialog,
                          icon: Icon(
                            Icons.settings_rounded,
                            size: 16,
                            color: AppColors.surface,
                          ),
                          label: Text(
                            'Configurar Discord',
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              color: AppColors.surface,
                            ),
                          ),
                          style: OutlinedButton.styleFrom(
                            side: BorderSide(
                              color: AppColors.surface,
                              width: 2,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.surface,
                  border: Border.all(color: AppColors.outline, width: 2),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.info_outline_rounded,
                      size: 16,
                      color: AppColors.text,
                    ),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Serás redirigido a Discord. Usa la invitación del grupo.',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: AppColors.text,
                        ),
                      ),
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

class GroupSprintTab extends StatelessWidget {
  const GroupSprintTab({super.key, this.groupId});

  final String? groupId;

  @override
  Widget build(BuildContext context) {
    return SprintSheetScreen(groupId: groupId);
  }
}

class GroupKanbanTab extends StatelessWidget {
  const GroupKanbanTab({super.key, this.groupId});

  final String? groupId;

  @override
  Widget build(BuildContext context) {
    return KanbanScreen(groupId: groupId);
  }
}

class GroupScheduleTab extends StatelessWidget {
  const GroupScheduleTab({super.key, this.groupId});

  final String? groupId;

  @override
  Widget build(BuildContext context) {
    return ScheduleMeetingScreen(groupId: groupId);
  }
}
