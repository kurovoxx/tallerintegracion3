package repository

import (
	"context"
	"errors"
	"fmt"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
)

var tutorConsentSchema = []schemaRequirement{
	relationRequirement("notes.ai_attachment_consents", "back/notes/db/migrations/010_ai_attachment_consent.sql"),
	columnRequirement("notes", "ai_messages", "attachments", "back/notes/db/migrations/010_ai_attachment_consent.sql"),
}

// VerifyTutorConsentSchema comprueba que la migración 010 esté aplicada. Sin
// ella el tutor nunca envía adjuntos a Gemini (responde solo con el texto).
func VerifyTutorConsentSchema(ctx context.Context, q SchemaQuerier) error {
	return verifySchema(ctx, q, "notes", tutorConsentSchema)
}

// TutorConsentRepository persiste el consentimiento de adjuntos del tutor.
type TutorConsentRepository struct {
	pool *pgxpool.Pool
}

func NewTutorConsentRepository(pool *pgxpool.Pool) *TutorConsentRepository {
	return &TutorConsentRepository{pool: pool}
}

func (r *TutorConsentRepository) Get(ctx context.Context, userID string) (*model.TutorAttachmentConsent, error) {
	var c model.TutorAttachmentConsent
	err := r.pool.QueryRow(ctx, `
		SELECT user_id, consent_version, granted_at, revoked_at
		FROM notes.ai_attachment_consents WHERE user_id = $1`, userID).
		Scan(&c.UserID, &c.Version, &c.GrantedAt, &c.RevokedAt)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, fmt.Errorf("get tutor consent: %w", err)
	}
	return &c, nil
}

// Grant registra (o renueva) el consentimiento para una versión del aviso.
// Usa la misma protección que el historial: una cuenta en eliminación no
// puede escribir (no quedan filas huérfanas).
func (r *TutorConsentRepository) Grant(ctx context.Context, userID, version string) (*model.TutorAttachmentConsent, error) {
	tx, err := r.pool.BeginTx(ctx, pgx.TxOptions{})
	if err != nil {
		return nil, fmt.Errorf("begin grant tutor consent: %w", err)
	}
	defer tx.Rollback(ctx)
	if err := userWriteGuard(ctx, tx, userID); err != nil {
		return nil, err
	}
	var c model.TutorAttachmentConsent
	err = tx.QueryRow(ctx, `
		INSERT INTO notes.ai_attachment_consents (user_id, consent_version, granted_at, revoked_at, updated_at)
		VALUES ($1, $2, now(), NULL, now())
		ON CONFLICT (user_id) DO UPDATE
		SET consent_version = EXCLUDED.consent_version, granted_at = now(), revoked_at = NULL, updated_at = now()
		RETURNING user_id, consent_version, granted_at, revoked_at`, userID, version).
		Scan(&c.UserID, &c.Version, &c.GrantedAt, &c.RevokedAt)
	if err != nil {
		return nil, fmt.Errorf("grant tutor consent: %w", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, fmt.Errorf("commit grant tutor consent: %w", err)
	}
	return &c, nil
}

// Revoke marca el consentimiento como revocado (idempotente). Desde ese
// momento Notes no envía adjuntos a Gemini.
func (r *TutorConsentRepository) Revoke(ctx context.Context, userID string) error {
	if _, err := r.pool.Exec(ctx, `
		UPDATE notes.ai_attachment_consents
		SET revoked_at = COALESCE(revoked_at, now()), updated_at = now()
		WHERE user_id = $1`, userID); err != nil {
		return fmt.Errorf("revoke tutor consent: %w", err)
	}
	return nil
}

// DeleteByUser borra el consentimiento al eliminar la cuenta. Toma el mismo
// bloqueo exclusivo que el historial: espera a un Grant en curso.
func (r *TutorConsentRepository) DeleteByUser(ctx context.Context, userID string) (int64, error) {
	tx, err := r.pool.BeginTx(ctx, pgx.TxOptions{})
	if err != nil {
		return 0, fmt.Errorf("begin delete tutor consent: %w", err)
	}
	defer tx.Rollback(ctx)
	if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtextextended('notes.ai_tutor:' || $1::text, 0))`, userID); err != nil {
		return 0, fmt.Errorf("tutor user lock: %w", err)
	}
	tag, err := tx.Exec(ctx, `DELETE FROM notes.ai_attachment_consents WHERE user_id = $1`, userID)
	if err != nil {
		return 0, fmt.Errorf("delete tutor consent: %w", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return 0, fmt.Errorf("commit delete tutor consent: %w", err)
	}
	return tag.RowsAffected(), nil
}
