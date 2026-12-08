package service

import (
	"context"
	"crypto/rand"
	"crypto/tls"
	"encoding/hex"
	"fmt"
	"net/http/httptrace"
	"strings"
	"sync"
	"time"
)

// Instrumentación HTTP de cada intento contra Gemini (5_4_3, diagnóstico de
// latencia). Se engancha al contexto de la petición con httptrace: no cambia
// el cliente, los timeouts ni los reintentos.
//
// Registra, en milisegundos desde el inicio del intento: DNS, conexión TCP,
// TLS, conexión obtenida (y si se reutilizó), petición enviada, primer byte
// de la respuesta (cabeceras) y respuesta completa; además la última fase
// alcanzada ("fase_final"), que indica dónde se fue el tiempo si el intento
// terminó por timeout o cancelación.
//
// Nunca registra la URL (con su ruta/consulta), cabeceras, la clave, el
// cuerpo enviado ni la respuesta. La IP remota es la del servidor de Google.

// Fases en el orden en que ocurren.
const (
	faseInicio             = "inicio"
	faseDNS                = "dns"
	faseConexionTCP        = "conexion_tcp"
	faseTLS                = "tls"
	faseEnviandoPeticion   = "enviando_peticion"
	faseEsperandoCabeceras = "esperando_cabeceras"
	faseLeyendoCuerpo      = "leyendo_cuerpo"
	faseCompletada         = "completada"
)

// attemptTrace acumula los tiempos de un intento. Los callbacks de httptrace
// pueden ejecutarse en otras goroutines: todo acceso va bajo mutex.
type attemptTrace struct {
	mu    sync.Mutex
	id    string
	start time.Time

	dnsStart, dnsDone       time.Duration
	connectStart, connected time.Duration
	tlsStart, tlsDone       time.Duration
	gotConn                 time.Duration
	reused                  bool
	wrote                   time.Duration
	firstByte               time.Duration
	bodyDone                time.Duration
	remoteIP                string
	errPhase                string // fase en la que un callback informó error
	errKind                 string // tipo de error (sin mensaje)
	seen                    map[string]bool
}

func newAttemptTrace() *attemptTrace {
	return &attemptTrace{id: traceID(), start: time.Now(), seen: map[string]bool{}}
}

func traceID() string {
	b := make([]byte, 4)
	if _, err := rand.Read(b); err != nil {
		return "00000000"
	}
	return hex.EncodeToString(b)
}

// mark guarda el instante relativo de un evento (solo el primero).
func (t *attemptTrace) mark(name string, dst *time.Duration) {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.seen[name] {
		return
	}
	t.seen[name] = true
	*dst = time.Since(t.start)
}

