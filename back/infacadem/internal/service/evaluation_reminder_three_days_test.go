package service

// Ventana de tres días y deduplicación diaria (migración 009, Fase 10).
//
// Las pruebas con BD usan el mismo harness que evaluation_reminder_behavior_test.go
// (Postgres real con las migraciones de db/migrations y reloj simulado en
// hora de Chile); se omiten si no hay ACADEMIC_TEST_DATABASE_URL. Las de la
// plantilla no necesitan BD.

import (
	"context"
	"strings"
	"testing"
	"time"

	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/mail"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/model"
)

// countItems cuenta los ítems activos de una evaluación en un día de envío.
func (h *behHarness) countItems(gradeID, sendDate string) int {
	h.t.Helper()
	var n int
	if err := h.pool.QueryRow(context.Background(), `
		SELECT count(*) FROM academic.evaluation_reminder_items
		WHERE grade_id = $1 AND send_date = $2::date AND active`, gradeID, sendDate).Scan(&n); err != nil {
		h.t.Fatal(err)
	}
	return n
}

// Una evaluación del martes 8 se avisa el domingo 6 (pasado mañana), el
// lunes 7 (mañana) y el martes 8 (hoy): un correo por día, nunca el sábado
// 5 (hoy + 3) y nunca dos veces el mismo día, aunque las pasadas cruzan la
// medianoche cada 10 minutos durante cuatro días.
func TestReminderTresDias_ProgresionDeUnaEvaluacion(t *testing.T) {
	h := newBehHarness(t)
	id := h.grade(behUserA, "Certamen final", "2026-12-08")
	h.every("2026-12-05 00:00", "2026-12-05 23:50", 10*time.Minute)
	h.expectMails("ana@example.com", 0, nil, nil)
	h.every("2026-12-06 00:00", "2026-12-06 23:50", 10*time.Minute)
	h.expectMails("ana@example.com", 1, []string{"Recordatorio: pasado mañana tienes 1 evaluación", "Pasado mañana, martes 8 de diciembre:", "Certamen final"}, []string{"Hoy,", "\nMañana,"})
	h.every("2026-12-07 00:00", "2026-12-07 23:50", 10*time.Minute)
	h.expectMails("ana@example.com", 2, []string{"Recordatorio: mañana tienes 1 evaluación", "Mañana, martes 8 de diciembre:", "Certamen final"}, []string{"Hoy,", "Pasado mañana"})
	h.every("2026-12-08 00:00", "2026-12-08 23:50", 10*time.Minute)
	h.expectMails("ana@example.com", 3, []string{"Recordatorio: hoy tienes 1 evaluación", "Hoy, martes 8 de diciembre:", "Certamen final"}, []string{"Pasado mañana", "\nMañana,"})
	h.every("2026-12-09 00:00", "2026-12-09 23:50", 10*time.Minute)
	h.expectMails("ana@example.com", 3, nil, nil) // vencida: ya no se avisa
	for _, day := range []string{"2026-12-06", "2026-12-07", "2026-12-08"} {
		if n := h.countItems(id, day); n != 1 {
			t.Fatalf("%s: %d ítems activos, want 1", day, n)
		}
	}
	if n := h.countItems(id, "2026-12-05"); n != 0 {
		t.Fatalf("hoy+3 no se planifica: %d", n)
	}
}

