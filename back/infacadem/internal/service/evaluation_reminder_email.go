package service

import (
	"errors"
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

// formatReminderDate: "2026-12-05" -> "sábado 5 de diciembre".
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

func evaluationsWord(n int) string {
	if n == 1 {
		return "1 evaluación"
	}
	return fmt.Sprintf("%d evaluaciones", n)
}

// reminderSection es un bloque del correo: "Hoy, ..." o "Mañana, ...".
type reminderSection struct {
	title string // "Hoy" | "Mañana"
	date  string // yyyy-MM-dd
	items []model.ReminderItem
}

// BuildReminderEmail arma el resumen enviado el día sendDate (yyyy-MM-dd).
// Cada ítem trae su tipo explícito: today (la evaluación es ese mismo día,
// p. ej. agregada después del corte de las 22:00 del día anterior) o
// tomorrow. Las evaluaciones de hoy van primero y nunca se describen como
// "mañana". Todo dato del usuario se escapa en el HTML.
func BuildReminderEmail(sendDate string, items []model.ReminderItem) (ReminderEmail, error) {
	tomorrow, err := addCivilDays(sendDate, 1)
	if err != nil {
		return ReminderEmail{}, err
	}
	today := reminderSection{title: "Hoy", date: sendDate}
	next := reminderSection{title: "Mañana", date: tomorrow}
	for _, it := range items {
		switch it.Kind {
		case model.ReminderKindToday:
			today.items = append(today.items, it)
		case model.ReminderKindTomorrow:
			next.items = append(next.items, it)
		default:
			return ReminderEmail{}, fmt.Errorf("tipo de recordatorio desconocido %q", it.Kind)
		}
	}
	var sections []reminderSection
	for _, sec := range []reminderSection{today, next} {
		if len(sec.items) > 0 {
			sections = append(sections, sec)
		}
	}
	if len(sections) == 0 {
		return ReminderEmail{}, errors.New("resumen sin evaluaciones")
	}

	var subject, heading string
	switch {
	case len(today.items) > 0 && len(next.items) > 0:
		subject = fmt.Sprintf("Recordatorio: tienes %s hoy y %s mañana", evaluationsWord(len(today.items)), evaluationsWord(len(next.items)))
		heading = "Evaluaciones de hoy y mañana"
	case len(today.items) > 0:
		subject = "Recordatorio: hoy tienes " + evaluationsWord(len(today.items))
		heading = "Evaluaciones de hoy"
	default:
		subject = "Recordatorio: mañana tienes " + evaluationsWord(len(next.items))
		heading = "Evaluaciones de mañana"
	}
	const footer = "Recibes este correo porque tienes activados los recordatorios de evaluaciones de Sigma Academy."

	var text, body strings.Builder
	text.WriteString("Hola,\n")
	for _, sec := range sections {
		intro := fmt.Sprintf("%s, %s:", sec.title, formatReminderDate(sec.date))
		text.WriteString("\n" + intro + "\n\n")
		body.WriteString(`<p style="margin:16px 0 8px;font-size:15px;font-weight:700">` + html.EscapeString(intro) + `</p>`)
		body.WriteString(`<table role="presentation" style="width:100%;border-collapse:collapse;border:2px solid #111;font-size:14px">`)
		for _, it := range sec.items {
			line := "- " + it.SubjectName + ": " + reminderItemLabel(it)
			detail := reminderItemDetail(it)
			if detail != "" {
				line += " " + detail
			}
			text.WriteString(line + "\n")
			body.WriteString(`<tr><td style="padding:10px 12px;border-bottom:2px solid #111;font-weight:700">` +
				html.EscapeString(it.SubjectName) + `</td><td style="padding:10px 12px;border-bottom:2px solid #111">` +
				html.EscapeString(reminderItemLabel(it)))
			if detail != "" {
				body.WriteString(` <span style="color:#555">` + html.EscapeString(detail) + `</span>`)
			}
			body.WriteString("</td></tr>")
		}
		body.WriteString("</table>")
	}
	text.WriteString("\n¡Mucho éxito!\nSigma Academy\n\n" + footer + "\n")

	htmlBody := `<!DOCTYPE html><html lang="es"><body style="margin:0;padding:24px;background:#fdf6e3;font-family:Arial,Helvetica,sans-serif;color:#111">` +
		`<div style="max-width:560px;margin:0 auto;background:#fff;border:3px solid #111;box-shadow:6px 6px 0 #111;padding:24px">` +
		`<h1 style="margin:0 0 4px;font-size:22px">` + html.EscapeString(heading) + `</h1>` +
		body.String() +
		`<p style="margin:20px 0 0;font-size:15px;font-weight:700">¡Mucho éxito!</p>` +
		`<p style="margin:16px 0 0;font-size:12px;color:#555">` + html.EscapeString(footer) + `</p>` +
		`</div></body></html>`

	return ReminderEmail{Subject: subject, Text: text.String(), HTML: htmlBody}, nil
}
