package service

import (
	"context"
	"strings"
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

// planFor ejecuta RunOnce real en el instante dado y devuelve la fecha de
// mañana que planificó la corrida main ("" si no planificó) y la fecha civil
// de hoy con que cerró entregas viejas.
func planFor(t *testing.T, at time.Time) (planned, today string) {
	t.Helper()
	store := newMemReminderStore()
	svc := newReminderSvc(store, memSettings{enabled: true}, verified(), &memMailer{})
	if _, err := svc.RunOnce(context.Background(), at); err != nil {
		t.Fatal(err)
	}
	if len(store.closeToday) != 1 {
		t.Fatalf("CloseStale: %v", store.closeToday)
	}
	switch len(store.plannedDates) {
	case 0:
		return "", store.closeToday[0]
	case 1:
		if store.plans[0].sendDate != store.closeToday[0] {
			t.Fatalf("la corrida usa otra fecha de hoy: %v vs %s", store.plans[0], store.closeToday[0])
		}
		return store.plannedDates[0], store.closeToday[0]
	}
	t.Fatalf("planificó más de una fecha: %v", store.plannedDates)
	return "", ""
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
		name        string
		at          time.Time
		today, want string // fecha civil de hoy y "mañana" planificado ("" = no planifica)
	}{
		// Abril 2026 (fin del horario de verano).
		{"abril: sábado previo 08:59", santiago(t, "2026-04-04 08:59"), "2026-04-04", ""},
		{"abril: sábado previo 09:00", santiago(t, "2026-04-04 09:00"), "2026-04-04", "2026-04-05"},
		{"abril: sábado previo 21:59", santiago(t, "2026-04-04 21:59"), "2026-04-04", "2026-04-05"},
		{"abril: sábado 23:30 (1.ª vez, -03)", utcAt(t, "2026-04-05T02:30:00Z"), "2026-04-04", ""},
		{"abril: sábado 23:30 (2.ª vez, -04)", utcAt(t, "2026-04-05T03:30:00Z"), "2026-04-04", ""},
		{"abril: domingo del cambio 08:59", santiago(t, "2026-04-05 08:59"), "2026-04-05", ""},
		{"abril: domingo del cambio 09:00", santiago(t, "2026-04-05 09:00"), "2026-04-05", "2026-04-06"},
		{"abril: lunes posterior 09:00", santiago(t, "2026-04-06 09:00"), "2026-04-06", "2026-04-07"},
		// Septiembre 2026 (inicio del horario de verano): el bug A1.
		{"septiembre: viernes previo 09:00", santiago(t, "2026-09-04 09:00"), "2026-09-04", "2026-09-05"},
		{"septiembre: sábado previo 09:00", santiago(t, "2026-09-05 09:00"), "2026-09-05", "2026-09-06"},
		{"septiembre: sábado previo 21:59", santiago(t, "2026-09-05 21:59"), "2026-09-05", "2026-09-06"},
		{"septiembre: sábado previo 23:59", santiago(t, "2026-09-05 23:59"), "2026-09-05", ""},
		{"septiembre: domingo 01:00 (primer instante)", utcAt(t, "2026-09-06T04:00:00Z"), "2026-09-06", ""},
		{"septiembre: domingo del cambio 09:00", santiago(t, "2026-09-06 09:00"), "2026-09-06", "2026-09-07"},
		{"septiembre: lunes posterior 09:00", santiago(t, "2026-09-07 09:00"), "2026-09-07", "2026-09-08"},
		// Otros años.
		{"2025 sábado previo a sept", santiago(t, "2025-09-06 09:00"), "2025-09-06", "2025-09-07"},
		{"2027 sábado previo a sept", santiago(t, "2027-09-04 09:00"), "2027-09-04", "2027-09-05"},
		{"2027 domingo de abril", santiago(t, "2027-04-04 09:00"), "2027-04-04", "2027-04-05"},
		// Cambios de mes y de año.
		{"día normal", santiago(t, "2026-06-10 09:00"), "2026-06-10", "2026-06-11"},
		{"fin de enero", santiago(t, "2026-01-31 09:00"), "2026-01-31", "2026-02-01"},
		{"fin de febrero", santiago(t, "2026-02-28 09:00"), "2026-02-28", "2026-03-01"},
		{"febrero bisiesto", santiago(t, "2028-02-28 09:00"), "2028-02-28", "2028-02-29"},
		{"29 de febrero", santiago(t, "2028-02-29 09:00"), "2028-02-29", "2028-03-01"},
		{"fin de año", santiago(t, "2026-12-31 09:00"), "2026-12-31", "2027-01-01"},
		// 21:30 del 31-dic en Chile ya es 1-ene en UTC: manda la fecha local.
		{"fin de año, ya 1-ene en UTC", santiago(t, "2026-12-31 21:30"), "2026-12-31", "2027-01-01"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			planned, today := planFor(t, tc.at)
			if today != tc.today || planned != tc.want {
				t.Fatalf("a las %s: hoy=%q planificó=%q, want hoy=%q planificó=%q",
					tc.at.In(SantiagoLocation()).Format("2006-01-02 15:04 -07"), today, planned, tc.today, tc.want)
			}
		})
	}
}

