import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/models/social_models.dart';
import '../../core/services/notes_sharing_service.dart';
import '../../core/services/social_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/app_error_dialog.dart';
import '../../core/widgets/neobrutalism.dart';
import 'notes_api.dart' as notes;

enum _ShareDestination { group, link }

Future<void> showNoteShareFlow({
  required BuildContext context,
  required String noteId,
  required String noteTitle,
  bool isPublic = false,
  SocialService? socialService,
  NotesSharingService? sharingService,
  notes.NotesApi? notesApi,
}) async {
  final destination = await showNeobrutalistDialog<_ShareDestination>(
    context: context,
    dialog: const _ShareDestinationDialog(),
  );
  if (destination == null || !context.mounted) return;
  if (destination == _ShareDestination.link) {
    if (!isPublic) {
      _snack(
        context,
        'Solo puedes generar un enlace público de apuntes públicos.',
        error: true,
      );
      return;
    }
    final ownsNotesApi = notesApi == null;
    final api = notesApi ?? notes.NotesApi();
    try {
      final link = await api.createPublicShareLink(noteId: noteId);
      if (!context.mounted) return;
      final copied = await showNeobrutalistDialog<bool>(
        context: context,
        dialog: _PublicLinkDialog(
          url: link.url.isEmpty ? '/n/${link.token}' : link.url,
        ),
      );
      if (copied == true && context.mounted) {
        _snack(context, 'Enlace público copiado.');
      }
    } on notes.NotesApiException catch (e) {
      if (!context.mounted) return;
      _snack(context, e.message, error: true);
    } catch (_) {
      if (!context.mounted) return;
      _snack(context, 'No se pudo crear el enlace público.', error: true);
    } finally {
      if (ownsNotesApi) api.dispose();
    }
    return;
  }

  final ownsSocial = socialService == null;
  final social = socialService ?? SocialService();
  MyGroup? group;
  try {
    group = await showNeobrutalistDialog<MyGroup>(
      context: context,
      dialog: _GroupPickerDialog(service: social),
    );
  } finally {
    if (ownsSocial) social.dispose();
  }
  if (group == null || !context.mounted) return;

  final mode = await showNeobrutalistDialog<String>(
    context: context,
    dialog: _ShareModeDialog(noteTitle: noteTitle, groupName: group.name),
  );
  if (mode == null || !context.mounted) return;

  final ownsSharing = sharingService == null;
  final sharing = sharingService ?? NotesSharingService();
  try {
    await sharing.shareNote(
      noteId: noteId,
      groupId: group.groupId,
      accessMode: mode,
    );
    if (!context.mounted) return;
    _snack(context, 'Apunte compartido con "${group.name}".');
  } on NotesApiException catch (e) {
    if (!context.mounted) return;
    if (e.statusCode == 403 || e.code == 'forbidden') {
      await showNeobrutalistDialog<void>(
        context: context,
        dialog: const _SharePermissionDialog(),
      );
    } else {
      _snack(context, e.message, error: true);
    }
  } catch (_) {
    if (!context.mounted) return;
    _snack(context, 'No se pudo compartir el apunte.', error: true);
  } finally {
    if (ownsSharing) sharing.dispose();
  }
}

void _snack(BuildContext context, String message, {bool error = false}) {
  if (!context.mounted) return;
  if (error) {
    showAppErrorDialog(context, message: message);
    return;
  }
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      backgroundColor: AppColors.border,
      content: Text(
        message,
        style: TextStyle(color: AppColors.surface, fontWeight: FontWeight.w800),
      ),
    ),
  );
}

class _ShareDestinationDialog extends StatelessWidget {
  const _ShareDestinationDialog();

  @override
  Widget build(BuildContext context) {
    return NeobrutalistDialog(
      title: 'Compartir',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          NeobrutalistButton(
            label: 'A grupo',
            icon: Icons.group_rounded,
            variant: NeobrutalistButtonVariant.secondary,
            expand: true,
            onPressed: () => Navigator.of(context).pop(_ShareDestination.group),
          ),
          const SizedBox(height: AppDimens.spaceSm),
          NeobrutalistButton(
            label: 'Link',
            icon: Icons.link_rounded,
            variant: NeobrutalistButtonVariant.secondary,
            expand: true,
            onPressed: () => Navigator.of(context).pop(_ShareDestination.link),
          ),
        ],
      ),
    );
  }
}

class _GroupPickerDialog extends StatefulWidget {
  const _GroupPickerDialog({required this.service});

  final SocialService service;

  @override
  State<_GroupPickerDialog> createState() => _GroupPickerDialogState();
}

