package repository

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
)

var (
	ErrStudyNotFound     = errors.New("study resource not found")
	ErrStudyCardNotFound = errors.New("study card not found")
	ErrStudyInvalidCard  = errors.New("study card is empty")
	ErrStudyConflict     = errors.New("study resource conflict")
)

type StudyRepository struct {
	pool *pgxpool.Pool
}

func NewStudyRepository(pool *pgxpool.Pool) *StudyRepository {
	return &StudyRepository{pool: pool}
}

func (r *StudyRepository) VerifySchema(ctx context.Context) error {
	var ok bool
	err := r.pool.QueryRow(ctx, `
		SELECT to_regclass('notes.study_timer_presets') IS NOT NULL
		   AND to_regclass('notes.study_flashcard_sets') IS NOT NULL
		   AND to_regclass('notes.study_flashcards') IS NOT NULL
		   AND to_regclass('notes.study_sessions') IS NOT NULL
		   AND EXISTS (
		       SELECT 1 FROM information_schema.columns
		       WHERE table_schema = 'notes'
		         AND table_name = 'study_flashcards'
		         AND column_name = 'card_type'
		   )
		   AND EXISTS (
		       SELECT 1 FROM information_schema.columns
		       WHERE table_schema = 'notes'
		         AND table_name = 'study_flashcards'
		         AND column_name = 'hotspots'
		   )`).Scan(&ok)
	if err != nil {
		return err
	}
	if !ok {
		return errors.New("esquema de Zona de estudio incompleto (aplicar migraciones 011 y 014)")
	}
	return nil
}

func mapStudyDBError(err error) error {
	if err == nil {
		return nil
	}
	if errors.Is(err, pgx.ErrNoRows) {
		return ErrStudyNotFound
	}
	msg := err.Error()
	if strings.Contains(msg, "duplicate key") || strings.Contains(msg, "SQLSTATE 23505") {
		return ErrStudyConflict
	}
	return err
}

// ------------------------------- Timers -------------------------------

func (r *StudyRepository) EnsureDefaultTimers(ctx context.Context, userID string) error {
	tx, err := r.pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)

	var owner string
	err = tx.QueryRow(ctx, `
		INSERT INTO notes.study_settings (user_id)
		VALUES ($1::uuid)
		ON CONFLICT (user_id) DO NOTHING
		RETURNING user_id::text`, userID).Scan(&owner)
	if errors.Is(err, pgx.ErrNoRows) {
		return tx.Commit(ctx)
	}
	if err != nil {
		return err
	}
	_, err = tx.Exec(ctx, `
		INSERT INTO notes.study_timer_presets (user_id, name, focus_minutes, break_minutes)
		VALUES
			($1::uuid, 'Pomodoro clásico', 25, 5),
			($1::uuid, 'Enfoque profundo', 50, 10),
			($1::uuid, 'Sesión larga', 90, 20)
		ON CONFLICT (user_id, name) DO NOTHING`, userID)
	if err != nil {
		return err
	}
	return tx.Commit(ctx)
}

