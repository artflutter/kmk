// Supabase Edge Function: supabase-proxy
// Stateless, strictly allowlisted CORS proxy for the Supabase Management API
// so static web apps (https://artflutter.github.io/kmk/) can let users connect
// their own Supabase account via a Personal Access Token (sbp_...).
//
// Security hardening:
// - Rejects disallowed browser Origin headers BEFORE making any upstream call.
// - Strict allowlist: ONLY GET /v1/projects and GET /v1/projects/:ref/api-keys.
// - Strips ALL privileged/secret keys (service_role, sb_secret_*) server-side
//   so only public client keys (sb_publishable_* or legacy anon) ever cross the wire.
// - Cache-Control: no-store on every response; never logs or persists PATs.

const PROD_ORIGIN = "https://artflutter.github.io";
const LOCALHOST_RE = /^http:\/\/(localhost|127\.0\.0\.1)(:\d+)?$/;
const PROJECTS_LIST_RE = /^\/v1\/projects$/;
const PROJECT_KEYS_RE = /^\/v1\/projects\/([a-z0-9]{10,30})\/api-keys$/;
const MAX_POST_BYTES = 4096;

function isAllowedOrigin(origin: string | null): boolean {
  if (!origin) return true; // Non-browser CLI/curl health checks
  return origin === PROD_ORIGIN || LOCALHOST_RE.test(origin);
}

function corsHeadersFor(origin: string | null): Record<string, string> {
  const allowOrigin =
    origin && (origin === PROD_ORIGIN || LOCALHOST_RE.test(origin))
      ? origin
      : PROD_ORIGIN;
  return {
    "Access-Control-Allow-Origin": allowOrigin,
    "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
    "Access-Control-Allow-Headers":
      "Authorization, Content-Type, x-client-info, apikey, x-supabase-pat",
    "Access-Control-Expose-Headers": "Retry-After",
    "Access-Control-Max-Age": "86400",
    "Cache-Control": "no-store",
    "Vary": "Origin",
  };
}

function jsonResponse(
  body: unknown,
  status: number,
  origin: string | null,
  extraHeaders?: Record<string, string>,
): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      ...corsHeadersFor(origin),
      ...(extraHeaders ?? {}),
      "Content-Type": "application/json; charset=utf-8",
    },
  });
}

function validateAllowedRoute(
  rawTarget: string,
): { upstreamUrl: string; isApiKeysRoute: boolean } | null {
  let parsed: URL;
  try {
    parsed = new URL(rawTarget, "https://api.supabase.com");
  } catch {
    return null;
  }
  if (parsed.origin !== "https://api.supabase.com") return null;
  const pathname = parsed.pathname.replace(/\/+$/, "");
  if (pathname.includes("..")) return null;

  if (PROJECTS_LIST_RE.test(pathname)) {
    return {
      upstreamUrl: "https://api.supabase.com/v1/projects",
      isApiKeysRoute: false,
    };
  }

  const keyMatch = PROJECT_KEYS_RE.exec(pathname);
  if (keyMatch) {
    const ref = keyMatch[1];
    const reveal = parsed.searchParams.get("reveal");
    const suffix = reveal === "true" ? "?reveal=true" : "";
    return {
      upstreamUrl: `https://api.supabase.com/v1/projects/${ref}/api-keys${suffix}`,
      isApiKeysRoute: true,
    };
  }

  return null;
}

function extractPat(req: Request): string | null {
  const custom = req.headers.get("x-supabase-pat")?.trim();
  if (custom && custom.startsWith("sbp_")) return custom;

  const auth = req.headers.get("authorization")?.trim();
  if (auth && auth.toLowerCase().startsWith("bearer ")) {
    const token = auth.slice(7).trim();
    if (token.startsWith("sbp_")) return token;
  }
  return null;
}

function decodeJwtRole(token: string): string | null {
  const parts = token.split(".");
  if (parts.length !== 3) return null;
  try {
    const b64 = parts[1].replace(/-/g, "+").replace(/_/g, "/");
    const padded = b64 + "=".repeat((4 - (b64.length % 4)) % 4);
    const decoded = JSON.parse(atob(padded));
    return typeof decoded?.role === "string" ? decoded.role : null;
  } catch {
    return null;
  }
}

interface RawApiKey {
  id?: string | null;
  name?: string | null;
  api_key?: string | null;
  type?: string | null;
  prefix?: string | null;
  description?: string | null;
}

