// Edge function: ingest
//
// Used only by the uploader on the office PC (sync.ps1). It can ADD files and rows for audit
// reports / AWPs that are still waiting. It cannot list file contents, download anything, or touch
// reports already downloaded or marked Not CCT Client.
//
// Auth: header "x-ingest-token". Only the SHA-256 hash of the token is stored here, so this file
// is safe in a public repository. The token itself lives in settings.txt on the office PC.
//
//   POST ?action=state                       -> [{ id, status, saved_at, has_file }]
//   POST ?action=upload  (body = file bytes)  header "x-meta" = base64(JSON row)   (small files)
//   POST ?action=upload_url                    header "x-meta" -> { signedUrl } one-time link to PUT the file
//                                              straight into storage (any size the bucket allows)
//   POST ?action=commit                        header "x-meta" -> adds/updates the row once the file is there
//
// Deploy with JWT verification off.

import { createClient } from "npm:@supabase/supabase-js@2";

const TOKEN_SHA256 = "cada3ba791d908493a99acb7d0004b4bf54680f88867cd3b70f3b4752085c21b";
const BUCKET = "audit-reports";
const MAX_BYTES = 50 * 1024 * 1024; // for ?action=upload only; bigger files use upload_url
const EXT = new Set([".pdf", ".xlsx", ".xlsm", ".xls", ".docx", ".doc", ".zip"]);
const MIME: Record<string, string> = {
  ".pdf": "application/pdf",
  ".xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
  ".xlsm": "application/vnd.ms-excel.sheet.macroEnabled.12",
  ".xls": "application/vnd.ms-excel",
  ".docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
  ".doc": "application/msword",
  ".zip": "application/zip",
};

const admin = createClient(
  Deno.env.get("SUPABASE_URL")!,
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
  { auth: { persistSession: false } },
);

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "content-type, x-ingest-token, x-meta",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { ...CORS, "Content-Type": "application/json" } });

