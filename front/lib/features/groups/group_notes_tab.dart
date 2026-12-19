import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/services/note_links.dart';
import '../../core/services/notes_sharing_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/app_error_dialog.dart';
import '../../core/widgets/neobrutalism.dart';
import 'group_note_author.dart';
import 'group_permission_switch.dart';
import '../notes/attachment_resources.dart';
import '../notes/authenticated_attachment_image.dart';
import '../notes/latex_support.dart';
import '../notes/note_interaction_bar.dart';
import '../notes/note_markdown_body.dart';
import '../notes/notes_api.dart' show NoteInteractions, NotesApi;
import 'group_refresh.dart';

/// Padding compacto compartido por las acciones secundarias de la tarjeta
/// (like y Copiar), para que no compitan con «Abrir».
const EdgeInsets _compactActionPadding = EdgeInsets.symmetric(
  horizontal: AppDimens.spaceSm,
  vertical: 6,
);

/// Padding de las acciones principales/destructivas de la tarjeta.
const EdgeInsets _cardActionPadding = EdgeInsets.symmetric(
  horizontal: AppDimens.spaceMd,
  vertical: AppDimens.spaceSm,
);

/// Pestaña "NOTAS" de la vista de grupo: lista y abre las notas compartidas
/// con el grupo, permite compartir una nota propia eligiendo modo
/// (link/restricted) y dejar de compartir. Diseño Neo-Brutalism y estados de
/// carga/error/vacío explícitos con refresco tras cada mutación.
class GroupNotesTab extends StatefulWidget {
  const GroupNotesTab({
    super.key,
    this.groupId,
    NotesSharingService? service,
    NotesApi? notesApi,
  }) : _serviceOverride = service,
       _notesApiOverride = notesApi;

  final String? groupId;
  final NotesSharingService? _serviceOverride;

  /// Cliente de likes (`POST/DELETE /notes/:id/like`); inyectable en pruebas.
  final NotesApi? _notesApiOverride;

  @override
  State<GroupNotesTab> createState() => _GroupNotesTabState();
}