func (t *attemptTrace) fail(phase string, err error) {
	if err == nil {
		return
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.errPhase == "" {
		t.errPhase, t.errKind = phase, fmt.Sprintf("%T", err)
	}
}

// withTrace devuelve el contexto con los callbacks de httptrace.
func (t *attemptTrace) withTrace(ctx context.Context) context.Context {
	return httptrace.WithClientTrace(ctx, &httptrace.ClientTrace{
		DNSStart: func(httptrace.DNSStartInfo) { t.mark("dnsStart", &t.dnsStart) },
		DNSDone: func(i httptrace.DNSDoneInfo) {
			t.mark("dnsDone", &t.dnsDone)
			t.fail(faseDNS, i.Err)
		},
		ConnectStart: func(_, _ string) { t.mark("connectStart", &t.connectStart) },
		ConnectDone: func(_, _ string, err error) {
			t.mark("connected", &t.connected)
			t.fail(faseConexionTCP, err)
		},
		TLSHandshakeStart: func() { t.mark("tlsStart", &t.tlsStart) },
		TLSHandshakeDone: func(_ tls.ConnectionState, err error) {
			t.mark("tlsDone", &t.tlsDone)
			t.fail(faseTLS, err)
		},
		GotConn: func(i httptrace.GotConnInfo) {
			t.mark("gotConn", &t.gotConn)
			t.mu.Lock()
			t.reused = i.Reused
			if i.Conn != nil {
				if addr := i.Conn.RemoteAddr(); addr != nil {
					host := addr.String()
					if idx := strings.LastIndex(host, ":"); idx > 0 {
						host = host[:idx]
					}
					t.remoteIP = strings.Trim(host, "[]")
				}
			}
			t.mu.Unlock()
		},
		WroteRequest: func(i httptrace.WroteRequestInfo) {
			t.mark("wrote", &t.wrote)
			t.fail(faseEnviandoPeticion, i.Err)
		},
		GotFirstResponseByte: func() { t.mark("firstByte", &t.firstByte) },
	})
}

// bodyRead marca que la respuesta se leyó completa.
func (t *attemptTrace) bodyRead() { t.mark("bodyDone", &t.bodyDone) }

// phase devuelve la última fase alcanzada (dónde quedó el intento).
func (t *attemptTrace) phase() string {
	t.mu.Lock()
	defer t.mu.Unlock()
	switch {
	case t.seen["bodyDone"]:
		return faseCompletada
	case t.seen["firstByte"]:
		return faseLeyendoCuerpo
	case t.seen["wrote"]:
		return faseEsperandoCabeceras
	case t.seen["gotConn"]:
		return faseEnviandoPeticion
	case t.seen["tlsStart"]:
		return faseTLS
	case t.seen["connectStart"]:
		return faseConexionTCP
	case t.seen["dnsStart"]:
		return faseDNS
	default:
		return faseInicio
	}
}

// line arma la línea de log de la traza.
func (t *attemptTrace) line(noteID string, attempt int, outcome string, status int, total time.Duration) string {
	phase := t.phase()
	t.mu.Lock()
	defer t.mu.Unlock()
	ms := func(name string, d time.Duration) string {
		if !t.seen[name] {
			return "-"
		}
		return fmt.Sprintf("%d", d.Milliseconds())
	}
	span := func(from, to string, a, b time.Duration) string {
		if !t.seen[from] || !t.seen[to] {
			return "-"
		}
		return fmt.Sprintf("%d", (b - a).Milliseconds())
	}
	var b strings.Builder
	fmt.Fprintf(&b, "tutor: traza=%s note=%s intento=%d resultado=%s estado=%d fase_final=%s", t.id, noteID, attempt, outcome, status, phase)
	fmt.Fprintf(&b, " conexion_reutilizada=%t", t.reused)
	if t.remoteIP != "" {
		fmt.Fprintf(&b, " ip_remota=%s", t.remoteIP)
	}
	fmt.Fprintf(&b, " dns_ms=%s tcp_ms=%s tls_ms=%s conexion_lista_ms=%s peticion_enviada_ms=%s primer_byte_ms=%s respuesta_completa_ms=%s total_ms=%d",
		span("dnsStart", "dnsDone", t.dnsStart, t.dnsDone),
		span("connectStart", "connected", t.connectStart, t.connected),
		span("tlsStart", "tlsDone", t.tlsStart, t.tlsDone),
		ms("gotConn", t.gotConn), ms("wrote", t.wrote), ms("firstByte", t.firstByte), ms("bodyDone", t.bodyDone),
		total.Milliseconds())
	if t.seen["wrote"] && t.seen["firstByte"] {
		fmt.Fprintf(&b, " espera_servidor_ms=%d", (t.firstByte - t.wrote).Milliseconds())
	} else if t.seen["wrote"] {
		fmt.Fprintf(&b, " espera_servidor_ms>=%d", (total - t.wrote).Milliseconds())
	}
	if t.errPhase != "" {
		fmt.Fprintf(&b, " error_fase=%s error_tipo=%s", t.errPhase, t.errKind)
	}
	return b.String()
}
