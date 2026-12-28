# Flashcards tipo diagrama

Las tarjetas de la Zona de estudio pueden ser `standard` (pregunta/respuesta) o `diagram` (imagen base con zonas interactivas). El tipo es **por tarjeta**, así un mismo set puede mezclar ambos tipos en cualquier orden y una tarjeta se puede convertir de un tipo a otro al editarla.

## Modelo de datos

Cada tarjeta en `notes.study_flashcards` (migración `014_diagram_flashcards.sql`) tiene:

- `card_type`: `standard` (por defecto) o `diagram`.
- `hotspots jsonb`: arreglo de zonas interactivas, vacío por defecto.

Cada hotspot usa coordenadas normalizadas `0..1` sobre la imagen del anverso:

```json
{
  "id": "z1",
  "x": 0.35,
  "y": 0.42,
  "dx": 0.22,
  "dy": 0.18,
  "text": "**Mitocondria** — produce ATP."
}
```

- `x`, `y`: punto de anclaje (pin visible) sobre la imagen.
- `dx`, `dy`: desplazamiento del bloque de respuesta respecto al anclaje (`-1..1`).
- `text`: respuesta de la zona en Markdown/LaTeX (obligatoria, máx. 2000 caracteres).

Reglas de validación:

- Una tarjeta `diagram` exige imagen frontal (`front_image_file_id`) y entre 1 y 60 hotspots con texto e IDs únicos.
- En tarjetas `diagram` se limpian `front_content`, `back_content` y la imagen del reverso. En tarjetas `standard` se limpian los hotspots.
- La base de datos exige además que `hotspots` sea un arreglo no vacío si el tipo es `diagram`.

La API de sets (`POST/PUT /study/sets`) recibe y devuelve `card_type` y `hotspots` por tarjeta. Los clientes antiguos que no envían `card_type` siguen creando tarjetas `standard`.

## Editor

- Al crear o editar una tarjeta se elige **Normal** o **Diagrama**.
- En diagrama se muestra un tablero con el título del set que ocupa todo el espacio disponible: la imagen base queda centrada con márgenes blancos a los lados para colocar los puntos sin que las respuestas se corten.
- Se sube la imagen base (reutiliza el almacenamiento de imagen frontal), se toca cualquier punto del tablero (imagen o margen) para crear una zona y se arrastra cada bloque para moverlo. Cada bloque queda unido a su anclaje por una línea.
- Al editar una tarjeta diagrama se cargan su imagen, sus zonas y sus respuestas para poder modificarlas.

## Repaso (`/study/sets/:id/queue`)

- El tablero mantiene el mismo título y distribución que el editor, y ocupa el espacio disponible de la tarjeta para que la imagen y los bloques conserven un tamaño y posición equivalentes.
- Los pines son puntos amarillos pequeños (sin número) y decorativos, y tanto las líneas como los bloques están siempre visibles. Lo que permanece oculto es el texto de cada bloque, que mientras tanto muestra su número de zona. Al tocar la caja del bloque se revela (o vuelve a ocultar) su respuesta renderizada como Markdown/LaTeX.
- En la esquina inferior izquierda aparece una leyenda con las respuestas reveladas en orden (`1) texto`, `2) texto`, …).
- Las calificaciones SRS se habilitan cuando hay al menos una respuesta revelada.
- Al terminar la sesión se puede pulsar «Estudiar de nuevo» para repetir las tarjetas recién estudiadas; si no hay pendientes, «Repasar todas» vuelve a cargar todas las tarjetas del set para practicar aunque ya estén programadas.
- Respeta `MediaQuery.disableAnimationsOf` y se adapta a 360×640, landscape 800×360 y texto ampliado al 200 %.

## Enlace público (`/f/<token>`)

El snapshot público congela `card_type` y los hotspots con su texto sanitizado. El visor web muestra el mismo tablero a tamaño completo de la tarjeta con título, imagen centrada con márgenes laterales, pines como puntos amarillos, líneas y bloques siempre visibles (con el número de zona mientras el texto está oculto) hasta tocar cada caja, leyenda inferior izquierda y botón para mostrar/ocultar todas las respuestas. Los sets con tarjetas estándar conservan el giro clásico.
