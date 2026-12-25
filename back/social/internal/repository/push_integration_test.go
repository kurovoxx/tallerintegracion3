package repository

import (
	"context"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
)

// Cola de push contra Postgres real: verifica los triggers de la migración 012.

func pushUser(t *testing.T, pool *pgxpool.Pool) string {
	t.Helper()
	id := uuid.NewString()
	if _, err := pool.Exec(context.Background(), `INSERT INTO identity.users(id,email,password_hash) VALUES($1,$2,'x')`, id, id+"@example.test"); err != nil {
		t.Fatalf("crear usuario: %v", err)
	}
	t.Cleanup(func() { _, _ = pool.Exec(context.Background(), `DELETE FROM identity.users WHERE id=$1`, id) })
	return id
}

func notifyMeeting(t *testing.T, pool *pgxpool.Pool, group, owner, user string) (notification string) {
	t.Helper()
	if err := pool.QueryRow(context.Background(), `WITH m AS (
 INSERT INTO social.meetings(group_id,title,scheduled_at,created_by_user_id)
 VALUES($1,'Privada',now()+interval '1 day',$2) RETURNING id)
 INSERT INTO social.meeting_notifications(meeting_id,user_id) SELECT id,$3 FROM m RETURNING id::text`,
		group, owner, user).Scan(&notification); err != nil {
		t.Fatalf("crear notificación: %v", err)
	}
	return notification
}

func claim(t *testing.T, r PushRepository) *PushJob {
	t.Helper()
	j, err := r.Claim(context.Background())
	if err != nil {
		t.Fatalf("claim: %v", err)
	}
	return j
}

func TestIntegrationPushReunionReintentoYFin(t *testing.T) {
	groups, pool := testRepo(t)
	ctx := context.Background()
	r := PushRepository{Pool: pool}
	owner, user := pushUser(t, pool), pushUser(t, pool)
	g := newTestGroup(t, groups, owner)
	token := "it-" + uuid.NewString()

	// Sin dispositivo registrado no se encola nada.
	notifyMeeting(t, pool, g.ID, owner, user)
	if j := claim(t, r); j != nil {
		t.Fatalf("no debía haber trabajos: %+v", j)
	}

	if err := r.Register(ctx, user, token); err != nil {
		t.Fatal(err)
	}
	notification := notifyMeeting(t, pool, g.ID, owner, user)
	j := claim(t, r)
	if j == nil || !j.Active || j.Invitation || j.User != user || j.Token != token || j.Attempts != 1 {
		t.Fatalf("trabajo inesperado: %+v", j)
	}
	// La app programa el recordatorio con estos datos: deben calzar con la reunión.
	var meeting string
	var starts time.Time
	if err := pool.QueryRow(ctx, `SELECT m.id::text,m.scheduled_at FROM social.meetings m
 JOIN social.meeting_notifications n ON n.meeting_id=m.id WHERE n.id=$1`, notification).Scan(&meeting, &starts); err != nil {
		t.Fatal(err)
	}
	if j.MeetingID != meeting || j.StartsAt != starts.UnixMilli() {
		t.Fatalf("reunión = %s %d, se esperaba %s %d", j.MeetingID, j.StartsAt, meeting, starts.UnixMilli())
	}
	// Reservado: otra réplica no lo envía a la vez.
	if other := claim(t, r); other != nil {
		t.Fatalf("trabajo entregado dos veces: %+v", other)
	}
	if err := r.Finish(ctx, j, true); err != nil {
		t.Fatal(err)
	}
	if again := claim(t, r); again != nil {
		t.Fatal("el reintento debe esperar")
	}
	if _, err := pool.Exec(ctx, `UPDATE social.push_jobs SET due_at=now() WHERE id=$1`, j.ID); err != nil {
		t.Fatal(err)
	}
	retried := claim(t, r)
	if retried == nil || retried.ID != j.ID || retried.Attempts != 2 {
		t.Fatalf("reintento inesperado: %+v", retried)
	}
	if err := r.Finish(ctx, retried, false); err != nil {
		t.Fatal(err)
	}
	var left int
	if err := pool.QueryRow(ctx, `SELECT count(*) FROM social.push_jobs WHERE id=$1`, j.ID).Scan(&left); err != nil || left != 0 {
		t.Fatalf("la cola debe quedar vacía: %d %v", left, err)
	}
}

func TestIntegrationPushDescartaLoObsoleto(t *testing.T) {
	groups, pool := testRepo(t)
	ctx := context.Background()
	r := PushRepository{Pool: pool}
	owner, user, next := pushUser(t, pool), pushUser(t, pool), pushUser(t, pool)
	g := newTestGroup(t, groups, owner)
	token := "it-" + uuid.NewString()
	if err := r.Register(ctx, user, token); err != nil {
		t.Fatal(err)
	}
	drop := func(why string) {
		t.Helper()
		j := claim(t, r)
		if j == nil || j.Active {
			t.Fatalf("%s: se esperaba un trabajo inactivo, got %+v", why, j)
		}
		if err := r.Finish(ctx, j, false); err != nil {
			t.Fatal(err)
		}
	}

	read := notifyMeeting(t, pool, g.ID, owner, user)
	if _, err := pool.Exec(ctx, `UPDATE social.meeting_notifications SET read_at=now() WHERE id=$1`, read); err != nil {
		t.Fatal(err)
	}
	drop("notificación leída")

	if _, err := pool.Exec(ctx, `INSERT INTO social.group_invitations(group_id,invited_user_id,invited_by_user_id) VALUES($1,$2,$3)`, g.ID, user, owner); err != nil {
		t.Fatal(err)
	}
	j := claim(t, r)
	if j == nil || !j.Active || !j.Invitation || j.MeetingID != "" {
		t.Fatalf("invitación pendiente: %+v", j)
	}
	if err := r.Finish(ctx, j, true); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `UPDATE social.group_invitations SET status='rejected' WHERE group_id=$1`, g.ID); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `UPDATE social.push_jobs SET due_at=now() WHERE id=$1`, j.ID); err != nil {
		t.Fatal(err)
	}
	drop("invitación respondida")

	// El mismo celular pasa a otra cuenta: no recibe los avisos de la anterior.
	notifyMeeting(t, pool, g.ID, owner, user)
	if err := r.Register(ctx, next, token); err != nil {
		t.Fatal(err)
	}
	drop("dispositivo de otra cuenta")
}
