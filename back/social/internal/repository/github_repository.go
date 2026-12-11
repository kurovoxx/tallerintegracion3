package repository

import (
	"context"
	"errors"
	"fmt"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/model"
)

// GitHubRepository persiste la integración GitHub App en
// social.github_install_states, social.github_integrations y
// social.github_events (migración 011).
type GitHubRepository struct {
	pool *pgxpool.Pool
}

func NewGitHubRepository(pool *pgxpool.Pool) *GitHubRepository {
	return &GitHubRepository{pool: pool}
}

func (r *GitHubRepository) GroupRole(ctx context.Context, groupID, userID string) (bool, string, error) {
	var exists bool
	var role pgtype.Text
	err := r.pool.QueryRow(ctx, `
		SELECT true, gm.role
		FROM social.groups g
		LEFT JOIN social.group_memberships gm
		       ON gm.group_id = g.id AND gm.user_id = $2::uuid
		WHERE g.id = $1::uuid
	`, groupID, userID).Scan(&exists, &role)
	if errors.Is(err, pgx.ErrNoRows) {
		return false, "", nil
	}
	if err != nil {
		return false, "", fmt.Errorf("github group role: %w", err)
	}
	return true, role.String, nil
}

func (r *GitHubRepository) SaveInstallState(ctx context.Context, st model.GitHubInstallState) error {
	// Aprovecha cada alta para barrer states vencidos (tabla siempre chica).
	if _, err := r.pool.Exec(ctx, `DELETE FROM social.github_install_states WHERE expires_at < now()`); err != nil {
		return fmt.Errorf("github purge states: %w", err)
	}
	_, err := r.pool.Exec(ctx, `
		INSERT INTO social.github_install_states (state, group_id, user_id, expires_at)
		VALUES ($1, $2::uuid, $3::uuid, $4)
	`, st.State, st.GroupID, st.UserID, st.ExpiresAt)
	if err != nil {
		return fmt.Errorf("github save state: %w", err)
	}
	return nil
}

func (r *GitHubRepository) ConsumeInstallState(ctx context.Context, state string, now time.Time) (model.GitHubInstallState, bool, error) {
	var st model.GitHubInstallState
	err := r.pool.QueryRow(ctx, `
		DELETE FROM social.github_install_states
		WHERE state = $1
		RETURNING state, group_id::text, user_id::text, expires_at
	`, state).Scan(&st.State, &st.GroupID, &st.UserID, &st.ExpiresAt)
	if errors.Is(err, pgx.ErrNoRows) {
		return model.GitHubInstallState{}, false, nil
	}
	if err != nil {
		return model.GitHubInstallState{}, false, fmt.Errorf("github consume state: %w", err)
	}
	if !now.Before(st.ExpiresAt) {
		return model.GitHubInstallState{}, false, nil
	}
	return st, true, nil
}

func (r *GitHubRepository) GetGitHubLink(ctx context.Context, groupID string) (model.GitHubLink, bool, error) {
	var l model.GitHubLink
	var repoID pgtype.Int8
	var fullName, htmlURL, branch pgtype.Text
	err := r.pool.QueryRow(ctx, `
		SELECT group_id::text, installation_id, repo_id, repo_full_name,
		       repo_html_url, default_branch, connected_by::text, updated_at
		FROM social.github_integrations
		WHERE group_id = $1::uuid
	`, groupID).Scan(&l.GroupID, &l.InstallationID, &repoID, &fullName, &htmlURL, &branch, &l.ConnectedBy, &l.UpdatedAt)
	if errors.Is(err, pgx.ErrNoRows) {
		return model.GitHubLink{}, false, nil
	}
	if err != nil {
		return model.GitHubLink{}, false, fmt.Errorf("github get link: %w", err)
	}
	l.RepoID = repoID.Int64
	l.RepoFullName = fullName.String
	l.RepoHTMLURL = htmlURL.String
	l.DefaultBranch = branch.String
	return l, true, nil
}

func nullableInt8(v int64) pgtype.Int8 {
	return pgtype.Int8{Int64: v, Valid: v != 0}
}

func nullableText(s string) pgtype.Text {
	return pgtype.Text{String: s, Valid: s != ""}
}