// Lo enviado a las 09:00 no se repite a las 20:00; lo creado después de las
// 09:00 (mañana o pasado mañana) sí entra a las 20:00, una sola vez.
func TestReminderTresDias_EnviadaALas09NoSeRepiteALas20(t *testing.T) {
	h := newBehHarness(t)
	h.grade(behUserA, "Prueba mañana", "2026-12-06")
	h.grade(behUserA, "Prueba pasado", "2026-12-07")
	h.at("2026-12-05 09:00")
	h.expectMails("ana@example.com", 1, []string{"tienes 1 evaluación mañana y 1 evaluación pasado mañana", "Prueba mañana", "Prueba pasado"}, nil)
	h.at("2026-12-05 10:00")
	nuevaManana := h.grade(behUserA, "Nueva mañana", "2026-12-06")
	nuevaPasado := h.grade(behUserA, "Nueva pasado", "2026-12-07")
	h.every("2026-12-05 10:05", "2026-12-05 19:55", 5*time.Minute)
	h.expectMails("ana@example.com", 1, nil, nil)
	h.every("2026-12-05 20:00", "2026-12-05 21:55", 5*time.Minute)
	h.expectMails("ana@example.com", 2, []string{"Nueva mañana", "Nueva pasado", "Mañana, domingo 6 de diciembre:", "Pasado mañana, lunes 7 de diciembre:"}, []string{"Prueba mañana", "Prueba pasado"})
	if h.countItems(nuevaManana, "2026-12-05") != 1 || h.countItems(nuevaPasado, "2026-12-05") != 1 {
		t.Fatalf("las nuevas quedan registradas una vez en el día")
	}
}

// Fallo transitorio a las 09:00: los ítems siguen reservados (no se marcan
// como enviados) y la extra de las 20:00 no los duplica mientras la
// entrega principal sigue reintentándose; al recuperarse sale un solo correo.
func TestReminderTresDias_ReintentoNoDuplicaConLaExtra(t *testing.T) {
	h := newBehHarness(t)
	id := h.grade(behUserA, "Certamen", "2026-12-07")
	fails := 0
	h.mailer.fail = func(mail.Message) error {
		if fails < 1 {
			fails++
			return &mail.SMTPError{Stage: "dial"}
		}
		return nil
	}
	h.at("2026-12-05 09:00")
	h.expectMails("ana@example.com", 0, nil, nil)
	var status string
	if err := h.pool.QueryRow(context.Background(), `SELECT status FROM academic.evaluation_reminder_deliveries WHERE slot = 'main'`).Scan(&status); err != nil || status != "pending" {
		t.Fatalf("la principal queda para reintento: %q %v", status, err)
	}
	if h.countItems(id, "2026-12-05") != 1 {
		t.Fatalf("el ítem sigue reservado durante el reintento")
	}
	h.every("2026-12-05 09:05", "2026-12-05 21:55", 5*time.Minute)
	h.expectMails("ana@example.com", 1, []string{"Pasado mañana, lunes 7 de diciembre:", "Certamen"}, nil)
	var attempts int
	if err := h.pool.QueryRow(context.Background(), `SELECT status, attempts FROM academic.evaluation_reminder_deliveries WHERE slot = 'main'`).Scan(&status, &attempts); err != nil || status != "sent" || attempts != 2 {
		t.Fatalf("enviada en el segundo intento: %q %d %v", status, attempts, err)
	}
}

// Si la principal agota sus intentos (failed), sus evaluaciones se liberan
// y la extra de las 20:00 las vuelve a intentar: nunca se marcan como
// enviadas sin entregarse y al final sale un único correo exitoso ese día.
func TestReminderTresDias_FallidaSeLiberaParaLaExtra(t *testing.T) {
	h := newBehHarness(t)
	id := h.grade(behUserA, "Certamen", "2026-12-06")
	h.mailer.fail = func(mail.Message) error { return &mail.SMTPError{Stage: "dial"} }
	h.every("2026-12-05 09:00", "2026-12-05 19:55", 5*time.Minute)
	var status string
	if err := h.pool.QueryRow(context.Background(), `SELECT status FROM academic.evaluation_reminder_deliveries WHERE slot = 'main'`).Scan(&status); err != nil || status != "failed" {
		t.Fatalf("la principal agota sus intentos: %q %v", status, err)
	}
	if h.countItems(id, "2026-12-05") != 0 {
		t.Fatalf("una entrega fallida libera sus ítems")
	}
	h.mailer.fail = nil
	h.every("2026-12-05 20:00", "2026-12-05 21:55", 5*time.Minute)
	h.expectMails("ana@example.com", 1, []string{"Certamen"}, nil)
	if h.countItems(id, "2026-12-05") != 1 {
		t.Fatalf("tras el envío exitoso queda un ítem activo en el día")
	}
}

