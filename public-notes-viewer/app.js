(function () {
  const statusEl = document.getElementById("status");
  const titleEl = document.getElementById("note-title");
  const metaEl = document.getElementById("note-meta");
  const contentEl = document.getElementById("note-content");
  const attachmentsEl = document.getElementById("attachments");
  const attachmentListEl = document.getElementById("attachment-list");

  const token = (function () {
    const match = window.location.pathname.match(/^\/n\/([^/]+)\/?$/);
    return match ? decodeURIComponent(match[1]) : "";
  })();

  function setError(message) {
    statusEl.hidden = false;
    statusEl.classList.add("error");
    statusEl.textContent = message;
    titleEl.hidden = true;
    metaEl.hidden = true;
    contentEl.hidden = true;
    attachmentsEl.hidden = true;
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
    const resolved = resolveAttachmentRefs(markdown, attachments);
    if (window.marked && window.DOMPurify) {
      window.marked.setOptions({ gfm: true, breaks: true });
      return window.DOMPurify.sanitize(window.marked.parse(resolved), {
        USE_PROFILES: { html: true },
        ADD_ATTR: ["target", "rel"],
      });
    }
    return '<pre class="fallback">' + escapeHtml(resolved) + "</pre>";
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
    if (!/^[A-Za-z0-9_-]{32,128}$/.test(token)) {
      setError("Este enlace no es válido.");
      return;
    }
    const configured = Array.isArray(window.PUBLIC_NOTES_API_BASES)
      ? window.PUBLIC_NOTES_API_BASES
      : [window.PUBLIC_NOTES_API_BASE];
    const bases = configured
      .map(function (value) {
        return String(value || "").replace(/\/+$/, "");
      })
      .filter(function (value) {
        return value;
      });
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
})();
