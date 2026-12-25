package repository

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
)

// PublicStudySnapshotRepository persiste las copias inmutables de enlaces
// públicos de sets de flashcards.
type PublicStudySnapshotRepository struct {
	pool *pgxpool.Pool
}

func NewPublicStudySnapshotRepository(pool *pgxpool.Pool) *PublicStudySnapshotRepository {
	return &PublicStudySnapshotRepository{pool: pool}
}

func (r *PublicStudySnapshotRepository) VerifySchema(ctx context.Context) error {
	var ok bool
	if err := r.pool.QueryRow(ctx, `
		SELECT to_regclass('notes.public_flashcard_snapshots') IS NOT NULL`).Scan(&ok); err != nil {
		return err
	}
	if !ok {
		return errors.New("esquema de enlaces públicos de flashcards ausente (aplicar migración 013)")
	}
	return nil
}

func (r *PublicStudySnapshotRepository) Create(ctx context.Context, snap *model.PublicFlashcardSnapshot) error {
	cards, err := json.Marshal(snap.Cards)
	if err != nil {
		return fmt.Errorf("marshal public flashcard cards: %w", err)
	}
	_, err = r.pool.Exec(ctx, `
		INSERT INTO notes.public_flashcard_snapshots
			(token, set_id, author_id, title, cards, created_at)
		VALUES ($1, $2::uuid, $3::uuid, $4, $5::jsonb, $6)`,
		snap.Token, snap.SetID, snap.AuthorID, snap.Title, string(cards), snap.CreatedAt,
	)
	if err != nil {
		return fmt.Errorf("create public flashcard snapshot: %w", err)
	}
	return nil
}

func (r *PublicStudySnapshotRepository) GetByToken(ctx context.Context, token string) (*model.PublicFlashcardSnapshot, error) {
	var snap model.PublicFlashcardSnapshot
	var cards []byte
	err := r.pool.QueryRow(ctx, `
		SELECT token, set_id::text, author_id::text, title, cards, created_at
		FROM notes.public_flashcard_snapshots
		WHERE token = $1`, token).Scan(
		&snap.Token, &snap.SetID, &snap.AuthorID, &snap.Title, &cards, &snap.CreatedAt,
	)
	if err != nil {
		if err == pgx.ErrNoRows {
			return nil, nil
		}
		return nil, fmt.Errorf("get public flashcard snapshot: %w", err)
	}
	if len(cards) > 0 {
		if err := json.Unmarshal(cards, &snap.Cards); err != nil {
			return nil, fmt.Errorf("unmarshal public flashcard cards: %w", err)
		}
	}
	if snap.Cards == nil {
		snap.Cards = []model.PublicFlashcardCard{}
	}
	return &snap, nil
}
