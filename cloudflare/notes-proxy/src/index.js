const ALLOWED_ORIGIN = "*";

function corsHeaders(extra) {
  const headers = new Headers(extra || {});
  headers.set("Access-Control-Allow-Origin", ALLOWED_ORIGIN);
  headers.set(
    "Access-Control-Allow-Methods",
    "GET, POST, PUT, PATCH, DELETE, OPTIONS",
  );
  headers.set("Access-Control-Allow-Headers", "Content-Type, Authorization, X-User-Id");
  return headers;
}

function json(data, status) {
  return new Response(JSON.stringify(data), {
    status: status || 200,
    headers: corsHeaders({ "Content-Type": "application/json; charset=utf-8" }),
  });
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: corsHeaders() });
    }
    if (request.method === "POST" && url.pathname === "/__tunnel") {
      if (request.headers.get("X-Update-Secret") !== env.UPDATE_SECRET) {
        return json({ error: "forbidden" }, 403);
      }
      let body;
      try {
        body = await request.json();
      } catch (error) {
        return json({ error: "invalid_json" }, 400);
      }
      let target;
      try {
        target = new URL(String(body.url || ""));
      } catch (error) {
        return json({ error: "invalid_url" }, 400);
      }
      if (target.protocol !== "https:" || !target.hostname.endsWith(".trycloudflare.com")) {
        return json({ error: "invalid_target" }, 400);
      }
      await env.NOTES_TUNNELS.put("api_origin", target.origin);
      return json({ ok: true, api_origin: target.origin });
    }
    if (!url.pathname.startsWith("/api-notes/")) {
      return json({ error: "not_found" }, 404);
    }
    const apiOrigin = await env.NOTES_TUNNELS.get("api_origin");
    if (!apiOrigin) {
      return json({ error: "tunnel_not_configured" }, 503);
    }
    const upstream = new Request(apiOrigin + url.pathname + url.search, request);
    upstream.headers.delete("Host");
    const response = await fetch(upstream);
    const headers = corsHeaders(response.headers);
    headers.delete("Content-Length");
    headers.delete("Content-Encoding");
    headers.delete("Transfer-Encoding");
    return new Response(response.body, {
      status: response.status,
      statusText: response.statusText,
      headers,
    });
  },
};
