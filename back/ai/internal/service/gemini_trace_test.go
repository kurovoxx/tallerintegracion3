package service

import (
	"context"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"regexp"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// Instrumentación httptrace: todas las pruebas usan servidores simulados.

// traceLines devuelve las líneas "tutor: traza=" del log capturado.
func traceLines(out string) []string {
	var lines []string
	for _, l := range strings.Split(out, "\n") {
		if strings.HasPrefix(l, "tutor: traza=") {
			lines = append(lines, l)
		}
	}
	return lines
}

func field(line, name string) string {
	m := regexp.MustCompile(`\b` + regexp.QuoteMeta(name) + `=(\S+)`).FindStringSubmatch(line)
	if m == nil {
		return ""
	}
	return m[1]
}

func isNumber(v string) bool { return regexp.MustCompile(`^\d+$`).MatchString(v) }

// newFakeGeminiTLS: como newFakeGemini pero con TLS (para medir el handshake).
func newFakeGeminiTLS(t *testing.T, handler func(w http.ResponseWriter, r *http.Request)) (*GeminiAIService, *int32) {
	t.Helper()
	var calls int32
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&calls, 1)
		io.Copy(io.Discard, r.Body)
		handler(w, r)
	}))
	t.Cleanup(srv.Close)
	s := NewGeminiAIService(fakeCfg())
	s.baseURL = srv.URL
	s.httpClient = srv.Client() // confía en el certificado de prueba
	s.retryBackoff = 10 * time.Millisecond
	s.minRetryWindow = 50 * time.Millisecond
	return s, &calls
}

// Respuesta recibida: todas las fases medidas y enlazadas por la traza.
func TestTrace_RespuestaRecibidaConTLS(t *testing.T) {
	logs := captureLogs(t)
	s, _ := newFakeGeminiTLS(t, func(w http.ResponseWriter, r *http.Request) {
		io.WriteString(w, okAnswer(secretAnswerText, "STOP"))
	})
	if _, err := s.NoteTutor(context.Background(), samplePrepared(t)); err != nil {
		t.Fatal(err)
	}
	out := logs()
	lines := traceLines(out)
	if len(lines) != 1 {
		t.Fatalf("esperaba 1 línea de traza:\n%s", out)
	}
	l := lines[0]
	if field(l, "resultado") != "exito" || field(l, "estado") != "200" || field(l, "fase_final") != "completada" {
		t.Fatalf("traza inesperada: %s", l)
	}
	for _, f := range []string{"tcp_ms", "tls_ms", "conexion_lista_ms", "peticion_enviada_ms", "primer_byte_ms", "respuesta_completa_ms", "total_ms", "espera_servidor_ms"} {
		if !isNumber(field(l, f)) {
			t.Errorf("%s debe medirse: %s", f, l)
		}
	}
	if field(l, "ip_remota") != "127.0.0.1" || field(l, "conexion_reutilizada") != "false" {
		t.Errorf("conexión inesperada: %s", l)
	}
	// La línea de intento y la de traza comparten el identificador.
	id := field(l, "traza")
	if len(id) != 8 || !strings.Contains(out, "intento=1 traza="+id+" resultado=exito") {
		t.Fatalf("la traza %q debe enlazar con la línea del intento:\n%s", id, out)
	}
}

// DNS: con un nombre de host (no IP) se mide la resolución.
func TestTrace_ResolucionDNS(t *testing.T) {
	logs := captureLogs(t)
	s, _ := newFakeGemini(t, func(w http.ResponseWriter, r *http.Request, body []byte) {
		io.WriteString(w, okAnswer("ok", "STOP"))
	})
	s.baseURL = strings.Replace(s.baseURL, "127.0.0.1", "localhost", 1)
	if _, err := s.NoteTutor(context.Background(), samplePrepared(t)); err != nil {
		t.Skipf("localhost no resolvió en este entorno: %v", err)
	}
	l := traceLines(logs())[0]
	if !isNumber(field(l, "dns_ms")) {
		t.Fatalf("dns_ms debe medirse con un nombre de host: %s", l)
	}
}

// Timeout antes de recibir cabeceras: queda claro que la petición se envió y
// el tiempo se fue esperando al servidor.
func TestTrace_TimeoutAntesDeCabeceras(t *testing.T) {
	logs := captureLogs(t)
	s, calls := newFakeGemini(t, func(w http.ResponseWriter, r *http.Request, body []byte) {
		blockUntilCanceled(r, nil, nil)
	})
	s.cfg.NoteTutorTimeout, s.cfg.NoteTutorTotalTimeout = 500*time.Millisecond, 5*time.Second
	if _, err := s.NoteTutor(context.Background(), samplePrepared(t)); err == nil {
		t.Fatal("debía fallar por timeout")
	}
	l := traceLines(logs())[0]
	if field(l, "resultado") != "timeout" || field(l, "estado") != "0" || field(l, "fase_final") != "esperando_cabeceras" {
		t.Fatalf("traza de timeout inesperada: %s", l)
	}
	if field(l, "primer_byte_ms") != "-" || !isNumber(field(l, "peticion_enviada_ms")) {
		t.Fatalf("debe constar que se envió la petición y no llegó ningún byte: %s", l)
	}
	if !strings.Contains(l, "espera_servidor_ms>=") {
		t.Fatalf("debe indicar el tiempo mínimo esperando al servidor: %s", l)
	}
	if atomic.LoadInt32(calls) != 1 {
		t.Fatal("la instrumentación no debe añadir intentos")
	}
}

