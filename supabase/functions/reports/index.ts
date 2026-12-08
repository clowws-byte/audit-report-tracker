// Edge function: reports
//
// Every request must carry the caller's CCTaxLab session token in the "x-cct-token" header.
// The function checks it against the CCTaxLab Supabase project and only lets approved
// CCTaxLab staff (portal_profiles.status = 'approved') through. The action is then recorded
// under their CCTaxLab login.
//
// Actions (POST JSON body {action, id?}):
//   list              -> { me, rows }
//   file              -> { url } a 10-minute download link for a pending audit report or AWP
//   confirm_download  -> mark downloaded, record who/when, delete the PDF from storage
//   not_cct           -> mark Not CCT Client, record who/when, delete the PDF from storage
//   admin_state       -> CCTaxLab admins only: ids/status/saved_at of every row (for the Sync button)
//   ?action=admin_upload (body = file bytes, header x-meta = base64 JSON) -> admins only: add/update a waiting file (small)
//   ?action=admin_upload_url / ?action=admin_commit (header x-meta) -> admins only: one-time link to PUT a file of
//                        any size straight into storage, then record the row
//   restore           -> CCTaxLab admins only: move a report back to pending (Page 1).
//                        Its PDF was deleted, so the next sync_reports.py run re-uploads it.
//
// Deploy with JWT verification off (this function does its own check against CCTaxLab).

import { createClient } from "npm:@supabase/supabase-js@2";

// CCTaxLab portal project. The publishable key is public by design (it is in the portal's HTML).
const CCT_URL = "https://orszbsqshrzhjgtlihzc.supabase.co";
const CCT_KEY = "sb_publishable_by4wqCu53U9son8u0kp1qA_Uij0ysHW";
const BUCKET = "audit-reports";
const MIME: Record<string, string> = {
  pdf: "application/pdf",
  xlsx: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
  xlsm: "application/vnd.ms-excel.sheet.macroEnabled.12",
  xls: "application/vnd.ms-excel",
  docx: "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
  doc: "application/msword",
  zip: "application/zip",
};
const UPLOAD_EXT = new Set(["pdf", "xlsx", "xlsm", "xls", "docx", "doc", "zip"]);
const MAX_BYTES = 50 * 1024 * 1024;
const str = (v: unknown, max: number) => (typeof v === "string" && v.length <= max ? v : null);

function readMeta(req: Request) {
  let meta: Record<string, unknown>;
  try {
    const b64 = req.headers.get("x-meta") ?? "";
    meta = JSON.parse(new TextDecoder().decode(Uint8Array.from(atob(b64), (c) => c.charCodeAt(0))));
  } catch { return null; }
  const id = str(meta.id, 120);
  const docType = meta.doc_type === "awp" ? "awp" : meta.doc_type === "report" ? "report" : null;
  const ext = (str(meta.ext, 10) ?? "").toLowerCase().replace(/^\./, "");
  const fileName = str(meta.file_name, 400);
  const company = str(meta.company, 400);
  if (!id || !/^[ra]_[A-Za-z0-9_]{1,110}$/.test(id) || !docType || !UPLOAD_EXT.has(ext) || !fileName || !company) return null;
  if ((docType === "report") !== id.startsWith("r_")) return null;
  const fye = typeof meta.fye === "string" && /^\d{4}-\d{2}-\d{2}$/.test(meta.fye) ? meta.fye : null;
  const savedAt = typeof meta.saved_at === "string" && !isNaN(Date.parse(meta.saved_at)) ? meta.saved_at : null;
  return { id, docType, ext, fileName, company, fye, savedAt, obj: `${id}.${ext}`, raw: meta };
}