// Reinicio del worker (instancia nueva, mismo estado en la BD) después del
// envío: no vuelve a enviar lo del día.
func TestReminderTresDias_ReinicioSinDuplicar(t *testing.T) {
	h := newBehHarness(t)
	h.grade(behUserA, "Hoy", "2026-12-05")
	h.grade(behUserA, "Mañana", "2026-12-06")
	h.grade(behUserA, "Pasado", "2026-12-07")
	h.at("2026-12-05 09:00")
	h.expectMails("ana@example.com", 1, []string{"tienes 1 evaluación hoy, 1 evaluación mañana y 1 evaluación pasado mañana"}, nil)
	restarted := h.newWorker()
	for _, at := range []string{"2026-12-05 09:01", "2026-12-05 12:00", "2026-12-05 20:00", "2026-12-05 21:30"} {
		h.runWith(restarted, at)
	}
	h.expectMails("ana@example.com", 1, nil, nil)
}

// Fin del horario de verano (sábado 4 → domingo 5 de abril de 2026, a las
// 00:00 se vuelve a las 23:00): la evaluación del lunes 6 se avisa el
// sábado como pasado mañana, el domingo como mañana y el lunes como hoy,
// con las fechas correctas y un correo por día.
func TestReminderTresDias_CambioDeHorarioAbril(t *testing.T) {
	h := newBehHarness(t)
	h.grade(behUserA, "Lunes", "2026-04-06")
	h.every("2026-04-03 08:00", "2026-04-03 23:50", 10*time.Minute)
	h.expectMails("ana@example.com", 0, nil, nil)
	// Del sábado 08:00 al lunes 21:50 en pasos absolutos (cruza la hora
	// repetida del cambio).
	for at := santiago(t, "2026-04-04 08:00"); !at.After(santiago(t, "2026-04-06 21:50")); at = at.Add(10 * time.Minute) {
		if _, err := h.svc.RunOnce(context.Background(), at); err != nil {
			t.Fatal(err)
		}
	}
	got := h.mails("ana@example.com")
	if len(got) != 3 {
		t.Fatalf("un correo por día: %d", len(got))
	}
	for i, want := range []string{"Pasado mañana, lunes 6 de abril:", "Mañana, lunes 6 de abril:", "Hoy, lunes 6 de abril:"} {
		if !strings.Contains(got[i].Text, want) {
			t.Fatalf("correo %d sin %q:\n%s", i+1, want, got[i].Text)
		}
	}
}

