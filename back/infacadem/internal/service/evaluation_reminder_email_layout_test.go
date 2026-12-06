package service

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/model"
)

// authEmailSource es el código de las plantillas oficiales de Auth
// (confirmación de cuenta y recuperación de contraseña).
func authEmailSource(t *testing.T) string {
	t.Helper()
	src, err := os.ReadFile(filepath.Join("..", "..", "..", "auth", "internal", "service", "email_templates.go"))
	if err != nil {
		t.Skipf("plantillas de Auth no disponibles: %v", err)
	}
	return strings.ReplaceAll(string(src), "\r\n", "\n")
}

// goFunc extrae el código de una función de nivel superior (hasta "\n}\n").
func goFunc(t *testing.T, src, signature string) string {
	t.Helper()
	i := strings.Index(src, signature)
	if i < 0 {
		t.Fatalf("no se encontró %q", signature)
	}
	j := strings.Index(src[i:], "\n}\n")
	if j < 0 {
		t.Fatalf("no se encontró el final de %q", signature)
	}
	return src[i : i+j+3]
}

// El recordatorio usa exactamente el mismo layout y los mismos componentes
// que los correos de Auth: si alguien cambia uno, esta prueba lo detecta.
func TestEmailLayout_CoincideConAuth(t *testing.T) {
	auth := authEmailSource(t)
	for name, frag := range map[string]string{
		"body":       emailBodyStyle,
		"exterior":   emailOuterTable,
		"tarjeta":    emailCardTable,
		"encabezado": emailHeaderCell,
		"marca":      emailHeaderBrand,
		"título":     emailHeaderTitle,
		"contenido":  emailContentCell,
		"pie":        emailFooter,
		"sitio":      emailSiteURL,
	} {
		if !strings.Contains(auth, frag) {
			t.Errorf("el fragmento %q ya no coincide con auth/internal/service/email_templates.go:\n%s", name, frag)
		}
	}
	src, err := os.ReadFile("email_layout.go")
	if err != nil {
		t.Fatal(err)
	}
	academic := strings.ReplaceAll(string(src), "\r\n", "\n")
	for _, sig := range []string{
		"func emailLayout(", "func emailHeading(", "func emailParagraph(",
		"func emailInstruction(", "func emailDetails(", "func emailNotice(",
	} {
		if goFunc(t, academic, sig) != goFunc(t, auth, sig) {
			t.Errorf("%s difiere de la versión de Auth", sig)
		}
	}
}

func reminderSample() []model.ReminderItem {
	parent := "Laboratorios"
	return []model.ReminderItem{
		{GradeID: "g1", Name: "Certamen 1", SubjectName: "Cálculo II", Weight: 0.3, ScheduledDate: "2026-12-06", Kind: model.ReminderKindTomorrow},
		{GradeID: "g2", Name: "Lab 3", SubjectName: "Física", ParentName: &parent, Weight: 0.125, ScheduledDate: "2026-12-06", Kind: model.ReminderKindTomorrow},
		{GradeID: "g3", Name: "Examen", SubjectName: "Introducción a la Programación Orientada a Objetos y Estructuras de Datos Avanzadas", IsFinalExam: true, Weight: 0.4, ScheduledDate: "2026-12-06", Kind: model.ReminderKindTomorrow},
	}
}

func TestReminderEmail_MismaEstructuraQueAuth(t *testing.T) {
	email, err := BuildReminderEmail("2026-12-05", reminderSample())
	if err != nil {
		t.Fatal(err)
	}
	if email.Subject != "Recordatorio: mañana tienes 3 evaluaciones" {
		t.Fatalf("asunto: %q", email.Subject)
	}
	// Estructura oficial completa y en orden: documento, preheader,
	// tarjeta, encabezado amarillo con la marca, contenido y pie negro.
	order := []string{
		"<!DOCTYPE html>", `<html lang="es">`, `<meta charset="UTF-8">`,
		`<meta name="viewport" content="width=device-width, initial-scale=1.0">`,
		`<title>Recordatorio de evaluaciones</title>`,
		`<body style="` + emailBodyStyle + `">`,
		">Mañana tienes 3 evaluaciones.</div>",
		emailOuterTable, emailCardTable, emailHeaderCell, emailHeaderBrand,
		emailHeaderTitle + "Recordatorio de evaluaciones</div>",
		emailContentCell, "Mañana tienes evaluaciones programadas",
		emailFooter, "</html>",
	}
	pos := 0
	for _, want := range order {
		i := strings.Index(email.HTML[pos:], want)
		if i < 0 {
			t.Fatalf("falta (o está fuera de orden) %q en el HTML:\n%s", want, email.HTML)
		}
		pos += i + len(want)
	}
	// Mismo HTML que produciría el layout oficial con este contenido: no
	// hay estilos propios fuera de los componentes compartidos.
	if !strings.HasPrefix(email.HTML, "<!DOCTYPE html>\n<html lang=\"es\">") ||
		strings.Contains(email.HTML, "<style") || strings.Contains(email.HTML, "box-shadow") ||
		strings.Contains(email.HTML, "#fdf6e3") {
		t.Fatalf("el HTML no debe tener estilos fuera del layout oficial:\n%s", email.HTML)
	}
}

