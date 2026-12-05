package service

import (
	"context"
	"testing"
	"time"

	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/model"
)

// Cambios de horario de America/Santiago usados en los tests (tzdata):
//   - 2026-04-05 00:00 (-03) -> 2026-04-04 23:00 (-04): fin del horario de
//     verano; el sábado 4 la hora 23:xx ocurre dos veces.
//   - 2026-09-06 00:00 (-04) -> 2026-09-06 01:00 (-03): inicio; la
//     medianoche del domingo 6 no existe (origen del bug A1).
//   - 2025: 6-abr y 7-sep. 2027: 4-abr y 5-sep.
func TestReminderDST_OffsetsDeReferencia(t *testing.T) {
	loc := SantiagoLocation()
	for _, tc := range []struct {
		utc  string
		want int // offset en horas
	}{
		{"2026-04-05T02:59:00Z", -3}, // 04-04 23:59 -03
		{"2026-04-05T03:00:00Z", -4}, // 04-04 23:00 -04 (hora repetida)
		{"2026-09-06T03:59:00Z", -4}, // 09-05 23:59 -04
		{"2026-09-06T04:00:00Z", -3}, // 09-06 01:00 -03 (00:xx no existe)
	} {
		at, _ := time.Parse(time.RFC3339, tc.utc)
		if _, off := at.In(loc).Zone(); off/3600 != tc.want {
			t.Fatalf("%s: offset %d, want %d (¿tzdata distinta?)", tc.utc, off/3600, tc.want)
		}
	}
}

// planFor ejecuta RunOnce real en el instante dado y devuelve la fecha que
// planificó ("" si no planificó).
func planFor(t *testing.T, at time.Time) string {
	t.Helper()
	store := newMemReminderStore()
	svc := newReminderSvc(store, memSettings{enabled: true}, verified(), &memMailer{})
	if _, err := svc.RunOnce(context.Background(), at); err != nil {
		t.Fatal(err)
	}
	switch len(store.plannedDates) {
	case 0:
		return ""
	case 1:
		return store.plannedDates[0]
	}
	t.Fatalf("planificó más de una fecha: %v", store.plannedDates)
	return ""
}

func utcAt(t *testing.T, value string) time.Time {
	t.Helper()
	at, err := time.Parse(time.RFC3339, value)
	if err != nil {
		t.Fatal(err)
	}
	return at
}

func TestReminderDST_FechaPlanificadaEnHoraDeChile(t *testing.T) {
	cases := []struct {
		name string
		at   time.Time
		want string
	}{
		// Abril 2026 (fin del horario de verano).
		{"abril: sábado previo 08:59", santiago(t, "2026-04-04 08:59"), ""},
		{"abril: sábado previo 09:00", santiago(t, "2026-04-04 09:00"), "2026-04-05"},
		{"abril: sábado 23:30 (1.ª vez, -03)", utcAt(t, "2026-04-05T02:30:00Z"), "2026-04-05"},
		{"abril: sábado 23:30 (2.ª vez, -04)", utcAt(t, "2026-04-05T03:30:00Z"), "2026-04-05"},
		{"abril: domingo del cambio 08:59", santiago(t, "2026-04-05 08:59"), ""},
		{"abril: domingo del cambio 09:00", santiago(t, "2026-04-05 09:00"), "2026-04-06"},
		{"abril: lunes posterior 09:00", santiago(t, "2026-04-06 09:00"), "2026-04-07"},
		// Septiembre 2026 (inicio del horario de verano): el bug A1.
		{"septiembre: viernes previo 09:00", santiago(t, "2026-09-04 09:00"), "2026-09-05"},
		{"septiembre: sábado previo 09:00", santiago(t, "2026-09-05 09:00"), "2026-09-06"},
		{"septiembre: sábado previo 23:59", santiago(t, "2026-09-05 23:59"), "2026-09-06"},
		{"septiembre: domingo 01:00 (primer instante)", utcAt(t, "2026-09-06T04:00:00Z"), ""},
		{"septiembre: domingo del cambio 09:00", santiago(t, "2026-09-06 09:00"), "2026-09-07"},
		{"septiembre: lunes posterior 09:00", santiago(t, "2026-09-07 09:00"), "2026-09-08"},
		// Otros años.
		{"2025 sábado previo a sept", santiago(t, "2025-09-06 09:00"), "2025-09-07"},
		{"2027 sábado previo a sept", santiago(t, "2027-09-04 09:00"), "2027-09-05"},
		{"2027 domingo de abril", santiago(t, "2027-04-04 09:00"), "2027-04-05"},
		// Cambios de mes y de año.
		{"día normal", santiago(t, "2026-06-10 09:00"), "2026-06-11"},
		{"fin de enero", santiago(t, "2026-01-31 09:00"), "2026-02-01"},
		{"fin de febrero", santiago(t, "2026-02-28 09:00"), "2026-03-01"},
		{"febrero bisiesto", santiago(t, "2028-02-28 09:00"), "2028-02-29"},
		{"29 de febrero", santiago(t, "2028-02-29 09:00"), "2028-03-01"},
		{"fin de año", santiago(t, "2026-12-31 09:00"), "2027-01-01"},
		// 21:00 de Chile del 31-dic ya es 1-ene en UTC: manda la fecha local.
		{"fin de año, ya 1-ene en UTC", santiago(t, "2026-12-31 22:30"), "2027-01-01"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := planFor(t, tc.at); got != tc.want {
				t.Fatalf("a las %s planificó %q, want %q", tc.at.In(SantiagoLocation()).Format("2006-01-02 15:04 -07"), got, tc.want)
			}
		})
	}
}