async function adminUpload(req: Request) {
  let meta: Record<string, unknown>;
  try {
    const b64 = req.headers.get("x-meta") ?? "";
    meta = JSON.parse(new TextDecoder().decode(Uint8Array.from(atob(b64), (c) => c.charCodeAt(0))));
  } catch {
    return { status: 400, body: { error: "Bad x-meta" } };
  }
  const id = str(meta.id, 120);
  const docType = meta.doc_type === "awp" ? "awp" : meta.doc_type === "report" ? "report" : null;
  const ext = (str(meta.ext, 10) ?? "").toLowerCase().replace(/^\./, "");
  const fileName = str(meta.file_name, 400);
  const company = str(meta.company, 400);
  if (!id || !/^[ra]_[A-Za-z0-9_]{1,110}$/.test(id) || !docType || !UPLOAD_EXT.has(ext) || !fileName || !company) {
    return { status: 400, body: { error: "Missing or invalid fields" } };
  }
  if ((docType === "report") !== id.startsWith("r_")) return { status: 400, body: { error: "id/type mismatch" } };
  const fye = typeof meta.fye === "string" && /^\d{4}-\d{2}-\d{2}$/.test(meta.fye) ? meta.fye : null;
  const savedAt = typeof meta.saved_at === "string" && !isNaN(Date.parse(meta.saved_at)) ? meta.saved_at : null;

  const { data: cur } = await admin.from("audit_reports").select("status,storage_path").eq("id", id).maybeSingle();
  if (cur && cur.status !== "pending") return { status: 200, body: { ok: true, skipped: "already_handled" } };

  const bytes = new Uint8Array(await req.arrayBuffer());
  if (!bytes.length) return { status: 400, body: { error: "Empty file" } };
  if (bytes.length > MAX_BYTES) return { status: 413, body: { error: "File larger than 50 MB" } };

  const obj = `${id}.${ext}`;
  const { error: upErr } = await admin.storage.from(BUCKET).upload(obj, bytes, { contentType: mimeOf(fileName), upsert: true });
  if (upErr) throw upErr;
  if (cur?.storage_path && cur.storage_path !== obj) await admin.storage.from(BUCKET).remove([cur.storage_path]);
  const row = {
    id, doc_type: docType, company, fye, saved_at: savedAt, file_name: fileName,
    fy_folder: str(meta.fy_folder, 20) ?? "", source_path: str(meta.source_path, 800),
    source_root: str(meta.source_root, 400), storage_path: obj, status: "pending",
  };
  const { error: rowErr } = await admin.from("audit_reports").upsert(row, { onConflict: "id" });
  if (rowErr) throw rowErr;
  return { status: 200, body: { ok: true, added: !cur, attached: !!cur && !cur.storage_path, replaced: !!cur?.storage_path } };
}

const mimeOf = (name: string) => MIME[(name.split(".").pop() ?? "").toLowerCase()] ?? "application/octet-stream";
// Address of this tool on the CCTaxLab portal tile (portal_tools.url). Used, like the June FYE
// pipeline, to read the person's View/Edit level for this tool.
const TOOL_URL = Deno.env.get("TOOL_URL") ?? "https://clowws-byte.github.io/audit-report-tracker/";

const ALLOWED_ORIGINS = (Deno.env.get("ALLOWED_ORIGINS") ?? "https://clowws-byte.github.io")
  .split(",").map((s) => s.trim()).filter(Boolean);

function cors(req: Request): Record<string, string> {
  const origin = req.headers.get("origin") ?? "";
  const allow = ALLOWED_ORIGINS.includes("*") || ALLOWED_ORIGINS.includes(origin) ? origin || "*" : ALLOWED_ORIGINS[0];
  return {
    "Access-Control-Allow-Origin": allow,
    "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-cct-token, x-client-info, x-meta",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Vary": "Origin",
  };
}

function json(req: Request, status: number, body: unknown) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...cors(req), "Content-Type": "application/json" },
  });
}

const admin = createClient(
  Deno.env.get("SUPABASE_URL")!,
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
  { auth: { persistSession: false } },
);