func TestReminderEmail_ContenidoVariasEvaluaciones(t *testing.T) {
	email, err := BuildReminderEmail("2026-12-05", reminderSample())
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{
		// Sección y cada evaluación como tabla de detalles oficial.
		"Mañana, domingo 6 de diciembre",
		">Asignatura</td>", ">Cálculo II</td>", ">Certamen 1</td>", ">30 %</td>",
		">Física</td>", ">Laboratorios › Lab 3</td>", ">12,5 %</td>",
		">Examen final</td>", ">40 %</td>",
		// Tipo en todas las tarjetas.
		">Tipo</td>", ">Evaluación</td>", ">Parte de «Laboratorios»</td>",
		">Fecha</td>", ">domingo 6 de diciembre</td>",
		// Nombre largo completo, sin cortar.
		">Introducción a la Programación Orientada a Objetos y Estructuras de Datos Avanzadas</td>",
		// Cierre y motivo del envío, con el bloque de nota oficial.
		"¡Mucho éxito!",
		"Recibes este correo porque tienes activados los recordatorios de evaluaciones",
		"Mi Perfil, en «Recordatorios de evaluaciones»",
	} {
		if !strings.Contains(email.HTML, want) {
			t.Errorf("falta %q en el HTML", want)
		}
	}
	if n := strings.Count(email.HTML, ">Asignatura</td>"); n != 3 {
		t.Errorf("tarjetas de evaluación: %d, want 3", n)
	}
	if n := strings.Count(email.HTML, ">Tipo</td>"); n != 3 {
		t.Errorf("filas Tipo: %d, want 3", n)
	}
	// UTF-8 real (no entidades numéricas para los acentos).
	if strings.Contains(email.HTML, "&#") {
		t.Errorf("los acentos deben ir en UTF-8, no como entidades")
	}
	// Texto plano: mismas líneas de siempre y pie de Auth.
	for _, want := range []string{
		"Mañana, domingo 6 de diciembre:",
		"- Cálculo II: Certamen 1 (30 %)",
		"- Física: Laboratorios › Lab 3 (12,5 %)",
		"(examen final, 40 %)",
		"\n--\nSigma Academy\n" + emailSiteURL + "\n",
		"No respondas a este mensaje.",
	} {
		if !strings.Contains(email.Text, want) {
			t.Errorf("falta %q en el texto:\n%s", want, email.Text)
		}
	}
}

func TestReminderEmail_EscapaDatosDelUsuario(t *testing.T) {
	email, err := BuildReminderEmail("2026-12-05", []model.ReminderItem{{
		GradeID: "g1", Name: `<script>alert("x")</script>`, SubjectName: "Redes & Datos",
		Weight: 0.5, ScheduledDate: "2026-12-05", Kind: model.ReminderKindToday,
	}})
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(email.HTML, "<script>") ||
		!strings.Contains(email.HTML, "Redes &amp; Datos") ||
		!strings.Contains(email.HTML, "&lt;script&gt;") {
		t.Fatalf("datos sin escapar:\n%s", email.HTML)
	}
	// Solo de hoy: nunca menciona "mañana".
	if strings.Contains(strings.ToLower(email.HTML+email.Text+email.Subject), "mañana") {
		t.Fatalf("un resumen solo de hoy no debe decir mañana")
	}
	if !strings.Contains(email.HTML, "Hoy tienes evaluaciones programadas") {
		t.Fatalf("encabezado de hoy:\n%s", email.HTML)
	}
}