func (r *StudyRepository) ListTimers(ctx context.Context, userID string) ([]model.StudyTimer, error) {
	rows, err := r.pool.Query(ctx, `
		SELECT id::text, name, focus_minutes, break_minutes, created_at, updated_at
		FROM notes.study_timer_presets
		WHERE user_id = $1::uuid
		ORDER BY created_at ASC, name ASC`, userID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := make([]model.StudyTimer, 0)
	for rows.Next() {
		var t model.StudyTimer
		if err := rows.Scan(&t.ID, &t.Name, &t.FocusMinutes, &t.BreakMinutes, &t.CreatedAt, &t.UpdatedAt); err != nil {
			return nil, err
		}
		out = append(out, t)
	}
	return out, rows.Err()
}

func (r *StudyRepository) CreateTimer(ctx context.Context, userID, name string, focus, brk int) (*model.StudyTimer, error) {
	var t model.StudyTimer
	err := r.pool.QueryRow(ctx, `
		INSERT INTO notes.study_timer_presets (user_id, name, focus_minutes, break_minutes)
		VALUES ($1::uuid, $2, $3, $4)
		RETURNING id::text, name, focus_minutes, break_minutes, created_at, updated_at`,
		userID, name, focus, brk).
		Scan(&t.ID, &t.Name, &t.FocusMinutes, &t.BreakMinutes, &t.CreatedAt, &t.UpdatedAt)
	if err != nil {
		return nil, mapStudyDBError(err)
	}
	return &t, nil
}

func (r *StudyRepository) UpdateTimer(ctx context.Context, userID, id, name string, focus, brk int) (*model.StudyTimer, error) {
	var t model.StudyTimer
	err := r.pool.QueryRow(ctx, `
		UPDATE notes.study_timer_presets
		SET name = $3, focus_minutes = $4, break_minutes = $5, updated_at = now()
		WHERE id = $1::uuid AND user_id = $2::uuid
		RETURNING id::text, name, focus_minutes, break_minutes, created_at, updated_at`,
		id, userID, name, focus, brk).
		Scan(&t.ID, &t.Name, &t.FocusMinutes, &t.BreakMinutes, &t.CreatedAt, &t.UpdatedAt)
	if err != nil {
		return nil, mapStudyDBError(err)
	}
	return &t, nil
}

func (r *StudyRepository) DeleteTimer(ctx context.Context, userID, id string) error {
	tag, err := r.pool.Exec(ctx, `
		DELETE FROM notes.study_timer_presets
		WHERE id = $1::uuid AND user_id = $2::uuid`, id, userID)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return ErrStudyNotFound
	}
	return nil
}

// ------------------------------- Sets -------------------------------

const studyCardColumns = `id::text, set_id::text, front_content, back_content,
	front_image_file_id, front_image_url, back_image_file_id, back_image_url,
	card_type, hotspots,
	position, state, due_at, interval_days, ease_factor, repetitions, lapses,
	last_reviewed_at, created_at, updated_at`

func scanStudyCard(row pgx.Row) (*model.StudyCard, error) {
	var c model.StudyCard
	var hotspotsRaw []byte
	err := row.Scan(
		&c.ID, &c.SetID, &c.FrontContent, &c.BackContent,
		&c.FrontImageFileID, &c.FrontImageURL, &c.BackImageFileID, &c.BackImageURL,
		&c.CardType, &hotspotsRaw,
		&c.Position, &c.State, &c.DueAt, &c.IntervalDays, &c.EaseFactor,
		&c.Repetitions, &c.Lapses, &c.LastReviewedAt, &c.CreatedAt, &c.UpdatedAt,
	)
	if err != nil {
		return nil, err
	}
	if c.CardType == "" {
		c.CardType = model.StudyCardTypeStandard
	}
	if len(hotspotsRaw) > 0 {
		if err := json.Unmarshal(hotspotsRaw, &c.Hotspots); err != nil {
			return nil, err
		}
	}
	if c.Hotspots == nil {
		c.Hotspots = []model.DiagramHotspot{}
	}
	return &c, nil
}

func normalizeStudyCardType(cardType string) string {
	cardType = strings.ToLower(strings.TrimSpace(cardType))
	if cardType == "" {
		return model.StudyCardTypeStandard
	}
	return cardType
}

func studyHotspotsArg(cardType string, hotspots []model.DiagramHotspot) ([]byte, error) {
	if cardType != model.StudyCardTypeDiagram {
		return []byte("[]"), nil
	}
	if hotspots == nil {
		hotspots = []model.DiagramHotspot{}
	}
	return json.Marshal(hotspots)
}

