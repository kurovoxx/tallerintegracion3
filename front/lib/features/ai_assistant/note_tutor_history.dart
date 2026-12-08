import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/neobrutalism.dart';
import 'note_tutor_api.dart';

/// Fecha de última actividad en formato local corto (dd/mm/aaaa hh:mm).
String formatNoteTutorActivity(DateTime? d) {
  if (d == null) return '';
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(d.day)}/${two(d.month)}/${d.year} ${two(d.hour)}:${two(d.minute)}';
}

/// Panel de historial del tutor de un apunte: conversaciones del usuario por
/// última actividad, la actual marcada, nueva conversación y eliminar.
class NoteTutorHistoryPanel extends StatelessWidget {
  const NoteTutorHistoryPanel({
    super.key,
    required this.conversations,
    required this.currentId,
    required this.loading,
    required this.onSelect,
    required this.onDelete,
    required this.onNew,
    this.error,
    this.onRetry,
    this.deletingId,
    this.enabled = true,
    this.hasMore = false,
    this.loadingMore = false,
    this.onLoadMore,
    this.onClose,
  });

  final List<NoteTutorConversation> conversations;
  final String? currentId;
  final bool loading;
  final String? error;
  final VoidCallback? onRetry;
  final String? deletingId;
  final bool enabled;
  final ValueChanged<NoteTutorConversation> onSelect;
  final ValueChanged<NoteTutorConversation> onDelete;
  final VoidCallback onNew;

  /// Hay conversaciones más antiguas (paginación).
  final bool hasMore;
  final bool loadingMore;
  final VoidCallback? onLoadMore;

  /// Cierra el panel desplegable (null = sin botón de cerrar).
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('note-tutor-history'),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        boxShadow: AppShadows.card,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppDimens.spaceLg,
              AppDimens.spaceMd,
              AppDimens.spaceMd,
              AppDimens.spaceMd,
            ),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    'HISTORIAL',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.6,
                      color: AppColors.text,
                    ),
                  ),
                ),
                NeobrutalistButton(
                  key: const Key('note-tutor-history-new'),
                  label: 'Nueva',
                  icon: Icons.add_rounded,
                  variant: NeobrutalistButtonVariant.accent,
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppDimens.spaceMd,
                    vertical: AppDimens.spaceSm,
                  ),
                  onPressed: enabled ? onNew : null,
                ),
                if (onClose != null) ...<Widget>[
                  const SizedBox(width: AppDimens.spaceSm),
                  NeobrutalistIconButton(
                    key: const Key('note-tutor-history-close'),
                    icon: Icons.close_rounded,
                    tooltip: 'Cerrar historial',
                    size: 36,
                    onPressed: onClose,
                  ),
                ],
              ],
            ),
          ),
          Divider(
            color: AppColors.border,
            thickness: AppDimens.borderWidth,
            height: 1,
          ),
          Flexible(child: _buildBody()),
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (loading && conversations.isEmpty) {
      return Padding(
        key: const Key('note-tutor-history-loading'),
        padding: const EdgeInsets.all(AppDimens.spaceLg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              'Cargando historial…',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                color: AppColors.text,
              ),
            ),
            const SizedBox(height: AppDimens.spaceSm),
            LinearProgressIndicator(
              color: AppColors.text,
              backgroundColor: AppColors.bg,
            ),
          ],
        ),
      );
    }
    if (error != null && conversations.isEmpty) {
      return Padding(
        key: const Key('note-tutor-history-error'),
        padding: const EdgeInsets.all(AppDimens.spaceLg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              error!,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                height: 1.35,
                color: AppColors.text,
              ),
            ),
            if (onRetry != null) ...<Widget>[
              const SizedBox(height: AppDimens.spaceSm),
              NeobrutalistButton(
                key: const Key('note-tutor-history-retry'),
                label: 'Reintentar',
                icon: Icons.refresh_rounded,
                variant: NeobrutalistButtonVariant.secondary,
                onPressed: onRetry,
              ),
            ],
          ],
        ),
      );
    }
    if (conversations.isEmpty) {
      return Padding(
        key: const Key('note-tutor-history-empty'),
        padding: const EdgeInsets.all(AppDimens.spaceLg),
        child: Text(
          'Aún no hay conversaciones guardadas en este apunte. Tu primera '
          'pregunta creará una.',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            height: 1.35,
            color: AppColors.mutedStrong,
          ),
        ),
      );
    }
    return ListView.separated(
      shrinkWrap: true,
      padding: const EdgeInsets.all(AppDimens.spaceMd),
      itemCount: conversations.length + (hasMore ? 1 : 0),
      separatorBuilder: (_, _) => const SizedBox(height: AppDimens.spaceSm),
      itemBuilder: (_, i) {
        if (i == conversations.length) {
          return NeobrutalistButton(
            key: const Key('note-tutor-history-more'),
            label: loadingMore ? 'Cargando…' : 'Cargar más',
            icon: Icons.expand_more_rounded,
            variant: NeobrutalistButtonVariant.secondary,
            onPressed: loadingMore || !enabled ? null : onLoadMore,
          );
        }
        final c = conversations[i];
        return _HistoryItem(
          conversation: c,
          current: c.id == currentId,
          deleting: c.id == deletingId,
          enabled: enabled,
          onTap: () => onSelect(c),
          onDelete: () => onDelete(c),
        );
      },
    );
  }
}

class _HistoryItem extends StatelessWidget {
  const _HistoryItem({
    required this.conversation,
    required this.current,
    required this.deleting,
    required this.enabled,
    required this.onTap,
    required this.onDelete,
  });

  final NoteTutorConversation conversation;
  final bool current;
  final bool deleting;
  final bool enabled;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final title = conversation.title.isEmpty
        ? 'Conversación sin título'
        : conversation.title;
    return Semantics(
      selected: current,
      button: true,
      label: title,
      child: ClickCursor(
        child: GestureDetector(
          key: Key('note-tutor-history-item-${conversation.id}'),
          behavior: HitTestBehavior.opaque,
          onTap: enabled && !deleting ? onTap : null,
          child: Container(
            padding: const EdgeInsets.fromLTRB(
              AppDimens.spaceMd,
              AppDimens.spaceSm,
              AppDimens.spaceXs,
              AppDimens.spaceSm,
            ),
            decoration: BoxDecoration(
              color: current ? AppColors.accentYellow : AppColors.surface,
              border: Border.all(color: AppColors.outline, width: 1.5),
              borderRadius: BorderRadius.circular(AppDimens.radiusChip),
              boxShadow: current ? AppShadows.badge : const <BoxShadow>[],
            ),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                          height: 1.25,
                          color: AppColors.text,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        [
                          if (current) 'ACTUAL',
                          formatNoteTutorActivity(conversation.updatedAt),
                          if (conversation.messageCount > 0)
                            '${conversation.messageCount ~/ 2} preguntas',
                        ].where((s) => s.isNotEmpty).join(' · '),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: AppColors.mutedStrong,
                        ),
                      ),
                    ],
                  ),
                ),
                deleting
                    ? Padding(
                        padding: const EdgeInsets.all(AppDimens.spaceSm),
                        child: SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: AppColors.text,
                          ),
                        ),
                      )
                    : IconButton(
                        key: Key(
                          'note-tutor-history-delete-${conversation.id}',
                        ),
                        tooltip: 'Eliminar conversación',
                        icon: Icon(
                          Icons.delete_outline_rounded,
                          size: 18,
                          color: AppColors.text,
                        ),
                        onPressed: enabled ? onDelete : null,
                      ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
