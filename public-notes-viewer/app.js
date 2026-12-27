(function () {
  const TOKEN_RE = /^[A-Za-z0-9_-]{32,128}$/;
  const IMAGE_DATA_URL_RE =
    /^data:image\/(png|jpe?g|webp|gif|bmp);base64,[A-Za-z0-9+/=\s]+$/i;

  const pathname = window.location.pathname;
  const noteMatch = pathname.match(/^\/n\/([^/]+)\/?$/);
  const deckMatch = pathname.match(/^\/f\/([^/]+)\/?$/);

  function apiBases() {
    const configured = Array.isArray(window.PUBLIC_NOTES_API_BASES)
      ? window.PUBLIC_NOTES_API_BASES
      : [window.PUBLIC_NOTES_API_BASE];
    return configured
      .map(function (value) {
        return String(value || "").replace(/\/+$/, "");
      })
      .filter(function (value) {
        return value;
      });
  }

  function escapeHtml(value) {
    return value
      .replaceAll("&", "&amp;")
      .replaceAll("<", "&lt;")
      .replaceAll(">", "&gt;")
      .replaceAll('"', "&quot;")
      .replaceAll("'", "&#39;");
  }

  function formatDate(value) {
    const date = new Date(value);
    if (Number.isNaN(date.getTime())) return "";
    return new Intl.DateTimeFormat("es-CL", {
      dateStyle: "long",
      timeStyle: "short",
    }).format(date);
  }

  function formatBytes(value) {
    if (!Number.isFinite(value) || value <= 0) return "";
    if (value < 1024) return value + " B";
    if (value < 1024 * 1024) return (value / 1024).toFixed(1) + " KB";
    return (value / (1024 * 1024)).toFixed(1) + " MB";
  }

  function attachmentMap(attachments) {
    const map = new Map();
    for (const attachment of attachments) {
      if (attachment && attachment.id && attachment.data_url) {
        map.set(String(attachment.id).toLowerCase(), attachment.data_url);
      }
    }
    return map;
  }

  function resolveAttachmentRefs(markdown, attachments) {
    const map = attachmentMap(attachments);
    return markdown.replace(
      /attachment:([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})/g,
      function (full, id) {
        return map.get(id.toLowerCase()) || full;
      },
    );
  }

  function renderMarkdown(markdown, attachments) {
    const resolved = resolveAttachmentRefs(markdown, attachments || []);
    if (window.marked && window.DOMPurify) {
      window.marked.setOptions({ gfm: true, breaks: true });
      return window.DOMPurify.sanitize(window.marked.parse(resolved), {
        USE_PROFILES: { html: true },
        ADD_ATTR: ["target", "rel"],
      });
    }
    return '<pre class="fallback">' + escapeHtml(resolved) + "</pre>";
  }

  function renderRich(element, markdown, attachments) {
    const text = String(markdown || "");
    element.innerHTML = renderMarkdown(text, attachments || []);
    if (window.renderMathInElement) {
      try {
        window.renderMathInElement(element, {
          delimiters: [
            { left: "$$", right: "$$", display: true },
            { left: "\\[", right: "\\]", display: true },
            { left: "\\(", right: "\\)", display: false },
            { left: "$", right: "$", display: false },
          ],
          throwOnError: false,
        });
      } catch (error) {
        console.error("No se pudo renderizar LaTeX", error);
      }
    }
    if (!text.trim()) {
      element.innerHTML = '<p class="empty-face">Sin texto</p>';
    }
  }

  // ---------------------------- Apuntes ----------------------------

  function initNoteViewer(token) {
    const statusEl = document.getElementById("status");
    const titleEl = document.getElementById("note-title");
    const metaEl = document.getElementById("note-meta");
    const contentEl = document.getElementById("note-content");
    const attachmentsEl = document.getElementById("attachments");
    const attachmentListEl = document.getElementById("attachment-list");

    function setError(message) {
      statusEl.hidden = false;
      statusEl.classList.add("error");
      statusEl.textContent = message;
      titleEl.hidden = true;
      metaEl.hidden = true;
      contentEl.hidden = true;
      attachmentsEl.hidden = true;
    }

    function renderAttachments(attachments) {
      const items = attachments.filter(function (attachment) {
        return attachment && attachment.data_url;
      });
      if (items.length === 0) {
        attachmentsEl.hidden = true;
        return;
      }
      attachmentListEl.replaceChildren();
      for (const attachment of items) {
        const li = document.createElement("li");
        const link = document.createElement("a");
        const name = attachment.file_name || "Archivo adjunto";
        const size = formatBytes(attachment.file_size_bytes);
        link.href = attachment.data_url;
        link.download = name;
        link.target = "_blank";
        link.rel = "noopener";
        link.textContent = size ? name + " · " + size : name;
        li.appendChild(link);
        attachmentListEl.appendChild(li);
      }
      attachmentsEl.hidden = false;
    }

    function renderNote(snapshot) {
      statusEl.hidden = true;
      document.title = snapshot.title + " · Apunte público";
      titleEl.textContent = snapshot.title;
      titleEl.hidden = false;
      const date = formatDate(snapshot.created_at);
      metaEl.textContent = date ? "Compartido el " + date : "";
      metaEl.hidden = !date;
      contentEl.innerHTML = renderMarkdown(
        String(snapshot.content || ""),
        snapshot.attachments || [],
      );
      contentEl.hidden = false;
      renderAttachments(snapshot.attachments || []);
    }

    async function load() {
      if (!TOKEN_RE.test(token)) {
        setError("Este enlace no es válido.");
        return;
      }
      const bases = apiBases();
      if (bases.length === 0) {
        setError("El visor no tiene configurado el servicio de apuntes.");
        return;
      }
      let lastError = null;
      for (const base of bases) {
        try {
          const response = await fetch(
            base + "/public/notes/" + encodeURIComponent(token),
            {
              headers: { Accept: "application/json" },
              signal: AbortSignal.timeout(12000),
            },
          );
          if (response.status === 404) {
            setError("El enlace no existe o fue eliminado.");
            return;
          }
          if (!response.ok) {
            throw new Error("HTTP " + response.status);
          }
          const snapshot = await response.json();
          renderNote(snapshot);
          return;
        } catch (error) {
          lastError = error;
        }
      }
      setError("No pudimos cargar el apunte. Inténtalo más tarde.");
      console.error("No se pudo cargar el snapshot público", lastError);
    }

    load();
  }

  // --------------------------- Flashcards ---------------------------

  function initFlashcardViewer(token) {
    document.body.classList.add("flashcard-mode");
    document.getElementById("brand").textContent = "Pillán · Flashcards";
    const statusEl = document.getElementById("flashcard-status");
    const headEl = document.getElementById("deck-head");
    const titleEl = document.getElementById("deck-title");
    const metaEl = document.getElementById("deck-meta");
    const studyEl = document.getElementById("deck-study");
    const counterEl = document.getElementById("deck-counter");
    const cardEl = document.getElementById("flashcard");
    const frontFaceEl = document.getElementById("flashcard-front");
    const backFaceEl = document.getElementById("flashcard-back");
    const frontContentEl = document.getElementById("flashcard-front-content");
    const backContentEl = document.getElementById("flashcard-back-content");
    const frontImageEl = document.getElementById("flashcard-front-image");
    const backImageEl = document.getElementById("flashcard-back-image");
    const frontFichaEl = document.getElementById("flashcard-front-ficha");
    const backFichaEl = document.getElementById("flashcard-back-ficha");
    const hintEl = document.getElementById("flip-hint");
    const flipBtn = document.getElementById("flip-btn");
    const flipLabelEl = document.getElementById("flip-label");
    const prevBtn = document.getElementById("prev-btn");
    const nextBtn = document.getElementById("next-btn");
    const shuffleBtn = document.getElementById("shuffle-btn");

    const state = {
      cards: [],
      order: [],
      index: 0,
      showBack: false,
      loaded: false,
    };

    function setError(message) {
      statusEl.hidden = false;
      statusEl.classList.add("error");
      statusEl.textContent = message;
      headEl.hidden = true;
      studyEl.hidden = true;
    }

    function safeImage(value) {
      const src = String(value || "").trim();
      return IMAGE_DATA_URL_RE.test(src) ? src : "";
    }

    function setFaceImage(element, src) {
      if (src) {
        element.src = src;
        element.hidden = false;
      } else {
        element.removeAttribute("src");
        element.hidden = true;
      }
    }

    function renderCard() {
      if (!state.loaded || state.cards.length === 0) return;
      const card = state.cards[state.order[state.index]];
      if (!card) return;
      const back = state.showBack;

      const cardNumber = String(state.index + 1).padStart(2, "0");
      counterEl.textContent =
        "CARTA " + (state.index + 1) + " / " + state.cards.length;
      const ficha = cardNumber + " / FICHA";
      frontFichaEl.textContent = ficha;
      backFichaEl.textContent = ficha;
      renderRich(frontContentEl, String(card.front_content || ""), []);
      renderRich(backContentEl, String(card.back_content || ""), []);
      setFaceImage(frontImageEl, safeImage(card.front_image_data_url));
      setFaceImage(backImageEl, safeImage(card.back_image_data_url));
      cardEl.classList.toggle("is-flipped", back);
      cardEl.setAttribute("aria-pressed", back ? "true" : "false");
      cardEl.setAttribute(
        "aria-label",
        back
          ? "Carta: reverso visible. Pulsa para volver al anverso"
          : "Carta: anverso visible. Pulsa para mostrar la respuesta",
      );
      frontFaceEl.setAttribute("aria-hidden", back ? "true" : "false");
      backFaceEl.setAttribute("aria-hidden", back ? "false" : "true");
      flipLabelEl.textContent = back ? "Ocultar" : "Mostrar";
      flipBtn.setAttribute(
        "aria-label",
        back ? "Ocultar respuesta" : "Mostrar respuesta",
      );
      flipBtn.setAttribute("aria-pressed", back ? "true" : "false");
      hintEl.textContent = back
        ? "Reverso visible. Pulsa la carta o presiona Espacio para volver al anverso."
        : "Anverso visible. Pulsa la carta o presiona Espacio para mostrar la respuesta.";
      prevBtn.disabled = state.index <= 0;
      nextBtn.disabled = state.index >= state.cards.length - 1;
    }

    function toggleFlip() {
      if (!state.loaded || state.cards.length === 0) return;
      state.showBack = !state.showBack;
      renderCard();
    }

    function goTo(index) {
      if (!state.loaded || state.cards.length === 0) return;
      const next = Math.min(Math.max(index, 0), state.cards.length - 1);
      if (next === state.index && !state.showBack) return;
      state.index = next;
      state.showBack = false;
      renderCard();
    }

    function shuffle() {
      if (!state.loaded || state.cards.length === 0) return;
      for (let i = state.order.length - 1; i > 0; i -= 1) {
        const j = Math.floor(Math.random() * (i + 1));
        const tmp = state.order[i];
        state.order[i] = state.order[j];
        state.order[j] = tmp;
      }
      state.index = 0;
      state.showBack = false;
      renderCard();
    }

    function renderDeck(snapshot) {
      const cards = Array.isArray(snapshot.cards) ? snapshot.cards : [];
      if (cards.length === 0) {
        setError("Este set de flashcards no tiene tarjetas.");
        return;
      }
      state.cards = cards;
      state.order = cards.map(function (_, i) {
        return i;
      });
      state.index = 0;
      state.showBack = false;
      state.loaded = true;

      const title = String(snapshot.title || "Flashcards");
      document.title = title + " · Flashcards públicas";
      titleEl.textContent = title;
      const date = formatDate(snapshot.created_at);
      metaEl.textContent = date ? "Compartido el " + date : "";
      statusEl.hidden = true;
      headEl.hidden = false;
      studyEl.hidden = false;
      renderCard();
    }

    cardEl.addEventListener("click", function (event) {
      if (event.target && event.target.closest && event.target.closest("a")) {
        return;
      }
      toggleFlip();
    });
    cardEl.addEventListener("keydown", function (event) {
      if (event.key === "Enter" || event.key === " ") {
        event.preventDefault();
        event.stopPropagation();
        toggleFlip();
      }
    });
    flipBtn.addEventListener("click", toggleFlip);
    prevBtn.addEventListener("click", function () {
      goTo(state.index - 1);
    });
    nextBtn.addEventListener("click", function () {
      goTo(state.index + 1);
    });
    shuffleBtn.addEventListener("click", shuffle);
    document.addEventListener("keydown", function (event) {
      if (!state.loaded || event.defaultPrevented) return;
      const tag = (event.target && event.target.tagName) || "";
      if (event.key === "ArrowLeft") {
        event.preventDefault();
        goTo(state.index - 1);
      } else if (event.key === "ArrowRight") {
        event.preventDefault();
        goTo(state.index + 1);
      } else if (
        event.key === " " &&
        tag !== "BUTTON" &&
        tag !== "INPUT" &&
        tag !== "TEXTAREA"
      ) {
        event.preventDefault();
        toggleFlip();
      }
    });

    async function load() {
      if (!TOKEN_RE.test(token)) {
        setError("Este enlace no es válido.");
        return;
      }
      const bases = apiBases();
      if (bases.length === 0) {
        setError("El visor no tiene configurado el servicio de apuntes.");
        return;
      }
      let lastError = null;
      for (const base of bases) {
        try {
          const response = await fetch(
            base + "/public/flashcards/" + encodeURIComponent(token),
            {
              headers: { Accept: "application/json" },
              signal: AbortSignal.timeout(12000),
            },
          );
          if (response.status === 404) {
            setError("El enlace no existe o fue eliminado.");
            return;
          }
          if (!response.ok) {
            throw new Error("HTTP " + response.status);
          }
          const snapshot = await response.json();
          renderDeck(snapshot);
          return;
        } catch (error) {
          lastError = error;
        }
      }
      setError("No pudimos cargar las flashcards. Inténtalo más tarde.");
      console.error("No se pudo cargar el snapshot público de flashcards", lastError);
    }

    load();
  }

  if (deckMatch) {
    document.getElementById("note-card").hidden = true;
    document.getElementById("flashcard-card").hidden = false;
    initFlashcardViewer(decodeURIComponent(deckMatch[1]));
  } else {
    const token = noteMatch ? decodeURIComponent(noteMatch[1]) : "";
    document.getElementById("flashcard-card").hidden = true;
    initNoteViewer(token);
  }
})();
