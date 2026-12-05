package service

import (
	"fmt"
	"html"
	"math"
	"strings"
	"time"

	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/model"
)

var (
	reminderWeekdays = [...]string{"domingo", "lunes", "martes", "miércoles", "jueves", "viernes", "sábado"}
	reminderMonths   = [...]string{"enero", "febrero", "marzo", "abril", "mayo", "junio", "julio",
		"agosto", "septiembre", "octubre", "noviembre", "diciembre"}
)

// ReminderEmail es el contenido del resumen (asunto, texto y HTML).
type ReminderEmail struct {
	Subject string
	Text    string
	HTML    string
}

// formatReminderDate: "2026-12-05" -> "viernes 5 de diciembre".
func formatReminderDate(isoDate string) string {
	d, err := time.Parse("2006-01-02", isoDate)
	if err != nil {
		return isoDate
	}
	return fmt.Sprintf("%s %d de %s", reminderWeekdays[d.Weekday()], d.Day(), reminderMonths[d.Month()-1])
}

// reminderItemLabel: "Laboratorios › Lab 3" para subnotas, "Prueba 1" si no.
func reminderItemLabel(it model.ReminderItem) string {
	if it.ParentName != nil && strings.TrimSpace(*it.ParentName) != "" {
		return strings.TrimSpace(*it.ParentName) + " › " + it.Name
	}
	return it.Name
}

// reminderItemDetail: "(examen final, 30 %)", "(30 %)" o "".
func reminderItemDetail(it model.ReminderItem) string {
	var parts []string
	if it.IsFinalExam {
		parts = append(parts, "examen final")
	}
	if it.Weight > 0 {
		parts = append(parts, fmt.Sprintf("%s %%", formatReminderPercent(it.Weight*100)))
	}
	if len(parts) == 0 {
		return ""
	}
	return "(" + strings.Join(parts, ", ") + ")"
}

// formatReminderPercent: 30 -> "30", 12.5 -> "12,5" (coma decimal chilena).
func formatReminderPercent(v float64) string {
	v = math.Round(v*10) / 10
	if v == math.Trunc(v) {
		return fmt.Sprintf("%.0f", v)
	}
	return strings.Replace(fmt.Sprintf("%.1f", v), ".", ",", 1)
}

// BuildReminderEmail arma el resumen de las evaluaciones de evaluationDate.
// Todo dato del usuario se escapa en el HTML.
func BuildReminderEmail(evaluationDate string, items []model.ReminderItem) ReminderEmail {
	day := formatReminderDate(evaluationDate)
	n := len(items)
	subject := "Recordatorio: mañana tienes 1 evaluación"
	intro := fmt.Sprintf("Mañana, %s, tienes esta evaluación:", day)
	if n != 1 {
		subject = fmt.Sprintf("Recordatorio: mañana tienes %d evaluaciones", n)
		intro = fmt.Sprintf("Mañana, %s, tienes estas evaluaciones:", day)
	}
	const footer = "Recibes este correo porque tienes activados los recordatorios de evaluaciones de Sigma Academy."

	var text strings.Builder
	text.WriteString("Hola,\n\n" + intro + "\n\n")
	var rows strings.Builder
	for _, it := range items {
		line := "- " + it.SubjectName + ": " + reminderItemLabel(it)
		if detail := reminderItemDetail(it); detail != "" {
			line += " " + detail
		}
		text.WriteString(line + "\n")
		rows.WriteString(`<tr><td style="padding:10px 12px;border-bottom:2px solid #111;font-weight:700">` +
			html.EscapeString(it.SubjectName) + `</td><td style="padding:10px 12px;border-bottom:2px solid #111">` +
			html.EscapeString(reminderItemLabel(it)))
		if detail := reminderItemDetail(it); detail != "" {
			rows.WriteString(` <span style="color:#555">` + html.EscapeString(detail) + `</span>`)
		}
		rows.WriteString("</td></tr>")
	}
	text.WriteString("\n¡Mucho éxito!\nSigma Academy\n\n" + footer + "\n")

	htmlBody := `<!DOCTYPE html><html lang="es"><body style="margin:0;padding:24px;background:#fdf6e3;font-family:Arial,Helvetica,sans-serif;color:#111">` +
		`<div style="max-width:560px;margin:0 auto;background:#fff;border:3px solid #111;box-shadow:6px 6px 0 #111;padding:24px">` +
		`<h1 style="margin:0 0 12px;font-size:22px">Evaluaciones de mañana</h1>` +
		`<p style="margin:0 0 16px;font-size:15px">` + html.EscapeString(intro) + `</p>` +
		`<table role="presentation" style="width:100%;border-collapse:collapse;border:2px solid #111;font-size:14px">` + rows.String() + `</table>` +
		`<p style="margin:20px 0 0;font-size:15px;font-weight:700">¡Mucho éxito!</p>` +
		`<p style="margin:16px 0 0;font-size:12px;color:#555">` + html.EscapeString(footer) + `</p>` +
		`</div></body></html>`

	return ReminderEmail{Subject: subject, Text: text.String(), HTML: htmlBody}
}