class _GroupNotesTabState extends State<GroupNotesTab>
    with GroupRefresh<GroupNotesTab> {
  @override
  Future<void> refreshGroup() async {
    if (!_loading) await _load();
  }

  late final NotesSharingService _service;
  late final NotesApi _notesApi;

  bool _loading = false;
  String? _error;
  List<SharedGroupNote> _notes = const [];

  /// Vínculos creados en esta sesión: noteId -> sharedNoteId. Complementa el
  /// `shared_note_id` del listado para habilitar "dejar de compartir" también
  /// cuando un admin del grupo retira una nota de otro autor.
  final Map<String, String> _sharedByMe = {};

  String? _busyNoteId;
  String? _copyingNoteId;

  @override
  void initState() {
    super.initState();
    _service = widget._serviceOverride ?? NotesSharingService();
    _notesApi = widget._notesApiOverride ?? NotesApi();
    _load();
  }

  @override
  void dispose() {
    if (widget._serviceOverride == null) _service.dispose();
    if (widget._notesApiOverride == null) _notesApi.dispose();
    super.dispose();
  }

  String get _groupId => widget.groupId?.trim() ?? '';

  NoteInteractions _likeStateOf(SharedGroupNote note) => NoteInteractions(
    noteId: note.noteId,
    likesCount: note.likesCount,
    isLiked: note.isLiked,
  );

  /// Adopta el like confirmado por el servidor en la nota de la lista, para
  /// que tarjeta y visor muestren siempre el mismo contador y corazón.
  void _applyLike(NoteInteractions confirmed) {
    if (!mounted) return;
    setState(() {
      _notes = [
        for (final n in _notes)
          n.noteId == confirmed.noteId
              ? n.copyWith(
                  likesCount: confirmed.likesCount,
                  isLiked: confirmed.isLiked,
                )
              : n,
      ];
    });
  }

  /// Botón de like (sin guardar: en el grupo solo se pide reaccionar).
  Widget _likeButton(SharedGroupNote note) => NoteLikeSaveBar(
    api: _notesApi,
    initial: _likeStateOf(note),
    compact: true,
    showSave: false,
    onChanged: _applyLike,
  );

  void _snack(String message, {bool error = false}) {
    if (!mounted) return;
    if (error) {
      showAppErrorDialog(context, message: message);
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: AppColors.border),
    );
  }

  Future<void> _load() async {
    final gid = _groupId;
    if (gid.isEmpty) {
      setState(() {
        _loading = false;
        _error = 'Grupo no disponible.';
        _notes = const [];
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final notes = await _service.listGroupNotes(gid);
      if (!mounted) return;
      setState(() {
        _notes = notes;
        _loading = false;
      });
    } on NotesApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'No se pudieron cargar los apuntes del grupo.';
      });
    }
  }

  Future<void> _openNote(SharedGroupNote note) async {
    setState(() => _busyNoteId = note.noteId);
    SharedNoteContent content;
    try {
      content = await _service.getNoteContent(note.noteId);
    } on NotesApiException catch (e) {
      _snack(e.message, error: true);
      if (mounted) setState(() => _busyNoteId = null);
      return;
    } catch (_) {
      _snack('No se pudo abrir la nota.', error: true);
      if (mounted) setState(() => _busyNoteId = null);
      return;
    }
    if (mounted) setState(() => _busyNoteId = null);
    if (!mounted) return;
    await showNeobrutalistDialog<void>(
      context: context,
      dialog: NeobrutalistDialog(
        title: content.title,
        cancelLabel: 'Cerrar',
        maxWidth: 760,
        content: _NoteViewer(
          content: content,
          likeButton: _likeButton(
            _notes.firstWhere(
              (n) => n.noteId == note.noteId,
              orElse: () => note,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _shareFlow() async {
    final gid = _groupId;
    if (gid.isEmpty) {
      _snack('Grupo no disponible.', error: true);
      return;
    }
    List<MyNoteSummary> mine;
    try {
      mine = await _service.listMyNotes();
    } on NotesApiException catch (e) {
      _snack(e.message, error: true);
      return;
    } catch (_) {
      _snack('No se pudieron cargar tus apuntes.', error: true);
      return;
    }
    if (!mounted) return;
    if (mine.isEmpty) {
      _snack('No tienes apuntes para compartir.', error: true);
      return;
    }
    final choice = await showNeobrutalistDialog<_ShareChoice>(
      context: context,
      dialog: _ShareNoteDialog(
        notes: mine,
        alreadyShared: _notes.map((n) => n.noteId).toSet(),
      ),
    );
    if (choice == null || !mounted) return;
    try {
      final sharedId = await _service.shareNote(
        noteId: choice.noteId,
        groupId: gid,
        accessMode: choice.accessMode,
      );
      _sharedByMe[choice.noteId] = sharedId;
      if (!mounted) return;
      await _load();
      _snack('Nota compartida con el grupo.');
    } on NotesApiException catch (e) {
      _snack(e.message, error: true);
    } catch (_) {
      _snack('No se pudo compartir la nota.', error: true);
    }
  }

  /// Enlace visible solo para vínculos `link`; `restricted` nunca lo muestra.
  /// Prefiere el `link_url` del backend si es válido y cae a `buildNoteLink`.
  String? _linkFor(SharedGroupNote note) {
    if (!note.isLink) return null;
    try {
      return resolveNoteLink(note.noteId, serverUrl: note.linkUrl);
    } on ArgumentError {
      return null;
    }
  }

  /// El backend envía `can_unshare` según el solicitante (autor o admin del
  /// grupo). Se conserva el fallback de sesión para el vínculo recién creado
  /// antes del siguiente refresco; nunca se infiere desde `user_id`.
  bool _canUnshare(SharedGroupNote note) {
    if (note.canUnshare) return true;
    final fromSession = _sharedByMe[note.noteId];
    return fromSession != null && fromSession.isNotEmpty;
  }

  String? _sharedIdFor(SharedGroupNote note) {
    final fromSession = _sharedByMe[note.noteId];
    if (fromSession != null && fromSession.isNotEmpty) return fromSession;
    if (!note.canUnshare) return null;
    return note.sharedNoteId;
  }

  Future<void> _copyLink(SharedGroupNote note, String url) async {
    setState(() => _copyingNoteId = note.noteId);
    try {
      await Clipboard.setData(ClipboardData(text: url));
      if (mounted) _snack('Enlace copiado.');
    } catch (_) {
      if (mounted) _snack('No se pudo copiar el enlace.', error: true);
    } finally {
      if (mounted) setState(() => _copyingNoteId = null);
    }
  }

  Future<void> _unshare(SharedGroupNote note) async {
    final sharedId = _sharedIdFor(note);
    if (sharedId == null) {
      _snack(
        'Solo el autor o un administrador del grupo puede dejar de compartir este apunte.',
        error: true,
      );
      return;
    }
    final ok = await showNeobrutalistDialog<bool>(
      context: context,
      dialog: NeobrutalistDialog(
        title: 'Dejar de compartir',
        cancelLabel: 'Cancelar',
        confirmLabel: 'Retirar',
        confirmVariant: NeobrutalistButtonVariant.danger,
        closeOnConfirm: false,
        onConfirm: () => Navigator.of(context).pop(true),
        content: Text('¿Retirar "${note.title}" de este grupo?'),
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busyNoteId = note.noteId);
    try {
      await _service.unshare(sharedId);
      _sharedByMe.remove(note.noteId);
      if (!mounted) return;
      await _load();
      _snack('Se dejó de compartir la nota.');
    } on NotesApiException catch (e) {
      _snack(e.message, error: true);
    } catch (_) {
      _snack('No se pudo dejar de compartir la nota.', error: true);
    } finally {
      if (mounted) setState(() => _busyNoteId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: AppColors.bg,
      child: Column(
        children: [
          _header(),
          Divider(
            color: AppColors.border,
            thickness: AppDimens.borderWidth,
            height: 1,
          ),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  Widget _header() {
    return Container(
      color: AppColors.surface,
      padding: const EdgeInsets.symmetric(
        horizontal: AppDimens.spaceLg,
        vertical: AppDimens.spaceSm,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          // En pantallas angostas o con texto ampliado el botón con etiqueta
          // dejaba al título ~13 px de ancho (una letra por línea). Ahí el
          // refresco pasa a botón de ícono con tooltip.
          final textScale = MediaQuery.textScalerOf(context).scale(1);
          final compact = constraints.maxWidth < 420 || textScale > 1.3;
          return Row(
            children: [
              Icon(Icons.description_rounded, size: 16, color: AppColors.text),
              const SizedBox(width: AppDimens.spaceSm),
              const Expanded(
                child: Text(
                  'APUNTES COMPARTIDOS',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 12,
                    letterSpacing: 0.5,
                  ),
                ),
              ),
              if (!hasGroupToolbar) ...[
                const SizedBox(width: AppDimens.spaceSm),
                Flexible(
                  child: GroupPermissionSwitch(
                    groupId: _groupId,
                    permission: GroupPermission.shareNotes,
                    label: compact
                        ? 'TODOS COMPARTEN'
                        : 'TODOS PUEDEN COMPARTIR APUNTES',
                  ),
                ),
                const SizedBox(width: AppDimens.spaceSm),
                if (compact)
                  NeobrutalistIconButton(
                    icon: Icons.refresh_rounded,
                    tooltip: 'Refrescar',
                    size: 40,
                    onPressed: _loading ? null : _load,
                  )
                else
                  NeobrutalistButton(
                    label: 'Refrescar',
                    icon: Icons.refresh_rounded,
                    variant: NeobrutalistButtonVariant.secondary,
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppDimens.spaceMd,
                      vertical: AppDimens.spaceSm,
                    ),
                    onPressed: _loading ? null : _load,
                  ),
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _body() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      // Scroll: con texto ampliado (200 %) el estado no cabe en móviles.
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppDimens.spaceXl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline_rounded, size: 32),
              const SizedBox(height: AppDimens.spaceSm),
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: AppDimens.spaceMd),
              NeobrutalistButton(
                label: 'Reintentar',
                variant: NeobrutalistButtonVariant.secondary,
                onPressed: _load,
              ),
            ],
          ),
        ),
      );
    }
    return Column(
      children: [
        Expanded(
          child: _notes.isEmpty
              ? _empty()
              : ListView.builder(
                  padding: const EdgeInsets.all(AppDimens.spaceMd),
                  itemCount: _notes.length,
                  itemBuilder: (_, i) => _noteCard(_notes[i]),
                ),
        ),
        Padding(
          padding: const EdgeInsets.all(AppDimens.spaceMd),
          child: NeobrutalistButton(
            label: 'Compartir un apunte',
            icon: Icons.share_rounded,
            variant: NeobrutalistButtonVariant.accent,
            expand: true,
            onPressed: _groupId.isEmpty ? null : _shareFlow,
          ),
        ),
      ],
    );
  }

  Widget _empty() {
    return const Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.all(AppDimens.spaceXl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.folder_open_rounded, size: 36),
            SizedBox(height: AppDimens.spaceSm),
            Text(
              'Aún no hay apuntes compartidos con este grupo.',
              textAlign: TextAlign.center,
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
          ],
        ),
      ),
    );
  }

  Widget _noteCard(SharedGroupNote note) {
    final busy = _busyNoteId == note.noteId;
    final copying = _copyingNoteId == note.noteId;
    final canUnshare = _canUnshare(note);
    final link = _linkFor(note);
    final syncStatus = note.permissionSyncStatus;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppDimens.spaceMd),
      child: NeobrutalistCard(
        // Tres zonas: (1) información —título y badges de estado—, (2) autoría
        // pública como metadata discreta y (3) pie único de acciones.
        footer: _noteActions(
          note,
          busy: busy,
          copying: copying,
          canUnshare: canUnshare,
          link: link,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              child: Text(
                note.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w900,
                  color: AppColors.text,
                ),
              ),
            ),
            const SizedBox(height: AppDimens.spaceSm),
            Wrap(
              spacing: AppDimens.spaceSm,
              runSpacing: AppDimens.spaceXs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                NeobrutalistBadge(
                  label: note.visibility == 'public' ? 'Pública' : 'Privada',
                  tone: note.visibility == 'public'
                      ? NeobrutalistTone.info
                      : NeobrutalistTone.neutral,
                ),
                if (note.isLink)
                  NeobrutalistBadge(
                    key: Key('group-note-mode-${note.noteId}'),
                    label: 'Link',
                    icon: Icons.link_rounded,
                    tone: NeobrutalistTone.success,
                    compact: true,
                  )
                else if (note.isRestricted)
                  NeobrutalistBadge(
                    key: Key('group-note-mode-${note.noteId}'),
                    label: 'Restricted',
                    icon: Icons.group_rounded,
                    tone: NeobrutalistTone.neutral,
                    compact: true,
                  ),
                if (syncStatus == 'failed')
                  const NeobrutalistBadge(
                    label: 'Error de permisos Drive',
                    icon: Icons.sync_problem_rounded,
                    tone: NeobrutalistTone.danger,
                    compact: true,
                  )
                else if (syncStatus == 'pending')
                  const NeobrutalistBadge(
                    label: 'Sincronizando permisos',
                    icon: Icons.sync_rounded,
                    tone: NeobrutalistTone.pending,
                    compact: true,
                  ),
              ],
            ),
            const SizedBox(height: AppDimens.spaceMd),
            GroupNoteAuthor(
              key: Key('group-note-author-${note.noteId}'),
              publicId: note.authorPublicId,
              displayName: note.authorDisplayName,
              photoUrl: note.authorPhotoUrl,
            ),
          ],
        ),
      ),
    );
  }

  /// Zona 3: un único pie de acciones coherente —like, Abrir principal,
  /// Copiar compacto solo en Link y retiro destructivo integrado si aplica—.
  Widget _noteActions(
    SharedGroupNote note, {
    required bool busy,
    required bool copying,
    required bool canUnshare,
    required String? link,
  }) {
    return Wrap(
      key: Key('group-note-actions-${note.noteId}'),
      spacing: AppDimens.spaceSm,
      runSpacing: AppDimens.spaceSm,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        // Like real (sin guardar: en el grupo solo se pide reaccionar).
        _likeButton(note),
        NeobrutalistButton(
          label: 'Abrir',
          icon: Icons.open_in_new_rounded,
          variant: NeobrutalistButtonVariant.primary,
          padding: _cardActionPadding,
          onPressed: busy ? null : () => _openNote(note),
        ),
        if (link != null)
          Tooltip(
            message: 'Copiar enlace',
            child: NeobrutalistButton(
              key: Key('group-note-copy-link-${note.noteId}'),
              label: copying ? 'Copiando…' : 'Copiar',
              icon: Icons.copy_rounded,
              semanticLabel: 'Copiar enlace',
              variant: NeobrutalistButtonVariant.secondary,
              padding: _compactActionPadding,
              onPressed: busy || copying ? null : () => _copyLink(note, link),
            ),
          ),
        if (canUnshare)
          NeobrutalistButton(
            label: 'Dejar de compartir',
            icon: Icons.link_off_rounded,
            variant: NeobrutalistButtonVariant.danger,
            padding: _cardActionPadding,
            onPressed: busy ? null : () => _unshare(note),
          ),
      ],
    );
  }
}

