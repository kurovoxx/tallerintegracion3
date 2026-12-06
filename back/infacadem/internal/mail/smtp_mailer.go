// Package mail envía los correos de Academic (recordatorios de evaluaciones,
// 5_4_4) por SMTP.
//
// SMTPMailer es una copia de back/auth/internal/service/smtp_mailer.go
// (Sprint 3: confirmación de correo y recuperación de contraseña). Los
// servicios no se importan entre sí, así que el código compartido se copia
// (ver AGENTS.md). Diferencias con el original: API exportada Send(Message)
// y cabecera Message-ID opcional, para que cada resumen tenga un id estable
// entre reintentos. Mantener el resto alineado con Auth.
package mail

import (
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"mime"
	"mime/quotedprintable"
	"net"
	"net/mail"
	"net/smtp"
	"net/textproto"
	"strconv"
	"strings"
	"time"
)

const (
	SMTPTLSModeStartTLS = "starttls" // puerto 587: STARTTLS obligatorio
	SMTPTLSModeImplicit = "tls"      // puerto 465: TLS desde el primer byte

	defaultSMTPFromName = "Sigma Academy"
	defaultSMTPTimeout  = 10 * time.Second
)

// Message es un correo a un único destinatario. HTML vacío = text/plain.
// MessageID (opcional) va sin "<>": "id@dominio".
type Message struct {
	To        string
	Subject   string
	Text      string
	HTML      string
	MessageID string
}

// SMTPMailer envía correos transaccionales. Siempre cifra la conexión
// (STARTTLS o TLS implícito, TLS 1.2+) y autentica con PLAIN; las
// credenciales solo viven en el servidor (variables de entorno) y nunca
// aparecen en errores ni logs.
type SMTPMailer struct {
	Host     string
	Port     string
	Username string
	Password string
	From     string        // remitente; vacío = Username
	FromName string        // nombre visible; vacío = "Sigma Academy"
	TLSMode  string        // "starttls" (defecto) o "tls"
	Timeout  time.Duration // conexión + conversación completa; 0 = 10 s

	tlsConfig *tls.Config // solo pruebas: CA del servidor SMTP falso
}

// SMTPError describe en qué etapa falló un envío sin arrastrar el texto de
// la respuesta del servidor, que podría repetir direcciones o datos del
// mensaje. Code es el código SMTP (p. ej. 535) cuando el servidor respondió.
type SMTPError struct {
	Stage string
	Code  int
	err   error
}

func (e *SMTPError) Error() string {
	if e.Code > 0 {
		return fmt.Sprintf("smtp %s failed (code %d)", e.Stage, e.Code)
	}
	return "smtp " + e.Stage + " failed"
}

func (e *SMTPError) Unwrap() error { return e.err }

// Permanent indica un rechazo definitivo del servidor (5xx) o un mensaje
// imposible de enviar (dirección inválida): reintentar no sirve.
func (e *SMTPError) Permanent() bool {
	return e.Stage == "address" || (e.Stage == "rcpt" && e.Code >= 500)
}

func smtpFailure(stage string, err error) error {
	se := &SMTPError{Stage: stage, err: err}
	var tp *textproto.Error
	if errors.As(err, &tp) {
		se.Code = tp.Code
	}
	return se
}

// Ready indica si hay configuración completa y válida para enviar.
func (m *SMTPMailer) Ready() bool {
	return m != nil && m.Host != "" && m.Port != "" && m.Username != "" && m.Password != "" && m.Validate() == nil
}