// Cada evaluación dice cuánto falta (no solo el título de su sección),
// calculado desde su fecha y el día local de envío.
func TestReminderEmail_CuantoFaltaPorEvaluacion(t *testing.T) {
	items := []model.ReminderItem{
		{GradeID: "1", Name: "Quiz", SubjectName: "Física", Weight: 0.1, ScheduledDate: "2026-12-05", Kind: model.ReminderKindToday},
		{GradeID: "2", Name: "Certamen", SubjectName: "Cálculo", Weight: 0.3, ScheduledDate: "2026-12-06", Kind: model.ReminderKindTomorrow},
		{GradeID: "3", Name: "Informe", SubjectName: "Redes", Weight: 0.2, ScheduledDate: "2026-12-07", Kind: model.ReminderKindDayAfter},
	}
	email, err := BuildReminderEmail("2026-12-05", items)
	if err != nil {
		t.Fatal(err)
	}
	if n := strings.Count(email.HTML, ">Cuándo</td>"); n != 3 {
		t.Fatalf("una fila Cuándo por evaluación: %d", n)
	}
	// Dentro de cada tarjeta: Fecha → Cuándo → Tipo, con el valor correcto.
	for _, want := range []string{"Hoy", "Mañana (en 1 día)", "Pasado mañana (en 2 días)"} {
		i := strings.Index(email.HTML, ">Cuándo</td>")
		if i < 0 {
			t.Fatalf("falta Cuándo para %q", want)
		}
		card := email.HTML[strings.LastIndex(email.HTML[:i], ">Fecha</td>"):]
		card = card[:strings.Index(card, ">Tipo</td>")]
		if !strings.Contains(card, ">"+want+"</td>") {
			t.Fatalf("la tarjeta debe decir %q:\n%s", want, card)
		}
		email.HTML = email.HTML[i+len(">Cuándo</td>"):]
	}
	for _, want := range []string{
		"- Física: Quiz (10 %) — hoy\n",
		"- Cálculo: Certamen (30 %) — mañana, en 1 día\n",
		"- Redes: Informe (20 %) — pasado mañana, en 2 días\n",
	} {
		if !strings.Contains(email.Text, want) {
			t.Fatalf("falta %q en el texto:\n%s", want, email.Text)
		}
	}
}

// El valor depende del día de envío: la misma evaluación (martes 8) es
// "Pasado mañana" el domingo 6, "Mañana" el lunes 7 y "Hoy" el martes 8.
// También alrededor de los cambios de horario de Chile.
func TestReminderEmail_CuantoFaltaEsDinamico(t *testing.T) {
	cases := []struct {
		send, date, kind, want string
	}{
		{"2026-12-06", "2026-12-08", model.ReminderKindDayAfter, "Pasado mañana (en 2 días)"},
		{"2026-12-07", "2026-12-08", model.ReminderKindTomorrow, "Mañana (en 1 día)"},
		{"2026-12-08", "2026-12-08", model.ReminderKindToday, "Hoy"},
		{"2026-04-04", "2026-04-06", model.ReminderKindDayAfter, "Pasado mañana (en 2 días)"}, // fin del horario de verano
		{"2026-09-05", "2026-09-06", model.ReminderKindTomorrow, "Mañana (en 1 día)"},         // inicio del horario de verano
		{"2026-12-31", "2027-01-02", model.ReminderKindDayAfter, "Pasado mañana (en 2 días)"}, // cambio de año
	}
	for _, tc := range cases {
		email, err := BuildReminderEmail(tc.send, []model.ReminderItem{
			{GradeID: "x", Name: "Certamen", SubjectName: "Cálculo", Weight: 0.3, ScheduledDate: tc.date, Kind: tc.kind},
		})
		if err != nil {
			t.Fatal(err)
		}
		if !strings.Contains(email.HTML, ">Cuándo</td>") || !strings.Contains(email.HTML, ">"+tc.want+"</td>") {
			t.Fatalf("envío %s, evaluación %s: falta %q", tc.send, tc.date, tc.want)
		}
	}
	for _, tc := range []struct {
		send, date string
		ok         bool
		card       string
	}{
		{"2026-12-05", "2026-12-10", true, "En 5 días"},
		{"2026-12-05", "2026-12-04", false, ""}, // ya pasó: sin fila
		{"2026-12-05", "", false, ""},           // sin fecha: sin fila
		{"no-es-fecha", "2026-12-05", false, ""},
	} {
		card, _, ok := reminderCountdown(tc.send, tc.date)
		if ok != tc.ok || card != tc.card {
			t.Fatalf("reminderCountdown(%q, %q) = %q %v", tc.send, tc.date, card, ok)
		}
	}
}