func (r *GitHubRepository) UpsertGitHubLink(ctx context.Context, l model.GitHubLink) error {
	_, err := r.pool.Exec(ctx, `
		INSERT INTO social.github_integrations
		    (group_id, installation_id, repo_id, repo_full_name, repo_html_url, default_branch, connected_by)
		VALUES ($1::uuid, $2, $3, $4, $5, $6, $7::uuid)
		ON CONFLICT (group_id) DO UPDATE SET
		    installation_id = EXCLUDED.installation_id,
		    repo_id = EXCLUDED.repo_id,
		    repo_full_name = EXCLUDED.repo_full_name,
		    repo_html_url = EXCLUDED.repo_html_url,
		    default_branch = EXCLUDED.default_branch,
		    connected_by = EXCLUDED.connected_by,
		    updated_at = now()
	`, l.GroupID, l.InstallationID, nullableInt8(l.RepoID), nullableText(l.RepoFullName),
		nullableText(l.RepoHTMLURL), nullableText(l.DefaultBranch), l.ConnectedBy)
	if err != nil {
		return fmt.Errorf("github upsert link: %w", err)
	}
	return nil
}

func (r *GitHubRepository) DeleteGitHubLink(ctx context.Context, groupID string) error {
	if _, err := r.pool.Exec(ctx, `DELETE FROM social.github_integrations WHERE group_id = $1::uuid`, groupID); err != nil {
		return fmt.Errorf("github delete link: %w", err)
	}
	return nil
}

func (r *GitHubRepository) DeleteLinksByInstallation(ctx context.Context, installationID int64) (int64, error) {
	tag, err := r.pool.Exec(ctx, `DELETE FROM social.github_integrations WHERE installation_id = $1`, installationID)
	if err != nil {
		return 0, fmt.Errorf("github delete installation links: %w", err)
	}
	return tag.RowsAffected(), nil
}

func (r *GitHubRepository) ClearRepoForInstallation(ctx context.Context, installationID int64, repoIDs []int64) error {
	_, err := r.pool.Exec(ctx, `
		UPDATE social.github_integrations
		SET repo_id = NULL, repo_full_name = NULL, repo_html_url = NULL,
		    default_branch = NULL, updated_at = now()
		WHERE installation_id = $1 AND repo_id = ANY($2)
	`, installationID, repoIDs)
	if err != nil {
		return fmt.Errorf("github clear repos: %w", err)
	}
	return nil
}

func (r *GitHubRepository) GroupsForRepo(ctx context.Context, repoID int64) ([]string, error) {
	rows, err := r.pool.Query(ctx, `
		SELECT group_id::text FROM social.github_integrations WHERE repo_id = $1 ORDER BY group_id
	`, repoID)
	if err != nil {
		return nil, fmt.Errorf("github groups for repo: %w", err)
	}
	return pgx.CollectRows(rows, pgx.RowTo[string])
}

func (r *GitHubRepository) InsertGitHubEvent(ctx context.Context, ev model.GitHubEvent) (bool, error) {
	tag, err := r.pool.Exec(ctx, `
		INSERT INTO social.github_events (group_id, delivery_id, event_type, action, title, actor, url)
		VALUES ($1::uuid, $2, $3, $4, $5, $6, $7)
		ON CONFLICT (group_id, delivery_id) DO NOTHING
	`, ev.GroupID, ev.DeliveryID, ev.EventType, nullableText(ev.Action), ev.Title,
		nullableText(ev.Actor), nullableText(ev.URL))
	if err != nil {
		return false, fmt.Errorf("github insert event: %w", err)
	}
	return tag.RowsAffected() == 1, nil
}

func (r *GitHubRepository) ListGitHubEvents(ctx context.Context, groupID string, limit int) ([]model.GitHubEvent, error) {
	rows, err := r.pool.Query(ctx, `
		SELECT id::text, event_type, coalesce(action, ''), title,
		       coalesce(actor, ''), coalesce(url, ''), created_at
		FROM social.github_events
		WHERE group_id = $1::uuid
		ORDER BY created_at DESC
		LIMIT $2
	`, groupID, limit)
	if err != nil {
		return nil, fmt.Errorf("github list events: %w", err)
	}
	defer rows.Close()
	out := []model.GitHubEvent{}
	for rows.Next() {
		var ev model.GitHubEvent
		if err := rows.Scan(&ev.ID, &ev.EventType, &ev.Action, &ev.Title, &ev.Actor, &ev.URL, &ev.CreatedAt); err != nil {
			return nil, fmt.Errorf("github scan event: %w", err)
		}
		ev.GroupID = groupID
		out = append(out, ev)
	}
	return out, rows.Err()
}
