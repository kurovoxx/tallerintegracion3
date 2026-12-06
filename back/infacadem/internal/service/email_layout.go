package service

import (
	"html"
	"strings"
)

// Layout de los correos de Sigma Academy, COPIADO TAL CUAL de Auth
// (back/auth/internal/service/email_templates.go: confirmación de cuenta y
// recuperación de contraseña), que a su vez es el del aviso de reuniones de
// Social. Academic es un módulo Go independiente (su propio contexto Docker)
// y no puede importar el paquete de Auth; por eso se sigue el mismo patrón
// que Auth usa con Social: los fragmentos se copian sin cambios y
// TestEmailLayout_CoincideConAuth comprueba que sigan idénticos. Cualquier
// cambio visual se hace primero en Auth y luego se copia aquí.
//
// Solo tablas y estilos inline (Gmail, Outlook, móviles), sin CSS externo,
// sin JavaScript ni imágenes; el HTML siempre va con su versión de texto.

const (
	// Fragmentos idénticos a los del correo de reuniones (ver test).
	emailBodyStyle   = `margin:0;padding:0;background:#F5F0E8;font-family:Arial,Helvetica,sans-serif;color:#1A1A1A;`
	emailOuterTable  = `<table role="presentation" width="100%" cellspacing="0" cellpadding="0" border="0" style="background:#F5F0E8;padding:24px 12px;">`
	emailCardTable   = `<table role="presentation" width="600" cellspacing="0" cellpadding="0" border="0" style="width:100%;max-width:600px;background:#FFFFFF;border:2px solid #1A1A1A;">`
	emailHeaderCell  = `<tr><td style="background:#FFCC00;border-bottom:2px solid #1A1A1A;padding:18px 24px;">`
	emailHeaderBrand = `<div style="font-size:11px;font-weight:bold;letter-spacing:2px;text-transform:uppercase;color:#1A1A1A;">Sigma Academy</div>`
	emailHeaderTitle = `<div style="font-size:24px;font-weight:900;line-height:1.2;margin-top:4px;color:#1A1A1A;">`
	emailContentCell = `<tr><td style="padding:24px;">`
	emailFooter      = `<tr><td style="background:#1A1A1A;border-top:4px solid #FFCC00;padding:20px 24px;">
<div style="font-size:14px;font-weight:900;letter-spacing:2px;text-transform:uppercase;color:#FFCC00;">Sigma Academy</div>
<div style="font-size:12px;line-height:1.6;color:#F5F0E8;margin-top:6px;">Organiza tus grupos, tareas y reuniones en un solo lugar.</div>
<a href="https://ti3-brojas.dev.censei.cl" style="display:inline-block;margin-top:10px;font-size:12px;font-weight:bold;color:#FFCC00;text-decoration:none;">ti3-brojas.dev.censei.cl</a>
<div style="font-size:10px;line-height:1.5;color:#A6A6A6;margin-top:12px;">Este correo se generó automáticamente. No respondas a este mensaje.</div>
</td></tr>`

	emailSiteURL = "https://ti3-brojas.dev.censei.cl"
)

func emailLayout(headerTitle, preheader, contentHTML string) string {
	esc := html.EscapeString(headerTitle)
	return `<!DOCTYPE html>
<html lang="es">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<meta name="color-scheme" content="light only">
<title>` + esc + `</title>
</head>
<body style="` + emailBodyStyle + `">
<div style="display:none;max-height:0;overflow:hidden;opacity:0;color:#F5F0E8;font-size:1px;line-height:1px;">` + html.EscapeString(preheader) + `</div>
` + emailOuterTable + `
<tr><td align="center">
` + emailCardTable + `
` + emailHeaderCell + `
` + emailHeaderBrand + `
` + emailHeaderTitle + esc + `</div>
</td></tr>
` + emailContentCell + `
` + contentHTML + `
</td></tr>
` + emailFooter + `
</table>
</td></tr>
</table>
</body>
</html>`
}

func emailHeading(text string) string {
	return `<div style="font-size:20px;font-weight:900;line-height:1.3;color:#1A1A1A;">` + html.EscapeString(text) + `</div>`
}

func emailParagraph(text string) string {
	return `<p style="margin:10px 0 0;font-size:14px;line-height:1.6;color:#555555;">` + html.EscapeString(text) + `</p>`
}

// emailInstruction es el paso que debe seguir el usuario. La oración completa
// va en negrita con un único formato (font-weight en el párrafo, sin <strong>
// parcial): partirla dejaba las primeras palabras en negrita y el resto no.
func emailInstruction(sentence string) string {
	return `<p style="margin:18px 0 0;font-size:15px;font-weight:bold;line-height:1.6;color:#1A1A1A;">` +
		html.EscapeString(sentence) + `</p>`
}

// emailDetails es la tabla de etiquetas/valores (mismo estilo que detailRow
// del correo de reuniones).
func emailDetails(rows [][2]string) string {
	var b strings.Builder
	b.WriteString(`<table role="presentation" width="100%" cellspacing="0" cellpadding="0" border="0" style="margin-top:22px;border-top:1px solid #E5E0D8;">`)
	for _, r := range rows {
		b.WriteString(`<tr>` +
			`<td style="padding:10px 12px 10px 0;border-bottom:1px solid #E5E0D8;font-size:11px;font-weight:bold;letter-spacing:1px;text-transform:uppercase;color:#555555;vertical-align:top;width:90px;">` + html.EscapeString(r[0]) + `</td>` +
			`<td style="padding:10px 0;border-bottom:1px solid #E5E0D8;font-size:14px;line-height:1.5;color:#1A1A1A;">` + html.EscapeString(r[1]) + `</td>` +
			`</tr>`)
	}
	b.WriteString(`</table>`)
	return b.String()
}

// emailNotice es una nota lateral (mismo bloque que la descripción de la
// reunión, con borde amarillo).
func emailNotice(text string) string {
	return `<div style="margin-top:20px;padding:14px 16px;background:#F5F0E8;border-left:4px solid #FFCC00;font-size:13px;line-height:1.6;color:#1A1A1A;">` +
		html.EscapeString(text) + `</div>`
}