async function sha256(s: string) {
  const buf = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s));
  return [...new Uint8Array(buf)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

function sameLength(a: string, b: string) {
  if (a.length !== b.length) return false;
  let d = 0;
  for (let i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return d === 0;
}

const str = (v: unknown, max: number) => (typeof v === "string" && v.length <= max ? v : null);

type Meta = { id: string; docType: string; ext: string; fileName: string; company: string; fye: string | null; savedAt: string | null; obj: string; raw: Record<string, unknown> };
function readMeta(req: Request): Meta | null {
  let meta: Record<string, unknown>;
  try {
    const b64 = req.headers.get("x-meta") ?? "";
    meta = JSON.parse(new TextDecoder().decode(Uint8Array.from(atob(b64), (c) => c.charCodeAt(0))));
  } catch { return null; }
  const id = str(meta.id, 120);
  const docType = meta.doc_type === "awp" ? "awp" : meta.doc_type === "report" ? "report" : null;
  const ext = (str(meta.ext, 10) ?? "").toLowerCase();
  const fileName = str(meta.file_name, 400);
  const company = str(meta.company, 400);
  if (!id || !/^[ra]_[A-Za-z0-9_]{1,110}$/.test(id) || !docType || !EXT.has(ext) || !fileName || !company) return null;
  if ((docType === "report") !== id.startsWith("r_")) return null;
  const fye = typeof meta.fye === "string" && /^\d{4}-\d{2}-\d{2}$/.test(meta.fye) ? meta.fye : null;
  const savedAt = typeof meta.saved_at === "string" && !isNaN(Date.parse(meta.saved_at)) ? meta.saved_at : null;
  return { id, docType, ext, fileName, company, fye, savedAt, obj: id + ext, raw: meta };
}
async function saveRow(m: Meta, cur: { storage_path: string | null } | null) {
  if (cur?.storage_path && cur.storage_path !== m.obj) await admin.storage.from(BUCKET).remove([cur.storage_path]);
  const row = {
    id: m.id, doc_type: m.docType, company: m.company, fye: m.fye, saved_at: m.savedAt, file_name: m.fileName,
    fy_folder: str(m.raw.fy_folder, 20) ?? "", source_path: str(m.raw.source_path, 800),
    source_root: str(m.raw.source_root, 400), storage_path: m.obj, status: "pending",
  };
  const { error } = await admin.from("audit_reports").upsert(row, { onConflict: "id" });
  if (error) throw error;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return json(405, { error: "POST only" });
  const token = req.headers.get("x-ingest-token") ?? "";
  if (!token || !sameLength(await sha256(token), TOKEN_SHA256)) return json(401, { error: "Bad upload token" });

  const action = new URL(req.url).searchParams.get("action");
  try {
    if (action === "state") {
      const { data, error } = await admin.from("audit_reports").select("id,status,saved_at,storage_path");
      if (error) throw error;
      return json(200, (data ?? []).map((r) => ({ id: r.id, status: r.status, saved_at: r.saved_at, has_file: !!r.storage_path })));
    }

    if (action === "upload_url" || action === "commit") {
      const m = readMeta(req);
      if (!m) return json(400, { error: "Missing or invalid fields" });
      const { data: cur } = await admin.from("audit_reports").select("status,storage_path").eq("id", m.id).maybeSingle();
      if (cur && cur.status !== "pending") return json(200, { ok: true, skipped: "already_handled" });
      if (action === "upload_url") {
        const { data, error } = await admin.storage.from(BUCKET).createSignedUploadUrl(m.obj, { upsert: true });
        if (error || !data) throw error ?? new Error("no upload url");
        return json(200, { ok: true, signedUrl: data.signedUrl });
      }
      const { data: there } = await admin.storage.from(BUCKET).exists(m.obj);
      if (!there) return json(400, { error: "File not found in storage; upload it first" });
      await saveRow(m, cur);
      return json(200, { ok: true, added: !cur, replaced: !!cur });
    }

    if (action === "upload") {
      let meta: Record<string, unknown>;
      try {
        const b64 = req.headers.get("x-meta") ?? "";
        meta = JSON.parse(new TextDecoder().decode(Uint8Array.from(atob(b64), (c) => c.charCodeAt(0))));
      } catch {
        return json(400, { error: "Bad x-meta" });
      }
      const id = str(meta.id, 120);
      const docType = meta.doc_type === "awp" ? "awp" : meta.doc_type === "report" ? "report" : null;
      const ext = (str(meta.ext, 10) ?? "").toLowerCase();
      const fileName = str(meta.file_name, 400);
      const company = str(meta.company, 400);
      if (!id || !/^[ra]_[A-Za-z0-9_]{1,110}$/.test(id) || !docType || !EXT.has(ext) || !fileName || !company) {
        return json(400, { error: "Missing or invalid fields" });
      }
      if (docType === "report" && !id.startsWith("r_")) return json(400, { error: "id/type mismatch" });
      if (docType === "awp" && !id.startsWith("a_")) return json(400, { error: "id/type mismatch" });
      const fye = typeof meta.fye === "string" && /^\d{4}-\d{2}-\d{2}$/.test(meta.fye) ? meta.fye : null;
      const savedAt = typeof meta.saved_at === "string" && !isNaN(Date.parse(meta.saved_at)) ? meta.saved_at : null;

      const { data: cur } = await admin.from("audit_reports").select("status,storage_path").eq("id", id).maybeSingle();
      if (cur && cur.status !== "pending") return json(200, { ok: true, skipped: "already_handled" });

      const body = new Uint8Array(await req.arrayBuffer());
      if (!body.length) return json(400, { error: "Empty file" });
      if (body.length > MAX_BYTES) return json(413, { error: "File larger than 50 MB" });

      const obj = id + ext;
      const { error: upErr } = await admin.storage.from(BUCKET).upload(obj, body, { contentType: MIME[ext], upsert: true });
      if (upErr) throw upErr;
      if (cur?.storage_path && cur.storage_path !== obj) await admin.storage.from(BUCKET).remove([cur.storage_path]);

      const row = {
        id, doc_type: docType, company, fye, saved_at: savedAt, file_name: fileName,
        fy_folder: str(meta.fy_folder, 20) ?? "", source_path: str(meta.source_path, 800),
        source_root: str(meta.source_root, 400), storage_path: obj, status: "pending",
      };
      const { error: rowErr } = await admin.from("audit_reports").upsert(row, { onConflict: "id" });
      if (rowErr) throw rowErr;
      return json(200, { ok: true, added: !cur, replaced: !!cur });
    }

    return json(400, { error: "Unknown action" });
  } catch (e) {
    console.error(e);
    return json(500, { error: "Server error" });
  }
});