// Agrupación de la plantilla (sin BD): tres secciones en orden, varias
// evaluaciones por sección, en HTML y en texto plano.
func TestReminderEmail_TresSeccionesYVariasPorSeccion(t *testing.T) {
	mk := func(id, name, subject, date, kind string) model.ReminderItem {
		return model.ReminderItem{GradeID: id, Name: name, SubjectName: subject, Weight: 0.2, ScheduledDate: date, Kind: kind}
	}
	items := []model.ReminderItem{
		mk("1", "Quiz A", "Física", "2026-12-05", model.ReminderKindToday),
		mk("2", "Quiz B", "Química", "2026-12-05", model.ReminderKindToday),
		mk("3", "Certamen A", "Cálculo", "2026-12-06", model.ReminderKindTomorrow),
		mk("4", "Certamen B", "Álgebra", "2026-12-06", model.ReminderKindTomorrow),
		mk("5", "Informe A", "Redes", "2026-12-07", model.ReminderKindDayAfter),
		mk("6", "Informe B", "Bases de Datos", "2026-12-07", model.ReminderKindDayAfter),
	}
	email, err := BuildReminderEmail("2026-12-05", items)
	if err != nil {
		t.Fatal(err)
	}
	if email.Subject != "Recordatorio: tienes 2 evaluaciones hoy, 2 evaluaciones mañana y 2 evaluaciones pasado mañana" {
		t.Fatalf("asunto: %q", email.Subject)
	}
	order := func(doc string, parts ...string) {
		t.Helper()
		pos := 0
		for _, p := range parts {
			i := strings.Index(doc[pos:], p)
			if i < 0 {
				t.Fatalf("falta (o fuera de orden) %q en:\n%s", p, doc)
			}
			pos += i + len(p)
		}
	}
	order(email.HTML, "Tienes evaluaciones programadas para los próximos días",
		"Hoy, sábado 5 de diciembre", "Quiz A", "Quiz B",
		"Mañana, domingo 6 de diciembre", "Certamen A", "Certamen B",
		"Pasado mañana, lunes 7 de diciembre", "Informe A", "Informe B", emailFooter)
	order(email.Text, "Hoy, sábado 5 de diciembre:", "- Física: Quiz A", "- Química: Quiz B",
		"Mañana, domingo 6 de diciembre:", "- Cálculo: Certamen A", "- Álgebra: Certamen B",
		"Pasado mañana, lunes 7 de diciembre:", "- Redes: Informe A", "- Bases de Datos: Informe B")
	if n := strings.Count(email.HTML, ">Asignatura</td>"); n != 6 {
		t.Fatalf("tarjetas: %d, want 6", n)
	}
	if n := strings.Count(email.HTML, ">lunes 7 de diciembre</td>"); n != 2 {
		t.Fatalf("la fecha de pasado mañana va en cada tarjeta de esa sección: %d", n)
	}
}

// Secciones vacías se omiten: solo pasado mañana, y hoy + pasado mañana sin
// mañana. Sin evaluaciones no hay correo.
func TestReminderEmail_SeccionesVaciasSeOmiten(t *testing.T) {
	only, err := BuildReminderEmail("2026-12-05", []model.ReminderItem{
		{GradeID: "1", Name: "Informe", SubjectName: "Redes", Weight: 0.3, ScheduledDate: "2026-12-07", Kind: model.ReminderKindDayAfter},
	})
	if err != nil {
		t.Fatal(err)
	}
	if only.Subject != "Recordatorio: pasado mañana tienes 1 evaluación" ||
		!strings.Contains(only.HTML, "Pasado mañana tienes evaluaciones programadas") ||
		strings.Contains(only.Text, "Hoy,") || strings.Contains(only.Text, "\nMañana,") {
		t.Fatalf("solo pasado mañana:\n%s\n%s", only.Subject, only.Text)
	}
	mixed, err := BuildReminderEmail("2026-12-05", []model.ReminderItem{
		{GradeID: "1", Name: "Quiz", SubjectName: "Física", Weight: 0.1, ScheduledDate: "2026-12-05", Kind: model.ReminderKindToday},
		{GradeID: "2", Name: "Informe", SubjectName: "Redes", Weight: 0.3, ScheduledDate: "2026-12-07", Kind: model.ReminderKindDayAfter},
	})
	if err != nil {
		t.Fatal(err)
	}
	if mixed.Subject != "Recordatorio: tienes 1 evaluación hoy y 1 evaluación pasado mañana" ||
		strings.Contains(mixed.Text, "\nMañana,") || !strings.Contains(mixed.Text, "Pasado mañana, lunes 7 de diciembre:") {
		t.Fatalf("hoy + pasado mañana:\n%s\n%s", mixed.Subject, mixed.Text)
	}
	if _, err := BuildReminderEmail("2026-12-05", nil); err == nil {
		t.Fatal("sin evaluaciones no se arma correo")
	}
	if _, err := BuildReminderEmail("2026-12-05", []model.ReminderItem{{GradeID: "x", Kind: "otro"}}); err == nil {
		t.Fatal("un tipo desconocido es un error")
	}
}