// Validate comprueba el formato de la configuración. Los mensajes nombran el
// campo, nunca su valor, para poder registrarlos sin exponer nada.
func (m *SMTPMailer) Validate() error {
	if strings.TrimSpace(m.Host) == "" || strings.ContainsAny(m.Host, " \r\n/") {
		return errors.New("SMTP_HOST inválido")
	}
	port, err := strconv.Atoi(m.Port)
	if err != nil || port < 1 || port > 65535 {
		return errors.New("SMTP_PORT inválido")
	}
	switch m.tlsMode() {
	case SMTPTLSModeStartTLS, SMTPTLSModeImplicit:
	default:
		return errors.New("SMTP_TLS_MODE debe ser starttls o tls")
	}
	if strings.ContainsAny(m.Username, "\r\n") {
		return errors.New("SMTP_USERNAME inválido")
	}
	if _, err := parseBareAddress(m.from()); err != nil {
		return errors.New("SMTP_FROM inválido")
	}
	if strings.ContainsAny(m.FromName, "\r\n") {
		return errors.New("SMTP_FROM_NAME inválido")
	}
	return nil
}

func (m *SMTPMailer) tlsMode() string {
	mode := strings.ToLower(strings.TrimSpace(m.TLSMode))
	if mode == "" {
		return SMTPTLSModeStartTLS
	}
	return mode
}

func (m *SMTPMailer) from() string {
	if m.From != "" {
		return m.From
	}
	return m.Username
}

func (m *SMTPMailer) fromName() string {
	if m.FromName != "" {
		return m.FromName
	}
	return defaultSMTPFromName
}

// FromDomain es el dominio del remitente, para armar Message-ID propios.
func (m *SMTPMailer) FromDomain() string {
	from := m.from()
	if i := strings.LastIndex(from, "@"); i >= 0 && i < len(from)-1 {
		return from[i+1:]
	}
	return "sigma-academy.local"
}

// parseBareAddress acepta solo una dirección simple (sin nombre visible ni
// saltos de línea) para usarla en MAIL FROM/RCPT TO y cabeceras.
func parseBareAddress(address string) (string, error) {
	if address == "" || strings.ContainsAny(address, "\r\n<>") {
		return "", errors.New("invalid address")
	}
	parsed, err := mail.ParseAddress(address)
	if err != nil || parsed.Name != "" || parsed.Address != address {
		return "", errors.New("invalid address")
	}
	return parsed.Address, nil
}

// validMessageID acepta "parte@dominio" sin espacios, saltos ni "<>".
func validMessageID(id string) bool {
	if id == "" || strings.ContainsAny(id, " \t\r\n<>") {
		return false
	}
	at := strings.Index(id, "@")
	return at > 0 && at < len(id)-1 && strings.Count(id, "@") == 1
}

