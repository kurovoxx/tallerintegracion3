package service

// Validación de adjuntos del Tutor IA (5_4_3, multimodal).
//
// Copia idéntica en back/notes/internal/service/tutor_media.go y
// back/ai/internal/service/tutor_media.go: los servicios no se importan entre
// sí (ver AGENTS.md); mantener ambas copias iguales.
//
// Solo biblioteca estándar: detecta el tipo real por los bytes, decodifica la
// cabecera de las imágenes y cuenta las páginas de un PDF (incluidos los que
// guardan sus objetos en "object streams" comprimidos).

import (
	"bytes"
	"compress/zlib"
	"errors"
	"image"
	_ "image/jpeg" // registra el decodificador JPEG para image.DecodeConfig
	_ "image/png"  // registra el decodificador PNG para image.DecodeConfig
	"io"
	"net/http"
	"regexp"
	"strconv"
)

// Tipos de adjunto que el tutor puede enviar a Gemini.
const (
	TutorMimePNG  = "image/png"
	TutorMimeJPEG = "image/jpeg"
	TutorMimePDF  = "application/pdf"
)

// TutorMediaInfo describe un adjunto válido.
type TutorMediaInfo struct {
	MimeType string // tipo real (por los bytes)
	Width    int    // imágenes
	Height   int    // imágenes
	Pages    int    // PDF
}

// Errores de validación (el llamador los traduce a un estado legible).
var (
	ErrTutorMediaUnsupported = errors.New("tipo de archivo no compatible")
	ErrTutorMediaCorrupt     = errors.New("archivo dañado o ilegible")
	ErrTutorMediaMismatch    = errors.New("el contenido no coincide con el tipo declarado")
)

// tutorPDFMaxInflate acota lo que se descomprime al contar páginas (evita
// bombas de compresión).
const tutorPDFMaxInflate = 32 << 20

// InspectTutorMedia valida un adjunto por su contenido real. declared es el
// tipo registrado en Notes (puede estar vacío); si no coincide con la familia
// detectada (imagen frente a PDF) se rechaza.
func InspectTutorMedia(data []byte, declared string) (TutorMediaInfo, error) {
	if len(data) == 0 {
		return TutorMediaInfo{}, ErrTutorMediaCorrupt
	}
	sniffed := http.DetectContentType(data)
	switch sniffed {
	case TutorMimePNG, TutorMimeJPEG:
		if declared != "" && declared != TutorMimePNG && declared != TutorMimeJPEG {
			return TutorMediaInfo{}, ErrTutorMediaMismatch
		}
		cfg, format, err := image.DecodeConfig(bytes.NewReader(data))
		if err != nil || cfg.Width <= 0 || cfg.Height <= 0 {
			return TutorMediaInfo{}, ErrTutorMediaCorrupt
		}
		mt := TutorMimePNG
		if format == "jpeg" {
			mt = TutorMimeJPEG
		}
		return TutorMediaInfo{MimeType: mt, Width: cfg.Width, Height: cfg.Height}, nil
	case TutorMimePDF:
		if declared != "" && declared != TutorMimePDF {
			return TutorMediaInfo{}, ErrTutorMediaMismatch
		}
		pages, err := TutorPDFPageCount(data)
		if err != nil {
			return TutorMediaInfo{}, err
		}
		return TutorMediaInfo{MimeType: TutorMimePDF, Pages: pages}, nil
	default:
		if declared == TutorMimePNG || declared == TutorMimeJPEG || declared == TutorMimePDF {
			// Declarado compatible pero los bytes no lo son: dañado o falso.
			return TutorMediaInfo{}, ErrTutorMediaCorrupt
		}
		return TutorMediaInfo{}, ErrTutorMediaUnsupported
	}
}

var (
	pdfPagesTypeRe = regexp.MustCompile(`/Type\s*/Pages\b`)
	pdfCountRe     = regexp.MustCompile(`/Count\s+(\d+)`)
	pdfLeafPageRe  = regexp.MustCompile(`/Type\s*/Page(?:[^s\w]|$)`)
	pdfObjStmRe    = regexp.MustCompile(`/Type\s*/ObjStm\b`)
	pdfStreamRe    = regexp.MustCompile(`stream\r?\n`)
	pdfEncryptRe   = regexp.MustCompile(`/Encrypt\s`)
)

