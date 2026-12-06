package service

import (
	"errors"
	"fmt"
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

// reminderCountdown dice cuánto falta para una evaluación, calculado como la
// diferencia entre su fecha (scheduledDate) y el día local de envío
// (sendDate, ambos fechas civiles de Chile). La resta se hace en UTC, donde
// cada día dura 24 h, así que los cambios de horario no la afectan.
// Devuelve el texto para la tarjeta HTML ("Mañana (en 1 día)") y para el
// texto plano ("mañana, en 1 día"); ok=false si las fechas no son válidas o
// la evaluación ya pasó.
func reminderCountdown(sendDate, scheduledDate string) (card, plain string, ok bool) {
	from, err1 := time.Parse(isoDate, sendDate)
	to, err2 := time.Parse(isoDate, scheduledDate)
	if err1 != nil || err2 != nil {
		return "", "", false
	}
	days := int(to.Sub(from).Hours() / 24)
	switch {
	case days < 0:
		return "", "", false
	case days == 0:
		return "Hoy", "hoy", true
	case days == 1:
		return "Mañana (en 1 día)", "mañana, en 1 día", true
	case days == 2:
		return "Pasado mañana (en 2 días)", "pasado mañana, en 2 días", true
	default:
		return fmt.Sprintf("En %d días", days), fmt.Sprintf("en %d días", days), true
	}
}

// reminderItemKind: tipo de la evaluación según el modelo (sin inventar
// categorías): examen final, parte de una nota subdividida o evaluación.
func reminderItemKind(it model.ReminderItem) string {
	switch {
	case it.IsFinalExam:
		return "Examen final"
	case it.ParentName != nil && strings.TrimSpace(*it.ParentName) != "":
		return "Parte de «" + strings.TrimSpace(*it.ParentName) + "»"
	default:
		return "Evaluación"
	}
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
	title string // "Hoy" | "Mañana" | "Pasado mañana"
	date  string // yyyy-MM-dd
	items []model.ReminderItem
}

// BuildReminderEmail arma el resumen enviado el día sendDate (yyyy-MM-dd).
// Cada ítem trae su tipo explícito: today (ese mismo día), tomorrow o
// day_after (pasado mañana). El correo agrupa por fecha en ese orden y
// omite las secciones vacías; las evaluaciones de hoy nunca se describen
// como "mañana". Todo dato del usuario se escapa en el HTML.
func BuildReminderEmail(sendDate string, items []model.ReminderItem) (ReminderEmail, error) {
	tomorrow, err := addCivilDays(sendDate, 1)
	if err != nil {
		return ReminderEmail{}, err
	}
	dayAfter, err := addCivilDays(sendDate, 2)
	if err != nil {
		return ReminderEmail{}, err
	}
	today := reminderSection{title: "Hoy", date: sendDate}
	next := reminderSection{title: "Mañana", date: tomorrow}
	after := reminderSection{title: "Pasado mañana", date: dayAfter}
	for _, it := range items {
		switch it.Kind {
		case model.ReminderKindToday:
			today.items = append(today.items, it)
		case model.ReminderKindTomorrow:
			next.items = append(next.items, it)
		case model.ReminderKindDayAfter:
			after.items = append(after.items, it)
		default:
			return ReminderEmail{}, fmt.Errorf("tipo de recordatorio desconocido %q", it.Kind)
		}
	}
	var sections []reminderSection
	for _, sec := range []reminderSection{today, next, after} {
		if len(sec.items) > 0 {
			sections = append(sections, sec)
		}
	}
	if len(sections) == 0 {
		return ReminderEmail{}, errors.New("resumen sin evaluaciones")
	}

	// Encabezado y resumen según qué días incluye. Un resumen solo de hoy
	// nunca menciona "mañana" (ni en el asunto ni en el HTML).
	var subject, heading, preheader string
	switch {
	case len(after.items) > 0 && len(sections) > 1:
		// Varias fechas incluyendo pasado mañana: "1 evaluación hoy, 2
		// evaluaciones mañana y 1 evaluación pasado mañana".
		var parts []string
		for _, sec := range sections {
			parts = append(parts, evaluationsWord(len(sec.items))+" "+strings.ToLower(sec.title))
		}
		summary := strings.Join(parts[:len(parts)-1], ", ") + " y " + parts[len(parts)-1]
		subject = "Recordatorio: tienes " + summary
		heading = "Tienes evaluaciones programadas para los próximos días"
		preheader = "Tienes " + summary + "."
	case len(after.items) > 0:
		subject = "Recordatorio: pasado mañana tienes " + evaluationsWord(len(after.items))
		heading = "Pasado mañana tienes evaluaciones programadas"
		preheader = "Pasado mañana tienes " + evaluationsWord(len(after.items)) + "."
	case len(today.items) > 0 && len(next.items) > 0:
		subject = fmt.Sprintf("Recordatorio: tienes %s hoy y %s mañana", evaluationsWord(len(today.items)), evaluationsWord(len(next.items)))
		heading = "Hoy y mañana tienes evaluaciones programadas"
		preheader = fmt.Sprintf("Hoy tienes %s y mañana %s.", evaluationsWord(len(today.items)), evaluationsWord(len(next.items)))
	case len(today.items) > 0:
		subject = "Recordatorio: hoy tienes " + evaluationsWord(len(today.items))
		heading = "Hoy tienes evaluaciones programadas"
		preheader = "Hoy tienes " + evaluationsWord(len(today.items)) + "."
	default:
		subject = "Recordatorio: mañana tienes " + evaluationsWord(len(next.items))
		heading = "Mañana tienes evaluaciones programadas"
		preheader = "Mañana tienes " + evaluationsWord(len(next.items)) + "."
	}
	const (
		closing = "¡Mucho éxito! Puedes revisar el detalle en el horario y en el calendario de tus ramos en Sigma Academy."
		why     = "Recibes este correo porque tienes activados los recordatorios de evaluaciones de Sigma Academy. Puedes desactivarlos cuando quieras en Mi Perfil, en «Recordatorios de evaluaciones»."
	)

	// Texto plano (multipart/alternative): mismas líneas de siempre y el
	// pie de los correos de Auth.
	var text strings.Builder
	text.WriteString("Hola,\n")
	for _, sec := range sections {
		text.WriteString("\n" + fmt.Sprintf("%s, %s:", sec.title, formatReminderDate(sec.date)) + "\n\n")
		for _, it := range sec.items {
			line := "- " + it.SubjectName + ": " + reminderItemLabel(it)
			if detail := reminderItemDetail(it); detail != "" {
				line += " " + detail
			}
			// Cuánto falta, calculado desde la fecha de la evaluación.
			if _, plain, ok := reminderCountdown(sendDate, it.ScheduledDate); ok {
				line += " — " + plain
			}
			text.WriteString(line + "\n")
		}
	}
	text.WriteString("\n" + closing + "\n\n" + why + "\n")
	text.WriteString("\n--\nSigma Academy\n" + emailSiteURL + "\nEste correo se generó automáticamente. No respondas a este mensaje.\n")

	// HTML: layout y componentes oficiales (email_layout.go, copia de Auth).
	// Cada evaluación es una tabla de detalles como la de los correos de
	// confirmación y recuperación.
	var c strings.Builder
	c.WriteString(emailHeading(heading))
	c.WriteString(emailParagraph("Este es el resumen de las evaluaciones que tienes registradas en tu calendario de Sigma Academy."))
	for _, sec := range sections {
		c.WriteString(emailInstruction(fmt.Sprintf("%s, %s", sec.title, formatReminderDate(sec.date))))
		for _, it := range sec.items {
			rows := [][2]string{
				{"Asignatura", it.SubjectName},
				{"Evaluación", reminderItemLabel(it)},
				{"Fecha", formatReminderDate(sec.date)},
			}
			// Cuánto falta para ESTA evaluación (no solo el título de la
			// sección): diferencia entre su fecha y el día de envío.
			if card, _, ok := reminderCountdown(sendDate, it.ScheduledDate); ok {
				rows = append(rows, [2]string{"Cuándo", card})
			}
			rows = append(rows, [2]string{"Tipo", reminderItemKind(it)})
			if it.Weight > 0 {
				rows = append(rows, [2]string{"Ponderación", formatReminderPercent(it.Weight*100) + " %"})
			}
			c.WriteString(emailDetails(rows))
		}
	}
	c.WriteString(emailParagraph(closing))
	c.WriteString(emailNotice(why))
	htmlBody := emailLayout("Recordatorio de evaluaciones", preheader, c.String())

	return ReminderEmail{Subject: subject, Text: text.String(), HTML: htmlBody}, nil
}