// Cancelación del llamante: se distingue del timeout.
func TestTrace_Cancelacion(t *testing.T) {
	logs := captureLogs(t)
	received := make(chan struct{}, 1)
	s, _ := newFakeGemini(t, func(w http.ResponseWriter, r *http.Request, body []byte) {
		blockUntilCanceled(r, received, nil)
	})
	// Intento largo: solo la cancelación (sincronizada con la llegada de la
	// petición al servidor) puede terminarlo.
	s.cfg.NoteTutorTimeout, s.cfg.NoteTutorTotalTimeout = 5*time.Second, 6*time.Second
	ctx, cancel := context.WithCancel(context.Background())
	go func() {
		<-received
		cancel()
	}()
	_, _ = s.NoteTutor(ctx, samplePrepared(t))
	l := traceLines(logs())[0]
	if field(l, "resultado") != "cancelado" || field(l, "fase_final") != "esperando_cabeceras" {
		t.Fatalf("traza de cancelación inesperada: %s", l)
	}
}

// Fallo de conexión TCP: la fase final y el tipo de error lo muestran.
func TestTrace_FalloDeConexion(t *testing.T) {
	logs := captureLogs(t)
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	addr := ln.Addr().String()
	ln.Close() // puerto cerrado: conexión rechazada
	s := NewGeminiAIService(fakeCfg())
	s.baseURL = "http://" + addr
	s.httpClient = &http.Client{Transport: &http.Transport{}} // transporte propio
	if _, err := s.NoteTutor(context.Background(), samplePrepared(t)); err == nil {
		t.Fatal("debía fallar la conexión")
	}
	l := traceLines(logs())[0]
	if field(l, "resultado") != "red" || field(l, "fase_final") != "conexion_tcp" || field(l, "error_fase") != "conexion_tcp" || field(l, "error_tipo") == "" {
		t.Fatalf("traza de conexión fallida inesperada: %s", l)
	}
}

// Conexión reutilizada: el segundo intento no repite DNS/TCP/TLS.
func TestTrace_ConexionReutilizada(t *testing.T) {
	logs := captureLogs(t)
	s, _ := newFakeGeminiTLS(t, func(w http.ResponseWriter, r *http.Request) {
		io.WriteString(w, okAnswer("ok", "STOP"))
	})
	for i := 0; i < 2; i++ {
		if _, err := s.NoteTutor(context.Background(), samplePrepared(t)); err != nil {
			t.Fatal(err)
		}
	}
	lines := traceLines(logs())
	if len(lines) != 2 {
		t.Fatalf("esperaba 2 trazas: %v", lines)
	}
	second := lines[1]
	if field(second, "conexion_reutilizada") != "true" || field(second, "tcp_ms") != "-" || field(second, "tls_ms") != "-" {
		t.Fatalf("la segunda petición debe reutilizar la conexión: %s", second)
	}
	if field(lines[0], "traza") == field(second, "traza") {
		t.Fatal("cada intento debe tener su propio identificador de traza")
	}
}

// Reintento tras 503: una traza por intento, con identificadores distintos.
func TestTrace_UnaTrazaPorIntento(t *testing.T) {
	logs := captureLogs(t)
	var n int32
	s, calls := newFakeGemini(t, func(w http.ResponseWriter, r *http.Request, body []byte) {
		if atomic.AddInt32(&n, 1) == 1 {
			overloaded(w)
			return
		}
		io.WriteString(w, okAnswer("ok", "STOP"))
	})
	if _, err := s.NoteTutor(context.Background(), samplePrepared(t)); err != nil {
		t.Fatal(err)
	}
	lines := traceLines(logs())
	if len(lines) != 2 || atomic.LoadInt32(calls) != 2 {
		t.Fatalf("esperaba 2 intentos y 2 trazas: %d / %v", atomic.LoadInt32(calls), lines)
	}
	if field(lines[0], "intento") != "1" || field(lines[0], "estado") != "503" || field(lines[0], "resultado") != "alta_demanda" ||
		field(lines[1], "intento") != "2" || field(lines[1], "resultado") != "exito" {
		t.Fatalf("trazas por intento inesperadas: %v", lines)
	}
}

// Ninguna línea expone la clave, la URL, el apunte, la pregunta ni la respuesta.
func TestTrace_SinDatosSensibles(t *testing.T) {
	logs := captureLogs(t)
	s, _ := newFakeGeminiTLS(t, func(w http.ResponseWriter, r *http.Request) {
		io.WriteString(w, okAnswer(secretAnswerText, "STOP"))
	})
	if _, err := s.NoteTutor(context.Background(), samplePrepared(t)); err != nil {
		t.Fatal(err)
	}
	out := logs()
	for _, secret := range []string{fakeKey, secretNote, secretQuestion, secretAnswerText, "x-goog-api-key", "generateContent", "https://", "?key="} {
		if strings.Contains(out, secret) {
			t.Fatalf("el log contiene un dato no permitido (%s):\n%s", secret, out)
		}
	}
}