// Fecha planificada vs fecha evaluada: el mismo día del cambio de septiembre
// se envía el resumen de mañana y se descarta (expired) uno de hoy. Con el
// bug, el 6-sep la "fecha de hoy" era el 5 y se enviaba el del 6.
func TestReminderDST_ExpiracionUsaLaFechaCivilCorrecta(t *testing.T) {
	cases := []struct {
		at                 time.Time
		evaluation         string
		wantStatus, reason string
	}{
		{santiago(t, "2026-09-06 09:00"), "2026-09-07", model.ReminderSent, ""},
		{santiago(t, "2026-09-06 09:00"), "2026-09-06", model.ReminderSkipped, model.ReminderReasonExpired},
		{santiago(t, "2026-09-05 09:00"), "2026-09-06", model.ReminderSent, ""},
		{santiago(t, "2026-09-05 23:59"), "2026-09-06", model.ReminderSent, ""},
		{santiago(t, "2026-04-05 09:00"), "2026-04-06", model.ReminderSent, ""},
		{santiago(t, "2026-04-05 09:00"), "2026-04-05", model.ReminderSkipped, model.ReminderReasonExpired},
		{santiago(t, "2026-12-31 09:00"), "2027-01-01", model.ReminderSent, ""},
	}
	for _, tc := range cases {
		store := newMemReminderStore()
		store.add("d1", tc.evaluation, 0, prueba("Cálculo", "Prueba"))
		mailer := &memMailer{}
		if _, err := newReminderSvc(store, memSettings{enabled: true}, verified(), mailer).RunOnce(context.Background(), tc.at); err != nil {
			t.Fatal(err)
		}
		got := store.finished["d1"]
		if got.Status != tc.wantStatus || got.Reason != tc.reason {
			t.Fatalf("%s, evaluación %s: got %s/%s, want %s/%s", tc.at.In(SantiagoLocation()).Format("2006-01-02 15:04"), tc.evaluation, got.Status, got.Reason, tc.wantStatus, tc.reason)
		}
		if tc.wantStatus == model.ReminderSent && len(mailer.sent) != 1 {
			t.Fatalf("%s: debía enviarse un correo", tc.evaluation)
		}
	}
}

func TestCivilDates(t *testing.T) {
	loc := SantiagoLocation()
	if got := civilDateIn(utcAt(t, "2026-09-06T04:00:00Z"), loc); got != "2026-09-06" {
		t.Fatalf("primer instante del 6-sep: %s", got)
	}
	if got := civilDateIn(utcAt(t, "2026-09-06T03:59:59Z"), loc); got != "2026-09-05" {
		t.Fatalf("último instante del 5-sep: %s", got)
	}
	for in, want := range map[[2]any]string{
		{"2026-09-05", 1}:  "2026-09-06",
		{"2026-09-06", 1}:  "2026-09-07",
		{"2026-04-04", 1}:  "2026-04-05",
		{"2026-12-31", 1}:  "2027-01-01",
		{"2028-02-28", 1}:  "2028-02-29",
		{"2026-03-01", -1}: "2026-02-28",
	} {
		got, err := addCivilDays(in[0].(string), in[1].(int))
		if err != nil || got != want {
			t.Fatalf("addCivilDays(%v) = %q %v, want %q", in, got, err, want)
		}
	}
	if _, err := addCivilDays("2026-02-31x", 1); err == nil {
		t.Fatal("fecha inválida debe fallar")
	}
}