async function cctStaff(token: string) {
  const cct = createClient(CCT_URL, CCT_KEY, {
    auth: { persistSession: false },
    global: { headers: { Authorization: `Bearer ${token}` } },
  });
  const { data: u, error } = await cct.auth.getUser(token);
  if (error || !u?.user) return null;
  // Same check as the June FYE pipeline: the portal tile for this address gives name, admin and View/Edit level.
  const { data: acc } = await cct.rpc("portal_my_access", { p_tool: null, p_url: TOOL_URL });
  const row = Array.isArray(acc) ? acc[0] : null;
  if (row) {
    return { id: u.user.id, email: row.email ?? u.user.email ?? "", name: row.full_name ?? "", isAdmin: !!row.is_admin, canEdit: !!row.can_edit };
  }
  // Tile not set up yet: fall back to approved staff (as the June pipeline does).
  const { data: prof } = await cct
    .from("portal_profiles")
    .select("email,full_name,status,is_admin")
    .eq("id", u.user.id)
    .maybeSingle();
  if (!prof || prof.status !== "approved") return null;
  return { id: u.user.id, email: prof.email ?? u.user.email ?? "", name: prof.full_name ?? "", isAdmin: !!prof.is_admin, canEdit: true };
}

async function finish(id: string, status: "downloaded" | "not_cct_client", who: { id: string; email: string; name: string }) {
  const { data: row, error } = await admin
    .from("audit_reports")
    .update({
      status,
      action_by_id: who.id,
      action_by_email: who.email,
      action_by_name: who.name,
      action_at: new Date().toISOString(),
    })
    .eq("id", id)
    .eq("status", "pending")
    .select("id,storage_path")
    .maybeSingle();
  if (error) throw error;
  if (!row) return { ok: false, reason: "already_done" };
  if (row.storage_path) {
    const { error: rmErr } = await admin.storage.from(BUCKET).remove([row.storage_path]);
    if (!rmErr) await admin.from("audit_reports").update({ storage_path: null }).eq("id", id);
    else return { ok: true, warning: "recorded, but the PDF could not be removed from storage" };
  }
  return { ok: true };
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors(req) });
  if (req.method !== "POST") return json(req, 405, { error: "POST only" });

  const token = req.headers.get("x-cct-token") ?? "";
  if (!token) return json(req, 401, { error: "Sign in to CCTaxLab first." });
  const who = await cctStaff(token);
  if (!who) return json(req, 403, { error: "Your CCTaxLab account is not approved for this tool." });

  const qa = new URL(req.url).searchParams.get("action");
  if (qa === "admin_upload_url" || qa === "admin_commit") {
    if (!who.isAdmin) return json(req, 403, { error: "Only CCTaxLab admins can sync files." });
    try {
      const m = readMeta(req);
      if (!m) return json(req, 400, { error: "Missing or invalid fields" });
      const { data: cur } = await admin.from("audit_reports").select("status,storage_path").eq("id", m.id).maybeSingle();
      if (cur && cur.status !== "pending") return json(req, 200, { ok: true, skipped: "already_handled" });
      if (qa === "admin_upload_url") {
        const { data, error } = await admin.storage.from(BUCKET).createSignedUploadUrl(m.obj, { upsert: true });
        if (error || !data) throw error ?? new Error("no upload url");
        return json(req, 200, { ok: true, signedUrl: data.signedUrl });
      }
      const { data: there } = await admin.storage.from(BUCKET).exists(m.obj);
      if (!there) return json(req, 400, { error: "File not found in storage; upload it first" });
      if (cur?.storage_path && cur.storage_path !== m.obj) await admin.storage.from(BUCKET).remove([cur.storage_path]);
      const row = {
        id: m.id, doc_type: m.docType, company: m.company, fye: m.fye, saved_at: m.savedAt, file_name: m.fileName,
        fy_folder: str(m.raw.fy_folder, 20) ?? "", source_path: str(m.raw.source_path, 800),
        source_root: str(m.raw.source_root, 400), storage_path: m.obj, status: "pending",
      };
      const { error: rowErr } = await admin.from("audit_reports").upsert(row, { onConflict: "id" });
      if (rowErr) throw rowErr;
      return json(req, 200, { ok: true, added: !cur, attached: !!cur && !cur.storage_path, replaced: !!cur?.storage_path });
    } catch (e) {
      console.error(e);
      return json(req, 500, { error: "Server error. Please try again." });
    }
  }

  if (qa === "admin_upload") {
    if (!who.isAdmin) return json(req, 403, { error: "Only CCTaxLab admins can sync files." });
    try {
      const out = await adminUpload(req);
      return json(req, out.status, out.body);
    } catch (e) {
      console.error(e);
      return json(req, 500, { error: "Server error. Please try again." });
    }
  }

  let body: { action?: string; id?: string } = {};
  try { body = await req.json(); } catch { /* empty body */ }

  const changes = ["file", "confirm_download", "not_cct", "restore"];
  if (changes.includes(body.action ?? "") && !who.canEdit) {
    return json(req, 403, { error: "You have view-only access to this tool in CCTaxLab." });
  }

  try {
    switch (body.action) {
      case "list": {
        const { data, error } = await admin
          .from("audit_reports")
          .select("id,doc_type,company,fye,fy_folder,saved_at,file_name,status,storage_path,action_by_email,action_by_name,action_at,restored_by_email,restored_by_name,restored_at")
          .order("saved_at", { ascending: false });
        if (error) throw error;
        return json(req, 200, { me: { email: who.email, name: who.name, isAdmin: who.isAdmin, canEdit: who.canEdit }, rows: data });
      }
      case "file": {
        if (!body.id) return json(req, 400, { error: "id required" });
        const { data: row } = await admin
          .from("audit_reports").select("file_name,storage_path,status").eq("id", body.id).maybeSingle();
        if (!row || row.status !== "pending" || !row.storage_path) return json(req, 404, { error: "This file is no longer available to download." });
        const { data, error } = await admin.storage.from(BUCKET).createSignedUrl(row.storage_path, 600, { download: row.file_name });
        if (error || !data) return json(req, 404, { error: "The file could not be found in storage." });
        return json(req, 200, { url: data.signedUrl, name: row.file_name });
      }
      case "confirm_download": {
        if (!body.id) return json(req, 400, { error: "id required" });
        return json(req, 200, await finish(body.id, "downloaded", who));
      }
      case "not_cct": {
        if (!body.id) return json(req, 400, { error: "id required" });
        return json(req, 200, await finish(body.id, "not_cct_client", who));
      }
      case "admin_state": {
        if (!who.isAdmin) return json(req, 403, { error: "Only CCTaxLab admins can sync files." });
        const { data, error } = await admin.from("audit_reports").select("id,status,saved_at,storage_path");
        if (error) throw error;
        return json(req, 200, (data ?? []).map((r) => ({ id: r.id, status: r.status, saved_at: r.saved_at, has_file: !!r.storage_path })));
      }
      case "restore": {
        if (!who.isAdmin) return json(req, 403, { error: "Only CCTaxLab admins can restore reports." });
        if (!body.id) return json(req, 400, { error: "id required" });
        const { data: row, error } = await admin
          .from("audit_reports")
          .update({
            status: "pending",
            restored_by_email: who.email,
            restored_by_name: who.name,
            restored_at: new Date().toISOString(),
            action_by_id: null, action_by_email: null, action_by_name: null, action_at: null,
          })
          .eq("id", body.id)
          .neq("status", "pending")
          .select("id,storage_path")
          .maybeSingle();
        if (error) throw error;
        return json(req, 200, row ? { ok: true, needsPdf: !row.storage_path } : { ok: false, reason: "already_pending" });
      }
      default:
        return json(req, 400, { error: "Unknown action" });
    }
  } catch (e) {
    console.error(e);
    return json(req, 500, { error: "Server error. Please try again." });
  }
});