// Send entrega un correo UTF-8 a un único destinatario. Con HTML vacío es
// text/plain; si no, multipart/alternative con el texto primero (los
// clientes muestran la última parte que soportan, normalmente el HTML).
func (m *SMTPMailer) Send(ctx context.Context, msg Message) error {
	if !m.Ready() {
		return &SMTPError{Stage: "config"}
	}
	to, err := parseBareAddress(msg.To)
	if err != nil {
		return &SMTPError{Stage: "address", err: err}
	}
	if msg.MessageID != "" && !validMessageID(msg.MessageID) {
		return &SMTPError{Stage: "address", err: errors.New("invalid message id")}
	}
	from := m.from()
	timeout := m.Timeout
	if timeout <= 0 {
		timeout = defaultSMTPTimeout
	}
	ctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()

	conn, err := (&net.Dialer{}).DialContext(ctx, "tcp", net.JoinHostPort(m.Host, m.Port))
	if err != nil {
		return smtpFailure("dial", err)
	}
	defer conn.Close()
	deadline, _ := ctx.Deadline()
	if err := conn.SetDeadline(deadline); err != nil {
		return smtpFailure("dial", err)
	}
	stop := context.AfterFunc(ctx, func() { conn.Close() })
	defer stop()

	tlsCfg := &tls.Config{ServerName: m.Host, MinVersion: tls.VersionTLS12}
	if m.tlsConfig != nil {
		tlsCfg = m.tlsConfig.Clone()
	}
	if m.tlsMode() == SMTPTLSModeImplicit {
		tlsConn := tls.Client(conn, tlsCfg)
		if err := tlsConn.HandshakeContext(ctx); err != nil {
			return smtpFailure("tls", err)
		}
		conn = tlsConn
	}
	client, err := smtp.NewClient(conn, m.Host)
	if err != nil {
		return smtpFailure("greeting", err)
	}
	defer client.Close()
	if m.tlsMode() == SMTPTLSModeStartTLS {
		if ok, _ := client.Extension("STARTTLS"); !ok {
			// Nunca degradar a texto plano.
			return &SMTPError{Stage: "starttls"}
		}
		if err := client.StartTLS(tlsCfg); err != nil {
			return smtpFailure("starttls", err)
		}
	}
	if err := client.Auth(smtp.PlainAuth("", m.Username, m.Password, m.Host)); err != nil {
		return smtpFailure("auth", err)
	}
	if err := client.Mail(from); err != nil {
		return smtpFailure("mail_from", err)
	}
	if err := client.Rcpt(to); err != nil {
		return smtpFailure("rcpt", err)
	}
	writer, err := client.Data()
	if err != nil {
		return smtpFailure("data", err)
	}
	headers := "From: " + (&mail.Address{Name: m.fromName(), Address: from}).String() + "\r\n" +
		"To: " + to + "\r\n" +
		"Subject: " + mime.QEncoding.Encode("utf-8", msg.Subject) + "\r\n" +
		"Date: " + time.Now().UTC().Format(time.RFC1123Z) + "\r\n"
	if msg.MessageID != "" {
		headers += "Message-ID: <" + msg.MessageID + ">\r\n"
	}
	message := headers + "MIME-Version: 1.0\r\n" + mimeBody(msg.Text, msg.HTML)
	if _, err := fmt.Fprint(writer, message); err != nil {
		return smtpFailure("data", err)
	}
	if err := writer.Close(); err != nil {
		return smtpFailure("data", err)
	}
	// El servidor ya aceptó el mensaje (250 tras DATA): un fallo de QUIT no
	// significa que el correo se haya perdido, así que no se informa como error.
	_ = client.Quit()
	return nil
}

// mimeBody arma Content-Type y cuerpo. Sin HTML es text/plain 8bit (líneas
// cortas). Con HTML es multipart/alternative y ambas partes van en
// quoted-printable (RFC 2045), que parte las líneas largas del HTML en
// líneas de 76 como máximo y codifica UTF-8 de forma segura.
func mimeBody(textBody, htmlBody string) string {
	if htmlBody == "" {
		return "Content-Type: text/plain; charset=UTF-8\r\n" +
			"Content-Transfer-Encoding: 8bit\r\n\r\n" + textBody
	}
	boundary := "sigma-academy-" + strconv.FormatInt(time.Now().UnixNano(), 36)
	return "Content-Type: multipart/alternative; boundary=\"" + boundary + "\"\r\n\r\n" +
		"--" + boundary + "\r\n" +
		"Content-Type: text/plain; charset=UTF-8\r\n" +
		"Content-Transfer-Encoding: quoted-printable\r\n\r\n" +
		quotedPrintable(textBody) + "\r\n" +
		"--" + boundary + "\r\n" +
		"Content-Type: text/html; charset=UTF-8\r\n" +
		"Content-Transfer-Encoding: quoted-printable\r\n\r\n" +
		quotedPrintable(htmlBody) + "\r\n" +
		"--" + boundary + "--\r\n"
}

// quotedPrintable codifica s en quoted-printable con saltos de línea CRLF.
func quotedPrintable(s string) string {
	var b strings.Builder
	w := quotedprintable.NewWriter(&b)
	_, _ = w.Write([]byte(strings.ReplaceAll(s, "\r\n", "\n")))
	_ = w.Close()
	return b.String()
}