func (r *StudyRepository) ListSets(ctx context.Context, userID, subjectID, query string) ([]model.StudySet, error) {
	rows, err := r.pool.Query(ctx, `
		SELECT s.id::text, s.name, s.subject_id::text, s.last_studied_at,
		       s.created_at, s.updated_at,
		       count(c.id)::int AS card_count,
		       count(c.id) FILTER (WHERE c.state = 'new' OR c.due_at <= now())::int AS due_count
		FROM notes.study_flashcard_sets s
		LEFT JOIN notes.study_flashcards c ON c.set_id = s.id
		WHERE s.user_id = $1::uuid
		  AND ($2 = '' OR s.subject_id::text = $2)
		  AND ($3 = '' OR s.name ILIKE '%' || $3 || '%')
		GROUP BY s.id
		ORDER BY s.updated_at DESC, s.created_at DESC`,
		userID, strings.TrimSpace(subjectID), strings.TrimSpace(query))
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := make([]model.StudySet, 0)
	for rows.Next() {
		var s model.StudySet
		if err := rows.Scan(
			&s.ID, &s.Name, &s.SubjectID, &s.LastStudiedAt,
			&s.CreatedAt, &s.UpdatedAt, &s.CardCount, &s.DueCount,
		); err != nil {
			return nil, err
		}
		out = append(out, s)
	}
	return out, rows.Err()
}

func (r *StudyRepository) GetSet(ctx context.Context, userID, id string) (*model.StudySet, error) {
	var s model.StudySet
	err := r.pool.QueryRow(ctx, `
		SELECT s.id::text, s.name, s.subject_id::text, s.last_studied_at,
		       s.created_at, s.updated_at,
		       count(c.id)::int AS card_count,
		       count(c.id) FILTER (WHERE c.state = 'new' OR c.due_at <= now())::int AS due_count
		FROM notes.study_flashcard_sets s
		LEFT JOIN notes.study_flashcards c ON c.set_id = s.id
		WHERE s.id = $1::uuid AND s.user_id = $2::uuid
		GROUP BY s.id`,
		id, userID).Scan(
		&s.ID, &s.Name, &s.SubjectID, &s.LastStudiedAt,
		&s.CreatedAt, &s.UpdatedAt, &s.CardCount, &s.DueCount,
	)
	if err != nil {
		return nil, mapStudyDBError(err)
	}
	cards, err := r.listCards(ctx, s.ID)
	if err != nil {
		return nil, err
	}
	s.Cards = cards
	return &s, nil
}