// Strip ALL privileged keys (sb_secret_*, service_role, etc.) before returning!
function filterPublicApiKeys(raw: unknown): RawApiKey[] {
  if (!Array.isArray(raw)) return [];
  const safe: RawApiKey[] = [];

  for (const item of raw) {
    if (!item || typeof item !== "object") continue;
    const rec = item as RawApiKey;
    const keyVal = typeof rec.api_key === "string" ? rec.api_key.trim() : "";
    const type = typeof rec.type === "string" ? rec.type.toLowerCase() : "";
    const name = typeof rec.name === "string" ? rec.name.toLowerCase() : "";
    const id = typeof rec.id === "string" ? rec.id.toLowerCase() : "";

    // Explicitly block secret / service_role keys unconditionally
    if (
      type === "secret" ||
      name.includes("service_role") ||
      name.includes("secret") ||
      keyVal.startsWith("sb_secret_")
    ) {
      continue;
    }

    // Modern publishable key: type === "publishable" and starts with sb_publishable_
    if (type === "publishable" && keyVal.startsWith("sb_publishable_")) {
      safe.push({
        id: rec.id ?? null,
        name: rec.name ?? "publishable",
        type: "publishable",
        api_key: keyVal,
        description: rec.description ?? null,
      });
      continue;
    }

    // Legacy anon JWT key: name/id === "anon" AND decoded JWT role === "anon"
    if ((name === "anon" || id === "anon") && keyVal.startsWith("eyJ")) {
      const role = decodeJwtRole(keyVal);
      if (role === "anon") {
        safe.push({
          id: rec.id ?? "anon",
          name: rec.name ?? "anon",
          type: "legacy",
          api_key: keyVal,
          description: rec.description ?? null,
        });
      }
    }
  }

  return safe;
}

Deno.serve(async (req: Request): Promise<Response> => {
  const origin = req.headers.get("origin");

  // 1. Reject disallowed browser origins BEFORE doing any upstream work
  if (origin && !isAllowedOrigin(origin)) {
    return jsonResponse({ error: "Origin not allowed." }, 403, origin);
  }

  // 2. CORS Preflight
  if (req.method === "OPTIONS") {
    return new Response(null, {
      status: 200,
      headers: corsHeadersFor(origin),
    });
  }

  if (req.method !== "GET" && req.method !== "POST") {
    return jsonResponse(
      { error: "Method not allowed. Use GET, POST, or OPTIONS." },
      405,
      origin,
    );
  }

  // 3. Extract target path
  const reqUrl = new URL(req.url);
  let targetPath = "";

  const marker = "/supabase-proxy";
  const markerIdx = reqUrl.pathname.indexOf(marker);
  if (markerIdx >= 0) {
    const tail = reqUrl.pathname.slice(markerIdx + marker.length);
    if (tail && tail !== "/") {
      targetPath = tail + reqUrl.search;
    }
  }

  if (!targetPath) {
    const qPath = reqUrl.searchParams.get("path");
    if (qPath) targetPath = qPath;
  }

  if (!targetPath && req.method === "POST") {
    try {
      const text = await req.text();
      if (text.length <= MAX_POST_BYTES) {
        const payload = JSON.parse(text);
        if (payload && typeof payload.path === "string") {
          targetPath = payload.path;
        }
      }
    } catch {
      // Fall through to 403
    }
  }

  // 4. Enforce strict Management API route allowlist
  const route = validateAllowedRoute(targetPath);
  if (!route) {
    return jsonResponse(
      {
        error:
          "Forbidden path. Allowed endpoints: GET /v1/projects and GET /v1/projects/:ref/api-keys?reveal=true.",
      },
      403,
      origin,
    );
  }

  // 5. Extract user PAT
  const pat = extractPat(req);
  if (!pat) {
    return jsonResponse(
      {
        error:
          "Missing or invalid Supabase Personal Access Token (expected sbp_...).",
      },
      401,
      origin,
    );
  }

  // 6. Proxy request to Supabase Management API with timeout & no redirects
  try {
    const upstream = await fetch(route.upstreamUrl, {
      method: "GET",
      redirect: "error",
      signal: AbortSignal.timeout(15000),
      headers: {
        Authorization: `Bearer ${pat}`,
        Accept: "application/json",
      },
    });

    const extra: Record<string, string> = {};
    const retryAfter = upstream.headers.get("retry-after");
    if (retryAfter) extra["Retry-After"] = retryAfter;

    const text = await upstream.text();

    // Never leak secret/service_role keys from api-keys endpoint!
    if (upstream.ok && route.isApiKeysRoute) {
      try {
        const parsed = JSON.parse(text);
        const filtered = filterPublicApiKeys(parsed);
        return jsonResponse(filtered, 200, origin, extra);
      } catch {
        return jsonResponse(
          { error: "Unexpected response from Supabase Management API." },
          502,
          origin,
        );
      }
    }

    return new Response(text, {
      status: upstream.status,
      headers: {
        ...corsHeadersFor(origin),
        ...extra,
        "Content-Type":
          upstream.headers.get("content-type") ??
          "application/json; charset=utf-8",
      },
    });
  } catch {
    return jsonResponse(
      { error: "Unable to reach Supabase Management API." },
      502,
      origin,
    );
  }
});