// Fecha de envío vs fecha de la evaluación: el día del cambio de septiembre
// se envía la entrega de ese día (con "mañana" = 7-sep) y se descarta una
// del día anterior. Con el bug, el 6-sep la "fecha de hoy" era el 5.
func TestReminderDST_EntregaDelDiaCorrectoYContenido(t *testing.T) {
	cases := []struct {
		at                 time.Time
		sendDate           string
		wantStatus, reason string
		wantText           string
	}{
		{santiago(t, "2026-09-06 09:00"), "2026-09-06", model.ReminderSent, "", "Mañana, lunes 7 de septiembre:"},
		{santiago(t, "2026-09-06 09:00"), "2026-09-05", model.ReminderSkipped, model.ReminderReasonWindowClosed, ""},
		{santiago(t, "2026-09-05 09:00"), "2026-09-05", model.ReminderSent, "", "Mañana, domingo 6 de septiembre:"},
		{santiago(t, "2026-09-05 21:59"), "2026-09-05", model.ReminderSent, "", "Mañana, domingo 6 de septiembre:"},
		{santiago(t, "2026-04-05 09:00"), "2026-04-05", model.ReminderSent, "", "Mañana, lunes 6 de abril:"},
		{santiago(t, "2026-04-05 09:00"), "2026-04-04", model.ReminderSkipped, model.ReminderReasonWindowClosed, ""},
		{santiago(t, "2026-12-31 09:00"), "2026-12-31", model.ReminderSent, "", "Mañana, viernes 1 de enero:"},
	}
	for _, tc := range cases {
		store := newMemReminderStore()
		store.add("d1", tc.sendDate, 0, prueba("Cálculo", "Prueba"))
		mailer := &memMailer{}
		if _, err := newReminderSvc(store, memSettings{enabled: true}, verified(), mailer).RunOnce(context.Background(), tc.at); err != nil {
			t.Fatal(err)
		}
		got := store.finished["d1"]
		if got.Status != tc.wantStatus || got.Reason != tc.reason {
			t.Fatalf("%s, entrega del %s: got %s/%s, want %s/%s", tc.at.In(SantiagoLocation()).Format("2006-01-02 15:04"), tc.sendDate, got.Status, got.Reason, tc.wantStatus, tc.reason)
		}
		if tc.wantStatus == model.ReminderSent && (len(mailer.sent) != 1 || !strings.Contains(mailer.sent[0].Text, tc.wantText)) {
			t.Fatalf("%s: debía enviarse un correo con %q: %+v", tc.sendDate, tc.wantText, mailer.sent)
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
