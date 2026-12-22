package repository

import (
	"context"
	"errors"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

type PushRepository struct{ Pool *pgxpool.Pool }

func (r PushRepository) Register(ctx context.Context, user, token string) error {
	_, err := r.Pool.Exec(ctx, `INSERT INTO social.push_devices(user_id,token) VALUES($1,$2)
 ON CONFLICT(token) DO UPDATE SET user_id=excluded.user_id, updated_at=now()`, user, token)
	return err
}

func (r PushRepository) Remove(ctx context.Context, user, token string) error {
	_, err := r.Pool.Exec(ctx, `DELETE FROM social.push_devices WHERE user_id=$1 AND token=$2`, user, token)
	return err
}

type PushJob struct {
	ID, User, Token    string
	Invitation, Active bool
	Attempts           int
	MeetingID          string // vacío en invitaciones
	StartsAt           int64  // inicio de la reunión en milisegundos Unix
}

// Reserva corta para no mantener una transacción abierta durante la llamada HTTP.
// Si el proceso muere, otra réplica podrá recuperar el trabajo.
func (r PushRepository) Claim(ctx context.Context) (*PushJob, error) {
	var j PushJob
	err := r.Pool.QueryRow(ctx, `WITH job AS (
 UPDATE social.push_jobs SET attempts=attempts+1, due_at=now()+interval '90 seconds'
 WHERE id=(SELECT id FROM social.push_jobs WHERE due_at<=now()
 ORDER BY due_at LIMIT 1 FOR UPDATE SKIP LOCKED) RETURNING *)
 SELECT j.id::text,d.user_id::text,d.token,j.invitation_id IS NOT NULL,
 j.attempts<=6 AND j.created_at>now()-interval '1 day'
 AND d.updated_at>now()-interval '30 days'
 AND (CASE WHEN j.invitation_id IS NOT NULL THEN i.invited_user_id=d.user_id AND i.status='pending'
 ELSE n.user_id=d.user_id AND n.read_at IS NULL AND m.scheduled_at>now() END),j.attempts,
 coalesce(m.id::text,''),coalesce(floor(extract(epoch FROM m.scheduled_at)*1000)::bigint,0)
 FROM job j JOIN social.push_devices d ON j.device_id=d.id
 LEFT JOIN social.group_invitations i ON i.id=j.invitation_id
 LEFT JOIN social.meeting_notifications n ON n.id=j.notification_id
 LEFT JOIN social.meetings m ON m.id=n.meeting_id`).Scan(&j.ID, &j.User, &j.Token, &j.Invitation, &j.Active, &j.Attempts, &j.MeetingID, &j.StartsAt)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, nil
	}
	return &j, err
}

func (r PushRepository) Finish(ctx context.Context, j *PushJob, retry bool) error {
	if retry && j.Attempts < 6 {
		_, err := r.Pool.Exec(ctx, `UPDATE social.push_jobs SET due_at=now()+make_interval(secs=>$2)
  WHERE id=$1 AND attempts=$3`, j.ID, 60<<(j.Attempts-1), j.Attempts)
		return err
	}
	_, err := r.Pool.Exec(ctx, `DELETE FROM social.push_jobs WHERE id=$1 AND attempts=$2`, j.ID, j.Attempts)
	return err
}