/// Visor neobrutalista del contenido de una nota compartida + sus recursos
/// adjuntos (`attachment:<id>` resueltos con los adjuntos reales).
class _NoteViewer extends StatelessWidget {
  const _NoteViewer({required this.content, this.likeButton});

  final SharedNoteContent content;

  /// Botón de like de la nota (mismo estado que la tarjeta de la lista).
  final Widget? likeButton;

  Future<void> _openDrive(String url) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    // Misma sanitización que el editor personal: neutraliza comandos LaTeX
    // bloqueados (\href, \html*, \new*...) aunque la nota venga de otro
    // cliente que no la haya saneado al guardar.
    final markdown = sanitizeNoteMarkdown(content.content);
    final real = attachmentResources(content.noteId, content.attachments);
    final fromMarkdown = resourcesFromMarkdown(markdown);
    final resources = mergeAttachmentResources(real, fromMarkdown);
    // Las imágenes referenciadas en el cuerpo ya se pintan en línea; abajo
    // solo se listan PDFs/documentos y las imágenes que el texto no cita.
    final listed = resources
        .where((r) {
          if (r['type'] != 'image') return true;
          final id = r['attachment_id'] as String? ?? '';
          final url = r['url'] as String? ?? '';
          final inBody =
              (id.isNotEmpty && markdown.contains(id)) ||
              (url.isNotEmpty && markdown.contains(url));
          return !inBody;
        })
        .toList(growable: false);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (likeButton != null) ...[
          Align(alignment: Alignment.centerLeft, child: likeButton),
          const SizedBox(height: AppDimens.spaceMd),
        ],
        if (markdown.trim().isEmpty)
          Text(
            '(sin contenido)',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: AppColors.mutedStrong,
            ),
          )
        else
          // Motor compartido con el visor personal y la vista pública:
          // Markdown (#, listas, código...) + LaTeX ($...$, $$...$$) + imágenes
          // por el endpoint autenticado de adjuntos.
          NoteMarkdownBody(
            key: const Key('group-note-markdown'),
            content: markdown,
            resources: resources,
            imageBaseUrl: NotesSharingService.baseUrl,
            onOpenResource: (r) => _openDrive(r['url'] as String? ?? ''),
          ),
        if (listed.isNotEmpty) ...[
          const SizedBox(height: AppDimens.spaceLg),
          Divider(
            color: AppColors.border,
            thickness: AppDimens.borderWidth,
            height: 1,
          ),
          const SizedBox(height: AppDimens.spaceMd),
          const Text(
            'RECURSOS ADJUNTOS',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w900,
              letterSpacing: 0.6,
            ),
          ),
          const SizedBox(height: AppDimens.spaceSm),
          ...listed.map(_resourceTile),
        ],
      ],
    );
  }

  Widget _resourceTile(Map<String, dynamic> resource) {
    final type = resource['type'] as String? ?? 'doc';
    final name = (resource['name'] as String? ?? 'Adjunto').trim();
    final url = resource['url'] as String? ?? '';
    final attachmentId = resource['attachment_id'] as String? ?? '';
    final isImage = type == 'image' && attachmentId.isNotEmpty;

    if (isImage) {
      return Padding(
        padding: const EdgeInsets.only(bottom: AppDimens.spaceMd),
        child: Container(
          height: 220,
          decoration: BoxDecoration(
            color: AppColors.surfaceLow,
            border: Border.all(
              color: AppColors.outline,
              width: AppDimens.borderWidth,
            ),
            borderRadius: BorderRadius.circular(AppDimens.radius),
            boxShadow: AppShadows.badge,
          ),
          child: AuthenticatedAttachmentImage(
            key: ValueKey('att:$attachmentId'),
            contentUri: Uri.parse(
              '${NotesSharingService.baseUrl}/notes/${content.noteId}/attachments/$attachmentId/content',
            ),
            fit: BoxFit.contain,
            onOpenDrive: () => _openDrive(url),
            debugLabel: 'SHARED_NOTE',
          ),
        ),
      );
    }

    final icon = type == 'pdf'
        ? Icons.picture_as_pdf_rounded
        : Icons.attach_file_rounded;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppDimens.spaceSm),
      child: Container(
        padding: const EdgeInsets.all(AppDimens.spaceMd),
        decoration: BoxDecoration(
          color: AppColors.surface,
          border: Border.all(
            color: AppColors.outline,
            width: AppDimens.borderWidth,
          ),
          borderRadius: BorderRadius.circular(AppDimens.radius),
          boxShadow: AppShadows.badge,
        ),
        child: Row(
          children: [
            Icon(icon, size: 18, color: AppColors.text),
            const SizedBox(width: AppDimens.spaceSm),
            Expanded(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 13,
                ),
              ),
            ),
            if (url.isNotEmpty)
              NeobrutalistButton(
                label: 'Abrir',
                icon: Icons.open_in_new_rounded,
                variant: NeobrutalistButtonVariant.info,
                padding: const EdgeInsets.symmetric(
                  horizontal: AppDimens.spaceMd,
                  vertical: AppDimens.spaceSm,
                ),
                onPressed: () => _openDrive(url),
              ),
          ],
        ),
      ),
    );
  }
}