class _GroupPickerDialogState extends State<_GroupPickerDialog> {
  List<MyGroup>? _groups;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _groups = null;
      _error = null;
    });
    try {
      final groups = await widget.service.listMyGroups();
      if (!mounted) return;
      setState(() => _groups = groups);
    } on SocialApiException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = 'No se pudieron cargar tus grupos.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return NeobrutalistDialog(
      title: 'Compartir: a grupo',
      cancelLabel: 'Cancelar',
      content: _content(),
    );
  }

  Widget _content() {
    if (_error != null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(_error!, textAlign: TextAlign.center),
          const SizedBox(height: AppDimens.spaceMd),
          NeobrutalistButton(
            label: 'Reintentar',
            variant: NeobrutalistButtonVariant.secondary,
            onPressed: _load,
          ),
        ],
      );
    }
    final groups = _groups;
    if (groups == null) {
      return const SizedBox(
        height: 96,
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (groups.isEmpty) {
      return const Text(
        'No perteneces a ningún grupo.',
        textAlign: TextAlign.center,
      );
    }
    // En el celular se desplaza el diálogo: con dos scrolls el último grupo
    // podía quedar tapado.
    final scrollsAll = context.scrollsWholePage;
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: scrollsAll ? double.infinity : 300,
      ),
      child: ListView.separated(
        shrinkWrap: true,
        physics: scrollsAll ? const NeverScrollableScrollPhysics() : null,
        itemCount: groups.length,
        separatorBuilder: (_, _) => const SizedBox(height: AppDimens.spaceSm),
        itemBuilder: (context, index) {
          final group = groups[index];
          return NeobrutalistCard(
            onTap: () => Navigator.of(context).pop(group),
            padding: const EdgeInsets.all(AppDimens.spaceMd),
            child: Row(
              children: [
                const Icon(Icons.groups_rounded, size: 18),
                const SizedBox(width: AppDimens.spaceSm),
                Expanded(
                  child: Text(
                    group.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 13,
                    ),
                  ),
                ),
                if (group.isAdmin)
                  const NeobrutalistBadge(
                    label: 'Admin',
                    tone: NeobrutalistTone.pending,
                    compact: true,
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _ShareModeDialog extends StatefulWidget {
  const _ShareModeDialog({required this.noteTitle, required this.groupName});

  final String noteTitle;
  final String groupName;

  @override
  State<_ShareModeDialog> createState() => _ShareModeDialogState();
}

class _ShareModeDialogState extends State<_ShareModeDialog> {
  String _mode = NotesSharingService.accessModeLink;

  @override
  Widget build(BuildContext context) {
    return NeobrutalistDialog(
      title: 'Compartir apunte',
      cancelLabel: 'Cancelar',
      confirmLabel: 'Compartir',
      closeOnConfirm: false,
      onConfirm: () => Navigator.of(context).pop(_mode),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Vas a compartir "${widget.noteTitle}" con "${widget.groupName}".',
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 13,
              color: AppColors.text,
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
          Wrap(
            spacing: AppDimens.spaceSm,
            runSpacing: AppDimens.spaceSm,
            children: [
              NeobrutalistButton(
                label: 'Link',
                icon: Icons.link_rounded,
                variant: _mode == NotesSharingService.accessModeLink
                    ? NeobrutalistButtonVariant.accent
                    : NeobrutalistButtonVariant.secondary,
                padding: const EdgeInsets.symmetric(
                  horizontal: AppDimens.spaceMd,
                  vertical: AppDimens.spaceSm,
                ),
                onPressed: () =>
                    setState(() => _mode = NotesSharingService.accessModeLink),
              ),
              NeobrutalistButton(
                label: 'Restricted',
                icon: Icons.group_rounded,
                variant: _mode == NotesSharingService.accessModeRestricted
                    ? NeobrutalistButtonVariant.accent
                    : NeobrutalistButtonVariant.secondary,
                padding: const EdgeInsets.symmetric(
                  horizontal: AppDimens.spaceMd,
                  vertical: AppDimens.spaceSm,
                ),
                onPressed: () => setState(
                  () => _mode = NotesSharingService.accessModeRestricted,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppDimens.spaceSm),
          Text(
            _mode == NotesSharingService.accessModeLink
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

class _SharePermissionDialog extends StatelessWidget {
  const _SharePermissionDialog();

  @override
  Widget build(BuildContext context) {
    return NeobrutalistDialog(
      title: 'Sin permiso',
      content: const Text(
        'Actualmente no tienes permiso para compartir apuntes a este grupo',
      ),
      actions: [
        NeobrutalistButton(
          label: 'Ok',
          variant: NeobrutalistButtonVariant.accent,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }
}

class _PublicLinkDialog extends StatelessWidget {
  const _PublicLinkDialog({required this.url});

  final String url;

  @override
  Widget build(BuildContext context) {
    return NeobrutalistDialog(
      title: 'Enlace público',
      cancelLabel: 'Cerrar',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Cualquier persona con este enlace puede ver una copia congelada '
            'del apunte, aunque luego cambies su privacidad.',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: AppDimens.spaceMd),
          SelectableText(
            url,
            style: const TextStyle(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: AppDimens.spaceMd),
          NeobrutalistButton(
            label: 'Copiar enlace',
            icon: Icons.copy_rounded,
            expand: true,
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: url));
              if (context.mounted) Navigator.of(context).pop(true);
            },
          ),
        ],
      ),
    );
  }
}
