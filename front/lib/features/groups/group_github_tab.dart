import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/common_widgets.dart';
import '../../core/models/social_models.dart';
import '../../core/services/github_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/neobrutalism.dart';
import 'group_refresh.dart';

/// Abre una URL externa; inyectable para pruebas.
typedef GitHubUrlOpener = Future<bool> Function(Uri uri);

Future<bool> _defaultOpener(Uri uri) async {
  try {
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    return false;
  }
}

enum _GitHubSection { commits, issues, pulls, activity }

/// Pestaña GITHUB del grupo: conectar un repositorio vía GitHub App y ver
/// commits, issues, pull requests y la actividad recibida por webhooks.
///
/// - Admin: conecta (instala la App), elige el repositorio y desconecta.
/// - Miembros: ven los datos y pueden crear issues.
class GroupGitHubTab extends StatefulWidget {
  const GroupGitHubTab({
    super.key,
    required this.groupId,
    this.service,
    this.openUrl,
  });

  final String? groupId;
  final GitHubService? service;
  final GitHubUrlOpener? openUrl;

  @override
  State<GroupGitHubTab> createState() => _GroupGitHubTabState();
}

class _GroupGitHubTabState extends State<GroupGitHubTab>
    with GroupRefresh<GroupGitHubTab> {
  @override
  Future<void> refreshGroup() async {
    if (!_loading && !_busy && !_loadingSection) await _load();
  }

  late final GitHubService _service = widget.service ?? GitHubService();
  GitHubUrlOpener get _open => widget.openUrl ?? _defaultOpener;

  bool _loading = true;
  String? _error;
  GitHubStatus? _status;

  // Sin repo elegido (admin): repos disponibles en la instalación.
  List<GitHubRepo>? _repos;
  bool _busy = false;
  bool _installStarted = false;

  _GitHubSection _section = _GitHubSection.commits;
  bool _loadingSection = false;
  String? _sectionError;
  List<GitHubCommit> _commits = const [];
  List<GitHubIssue> _issues = const [];
  List<GitHubPullRequest> _pulls = const [];
  List<GitHubActivity> _activity = const [];

  String get _gid => widget.groupId?.trim() ?? '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    if (widget.service == null) _service.dispose();
    super.dispose();
  }

  String _messageOf(Object e) =>
      e is SocialApiException ? e.message : 'No se pudo cargar GitHub.';

  Future<void> _load() async {
    if (_gid.isEmpty) {
      setState(() {
        _loading = false;
        _error = 'Grupo no válido.';
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final status = await _service.getStatus(_gid);
      List<GitHubRepo>? repos;
      if (status.configured &&
          status.connected &&
          status.repository == null &&
          status.isAdmin) {
        repos = await _service.listRepositories(_gid);
      }
      if (!mounted) return;
      setState(() {
        _status = status;
        _repos = repos;
        _loading = false;
      });
      if (status.repository != null) await _loadSection();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _messageOf(e);
      });
    }
  }

  Future<void> _loadSection() async {
    setState(() {
      _loadingSection = true;
      _sectionError = null;
    });
    try {
      switch (_section) {
        case _GitHubSection.commits:
          _commits = await _service.listCommits(_gid);
        case _GitHubSection.issues:
          _issues = await _service.listIssues(_gid);
        case _GitHubSection.pulls:
          _pulls = await _service.listPullRequests(_gid);
        case _GitHubSection.activity:
          _activity = await _service.listActivity(_gid);
      }
    } catch (e) {
      _sectionError = _messageOf(e);
    }
    if (mounted) setState(() => _loadingSection = false);
  }

  void _snack(String text) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _connect() async {
    setState(() => _busy = true);
    try {
      final url = await _service.startInstall(_gid);
      final opened = await _open(Uri.parse(url));
      if (!mounted) return;
      setState(() => _installStarted = true);
      if (!opened) _snack('No se pudo abrir GitHub. Copia el enlace: $url');
    } catch (e) {
      if (mounted) _snack(_messageOf(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _selectRepo(GitHubRepo repo) async {
    setState(() => _busy = true);
    try {
      await _service.selectRepository(_gid, repo.fullName);
      if (!mounted) return;
      _snack('Repositorio ${repo.fullName} conectado.');
      await _load();
    } catch (e) {
      if (mounted) _snack(_messageOf(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _changeRepo() async {
    setState(() => _busy = true);
    try {
      final repos = await _service.listRepositories(_gid);
      if (!mounted) return;
      setState(() {
        _repos = repos;
        _status = GitHubStatus(
          configured: true,
          connected: true,
          isAdmin: true,
          repository: null,
        );
      });
    } catch (e) {
      if (mounted) _snack(_messageOf(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _disconnect() async {
    final confirmed = await showNeobrutalistDialog<bool>(
      context: context,
      dialog: Builder(
        builder: (ctx) => NeobrutalistDialog(
          title: 'Desconectar GitHub',
          content: const Text(
            'El grupo dejará de ver el repositorio y su actividad. La GitHub '
            'App seguirá instalada en GitHub; puedes desinstalarla desde la '
            'configuración de tu cuenta u organización.',
          ),
          cancelLabel: 'Cancelar',
          confirmLabel: 'Desconectar',
          confirmVariant: NeobrutalistButtonVariant.danger,
          closeOnConfirm: false,
          onConfirm: () => Navigator.of(ctx).pop(true),
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await _service.disconnect(_gid);
      if (!mounted) return;
      _snack('GitHub desconectado.');
      await _load();
    } catch (e) {
      if (mounted) _snack(_messageOf(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _newIssue() async {
    final created = await showNeobrutalistDialog<GitHubIssue>(
      context: context,
      dialog: _NewIssueDialog(
        onSubmit: (title, body) =>
            _service.createIssue(_gid, title: title, body: body),
        messageOf: _messageOf,
      ),
    );
    if (created == null || !mounted) return;
    _snack('Issue #${created.number} creado en GitHub.');
    setState(() => _section = _GitHubSection.issues);
    await _loadSection();
  }

  // -------------------------------------------------------------------------
  // UI
  // -------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.all(AppDimens.spaceLg),
        children: [
          if (_error != null)
            _InfoCard(
              icon: Icons.error_outline_rounded,
              title: 'NO SE PUDO CARGAR GITHUB',
              message: _error!,
              action: NeobrutalistButton(
                key: const ValueKey('github-retry'),
                label: 'Reintentar',
                icon: Icons.refresh_rounded,
                variant: NeobrutalistButtonVariant.secondary,
                onPressed: _load,
              ),
            )
          else
            ..._content(_status!),
        ],
      ),
    );
  }

  List<Widget> _content(GitHubStatus st) {
    if (!st.configured) {
      return [
        const _InfoCard(
          key: ValueKey('github-not-configured'),
          icon: Icons.settings_rounded,
          title: 'GITHUB NO DISPONIBLE',
          message:
              'La integración con GitHub aún no está configurada en el '
              'servidor. Pide al administrador de la plataforma que registre '
              'la GitHub App.',
        ),
      ];
    }
    if (!st.connected) return [_connectCard(st)];
    if (st.repository == null) return [_pickRepoCard(st)];
    return [
      _repoHeader(st),
      const SizedBox(height: AppDimens.spaceLg),
      _sectionTabs(),
      const SizedBox(height: AppDimens.spaceMd),
      ..._sectionBody(),
    ];
  }

  Widget _connectCard(GitHubStatus st) {
    return _InfoCard(
      key: const ValueKey('github-connect-card'),
      icon: Icons.hub_rounded,
      title: 'CONECTAR REPOSITORIO DE GITHUB',
      message: st.isAdmin
          ? (_installStarted
                ? 'Completa la instalación en GitHub y luego pulsa '
                      'ACTUALIZAR para ver el repositorio.'
                : 'Instala la GitHub App en tu cuenta u organización y elige '
                      'el repositorio del proyecto. Verás commits, issues y '
                      'pull requests aquí.')
          : 'Un administrador del grupo debe conectar el repositorio de '
                'GitHub del proyecto.',
      action: st.isAdmin
          ? Wrap(
              spacing: AppDimens.spaceSm,
              runSpacing: AppDimens.spaceSm,
              children: [
                NeobrutalistButton(
                  key: const ValueKey('github-connect'),
                  label: 'Conectar repositorio de GitHub',
                  icon: Icons.link_rounded,
                  variant: NeobrutalistButtonVariant.accent,
                  onPressed: _busy ? null : _connect,
                ),
                if (_installStarted)
                  NeobrutalistButton(
                    key: const ValueKey('github-refresh'),
                    label: 'Actualizar',
                    icon: Icons.refresh_rounded,
                    variant: NeobrutalistButtonVariant.secondary,
                    onPressed: _busy ? null : _load,
                  ),
              ],
            )
          : null,
    );
  }

  Widget _pickRepoCard(GitHubStatus st) {
    if (!st.isAdmin) {
      return const _InfoCard(
        icon: Icons.hourglass_top_rounded,
        title: 'REPOSITORIO PENDIENTE',
        message:
            'La GitHub App ya está instalada. Falta que un administrador '
            'elija el repositorio del proyecto.',
      );
    }
    final repos = _repos ?? const <GitHubRepo>[];
    return NeobrutalistCard(
      key: const ValueKey('github-pick-repo'),
      title: 'ELIGE EL REPOSITORIO DEL PROYECTO',
      child: repos.isEmpty
          ? const Text(
              'La instalación no da acceso a ningún repositorio. Agrega uno '
              'desde la configuración de la GitHub App y pulsa actualizar.',
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final repo in repos)
                  Padding(
                    padding: const EdgeInsets.only(bottom: AppDimens.spaceSm),
                    child: NeobrutalistButton(
                      key: ValueKey('github-repo-${repo.fullName}'),
                      label: repo.fullName,
                      labelLines: 3,
                      icon: repo.isPrivate
                          ? Icons.lock_rounded
                          : Icons.public_rounded,
                      variant: NeobrutalistButtonVariant.secondary,
                      expand: true,
                      onPressed: _busy ? null : () => _selectRepo(repo),
                    ),
                  ),
              ],
            ),
    );
  }

  Widget _repoHeader(GitHubStatus st) {
    final repo = st.repository!;
    return NeobrutalistCard(
      key: const ValueKey('github-repo-header'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.hub_rounded, size: 20, color: AppColors.text),
              const SizedBox(width: AppDimens.spaceSm),
              Expanded(
                child: Text(
                  repo.fullName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 15,
                    color: AppColors.text,
                  ),
                ),
              ),
              if (repo.defaultBranch.isNotEmpty)
                NeobrutalistBadge(
                  label: repo.defaultBranch,
                  icon: Icons.call_split_rounded,
                  compact: true,
                ),
            ],
          ),
          const SizedBox(height: AppDimens.spaceMd),
          Wrap(
            spacing: AppDimens.spaceSm,
            runSpacing: AppDimens.spaceSm,
            children: [
              if (repo.htmlUrl.isNotEmpty)
                NeobrutalistButton(
                  key: const ValueKey('github-open-repo'),
                  label: 'Abrir en GitHub',
                  icon: Icons.open_in_new_rounded,
                  variant: NeobrutalistButtonVariant.secondary,
                  onPressed: () => _open(Uri.parse(repo.htmlUrl)),
                ),
              if (st.isAdmin) ...[
                NeobrutalistButton(
                  key: const ValueKey('github-change-repo'),
                  label: 'Cambiar repositorio',
                  icon: Icons.swap_horiz_rounded,
                  variant: NeobrutalistButtonVariant.secondary,
                  onPressed: _busy ? null : _changeRepo,
                ),
                NeobrutalistButton(
                  key: const ValueKey('github-disconnect'),
                  label: 'Desconectar',
                  icon: Icons.link_off_rounded,
                  variant: NeobrutalistButtonVariant.danger,
                  onPressed: _busy ? null : _disconnect,
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _sectionTabs() {
    const labels = {
      _GitHubSection.commits: ('Commits', Icons.commit_rounded),
      _GitHubSection.issues: ('Issues', Icons.adjust_rounded),
      _GitHubSection.pulls: ('Pull requests', Icons.merge_type_rounded),
      _GitHubSection.activity: ('Actividad', Icons.bolt_rounded),
    };
    return Wrap(
      spacing: AppDimens.spaceSm,
      runSpacing: AppDimens.spaceSm,
      children: [
        for (final entry in labels.entries)
          NeobrutalistButton(
            key: ValueKey('github-section-${entry.key.name}'),
            label: entry.value.$1,
            icon: entry.value.$2,
            variant: entry.key == _section
                ? NeobrutalistButtonVariant.accent
                : NeobrutalistButtonVariant.secondary,
            padding: const EdgeInsets.symmetric(
              horizontal: AppDimens.spaceMd,
              vertical: AppDimens.spaceSm,
            ),
            onPressed: () {
              if (_section == entry.key) return;
              setState(() => _section = entry.key);
              _loadSection();
            },
          ),
      ],
    );
  }

  List<Widget> _sectionBody() {
    final header = <Widget>[
      if (_section == _GitHubSection.issues)
        Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.only(bottom: AppDimens.spaceMd),
            child: NeobrutalistButton(
              key: const ValueKey('github-new-issue'),
              label: 'Nuevo issue',
              icon: Icons.add_rounded,
              variant: NeobrutalistButtonVariant.primary,
              onPressed: _newIssue,
            ),
          ),
        ),
    ];
    if (_loadingSection) {
      return [
        ...header,
        const Padding(
          padding: EdgeInsets.all(AppDimens.spaceXl),
          child: Center(child: CircularProgressIndicator()),
        ),
      ];
    }
    if (_sectionError != null) {
      return [
        ...header,
        _InfoCard(
          icon: Icons.error_outline_rounded,
          title: 'ERROR',
          message: _sectionError!,
        ),
      ];
    }
    final items = switch (_section) {
      _GitHubSection.commits => [
        for (final c in _commits)
          _ItemTile(
            icon: Icons.commit_rounded,
            title: c.title,
            subtitle: '${c.shortSha} · ${c.author}${_when(c.date)}',
            onTap: c.htmlUrl.isEmpty ? null : () => _open(Uri.parse(c.htmlUrl)),
          ),
      ],
      _GitHubSection.issues => [
        for (final i in _issues)
          _ItemTile(
            icon: Icons.adjust_rounded,
            title: '#${i.number} ${i.title}',
            subtitle: [
              i.author,
              if (i.comments > 0) '${i.comments} comentarios',
              ...i.labels,
            ].where((s) => s.isNotEmpty).join(' · '),
            onTap: i.htmlUrl.isEmpty ? null : () => _open(Uri.parse(i.htmlUrl)),
          ),
      ],
      _GitHubSection.pulls => [
        for (final p in _pulls)
          _ItemTile(
            icon: Icons.merge_type_rounded,
            title: '#${p.number} ${p.title}',
            subtitle: [
              p.author,
              if (p.draft) 'borrador',
              if (p.merged) 'fusionado',
            ].where((s) => s.isNotEmpty).join(' · '),
            onTap: p.htmlUrl.isEmpty ? null : () => _open(Uri.parse(p.htmlUrl)),
          ),
      ],
      _GitHubSection.activity => [
        for (final a in _activity)
          _ItemTile(
            icon: switch (a.eventType) {
              'push' => Icons.upload_rounded,
              'issues' => Icons.adjust_rounded,
              'pull_request' => Icons.merge_type_rounded,
              _ => Icons.bolt_rounded,
            },
            title: a.title,
            subtitle: '${a.actor}${_when(a.createdAt)}',
            onTap: a.url.isEmpty ? null : () => _open(Uri.parse(a.url)),
          ),
      ],
    };
    if (items.isEmpty) {
      final empty = switch (_section) {
        _GitHubSection.commits => 'Todavía no hay commits.',
        _GitHubSection.issues => 'No hay issues abiertos.',
        _GitHubSection.pulls => 'No hay pull requests abiertos.',
        _GitHubSection.activity =>
          'Aún no llegan eventos. Los push, issues y pull requests nuevos '
              'aparecerán aquí.',
      };
      return [
        ...header,
        Padding(
          key: const ValueKey('github-empty'),
          padding: const EdgeInsets.all(AppDimens.spaceLg),
          child: Text(
            empty,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              color: AppColors.mutedStrong,
            ),
          ),
        ),
      ];
    }
    return [...header, ...items];
  }

  static String _when(DateTime? date) {
    if (date == null) return '';
    final d = date.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return ' · ${two(d.day)}/${two(d.month)}/${d.year} ${two(d.hour)}:${two(d.minute)}';
  }
}

class _InfoCard extends StatelessWidget {
  const _InfoCard({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.action,
  });

  final IconData icon;
  final String title;
  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return NeobrutalistCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 20, color: AppColors.text),
              const SizedBox(width: AppDimens.spaceSm),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 14,
                    letterSpacing: 0.4,
                    color: AppColors.text,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppDimens.spaceSm),
          Text(
            message,
            style: TextStyle(
              fontSize: 13,
              height: 1.4,
              fontWeight: FontWeight.w600,
              color: AppColors.mutedStrong,
            ),
          ),
          if (action != null) ...[
            const SizedBox(height: AppDimens.spaceMd),
            action!,
          ],
        ],
      ),
    );
  }
}

class _ItemTile extends StatelessWidget {
  const _ItemTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppDimens.spaceSm),
      child: NeobrutalistCard(
        padding: const EdgeInsets.all(AppDimens.spaceMd),
        shadow: AppShadows.hard2,
        onTap: onTap,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 18, color: AppColors.text),
            const SizedBox(width: AppDimens.spaceSm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 13.5,
                      color: AppColors.text,
                    ),
                  ),
                  if (subtitle.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.mutedStrong,
                      ),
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
}

/// Diálogo para crear un issue; se cierra devolviendo el issue creado.
class _NewIssueDialog extends StatefulWidget {
  const _NewIssueDialog({required this.onSubmit, required this.messageOf});

  final Future<GitHubIssue> Function(String title, String body) onSubmit;
  final String Function(Object error) messageOf;

  @override
  State<_NewIssueDialog> createState() => _NewIssueDialogState();
}

class _NewIssueDialogState extends State<_NewIssueDialog> {
  // El diálogo es dueño de sus controladores: se liberan cuando el diálogo
  // termina de cerrarse, no mientras su animación de salida aún los usa.
  final _titleController = TextEditingController();
  final _bodyController = TextEditingController();
  bool _sending = false;
  String? _error;

  @override
  void dispose() {
    _titleController.dispose();
    _bodyController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final title = _titleController.text.trim();
    if (title.isEmpty) {
      setState(() => _error = 'El título es obligatorio.');
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      final issue = await widget.onSubmit(title, _bodyController.text.trim());
      if (mounted) Navigator.of(context).pop(issue);
    } catch (e) {
      if (mounted) {
        setState(() {
          _sending = false;
          _error = widget.messageOf(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return NeobrutalistDialog(
      title: 'Nuevo issue',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const AppFieldLabel('TÍTULO'),
          const SizedBox(height: 4),
          TextField(
            key: const ValueKey('github-issue-title'),
            controller: _titleController,
            maxLength: 256,
            enabled: !_sending,
            decoration: appInputDecoration('Describe el problema o tarea'),
          ),
          const SizedBox(height: AppDimens.spaceSm),
          const AppFieldLabel('DESCRIPCIÓN (OPCIONAL)'),
          const SizedBox(height: 4),
          TextField(
            key: const ValueKey('github-issue-body'),
            controller: _bodyController,
            minLines: 3,
            maxLines: 6,
            enabled: !_sending,
            decoration: appInputDecoration('Detalles, pasos, contexto…'),
          ),
          if (_error != null) ...[
            const SizedBox(height: AppDimens.spaceSm),
            Text(
              _error!,
              key: const ValueKey('github-issue-error'),
              style: TextStyle(
                color: AppColors.errorDeep,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ],
      ),
      actions: [
        NeobrutalistButton(
          label: 'Cancelar',
          variant: NeobrutalistButtonVariant.secondary,
          onPressed: _sending ? null : () => Navigator.of(context).pop(),
        ),
        NeobrutalistButton(
          key: const ValueKey('github-issue-submit'),
          label: _sending ? 'Creando…' : 'Crear issue',
          icon: Icons.add_rounded,
          variant: NeobrutalistButtonVariant.accent,
          onPressed: _sending ? null : _submit,
        ),
      ],
    );
  }
}