class _ShareChoice {
  const _ShareChoice(this.noteId, this.accessMode);

  final String noteId;
  final String accessMode;
}

/// Diálogo neobrutalista para elegir la nota propia y el modo de compartición.
class _ShareNoteDialog extends StatefulWidget {
  const _ShareNoteDialog({required this.notes, this.alreadyShared = const {}});

  final List<MyNoteSummary> notes;

  /// Notas que ya tienen vínculo con este grupo. Se marcan "YA COMPARTIDA":
  /// el backend responde 409 already_shared si se intenta de nuevo.
  final Set<String> alreadyShared;

  @override
  State<_ShareNoteDialog> createState() => _ShareNoteDialogState();
}

class _ShareNoteDialogState extends State<_ShareNoteDialog> {
  /// Primera nota que aún no está en el grupo; null si todas ya lo están.
  late String? _noteId = widget.notes
      .where((n) => !widget.alreadyShared.contains(n.noteId))
      .map((n) => n.noteId)
      .firstOrNull;
  String _accessMode = NotesSharingService.accessModeLink;

  @override
  Widget build(BuildContext context) {
    return NeobrutalistDialog(
      title: 'Compartir una nota',
      cancelLabel: 'Cancelar',
      confirmLabel: 'Compartir',
      closeOnConfirm: false,
      // Sin nota seleccionable (todas ya compartidas) el botón queda inactivo.
      onConfirm: _noteId == null
          ? null
          : () =>
                Navigator.of(context).pop(_ShareChoice(_noteId!, _accessMode)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'NOTA',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w900,
              letterSpacing: 0.5,
            ),
          ),
          const SizedBox(height: AppDimens.spaceSm),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 220),
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: widget.notes.length,
              itemBuilder: (_, i) {
                final n = widget.notes[i];
                // YA COMPARTIDA: tile deshabilitado, no se puede marcar
                // (el backend respondería 409 already_shared).
                final disabled = widget.alreadyShared.contains(n.noteId);
                final selected = !disabled && n.noteId == _noteId;
                return Padding(
                  padding: const EdgeInsets.only(bottom: AppDimens.spaceSm),
                  child: Semantics(
                    key: Key('share-note-tile-${n.noteId}'),
                    enabled: !disabled,
                    selected: selected,
                    child: MouseRegion(
                      cursor: disabled
                          ? SystemMouseCursors.forbidden
                          : SystemMouseCursors.click,
                      child: GestureDetector(
                        onTap: disabled
                            ? null
                            : () => setState(() => _noteId = n.noteId),
                        child: Container(
                          padding: const EdgeInsets.all(AppDimens.spaceMd),
                          decoration: BoxDecoration(
                            color: disabled
                                ? AppColors.surfaceLow
                                : selected
                                ? AppColors.accentYellow
                                : AppColors.surface,
                            border: Border.all(
                              color: AppColors.outline,
                              width: AppDimens.borderWidth,
                            ),
                            borderRadius: BorderRadius.circular(
                              AppDimens.radius,
                            ),
                            boxShadow: selected ? AppShadows.badge : null,
                          ),
                          child: Row(
                            children: [
                              Icon(
                                disabled
                                    ? Icons.block_rounded
                                    : selected
                                    ? Icons.radio_button_checked_rounded
                                    : Icons.radio_button_unchecked_rounded,
                                size: 18,
                                color: disabled
                                    ? AppColors.mutedStrong
                                    : AppColors.text,
                              ),
                              const SizedBox(width: AppDimens.spaceSm),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      n.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontWeight: FontWeight.w800,
                                        fontSize: 13,
                                        color: disabled
                                            ? AppColors.mutedStrong
                                            : AppColors.text,
                                      ),
                                    ),
                                    // Debajo del título (no al lado): en 360 px
                                    // con texto al 200 % la fila desbordaba.
                                    if (disabled)
                                      const Padding(
                                        padding: EdgeInsets.only(
                                          top: AppDimens.spaceXs,
                                        ),
                                        child: NeobrutalistBadge(
                                          label: 'Ya compartida',
                                          tone: NeobrutalistTone.pending,
                                          compact: true,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: AppDimens.spaceMd),
          const Text(
            'MODO',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w900,
              letterSpacing: 0.5,
            ),
          ),
          const SizedBox(height: AppDimens.spaceSm),
          // Wrap: en 360 px o con texto al 200 % los dos modos no caben en una
          // fila y el Row desbordaba por la derecha.
          Wrap(
            spacing: AppDimens.spaceSm,
            runSpacing: AppDimens.spaceSm,
            children: [
              NeobrutalistButton(
                label: 'Link',
                icon: Icons.link_rounded,
                variant: _accessMode == NotesSharingService.accessModeLink
                    ? NeobrutalistButtonVariant.accent
                    : NeobrutalistButtonVariant.secondary,
                padding: const EdgeInsets.symmetric(
                  horizontal: AppDimens.spaceMd,
                  vertical: AppDimens.spaceSm,
                ),
                onPressed: () => setState(
                  () => _accessMode = NotesSharingService.accessModeLink,
                ),
              ),
              NeobrutalistButton(
                label: 'Restricted',
                icon: Icons.group_rounded,
                variant: _accessMode == NotesSharingService.accessModeRestricted
                    ? NeobrutalistButtonVariant.accent
                    : NeobrutalistButtonVariant.secondary,
                padding: const EdgeInsets.symmetric(
                  horizontal: AppDimens.spaceMd,
                  vertical: AppDimens.spaceSm,
                ),
                onPressed: () => setState(
                  () => _accessMode = NotesSharingService.accessModeRestricted,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppDimens.spaceSm),
          Text(
            _accessMode == NotesSharingService.accessModeLink
                ? NotesSharingService.linkModeDescription
                : NotesSharingService.restrictedModeDescription,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: AppColors.muted,
            ),
          ),
        ],
      ),
    );
  }
}