// TutorPDFPageCount devuelve el número de páginas de un PDF. Usa el /Count
// del nodo /Pages raíz (el mayor), también dentro de object streams
// comprimidos con Flate; si no lo encuentra, cuenta las hojas /Page. Un PDF
// sin cabecera, sin marca de fin, cifrado o sin páginas reconocibles se
// considera ilegible (no se puede confirmar qué se enviaría).
func TutorPDFPageCount(data []byte) (int, error) {
	head := data
	if len(head) > 1024 {
		head = head[:1024]
	}
	if !bytes.Contains(head, []byte("%PDF-")) {
		return 0, ErrTutorMediaCorrupt
	}
	tail := data
	if len(tail) > 4096 {
		tail = tail[len(tail)-4096:]
	}
	if !bytes.Contains(tail, []byte("%%EOF")) {
		return 0, ErrTutorMediaCorrupt
	}
	if pdfEncryptRe.Match(tail) || pdfEncryptRe.Match(head) {
		return 0, ErrTutorMediaCorrupt
	}
	texts := [][]byte{data}
	texts = append(texts, inflateObjectStreams(data)...)

	maxCount, leaves := 0, 0
	for _, t := range texts {
		for _, loc := range pdfPagesTypeRe.FindAllIndex(t, -1) {
			dict := enclosingPDFDict(t, loc[0])
			if dict == nil {
				continue
			}
			if m := pdfCountRe.FindSubmatch(dict); m != nil {
				if n, err := strconv.Atoi(string(m[1])); err == nil && n > maxCount {
					maxCount = n
				}
			}
		}
		leaves += len(pdfLeafPageRe.FindAllIndex(t, -1))
	}
	switch {
	case maxCount > 0:
		return maxCount, nil
	case leaves > 0:
		return leaves, nil
	default:
		return 0, ErrTutorMediaCorrupt
	}
}

// enclosingPDFDict devuelve el diccionario << … >> que contiene la posición.
func enclosingPDFDict(b []byte, pos int) []byte {
	start, end, ok := enclosingPDFDictRange(b, pos)
	if !ok {
		return nil
	}
	return b[start:end]
}

// enclosingPDFDictRange devuelve [start, end) del diccionario << … >> que
// contiene la posición, respetando el anidamiento.
func enclosingPDFDictRange(b []byte, pos int) (int, int, bool) {
	depth, start := 0, -1
	for i := pos; i >= 1 && start < 0; i-- {
		switch {
		case b[i-1] == '>' && b[i] == '>':
			depth++
			i--
		case b[i-1] == '<' && b[i] == '<':
			if depth == 0 {
				start = i - 1
			} else {
				depth--
			}
			i--
		}
	}
	if start < 0 {
		return 0, 0, false
	}
	depth = 0
	for j := start; j+1 < len(b); j++ {
		switch {
		case b[j] == '<' && b[j+1] == '<':
			depth++
			j++
		case b[j] == '>' && b[j+1] == '>':
			depth--
			j++
			if depth == 0 {
				return start, j + 1, true
			}
		}
	}
	return 0, 0, false
}

// inflateObjectStreams descomprime los object streams (/Type /ObjStm) con
// /FlateDecode, donde los PDF modernos guardan el árbol de páginas.
func inflateObjectStreams(data []byte) [][]byte {
	var out [][]byte
	budget := tutorPDFMaxInflate
	for _, loc := range pdfObjStmRe.FindAllIndex(data, -1) {
		start, end, ok := enclosingPDFDictRange(data, loc[0])
		if !ok || !bytes.Contains(data[start:end], []byte("/FlateDecode")) {
			continue
		}
		m := pdfStreamRe.FindIndex(data[end:])
		if m == nil || m[0] > 16 {
			continue
		}
		bodyStart := end + m[1]
		stop := bytes.Index(data[bodyStart:], []byte("endstream"))
		if stop < 0 {
			continue
		}
		zr, err := zlib.NewReader(bytes.NewReader(data[bodyStart : bodyStart+stop]))
		if err != nil {
			continue
		}
		inflated, _ := io.ReadAll(io.LimitReader(zr, int64(budget)))
		_ = zr.Close()
		budget -= len(inflated)
		if len(inflated) > 0 {
			out = append(out, inflated)
		}
		if budget <= 0 {
			break
		}
	}
	return out
}

// Estimación de tokens de entrada por adjunto (presupuesto interno de Sigma
// Academy, no cifra de facturación). Tabla de media resolution de Gemini 3:
// PDF 560 tokens por página (resolución media, la usada por defecto para
// PDF) e imagen 1 120 tokens (valor por defecto de Gemini 3).
const (
	TutorTokensPerPDFPage = 560
	TutorTokensPerImage   = 1120
)

// EstimateTutorMediaTokens estima los tokens de entrada de un adjunto.
func EstimateTutorMediaTokens(info TutorMediaInfo) int {
	if info.MimeType == TutorMimePDF {
		return info.Pages * TutorTokensPerPDFPage
	}
	return TutorTokensPerImage
}
