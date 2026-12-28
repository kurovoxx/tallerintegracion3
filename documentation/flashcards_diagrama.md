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
- En diagrama: se sube la imagen base (reutiliza el almacenamiento de imagen frontal), se toca cualquier punto de la imagen para crear una zona y se arrastra cada bloque para moverlo. Cada bloque queda unido a su anclaje por una línea.
- Al editar una tarjeta diagrama se cargan su imagen, sus zonas y sus respuestas para poder modificarlas.

## Repaso (`/study/sets/:id/queue`)

- Los pines numerados están siempre visibles sobre la imagen.
- Los bloques de respuesta empiezan ocultos; al tocar un pin se revela (o vuelve a ocultar) su bloque conectado, renderizado como Markdown/LaTeX.
- Las calificaciones SRS se habilitan cuando hay al menos una respuesta revelada.
- Respeta `MediaQuery.disableAnimationsOf` y se adapta a 360×640, landscape 800×360 y texto ampliado al 200 %.

## Enlace público (`/f/<token>`)

El snapshot público congela `card_type` y los hotspots con su texto sanitizado. El visor web muestra la imagen con pines numerados, bloques ocultos que se revelan al tocar cada pin y un botón para mostrar/ocultar todas las respuestas. Los sets con tarjetas estándar conservan el giro clásico.
