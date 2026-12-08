package repository

import (
	"context"
	"encoding/json"
	"fmt"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
)

// PublicSnapshotRepository persiste las copias inmutables de enlaces públicos.
type PublicSnapshotRepository struct {
	pool *pgxpool.Pool
}

func NewPublicSnapshotRepository(pool *pgxpool.Pool) *PublicSnapshotRepository {
	return &PublicSnapshotRepository{pool: pool}
}

func (r *PublicSnapshotRepository) Create(ctx context.Context, snap *model.PublicNoteSnapshot) error {
	attachments, err := json.Marshal(snap.Attachments)
	if err != nil {
		return fmt.Errorf("marshal public snapshot attachments: %w", err)
	}
	_, err = r.pool.Exec(ctx, `
		INSERT INTO notes.public_note_snapshots
			(token, note_id, author_id, title, content, attachments, created_at)
		VALUES ($1, $2::uuid, $3::uuid, $4, $5, $6::jsonb, $7)`,
		snap.Token, snap.NoteID, snap.AuthorID, snap.Title, snap.Content, string(attachments), snap.CreatedAt,
	)
	if err != nil {
		return fmt.Errorf("create public snapshot: %w", err)
	}
	return nil
}

func (r *PublicSnapshotRepository) GetByToken(ctx context.Context, token string) (*model.PublicNoteSnapshot, error) {
	var snap model.PublicNoteSnapshot
	var attachments []byte
	err := r.pool.QueryRow(ctx, `
		SELECT token, note_id, author_id, title, content, attachments, created_at
		FROM notes.public_note_snapshots
		WHERE token = $1`, token).Scan(
		&snap.Token, &snap.NoteID, &snap.AuthorID, &snap.Title, &snap.Content, &attachments, &snap.CreatedAt,
	)
	if err != nil {
		if err == pgx.ErrNoRows {
			return nil, nil
		}
		return nil, fmt.Errorf("get public snapshot: %w", err)
	}
	if len(attachments) > 0 {
		if err := json.Unmarshal(attachments, &snap.Attachments); err != nil {
			return nil, fmt.Errorf("unmarshal public snapshot attachments: %w", err)
		}
	}
	if snap.Attachments == nil {
		snap.Attachments = []model.PublicSnapshotAttachment{}
	}
	return &snap, nil
}