func (r *StudyRepository) listCards(ctx context.Context, setID string) ([]model.StudyCard, error) {
	rows, err := r.pool.Query(ctx, `
		SELECT `+studyCardColumns+`
		FROM notes.study_flashcards
		WHERE set_id = $1::uuid
		ORDER BY position ASC, created_at ASC, id ASC`, setID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := make([]model.StudyCard, 0)
	for rows.Next() {
		c, err := scanStudyCard(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, *c)
	}
	return out, rows.Err()
}

func nullableImage(fileID, url *string) (*string, *string) {
	if fileID == nil || strings.TrimSpace(*fileID) == "" {
		return nil, nil
	}
	if url == nil || strings.TrimSpace(*url) == "" {
		return fileID, nil
	}
	return fileID, url
}

func strArg(p *string) any {
	if p == nil || strings.TrimSpace(*p) == "" {
		return nil
	}
	return *p
}

func timeArg(p *time.Time) any {
	if p == nil {
		return nil
	}
	return *p
}

func validateCardInput(in model.StudyCardInput) error {
	cardType := normalizeStudyCardType(in.CardType)
	if cardType != model.StudyCardTypeStandard && cardType != model.StudyCardTypeDiagram {
		return ErrStudyInvalidCard
	}
	if cardType == model.StudyCardTypeDiagram {
		if in.FrontImageFileID == nil || strings.TrimSpace(*in.FrontImageFileID) == "" || len(in.Hotspots) == 0 {
			return ErrStudyInvalidCard
		}
		return nil
	}
	if strings.TrimSpace(in.FrontContent) == "" &&
		strings.TrimSpace(in.BackContent) == "" &&
		(in.FrontImageFileID == nil || strings.TrimSpace(*in.FrontImageFileID) == "") &&
		(in.BackImageFileID == nil || strings.TrimSpace(*in.BackImageFileID) == "") {
		return ErrStudyInvalidCard
	}
	return nil
}

func insertStudyCard(ctx context.Context, tx pgx.Tx, setID string, position int, in model.StudyCardInput) error {
	frontID, frontURL := nullableImage(in.FrontImageFileID, in.FrontImageURL)
	backID, backURL := nullableImage(in.BackImageFileID, in.BackImageURL)
	cardType := normalizeStudyCardType(in.CardType)
	hotspots, err := studyHotspotsArg(cardType, in.Hotspots)
	if err != nil {
		return err
	}
	_, err = tx.Exec(ctx, `
		INSERT INTO notes.study_flashcards (
			set_id, front_content, back_content,
			front_image_file_id, front_image_url, back_image_file_id, back_image_url,
			card_type, hotspots, position
		) VALUES ($1::uuid, $2, $3, $4, $5, $6, $7, $8, $9::jsonb, $10)`,
		setID, in.FrontContent, in.BackContent, strArg(frontID), strArg(frontURL), strArg(backID), strArg(backURL),
		cardType, string(hotspots), position)
	return err
}

func (r *StudyRepository) CreateSet(ctx context.Context, userID, name string, subjectID *string, cards []model.StudyCardInput) (*model.StudySet, error) {
	for _, c := range cards {
		if err := validateCardInput(c); err != nil {
			return nil, err
		}
	}
	tx, err := r.pool.Begin(ctx)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback(ctx)

	var id string
	err = tx.QueryRow(ctx, `
		INSERT INTO notes.study_flashcard_sets (user_id, name, subject_id)
		VALUES ($1::uuid, $2, $3::uuid)
		RETURNING id::text`, userID, name, strArg(subjectID)).Scan(&id)
	if err != nil {
		return nil, mapStudyDBError(err)
	}
	for i, c := range cards {
		if err := insertStudyCard(ctx, tx, id, i, c); err != nil {
			return nil, mapStudyDBError(err)
		}
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, err
	}
	return r.GetSet(ctx, userID, id)
}

func (r *StudyRepository) UpdateSet(ctx context.Context, userID, setID, name string, subjectID *string, cards []model.StudyCardInput) (*model.StudySet, error) {
	for _, c := range cards {
		if err := validateCardInput(c); err != nil {
			return nil, err
		}
	}
	tx, err := r.pool.Begin(ctx)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback(ctx)

	var locked string
	err = tx.QueryRow(ctx, `
		SELECT id::text FROM notes.study_flashcard_sets
		WHERE id = $1::uuid AND user_id = $2::uuid
		FOR UPDATE`, setID, userID).Scan(&locked)
	if err != nil {
		return nil, mapStudyDBError(err)
	}

	rows, err := tx.Query(ctx, `SELECT id::text FROM notes.study_flashcards WHERE set_id = $1::uuid`, setID)
	if err != nil {
		return nil, err
	}
	existing := make(map[string]bool)
	for rows.Next() {
		var id string
		if err := rows.Scan(&id); err != nil {
			rows.Close()
			return nil, err
		}
		existing[id] = true
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return nil, err
	}
	rows.Close()

	keep := make(map[string]bool, len(cards))
	for i, c := range cards {
		frontID, frontURL := nullableImage(c.FrontImageFileID, c.FrontImageURL)
		backID, backURL := nullableImage(c.BackImageFileID, c.BackImageURL)
		if c.ID == nil || strings.TrimSpace(*c.ID) == "" {
			if err := insertStudyCard(ctx, tx, setID, i, c); err != nil {
				return nil, mapStudyDBError(err)
			}
			continue
		}
		cardID := strings.TrimSpace(*c.ID)
		if !existing[cardID] {
			return nil, ErrStudyCardNotFound
		}
		keep[cardID] = true
		cardType := normalizeStudyCardType(c.CardType)
		hotspots, err := studyHotspotsArg(cardType, c.Hotspots)
		if err != nil {
			return nil, err
		}
		tag, err := tx.Exec(ctx, `
			UPDATE notes.study_flashcards
			SET front_content = $3, back_content = $4,
			    front_image_file_id = $5, front_image_url = $6,
			    back_image_file_id = $7, back_image_url = $8,
			    card_type = $9, hotspots = $10::jsonb,
			    position = $11, updated_at = now()
			WHERE id = $1::uuid AND set_id = $2::uuid`,
			cardID, setID, c.FrontContent, c.BackContent,
			strArg(frontID), strArg(frontURL), strArg(backID), strArg(backURL),
			cardType, string(hotspots), i)
		if err != nil {
			return nil, mapStudyDBError(err)
		}
		if tag.RowsAffected() == 0 {
			return nil, ErrStudyCardNotFound
		}
	}

	for id := range existing {
		if keep[id] {
			continue
		}
		if _, err := tx.Exec(ctx, `
			DELETE FROM notes.study_flashcards
			WHERE id = $1::uuid AND set_id = $2::uuid`, id, setID); err != nil {
			return nil, err
		}
	}

	_, err = tx.Exec(ctx, `
		UPDATE notes.study_flashcard_sets
		SET name = $3, subject_id = $4::uuid, updated_at = now()
		WHERE id = $1::uuid AND user_id = $2::uuid`,
		setID, userID, name, strArg(subjectID))
	if err != nil {
		return nil, mapStudyDBError(err)
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, err
	}
	return r.GetSet(ctx, userID, setID)
}

func (r *StudyRepository) DeleteSet(ctx context.Context, userID, setID string) error {
	tag, err := r.pool.Exec(ctx, `
		DELETE FROM notes.study_flashcard_sets
		WHERE id = $1::uuid AND user_id = $2::uuid`, setID, userID)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return ErrStudyNotFound
	}
	return nil
}

