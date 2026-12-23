import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/common_widgets.dart';
import '../../core/services/session_manager.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/app_error_dialog.dart';
import '../../core/widgets/neobrutalism.dart';
import 'admin_api.dart';

/// Panel de administración de plataforma (5_2_1). Solo se llega aquí desde
/// el menú si /auth/me devuelve platform_admin; aun así el backend vuelve a
/// verificar el rol en cada request (403 si no corresponde).
class AdminPanelScreen extends StatefulWidget {
  const AdminPanelScreen({super.key, this.api});

  final AdminApi? api;

  @override
  State<AdminPanelScreen> createState() => _AdminPanelScreenState();
}

enum _AdminTab { overview, users, resources }

class _AdminPanelScreenState extends State<AdminPanelScreen> {
  late final AdminApi _api = widget.api ?? AdminApi();
  _AdminTab _tab = _AdminTab.overview;

  @override
  void dispose() {
    if (widget.api == null) _api.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(Icons.admin_panel_settings_rounded, color: AppColors.text),
            const SizedBox(width: AppDimens.spaceSm),
            Expanded(
              child: Text(
                'PANEL DE ADMINISTRACIÓN',
                style: TextStyle(
                  fontSize: context.isCompact ? 20 : 22,
                  fontWeight: FontWeight.w900,
                  color: AppColors.text,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: AppDimens.spaceMd),
        NeobrutalistButtonGroup.tabs(
          children: [
            _tabButton(_AdminTab.overview, 'Resumen', Icons.insights_rounded),
            _tabButton(_AdminTab.users, 'Usuarios', Icons.people_rounded),
            _tabButton(
              _AdminTab.resources,
              'Recursos',
              Icons.folder_copy_rounded,
            ),
          ],
        ),
        const SizedBox(height: AppDimens.spaceLg),
      ],
    );
    return SafeArea(
      child: switch (_tab) {
        _AdminTab.overview => _OverviewTab(api: _api, header: header),
        _AdminTab.users => _UsersTab(api: _api, header: header),
        _AdminTab.resources => _ResourcesTab(api: _api, header: header),
      },
    );
  }

  NeobrutalistButton _tabButton(_AdminTab tab, String label, IconData icon) {
    return NeobrutalistButton(
      key: Key('admin-tab-${tab.name}'),
      label: label,
      icon: icon,
      variant: _tab == tab
          ? NeobrutalistButtonVariant.accent
          : NeobrutalistButtonVariant.secondary,
      selected: _tab == tab,
      onPressed: () => setState(() => _tab = tab),
    );
  }
}

// ---------------------------------------------------------------------------
// Utilidades comunes

/// Cabecera (título, pestañas y filtros) sobre una lista. En el celular se
/// desplaza con ella: fija, dejaba a la vista un solo resultado.
class _AdminTabPage extends StatelessWidget {
  const _AdminTabPage({required this.header, required this.list, this.filters});

  final Widget header;
  final Widget? filters;
  final Widget list;

  /// En el celular el margen va dentro de la lista, para no recortar sombras.
  static EdgeInsets listPadding(BuildContext context) => context.isCompact
      ? const EdgeInsets.fromLTRB(
          AppDimens.spaceLg,
          0,
          AppDimens.spaceLg,
          AppDimens.spaceLg,
        )
      : EdgeInsets.zero;

  @override
  Widget build(BuildContext context) {
    final top = [header, ?filters];
    if (!context.isCompact) {
      return MaxWidthContainer(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ...top,
            Expanded(child: list),
          ],
        ),
      );
    }
    return NestedScrollView(
      headerSliverBuilder: (context, _) => [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(
            AppDimens.spaceLg,
            AppDimens.spaceLg,
            AppDimens.spaceLg,
            0,
          ),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: top,
            ),
          ),
        ),
      ],
      body: list,
    );
  }
}

String _formatDate(DateTime? d) {
  if (d == null) return '—';
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(d.day)}-${two(d.month)}-${d.year}';
}

Widget _errorBox(String message, VoidCallback onRetry) {
  return Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          message,
          textAlign: TextAlign.center,
          style: TextStyle(fontWeight: FontWeight.w700, color: AppColors.error),
        ),
        const SizedBox(height: AppDimens.spaceMd),
        NeobrutalistButton(
          label: 'Reintentar',
          icon: Icons.refresh_rounded,
          variant: NeobrutalistButtonVariant.secondary,
          onPressed: onRetry,
        ),
      ],
    ),
  );
}