func (r *StudyRepository) ListQueue(ctx context.Context, userID, setID string, limit int) ([]model.StudyCard, error) {
	var exists int
	err := r.pool.QueryRow(ctx, `
		SELECT 1 FROM notes.study_flashcard_sets
		WHERE id = $1::uuid AND user_id = $2::uuid`, setID, userID).Scan(&exists)
	if err != nil {
		return nil, mapStudyDBError(err)
	}
	if limit <= 0 || limit > 100 {
		limit = 20
	}
	rows, err := r.pool.Query(ctx, `
		SELECT `+studyCardColumns+`
		FROM notes.study_flashcards
		WHERE set_id = $1::uuid
		  AND (state = 'new' OR due_at <= now())
		ORDER BY CASE WHEN state = 'new' THEN 1 ELSE 0 END, due_at ASC, position ASC, id ASC
		LIMIT $2`, setID, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := make([]model.StudyCard, 0)
	for rows.Next() {
		c, err := scanStudyCard(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, *c)
	}
	return out, rows.Err()
}

func (r *StudyRepository) GetCardForUser(ctx context.Context, userID, cardID string) (*model.StudyCard, error) {
	row := r.pool.QueryRow(ctx, `
		SELECT c.id::text, c.set_id::text, c.front_content, c.back_content,
		       c.front_image_file_id, c.front_image_url, c.back_image_file_id, c.back_image_url,
		       c.card_type, c.hotspots,
		       c.position, c.state, c.due_at, c.interval_days, c.ease_factor,
		       c.repetitions, c.lapses, c.last_reviewed_at, c.created_at, c.updated_at
		FROM notes.study_flashcards c
		JOIN notes.study_flashcard_sets s ON s.id = c.set_id
		WHERE c.id = $1::uuid AND s.user_id = $2::uuid`, cardID, userID)
	c, err := scanStudyCard(row)
	if err != nil {
		return nil, mapStudyDBError(err)
	}
	return c, nil
}

func (r *StudyRepository) ApplyReview(ctx context.Context, userID, cardID string, c *model.StudyCard) (*model.StudyCard, error) {
	tx, err := r.pool.Begin(ctx)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback(ctx)

	var setID string
	err = tx.QueryRow(ctx, `
		SELECT c.set_id::text
		FROM notes.study_flashcards c
		JOIN notes.study_flashcard_sets s ON s.id = c.set_id
		WHERE c.id = $1::uuid AND s.user_id = $2::uuid
		FOR UPDATE OF c`, cardID, userID).Scan(&setID)
	if err != nil {
		return nil, mapStudyDBError(err)
	}
	updated, err := scanStudyCard(tx.QueryRow(ctx, `
		UPDATE notes.study_flashcards
		SET state = $2, due_at = $3, interval_days = $4, ease_factor = $5,
		    repetitions = $6, lapses = $7, last_reviewed_at = $8, updated_at = now()
		WHERE id = $1::uuid
		RETURNING `+studyCardColumns,
		cardID, c.State, c.DueAt, c.IntervalDays, c.EaseFactor,
		c.Repetitions, c.Lapses, c.LastReviewedAt))
	if err != nil {
		return nil, mapStudyDBError(err)
	}
	if _, err := tx.Exec(ctx, `
		UPDATE notes.study_flashcard_sets
		SET last_studied_at = now(), updated_at = now()
		WHERE id = $1::uuid`, setID); err != nil {
		return nil, err
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, err
	}
	return updated, nil
}

// ------------------------------- Sessions -------------------------------

func (r *StudyRepository) CreateSession(ctx context.Context, userID string, s model.StudySession) (*model.StudySession, error) {
	var out model.StudySession
	err := r.pool.QueryRow(ctx, `
		INSERT INTO notes.study_sessions (
			user_id, subject_id, timer_name, focus_minutes, break_minutes,
			started_at, ended_at, completed_focus_seconds, completed_breaks, status
		) VALUES ($1::uuid, $2::uuid, $3, $4, $5, $6, $7, $8, $9, $10)
		RETURNING id::text, subject_id::text, timer_name, focus_minutes, break_minutes,
		          started_at, ended_at, completed_focus_seconds, completed_breaks, status, created_at`,
		userID, strArg(s.SubjectID), s.TimerName, s.FocusMinutes, s.BreakMinutes,
		s.StartedAt, timeArg(s.EndedAt), s.CompletedFocusSeconds, s.CompletedBreaks, s.Status).
		Scan(&out.ID, &out.SubjectID, &out.TimerName, &out.FocusMinutes, &out.BreakMinutes,
			&out.StartedAt, &out.EndedAt, &out.CompletedFocusSeconds, &out.CompletedBreaks,
			&out.Status, &out.CreatedAt)
	if err != nil {
		return nil, mapStudyDBError(err)
	}
	return &out, nil
}

func (r *StudyRepository) ListSessions(ctx context.Context, userID string, since time.Time) ([]model.StudySession, error) {
	rows, err := r.pool.Query(ctx, `
		SELECT id::text, subject_id::text, timer_name, focus_minutes, break_minutes,
		       started_at, ended_at, completed_focus_seconds, completed_breaks, status, created_at
		FROM notes.study_sessions
		WHERE user_id = $1::uuid AND started_at >= $2
		ORDER BY started_at DESC`, userID, since)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := make([]model.StudySession, 0)
	for rows.Next() {
		var s model.StudySession
		if err := rows.Scan(
			&s.ID, &s.SubjectID, &s.TimerName, &s.FocusMinutes, &s.BreakMinutes,
			&s.StartedAt, &s.EndedAt, &s.CompletedFocusSeconds, &s.CompletedBreaks,
			&s.Status, &s.CreatedAt,
		); err != nil {
			return nil, err
		}
		out = append(out, s)
	}
	return out, rows.Err()
}