void _snack(BuildContext context, String message, {bool error = false}) {
  if (error) {
    showAppErrorDialog(context, message: message);
    return;
  }
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

// ---------------------------------------------------------------------------
// Resumen (métricas)

class _OverviewTab extends StatefulWidget {
  const _OverviewTab({required this.api, required this.header});
  final AdminApi api;
  final Widget header;

  @override
  State<_OverviewTab> createState() => _OverviewTabState();
}

class _OverviewTabState extends State<_OverviewTab> {
  AdminOverview? _data;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await widget.api.overview();
      if (!mounted) return;
      setState(() {
        _data = data;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'No se pudieron cargar las métricas: $e';
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) =>
      _AdminTabPage(header: widget.header, list: _buildMetrics());

  Widget _buildMetrics() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    final d = _data;
    if (_error != null || d == null) {
      return _errorBox(_error ?? 'Sin datos', _load);
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: _AdminTabPage.listPadding(context),
        children: [
          _section('USUARIOS', [
            _StatCard('Usuarios', d.totalUsers, Icons.people_rounded),
            _StatCard('Activos', d.activeUsers, Icons.check_circle_rounded),
            _StatCard('Suspendidos', d.suspendedUsers, Icons.block_rounded),
            _StatCard('Admins', d.admins, Icons.admin_panel_settings_rounded),
            _StatCard(
              'Correo verificado',
              d.verifiedUsers,
              Icons.mark_email_read_rounded,
            ),
            _StatCard('Nuevos 7 días', d.newLast7d, Icons.trending_up_rounded),
            _StatCard(
              'Nuevos 30 días',
              d.newLast30d,
              Icons.calendar_month_rounded,
            ),
          ]),
          const SizedBox(height: AppDimens.spaceXl),
          _section('CONTENIDO DE LA PLATAFORMA', [
            _StatCard('Mallas', d.curricula, Icons.account_tree_rounded),
            _StatCard('Ramos', d.subjects, Icons.menu_book_rounded),
            _StatCard('Apuntes', d.notes, Icons.description_rounded),
            _StatCard('Apuntes públicos', d.publicNotes, Icons.public_rounded),
            _StatCard('Grupos', d.groups, Icons.groups_rounded),
          ]),
        ],
      ),
    );
  }

  Widget _section(String title, List<Widget> cards) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(
            fontWeight: FontWeight.w900,
            letterSpacing: 1,
            color: AppColors.mutedStrong,
          ),
        ),
        const SizedBox(height: AppDimens.spaceSm),
        NeobrutalistTileGrid(children: cards),
      ],
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard(this.label, this.value, this.icon);

  final String label;
  final int? value;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 180,
      child: NeobrutalistCard(
        semanticLabel: '$label: ${value ?? 'no disponible'}',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: AppColors.text),
            const SizedBox(height: AppDimens.spaceSm),
            Text(
              // "—" cuando el backend no pudo leer ese esquema.
              value?.toString() ?? '—',
              style: TextStyle(
                fontSize: 28,
                fontWeight: FontWeight.w900,
                color: AppColors.text,
              ),
            ),
            Text(
              label,
              style: TextStyle(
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
// Usuarios (búsqueda, filtros, rol y suspensión)

class _UsersTab extends StatefulWidget {
  const _UsersTab({required this.api, required this.header});
  final AdminApi api;
  final Widget header;

  @override
  State<_UsersTab> createState() => _UsersTabState();
}

class _UsersTabState extends State<_UsersTab> {
  static const _pageSize = 25;

  final _search = TextEditingController();
  Timer? _debounce;
  String? _role;
  String? _status;
  final List<AdminUser> _users = [];
  int _total = 0;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;
  final Set<String> _busy = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<void> _load({bool more = false}) async {
    setState(() {
      if (more) {
        _loadingMore = true;
      } else {
        _loading = true;
        _error = null;
      }
    });
    try {
      final page = await widget.api.listUsers(
        query: _search.text,
        role: _role,
        status: _status,
        limit: _pageSize,
        offset: more ? _users.length : 0,
      );
      if (!mounted) return;
      setState(() {
        if (!more) _users.clear();
        _users.addAll(page.items);
        _total = page.total;
        _loading = false;
        _loadingMore = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        if (more) {
          _snack(context, 'No se pudieron cargar más usuarios: $e', error: true);
        } else {
          _error = 'No se pudieron cargar los usuarios: $e';
        }
      });
    }
  }

  void _onSearchChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), _load);
  }

  /// Pide confirmación y aplica el cambio. Los mensajes de las reglas
  /// (no cambiarse a sí mismo, no suspender admins) vienen del backend.
  Future<void> _change(
    AdminUser user, {
    String? role,
    String? status,
    required String title,
    required String message,
    required String confirm,
    bool danger = false,
  }) async {
    final ok = await showNeobrutalistDialog<bool>(
      context: context,
      dialog: NeobrutalistDialog(
        title: title,
        content: Text(message, style: TextStyle(color: AppColors.text)),
        cancelLabel: 'Cancelar',
        confirmLabel: confirm,
        confirmVariant: danger
            ? NeobrutalistButtonVariant.danger
            : NeobrutalistButtonVariant.accent,
        onConfirm: () => Navigator.of(context).pop(true),
        closeOnConfirm: false,
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy.add(user.id));
    try {
      final updated = await widget.api.updateUser(
        user.id,
        platformRole: role,
        status: status,
      );
      if (!mounted) return;
      setState(() {
        final i = _users.indexWhere((u) => u.id == user.id);
        if (i >= 0) _users[i] = updated;
      });
      _snack(context, 'Cambios guardados para ${updated.label}.');
    } catch (e) {
      if (mounted) _snack(context, e.toString(), error: true);
    } finally {
      if (mounted) setState(() => _busy.remove(user.id));
    }
  }

  Widget _filterChip(String label, bool selected, VoidCallback onTap) {
    return NeobrutalistButton(
      label: label,
      variant: selected
          ? NeobrutalistButtonVariant.primary
          : NeobrutalistButtonVariant.secondary,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      onPressed: onTap,
    );
  }

  @override
  Widget build(BuildContext context) => _AdminTabPage(
    header: widget.header,
    filters: _buildFilters(),
    list: _buildList(),
  );

  Widget _buildFilters() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const Key('admin-users-search'),
          controller: _search,
          onChanged: _onSearchChanged,
          decoration: appInputDecoration(
            'Buscar por correo, nombre o ID público',
          ).copyWith(prefixIcon: const Icon(Icons.search_rounded)),
        ),
        const SizedBox(height: AppDimens.spaceSm),
        Wrap(
          spacing: AppDimens.spaceSm,
          runSpacing: AppDimens.spaceSm,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _filterChip('Todos', _role == null && _status == null, () {
              setState(() => _role = _status = null);
              _load();
            }),
            _filterChip('Admins', _role == 'admin', () {
              setState(() => _role = _role == 'admin' ? null : 'admin');
              _load();
            }),
            _filterChip('Activos', _status == 'active', () {
              setState(() => _status = _status == 'active' ? null : 'active');
              _load();
            }),
            _filterChip('Suspendidos', _status == 'suspended', () {
              setState(
                () => _status = _status == 'suspended' ? null : 'suspended',
              );
              _load();
            }),
            if (!_loading)
              Text(
                '$_total resultado${_total == 1 ? '' : 's'}',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: AppColors.mutedStrong,
                ),
              ),
          ],
        ),
        const SizedBox(height: AppDimens.spaceMd),
      ],
    );
  }

  Widget _buildList() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) return _errorBox(_error!, _load);
    if (_users.isEmpty) {
      return Center(
        child: Text(
          'No hay usuarios con esos filtros.',
          style: TextStyle(color: AppColors.mutedStrong),
        ),
      );
    }
    final hasMore = _users.length < _total;
    return ListView.separated(
      padding: _AdminTabPage.listPadding(context),
      itemCount: _users.length + (hasMore ? 1 : 0),
      separatorBuilder: (_, _) => const SizedBox(height: AppDimens.spaceMd),
      itemBuilder: (context, i) {
        if (i == _users.length) {
          return Center(
            child: _loadingMore
                ? const CircularProgressIndicator()
                : NeobrutalistButton(
                    label: 'Cargar más',
                    variant: NeobrutalistButtonVariant.secondary,
                    onPressed: () => _load(more: true),
                  ),
          );
        }
        return _userCard(_users[i]);
      },
    );
  }

  Widget _userCard(AdminUser u) {
    final isMe = u.id == SessionManager.currentUserId;
    final busy = _busy.contains(u.id);
    return NeobrutalistCard(
      key: Key('admin-user-${u.id}'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            u.label,
            style: TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: 16,
              color: AppColors.text,
            ),
          ),
          Text(
            [
              u.email,
              if (u.institution?.isNotEmpty ?? false) u.institution!,
              'Alta ${_formatDate(u.createdAt)}',
            ].join(' · '),
            style: TextStyle(color: AppColors.mutedStrong),
          ),
          const SizedBox(height: AppDimens.spaceSm),
          Wrap(
            spacing: AppDimens.spaceSm,
            runSpacing: AppDimens.spaceSm,
            children: [
              NeobrutalistBadge(
                label: u.isAdmin ? 'Admin' : 'Usuario',
                tone: u.isAdmin
                    ? NeobrutalistTone.accent
                    : NeobrutalistTone.neutral,
                compact: true,
              ),
              NeobrutalistBadge(
                label: u.isSuspended ? 'Suspendido' : 'Activo',
                tone: u.isSuspended
                    ? NeobrutalistTone.danger
                    : NeobrutalistTone.success,
                compact: true,
              ),
              if (!u.emailVerified)
                const NeobrutalistBadge(
                  label: 'Correo sin verificar',
                  tone: NeobrutalistTone.pending,
                  compact: true,
                ),
              if (isMe)
                const NeobrutalistBadge(
                  label: 'Tú',
                  tone: NeobrutalistTone.info,
                  compact: true,
                ),
            ],
          ),
          if (!isMe) ...[
            const SizedBox(height: AppDimens.spaceMd),
            NeobrutalistButtonGroup(
              children: [
                NeobrutalistButton(
                  key: Key('admin-role-${u.id}'),
                  label: u.isAdmin ? 'Quitar admin' : 'Hacer admin',
                  icon: Icons.admin_panel_settings_rounded,
                  variant: NeobrutalistButtonVariant.secondary,
                  // Un suspendido no puede ser admin: se reactiva primero.
                  onPressed: busy || (u.isSuspended && !u.isAdmin)
                      ? null
                      : () => _change(
                          u,
                          role: u.isAdmin ? 'user' : 'admin',
                          title: u.isAdmin
                              ? 'Quitar rol de administrador'
                              : 'Dar rol de administrador',
                          message: u.isAdmin
                              ? '${u.label} dejará de acceder al panel de administración.'
                              : '${u.label} podrá ver métricas, gestionar usuarios y suspender cuentas.',
                          confirm: u.isAdmin ? 'Quitar rol' : 'Hacer admin',
                        ),
                ),
                NeobrutalistButton(
                  key: Key('admin-status-${u.id}'),
                  label: u.isSuspended ? 'Reactivar' : 'Suspender',
                  icon: u.isSuspended
                      ? Icons.lock_open_rounded
                      : Icons.block_rounded,
                  variant: u.isSuspended
                      ? NeobrutalistButtonVariant.info
                      : NeobrutalistButtonVariant.danger,
                  // Regla del backend: primero se quita el rol admin.
                  onPressed: busy || (u.isAdmin && !u.isSuspended)
                      ? null
                      : () => _change(
                          u,
                          status: u.isSuspended ? 'active' : 'suspended',
                          title: u.isSuspended
                              ? 'Reactivar cuenta'
                              : 'Suspender cuenta',
                          message: u.isSuspended
                              ? '${u.label} podrá volver a iniciar sesión.'
                              : '${u.label} no podrá iniciar sesión ni renovar su sesión. '
                                    'Su sesión actual caduca en pocos minutos.',
                          confirm: u.isSuspended ? 'Reactivar' : 'Suspender',
                          danger: !u.isSuspended,
                        ),
                ),
              ],
            ),
            if (u.isAdmin && !u.isSuspended)
              Padding(
                padding: const EdgeInsets.only(top: AppDimens.spaceXs),
                child: Text(
                  'Para suspender a un admin, primero quítale el rol.',
                  style: TextStyle(fontSize: 12, color: AppColors.mutedStrong),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Recursos (apuntes públicos y grupos, solo lectura)

class _ResourcesTab extends StatefulWidget {
  const _ResourcesTab({required this.api, required this.header});
  final AdminApi api;
  final Widget header;

  @override
  State<_ResourcesTab> createState() => _ResourcesTabState();
}

class _ResourcesTabState extends State<_ResourcesTab> {
  bool _groups = false;
  final _search = TextEditingController();
  Timer? _debounce;
  List<AdminResource> _items = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final items = _groups
          ? await widget.api.listGroups(query: _search.text)
          : await widget.api.listPublicNotes(query: _search.text);
      if (!mounted) return;
      setState(() {
        _items = items;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'No se pudieron cargar los recursos: $e';
        _loading = false;
      });
    }
  }

  /// Moderación disponible desde auth: suspender al dueño del recurso.
  Future<void> _suspendOwner(AdminResource r) async {
    final ok = await showNeobrutalistDialog<bool>(
      context: context,
      dialog: NeobrutalistDialog(
        title: 'Suspender al autor',
        content: Text(
          '${r.ownerLabel} no podrá iniciar sesión. El recurso «${r.title}» no '
          'se borra: la moderación directa de contenido aún no está disponible.',
          style: TextStyle(color: AppColors.text),
        ),
        cancelLabel: 'Cancelar',
        confirmLabel: 'Suspender',
        confirmVariant: NeobrutalistButtonVariant.danger,
        onConfirm: () => Navigator.of(context).pop(true),
        closeOnConfirm: false,
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await widget.api.updateUser(r.ownerId, status: 'suspended');
      if (!mounted) return;
      _snack(context, '${r.ownerLabel} fue suspendido.');
      await _load();
    } catch (e) {
      if (mounted) _snack(context, e.toString(), error: true);
    }
  }

  @override
  Widget build(BuildContext context) => _AdminTabPage(
    header: widget.header,
    filters: _buildFilters(),
    list: _buildList(),
  );

  Widget _buildFilters() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NeobrutalistButtonGroup.tabs(
          children: [
            NeobrutalistButton(
              key: const Key('admin-resources-notes'),
              label: 'Apuntes públicos',
              icon: Icons.description_rounded,
              variant: _groups
                  ? NeobrutalistButtonVariant.secondary
                  : NeobrutalistButtonVariant.primary,
              selected: !_groups,
              onPressed: () {
                setState(() => _groups = false);
                _load();
              },
            ),
            NeobrutalistButton(
              key: const Key('admin-resources-groups'),
              label: 'Grupos',
              icon: Icons.groups_rounded,
              variant: _groups
                  ? NeobrutalistButtonVariant.primary
                  : NeobrutalistButtonVariant.secondary,
              selected: _groups,
              onPressed: () {
                setState(() => _groups = true);
                _load();
              },
            ),
          ],
        ),
        const SizedBox(height: AppDimens.spaceSm),
        TextField(
          controller: _search,
          onChanged: (_) {
            _debounce?.cancel();
            _debounce = Timer(const Duration(milliseconds: 350), _load);
          },
          decoration: appInputDecoration(
            _groups ? 'Buscar grupo por nombre' : 'Buscar apunte por título',
          ).copyWith(prefixIcon: const Icon(Icons.search_rounded)),
        ),
        const SizedBox(height: AppDimens.spaceSm),
        Text(
          'Vista de solo lectura (últimos 50). Para moderar, suspende al autor.',
          style: TextStyle(fontSize: 12, color: AppColors.mutedStrong),
        ),
        const SizedBox(height: AppDimens.spaceMd),
      ],
    );
  }

  Widget _buildList() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) return _errorBox(_error!, _load);
    if (_items.isEmpty) {
      return Center(
        child: Text(
          _groups ? 'No hay grupos.' : 'No hay apuntes públicos.',
          style: TextStyle(color: AppColors.mutedStrong),
        ),
      );
    }
    return ListView.separated(
      padding: _AdminTabPage.listPadding(context),
      itemCount: _items.length,
      separatorBuilder: (_, _) => const SizedBox(height: AppDimens.spaceMd),
      itemBuilder: (context, i) {
        final r = _items[i];
        final ownerSuspended = r.ownerStatus == 'suspended';
        final isMe = r.ownerId == SessionManager.currentUserId;
        return NeobrutalistCard(
          key: Key('admin-resource-${r.id}'),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      r.title.isEmpty ? '(sin título)' : r.title,
                      style: TextStyle(
                        fontWeight: FontWeight.w900,
                        color: AppColors.text,
                      ),
                    ),
                    Text(
                      '${_groups ? 'Dueño' : 'Autor'}: ${r.ownerLabel} · '
                      '${r.metric} ${_groups ? 'miembros' : 'me gusta'} · '
                      '${_formatDate(r.createdAt)}',
                      style: TextStyle(color: AppColors.mutedStrong),
                    ),
                  ],
                ),
              ),
              if (ownerSuspended)
                const NeobrutalistBadge(
                  label: 'Autor suspendido',
                  tone: NeobrutalistTone.danger,
                  compact: true,
                )
              else if (!isMe && r.ownerId.isNotEmpty)
                NeobrutalistIconButton(
                  icon: Icons.block_rounded,
                  tooltip: 'Suspender al autor',
                  variant: NeobrutalistButtonVariant.danger,
                  onPressed: () => _suspendOwner(r),
                ),
            ],
          ),
        );
      },
    );
  }
}
