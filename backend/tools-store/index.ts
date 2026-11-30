// Supabase Edge Function: Mirsa Tools Store (tweaks, wallpapers, app tweaks, sounds, fonts).
// Auth: each app install signs in anonymously (Supabase Auth) and sends its own user JWT; verified here.
// Every upload starts as `uploading`, becomes `pending_review` once the bytes are verified, and is only listed
// after an admin approves it (x-admin-token, secret TOOLS_STORE_ADMIN_TOKEN). Files live in a private bucket and
// are served through short-lived signed URLs. Secrets (names only): TOOLS_STORE_ADMIN_TOKEN. SUPABASE_* are provided.
import { createClient } from "npm:@supabase/supabase-js@2.106.2";
import {
  MAX_PENDING_PER_USER, UUID_RE, MAX_BYTES, EXTENSIONS, extensionOf, safeFileName, cleanTarget,
  inspectHeader, readBounded, cleanText, publicItem, safeEqual, validateList, validateStars, validateUpload,
  validateEdit, validatePreviewBegin, previewKindOf, previewContentType,
  PREVIEW_MAX_COUNT, PREVIEW_MAX_IMAGE_BYTES, PREVIEW_MAX_VIDEO_BYTES,
} from "./logic.mjs";

const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
const BUCKET = "mirsa-tools";
const SIGNED_TTL = 600; // seconds
// Staged replacement uploads for item_edit (patch #13): uploads/edit/<item-id>/<uuid>/<file>.
// Preview objects (patch #9): review-previews/<item-id>/<preview-uuid>/preview-<n>.<ext>.
const EDIT_FILE_PREFIX = "uploads/edit";
const REVIEW_PREVIEWS_PREFIX = "review-previews";
// Only items in these states can be edited; uploading rows are still mid-upload,
// rejected rows stay as a record for the uploader.
const EDITABLE_STATUSES = ["approved", "pending_review", "held"];
const LIMITS: Record<string, { n: number; windowMs: number }> = {
  upload_begin: { n: 10, windowMs: 86_400_000 },
  rate: { n: 60, windowMs: 3_600_000 },
  download: { n: 120, windowMs: 3_600_000 },
  item_edit: { n: 60, windowMs: 3_600_000 },
  preview_begin: { n: 60, windowMs: 3_600_000 },
  preview_commit: { n: 60, windowMs: 3_600_000 },
};
const H = { "cache-control": "no-store", "x-content-type-options": "nosniff" };
const json = (d: unknown, s = 200) => new Response(JSON.stringify(d), { status: s, headers: { ...H, "content-type": "application/json" } });
const LIST_COLUMNS = "id,category,title,description,target_app,version,author_name,file_name,file_size,preview_path,downloads,rating_sum,rating_count,created_at";

async function user(req: Request) {
  const a = req.headers.get("authorization") ?? "";
  if (!/^Bearer [A-Za-z0-9._-]+$/.test(a)) return null;
  const { data, error } = await db.auth.getUser(a.slice(7));
  return !error && data.user ? data.user : null;
}

function isAdmin(req: Request) {
  const expected = Deno.env.get("TOOLS_STORE_ADMIN_TOKEN") ?? "";
  return expected.length >= 24 && safeEqual(req.headers.get("x-admin-token") ?? "", expected);
}

// Patch #13: item mutations (item_edit / item_get / preview_begin / preview_commit)
// accept either the admin token or the owning user's JWT. The app only shows the
// Edit button when the server said the caller may edit (admin, or the item is in
// my_uploads); the server re-checks here, so a forged client cannot edit others.
type EditAuth = { admin: boolean; uid: string | null };
async function editAuth(req: Request): Promise<EditAuth> {
  if (isAdmin(req)) return { admin: true, uid: null };
  const u = await user(req);
  return { admin: false, uid: u?.id ?? null };
}
function canEditRow(row: any, auth: EditAuth) {
  return auth.admin || (auth.uid !== null && row.uploader === auth.uid);
}

async function allow(uid: string, action: string) {
  const limit = LIMITS[action];
  if (!limit) return true;
  const { data, error } = await db.rpc("mirsa_tools_allow", {
    p_user: uid, p_action: action, p_limit: limit.n, p_window_ms: limit.windowMs,
  });
  if (error) throw new Error("rate_limit_unavailable");
  return data === true;
}

async function previews(rows: any[]): Promise<Map<string, string>> {
  const paths = rows.map((r) => r.preview_path).filter((p): p is string => typeof p === "string" && p.length > 0);
  const out = new Map<string, string>();
  if (!paths.length) return out;
  const { data } = await db.storage.from(BUCKET).createSignedUrls(paths, SIGNED_TTL);
  for (const s of data ?? []) if (s.path && s.signedUrl) out.set(s.path, s.signedUrl);
  return out;
}

async function myRatings(uid: string, ids: string[]): Promise<Map<string, number>> {
  const out = new Map<string, number>();
  if (!ids.length) return out;
  const { data } = await db.from("mirsa_tools_ratings").select("item_id,stars").eq("user_id", uid).in("item_id", ids);
  for (const r of data ?? []) out.set(r.item_id, r.stars);
  return out;
}

// Patch #13: previews of one or more items, display order first (sort_order,
// added by schema.sql) then creation order. Rows added before #13 have
// sort_order 0, which keeps their original created_at order.
async function previewsByItem(ids: string[]) {
  const out = new Map<string, any[]>();
  if (!ids.length) return out;
  const { data, error } = await db.from("mirsa_tools_previews")
    .select("id,item_id,kind,content_type,file_name,file_size,width,height,source,storage_path,status,sort_order,created_at")
    .in("item_id", ids).eq("status", "uploaded")
    .order("sort_order", { ascending: true }).order("created_at", { ascending: true });
  if (error) throw new Error("previews_unavailable");
  for (const p of data ?? []) {
    const list = out.get(p.item_id) ?? [];
    list.push(p);
    out.set(p.item_id, list);
  }
  return out;
}

// Signs every preview path in one round and marks the item's cover (icon):
// the client learns which preview is the icon without seeing storage paths.
async function signPreviewRows(rows: any[], coverPath: string | null) {
  const paths = rows.map((r) => r.storage_path);
  const { data } = paths.length
    ? await db.storage.from(BUCKET).createSignedUrls(paths, SIGNED_TTL)
    : { data: [] as any[] };
  const urls = new Map((data ?? []).map((s: any) => [s.path, s.signedUrl]));
  return rows.map(({ storage_path, ...rest }) => ({
    ...rest, is_cover: coverPath !== null && storage_path === coverPath,
    url: urls.get(storage_path) ?? null,
  }));
}

async function shape(rows: any[], uid: string) {
  const [pv, mine] = await Promise.all([previews(rows), myRatings(uid, rows.map((r) => r.id))]);
  return rows.map((r) => publicItem(r, mine.get(r.id) ?? null, r.preview_path ? pv.get(r.preview_path) ?? null : null));
}

async function list(body: any, uid: string) {
  const v = validateList(body);
  if (v.error) return json({ error: v.error }, 400);
  const { category, column, limit, offset, q } = v.value!;
  let query = db.from("mirsa_tools_items").select(LIST_COLUMNS).eq("status", "approved").eq("category", category);
  if (q) query = query.ilike("title", `%${q}%`);
  if (column === "rating_avg") {
    // Generated column (schema.sql); ties go to the item with more ratings.
    query = query.gt("rating_count", 0).order("rating_avg", { ascending: false }).order("rating_count", { ascending: false });
  } else {
    query = query.order(column, { ascending: false });
  }
  const { data, error } = await query.order("created_at", { ascending: false }).range(offset, offset + limit - 1);
  if (error) return json({ error: "server_error" }, 500);
  return json({ items: await shape(data ?? [], uid) });
}

async function myUploads(uid: string) {
  const { data, error } = await db.from("mirsa_tools_items").select(LIST_COLUMNS + ",status,review_note")
    .eq("uploader", uid).order("created_at", { ascending: false }).limit(50);
  if (error) return json({ error: "server_error" }, 500);
  const rows = (data ?? []) as any[];
  const shaped = await shape(rows, uid);
  return json({ items: shaped.map((it, i) => ({ ...it, status: rows[i].status, review_note: rows[i].review_note ?? null })) });
}

async function rate(body: any, uid: string) {
  const stars = validateStars(body.stars);
  if (!UUID_RE.test(String(body.id)) || !stars) return json({ error: "bad_request" }, 400);
  const { data, error } = await db.rpc("mirsa_tools_rate", { p_item: body.id, p_user: uid, p_stars: stars });
  if (error) return String(error.message).includes("not_found") ? json({ error: "not_found" }, 404) : json({ error: "server_error" }, 500);
  const row = Array.isArray(data) ? data[0] : data;
  const sum = row?.rating_sum ?? 0, count = row?.rating_count ?? 0;
  return json({ rating_avg: count ? Math.round((sum / count) * 10) / 10 : 0, rating_count: count, my_rating: stars });
}

async function download(body: any, uid: string) {
  if (!UUID_RE.test(String(body.id))) return json({ error: "bad_request" }, 400);
  const { data: row } = await db.from("mirsa_tools_items").select("id,storage_path,file_name").eq("id", body.id).eq("status", "approved").maybeSingle();
  if (!row) return json({ error: "not_found" }, 404);
  const { data, error } = await db.storage.from(BUCKET).createSignedUrl(row.storage_path, SIGNED_TTL, { download: row.file_name });
  if (error || !data?.signedUrl) return json({ error: "server_error" }, 500);
  await db.rpc("mirsa_tools_count_download", { p_item: row.id, p_user: uid });
  return json({ url: data.signedUrl });
}

async function uploadBegin(req: Request, body: any, uid: string) {
  const v = validateUpload(body);
  if (v.error) return json({ error: v.error }, v.error === "too_large" ? 413 : 400);
  const { count, error: countError } = await db.from("mirsa_tools_items").select("id", { count: "exact", head: true })
    .eq("uploader", uid).in("status", ["uploading", "pending_review", "held"]);
  if (countError) return json({ error: "server_error" }, 500);
  if ((count ?? 0) >= MAX_PENDING_PER_USER) return json({ error: "pending_limit" }, 429);
  const id = crypto.randomUUID();
  const path = `uploads/${uid}/${id}/${v.value!.file_name}`;
  const device = req.headers.get("x-mirsa-device") ?? "";
  const { error } = await db.from("mirsa_tools_items").insert({
    id, ...v.value!, storage_path: path, status: "uploading", uploader: uid,
    uploader_device: UUID_RE.test(device) ? device : null,
  });
  if (error) return json({ error: error.message.includes("pending_limit") ? "pending_limit" : "server_error" }, error.message.includes("pending_limit") ? 429 : 500);
  const { data, error: se } = await db.storage.from(BUCKET).createSignedUploadUrl(path, { upsert: false });
  if (se || !data?.signedUrl) { await db.from("mirsa_tools_items").delete().eq("id", id); return json({ error: "server_error" }, 500); }
  return json({ id, upload_url: data.signedUrl });
}

async function uploadCommit(req: Request, body: any, uid: string) {
  if (!UUID_RE.test(String(body.id))) return json({ error: "bad_request" }, 400);
  const { data: row, error: re } = await db.from("mirsa_tools_items").select("id,storage_path,file_size,file_ext,file_name,status")
    .eq("id", body.id).eq("uploader", uid).maybeSingle();
  if (re) return json({ error: "server_error" }, 500);
  if (!row) return json({ error: "not_found" }, 404);
  if (row.status !== "uploading") return json({ status: row.status });
  // Copy to an unpredictable service-only path BEFORE inspection. A reusable signed upload
  // capability can never mutate the reviewed object. Never publish the original uploads/ path.
  const sealed = `review/${row.id}/${crypto.randomUUID()}/${row.file_name}`;
  const { error: ce } = await db.storage.from(BUCKET).copy(row.storage_path, sealed);
  if (ce) return json({ error: "upload_unavailable" }, 409);
  const folder = sealed.split("/").slice(0, -1).join("/");
  const name = sealed.split("/").pop()!;
  const { data: objects, error: le } = await db.storage.from(BUCKET).list(folder, { limit: 5, search: name });
  if (le) { await db.storage.from(BUCKET).remove([sealed]); return json({ error: "server_error" }, 500); }
  const object = (objects ?? []).find((o: any) => o.name === name);
  const size = Number(object?.metadata?.size ?? 0);
  let flag = !object || size <= 0 || size > MAX_BYTES || size !== Number(row.file_size) ? "size_mismatch" : null;
  if (!flag) {
    const { data, error } = await db.storage.from(BUCKET).createSignedUrl(sealed, 60);
    if (error || !data?.signedUrl) { await db.storage.from(BUCKET).remove([sealed]); return json({ error: "server_error" }, 500); }
    try {
      const res = await fetch(data.signedUrl, { headers: { Range: "bytes=0-511" }, redirect: "error", signal: AbortSignal.timeout(15_000) });
      if (!res.ok) throw new Error("inspection_unavailable");
      flag = inspectHeader(row.file_ext, await readBounded(res.body, 512, true));
    } catch {
      await db.storage.from(BUCKET).remove([sealed]);
      return json({ error: "inspection_unavailable" }, 503);
    }
  }
  // Held state and owner alert outbox are committed atomically by the SQL trigger.
  // Patch #13 correction (owner, 2026-11-30): an admin upload always publishes,
  // even when the file was flagged suspicious — the reason goes into the review
  // note and the log. Only a broken file or a size mismatch stops it: those never
  // reach this point (copy/list/fetch failures return 409/500/503 above, and a
  // size mismatch stays held). The live server (v6) already behaves this way;
  // this aligns the repo with it. The first update must be pending_review (not
  // held) so the guard allows the second step to approved.
  const adminPublish = isAdmin(req) && flag !== "size_mismatch";
  const status = flag && !adminPublish ? "held" : "pending_review";
  // Optional SHA-256 of the sealed bytes, sent by the uploader (mirsa-store-add). A malformed
  // value is dropped, never stored: the column only ever holds a real 64-hex digest.
  const sha = typeof body.file_sha256 === "string" && /^[0-9a-f]{64}$/i.test(body.file_sha256)
    ? body.file_sha256.toLowerCase() : null;
  const update: Record<string, unknown> = {
    status, storage_path: sealed, submitted_at: new Date().toISOString(),
    review_note: flag ? "Held for suspicious file: " + flag : null,
  };
  if (sha) update.file_sha256 = sha;
  const { data: updated, error } = await db.from("mirsa_tools_items").update(update).eq("id", row.id).eq("uploader", uid).eq("status", "uploading").select("id");
  if (error || !updated?.length) {
    await db.storage.from(BUCKET).remove([sealed]);
    return json({ error: error ? "server_error" : "state_changed" }, error ? 500 : 409);
  }
  await db.storage.from(BUCKET).remove([row.storage_path]);
  // Patch #12: admin self-publish. The SQL guard only allows `approved` from
  // `pending_review`, so this is a second, separate update — never a shortcut
  // around the trigger (sealed review/ path, reviewed_at and a >=3-char note are
  // all set here). Patch #13: a flagged file publishes too (see above); the
  // flag reason is kept in the note and the log.
  if (adminPublish) {
    const { data: published, error: pubError } = await db.from("mirsa_tools_items").update({
      status: "approved", reviewed_at: new Date().toISOString(),
      review_note: flag ? `admin self-publish (${flag})` : "admin self-publish",
    }).eq("id", row.id).eq("uploader", uid).eq("status", "pending_review").select("id");
    if (!pubError && published?.length) {
      if (flag) console.error("tools_store_admin_publish_flagged", flag);
      return json({ status: "approved" });
    }
    // If the second step fails, the item is already safely pending_review.
  }
  return json({ status });
}

async function adminPending() {
  const { data, error } = await db.from("mirsa_tools_items")
    .select("id,category,title,description,target_app,version,author_name,file_name,file_ext,file_size,file_sha256,storage_path,preview_path,status,review_note,submitted_at,uploader_device")
    .in("status", ["pending_review", "held"]).order("submitted_at", { ascending: true }).limit(100);
  if (error) return json({ error: "server_error" }, 500);
  const rows = data ?? [];
  const ids = rows.map((r) => r.id);
  const byItem = await previewsByItem(ids);
  // One signing round for the files, so the admin sees the same bytes the
  // reviewer (Kat) saw: review_url for the file, url per preview.
  const { data: signed } = ids.length
    ? await db.storage.from(BUCKET).createSignedUrls(rows.map((r) => r.storage_path), SIGNED_TTL)
    : { data: [] as any[] };
  const urls = new Map((signed ?? []).map((s: any) => [s.path, s.signedUrl]));
  const signedPreviews: Record<string, any[]> = {};
  for (const r of rows) signedPreviews[r.id] = await signPreviewRows(byItem.get(r.id) ?? [], r.preview_path ?? null);
  return json({ items: rows.map(({ storage_path, ...r }) => ({
    ...r, file_sha256: r.file_sha256 ?? null, review_url: urls.get(storage_path) ?? null,
    previews: signedPreviews[r.id] ?? [],
  })) });
}

async function adminReview(body: any) {
  if (!UUID_RE.test(String(body.id)) || !["approve", "reject", "hold"].includes(String(body.decision))) return json({ error: "bad_request" }, 400);
  const { data: row } = await db.from("mirsa_tools_items").select("id,storage_path,status").eq("id", body.id).maybeSingle();
  if (!row) return json({ error: "not_found" }, 404);
  if (!["pending_review", "held", "approved"].includes(row.status)) return json({ error: "bad_state", status: row.status }, 409);
  const approve = body.decision === "approve";
  const hold = body.decision === "hold";
  if (hold && cleanText(body.note, 300).length < 3) return json({ error: "hold_reason_required" }, 400);
  // Acknowledgement is required for every file, including every dylib. Header checks
  // are not a review. Suspicious files cannot be approved through this endpoint.
  // Approval also requires the previews to have been reviewed: file_reviewed and
  // previews_reviewed must both be sent as true in the same request.
  if (approve && (row.status === "held" || body.file_reviewed !== true || body.previews_reviewed !== true ||
      cleanText(body.note, 300).length < 3 || !row.storage_path.startsWith("review/"))) return json({ error: "review_required" }, 409);
  const patch: Record<string, unknown> = {
    status: approve ? "approved" : hold ? "held" : "rejected", reviewed_at: new Date().toISOString(), review_note: cleanText(body.note, 300) || null,
  };
  if (approve && typeof body.preview_path === "string" && /^previews\/[A-Za-z0-9_-]{1,100}\.(png|jpg|jpeg|webp)$/.test(body.preview_path)) {
    patch.preview_path = body.preview_path;
  }
  const { data: changed, error } = await db.from("mirsa_tools_items").update(patch).eq("id", row.id).eq("status", row.status).select("id");
  if (error) return json({ error: "server_error" }, 500);
  if (!changed?.length) return json({ error: "state_changed" }, 409);
  // A rejected file is never served; remove the bytes and keep only the row for the uploader's status list.
  if (!approve && !hold) await db.storage.from(BUCKET).remove([row.storage_path]);
  return json({ ok: true, status: patch.status });
}

// ---- Patch #13: editing a store item (admin, or the user who uploaded it) ----

async function itemGet(req: Request, body: any) {
  const auth = await editAuth(req);
  if (!auth.admin && !auth.uid) return json({ error: "unauthorized" }, 401);
  if (!UUID_RE.test(String(body.id ?? ""))) return json({ error: "bad_request" }, 400);
  const { data: row, error } = await db.from("mirsa_tools_items")
    .select("id,category,title,description,target_app,version,author_name,file_name,file_size,file_sha256,status,review_note,submitted_at,storage_path,preview_path,uploader,uploader_device")
    .eq("id", body.id).maybeSingle();
  if (error) return json({ error: "server_error" }, 500);
  if (!row) return json({ error: "not_found" }, 404);
  if (!canEditRow(row, auth)) return json({ error: "forbidden" }, 403);
  const coverPath = row.preview_path ?? null;
  const { uploader: _uploader, uploader_device, preview_path: _cover, storage_path: _sealed, ...rest } = row;
  // The cover's signed URL, so the returned item is a complete representation
  // (the catalogue card falls back to it when the previews array is empty).
  const coverURL = coverPath ? (await previews([{ preview_path: coverPath }])).get(coverPath) ?? null : null;
  return json({
    item: {
      ...rest,
      preview_url: coverURL,
      uploader_device: auth.admin ? uploader_device : undefined,
      previews: await signPreviewRows((await previewsByItem([row.id])).get(row.id) ?? [], coverPath),
    },
  });
}

async function previewBegin(req: Request, body: any) {
  const auth = await editAuth(req);
  if (!auth.admin && !auth.uid) return json({ error: "unauthorized" }, 401);
  if (!auth.admin && !(await allow(auth.uid!, "preview_begin"))) return json({ error: "rate_limited" }, 429);
  const v = validatePreviewBegin(body);
  if (v) return json({ error: v }, 400);
  const { data: row, error } = await db.from("mirsa_tools_items").select("id,uploader,status").eq("id", body.id).maybeSingle();
  if (error) return json({ error: "server_error" }, 500);
  if (!row) return json({ error: "not_found" }, 404);
  if (!canEditRow(row, auth)) return json({ error: "forbidden" }, 403);
  if (!EDITABLE_STATUSES.includes(row.status)) return json({ error: "bad_state", status: row.status }, 409);
  const existing = (await previewsByItem([row.id])).get(row.id) ?? [];
  if (existing.length >= PREVIEW_MAX_COUNT) return json({ error: "too_many_previews" }, 409);
  const kind = previewKindOf(body.file_name)!;
  if (kind === "video" && existing.some((p) => p.kind === "video")) return json({ error: "too_many_videos" }, 409);
  const previewId = crypto.randomUUID();
  const path = `${REVIEW_PREVIEWS_PREFIX}/${row.id}/${previewId}/preview-${existing.length + 1}.${extensionOf(body.file_name)}`;
  const { data, error: se } = await db.storage.from(BUCKET).createSignedUploadUrl(path, { upsert: false });
  if (se || !data?.signedUrl) return json({ error: "server_error" }, 500);
  return json({ preview_id: previewId, upload_url: data.signedUrl, path });
}

async function previewCommit(req: Request, body: any) {
  const auth = await editAuth(req);
  if (!auth.admin && !auth.uid) return json({ error: "unauthorized" }, 401);
  if (!auth.admin && !(await allow(auth.uid!, "preview_commit"))) return json({ error: "rate_limited" }, 429);
  const id = String(body.id ?? "");
  const previewId = String(body.preview_id ?? "");
  if (!UUID_RE.test(id) || !UUID_RE.test(previewId)) return json({ error: "bad_request" }, 400);
  const { data: row, error } = await db.from("mirsa_tools_items").select("id,uploader,status").eq("id", id).maybeSingle();
  if (error) return json({ error: "server_error" }, 500);
  if (!row) return json({ error: "not_found" }, 404);
  if (!canEditRow(row, auth)) return json({ error: "forbidden" }, 403);
  if (!EDITABLE_STATUSES.includes(row.status)) return json({ error: "bad_state", status: row.status }, 409);
  const folder = `${REVIEW_PREVIEWS_PREFIX}/${id}/${previewId}`;
  const { data: objects, error: le } = await db.storage.from(BUCKET).list(folder, { limit: 5 });
  if (le) return json({ error: "server_error" }, 500);
  const object = (objects ?? []).find((o: any) => o.name.startsWith("preview-"));
  if (!object || !object.metadata?.size || object.metadata.size <= 0) return json({ error: "preview_missing" }, 409);
  const kind = previewKindOf(object.name);
  if (!kind) return json({ error: "bad_preview_type" }, 409);
  const max = kind === "video" ? PREVIEW_MAX_VIDEO_BYTES : PREVIEW_MAX_IMAGE_BYTES;
  if (object.metadata.size > max) {
    await db.storage.from(BUCKET).remove([`${folder}/${object.name}`]);
    return json({ error: "preview_too_large" }, 409);
  }
  const existing = (await previewsByItem([id])).get(id) ?? [];
  if (existing.some((p) => p.id === previewId)) return json({ error: "state_changed" }, 409); // replayed commit
  if (existing.length >= PREVIEW_MAX_COUNT) {
    await db.storage.from(BUCKET).remove([`${folder}/${object.name}`]);
    return json({ error: "too_many_previews" }, 409);
  }
  if (kind === "video" && existing.some((p) => p.kind === "video")) {
    await db.storage.from(BUCKET).remove([`${folder}/${object.name}`]);
    return json({ error: "too_many_videos" }, 409);
  }
  const sortOrder = existing.length ? Math.max(...existing.map((p) => Number(p.sort_order ?? 0))) + 1 : 0;
  const width = Number.isInteger(body.width) && body.width > 0 ? body.width : null;
  const height = Number.isInteger(body.height) && body.height > 0 ? body.height : null;
  const { error: ie } = await db.from("mirsa_tools_previews").insert({
    id: previewId, item_id: id, kind, content_type: previewContentType(object.name),
    file_name: object.name, file_size: object.metadata.size,
    storage_path: `${folder}/${object.name}`, status: "uploaded", source: "uploader",
    sort_order: sortOrder, width, height,
  });
  if (ie) return json({ error: "server_error" }, 500);
  return json({ preview_id: previewId, sort_order: sortOrder });
}

async function itemEdit(req: Request, body: any) {
  const auth = await editAuth(req);
  if (!auth.admin && !auth.uid) return json({ error: "unauthorized" }, 401);
  if (!auth.admin && !(await allow(auth.uid!, "item_edit"))) return json({ error: "rate_limited" }, 429);
  const v = validateEdit(body);
  if (v) return json({ error: v }, 400);
  const id = String(body.id);
  const { data: row, error } = await db.from("mirsa_tools_items")
    .select("id,category,title,description,target_app,version,file_name,file_size,file_sha256,status,review_note,preview_path,storage_path,uploader")
    .eq("id", id).maybeSingle();
  if (error) return json({ error: "server_error" }, 500);
  if (!row) return json({ error: "not_found" }, 404);
  if (!canEditRow(row, auth)) return json({ error: "forbidden" }, 403);
  const status = row.status as string;
  if (!EDITABLE_STATUSES.includes(status)) return json({ error: "bad_state", status }, 409);

  // --- File replacement, phase 1: staging. Returns a signed PUT URL; nothing
  // changes on the item yet. The commit (phase 2) sends replace_path back.
  const replaceName = typeof body.replace_file_name === "string" ? body.replace_file_name : null;
  const replaceSize = typeof body.replace_file_size === "number" ? body.replace_file_size : null;
  const replacePath = typeof body.replace_path === "string" ? body.replace_path : null;
  if (replaceName && !replacePath) {
    const ext = extensionOf(replaceName);
    if (!(EXTENSIONS as Record<string, string[]>)[row.category as string]?.includes(ext)) return json({ error: "bad_file" }, 400);
    if (replaceSize! > MAX_BYTES) return json({ error: "file_too_large" }, 413);
    const path = `${EDIT_FILE_PREFIX}/${id}/${crypto.randomUUID()}/${safeFileName(replaceName)}`;
    const { data, error: se } = await db.storage.from(BUCKET).createSignedUploadUrl(path, { upsert: false });
    if (se || !data?.signedUrl) return json({ error: "server_error" }, 500);
    return json({ upload_url: data.signedUrl, replace_path: path });
  }

  // --- File replacement, phase 2: verify the staged bytes, then seal them.
  // The old file is only deleted after the row update succeeds.
  let newFile: { storage_path: string; file_name: string; file_size: number; file_sha256: string | null; flag: string | null } | null = null;
  if (replacePath) {
    if (!replaceName || replaceSize === null) return json({ error: "bad_request" }, 400);
    const ext = extensionOf(replaceName);
    if (!(EXTENSIONS as Record<string, string[]>)[row.category as string]?.includes(ext)) return json({ error: "bad_file" }, 400);
    if (replaceSize > MAX_BYTES) return json({ error: "file_too_large" }, 413);
    const prefix = `${EDIT_FILE_PREFIX}/${id}/`;
    if (!replacePath.startsWith(prefix)) return json({ error: "bad_request" }, 400);
    const folder = replacePath.slice(0, replacePath.lastIndexOf("/"));
    const name = replacePath.slice(replacePath.lastIndexOf("/") + 1);
    const { data: objects, error: le } = await db.storage.from(BUCKET).list(folder, { limit: 5, search: name });
    if (le) return json({ error: "server_error" }, 500);
    const object = (objects ?? []).find((o: any) => o.name === name);
    if (!object || !object.metadata?.size || object.metadata.size <= 0) return json({ error: "replace_missing" }, 409);
    if (object.metadata.size !== replaceSize) {
      // Size mismatch: the staged bytes are not what was declared. Like
      // upload_commit, this stops here for everyone (patch #13 correction:
      // size_mismatch is the one exception to admin self-publish).
      await db.storage.from(BUCKET).remove([replacePath]);
      return json({ error: "size_mismatch" }, 409);
    }
    let flag: string | null = null;
    const { data: signed, error: se } = await db.storage.from(BUCKET).createSignedUrl(replacePath, 60);
    if (se || !signed?.signedUrl) return json({ error: "server_error" }, 500);
    try {
      const res = await fetch(signed.signedUrl, { headers: { Range: "bytes=0-511" }, redirect: "error", signal: AbortSignal.timeout(15_000) });
      if (!res.ok) throw new Error("inspection_unavailable");
      flag = inspectHeader(ext, await readBounded(res.body, 512, true));
    } catch {
      return json({ error: "inspection_unavailable" }, 503);
    }
    const sealed = `review/${id}/${crypto.randomUUID()}/${safeFileName(replaceName)}`;
    const { error: ce } = await db.storage.from(BUCKET).copy(replacePath, sealed);
    if (ce) return json({ error: "upload_unavailable" }, 409);
    const sha = typeof body.replace_sha256 === "string" && /^[0-9a-f]{64}$/i.test(body.replace_sha256)
      ? body.replace_sha256.toLowerCase() : null;
    newFile = { storage_path: sealed, file_name: safeFileName(replaceName), file_size: replaceSize, file_sha256: sha, flag };
  }

  // --- Previews: validate every change against the stored rows first, so a
  // bad id fails before anything is mutated.
  const existing = (await previewsByItem([id])).get(id) ?? [];
  const deleteIds: string[] = Array.isArray(body.delete_preview_ids) ? body.delete_preview_ids : [];
  if (deleteIds.find((x) => !existing.some((p) => p.id === x))) return json({ error: "bad_request" }, 400);
  const remaining = existing.filter((p) => !deleteIds.includes(p.id));
  let order = remaining.map((p) => p.id);
  if (Array.isArray(body.preview_order)) {
    const given: string[] = body.preview_order;
    const sameSet = given.length === remaining.length && new Set(given).size === given.length &&
      given.every((x) => remaining.some((p) => p.id === x));
    if (!sameSet) return json({ error: "bad_request" }, 400);
    order = given;
  }
  const iconId = body.icon_preview_id === undefined ? undefined : (body.icon_preview_id as string | null);
  if (iconId !== undefined && iconId !== null) {
    const iconRow = remaining.find((p) => p.id === iconId);
    if (!iconRow || iconRow.kind !== "image") return json({ error: "bad_request" }, 400);
  }
  const previewsChanged = deleteIds.length > 0 || Array.isArray(body.preview_order) || iconId !== undefined;
  let newPreviewPath: string | null | undefined = undefined;
  if (previewsChanged) {
    if (iconId !== undefined) {
      newPreviewPath = iconId === null ? null : remaining.find((p) => p.id === iconId)!.storage_path;
    } else {
      // Keep the cover (icon) in sync with the first image in display order.
      const firstImage = order.map((pid) => remaining.find((p) => p.id === pid)!).find((p) => p.kind === "image");
      newPreviewPath = firstImage ? firstImage.storage_path : null;
    }
  }

  // --- Metadata patch. Only fields present in the body change.
  const patch: Record<string, unknown> = {};
  if (typeof body.title === "string") patch.title = cleanText(body.title, 80);
  if (typeof body.description === "string") patch.description = cleanText(body.description, 1000);
  if (body.version !== undefined) patch.version = body.version === null ? null : cleanText(body.version, 40);
  if (typeof body.target_app === "string" && row.category === "app_tweaks") patch.target_app = cleanTarget(body.target_app);
  if (newPreviewPath !== undefined) patch.preview_path = newPreviewPath;
  if (newFile) {
    patch.storage_path = newFile.storage_path;
    patch.file_name = newFile.file_name;
    patch.file_size = newFile.file_size;
    patch.file_sha256 = newFile.file_sha256;
  }

  // --- Status. Admin edits always publish (patch #13 correction: even a
  // flagged file — size_mismatch and broken files already returned 409 above).
  // An uploader's file change goes back to review (held when flagged); a
  // metadata-only edit by the uploader keeps the current status.
  const flagged = newFile?.flag ?? null;
  const finalStatus = auth.admin ? "approved" : newFile ? (flagged ? "held" : "pending_review") : status;
  // The guard only allows `approved` from pending_review/approved, and an
  // approved file is immutable while approved — so a file change, or an edit
  // of a held item, goes through pending_review first, then to approved.
  const needsTwoStep = finalStatus === "approved" && (newFile !== null || status === "held");
  const firstStatus = needsTwoStep ? "pending_review" : finalStatus;
  const firstPatch: Record<string, unknown> = { ...patch, status: firstStatus };
  if (firstStatus === "approved" && auth.admin) {
    // Single-step approval (metadata-only edit of an approved or
    // pending_review item): the guard needs reviewed_at and a >=3-char note.
    firstPatch.reviewed_at = new Date().toISOString();
    firstPatch.review_note = "admin edit";
  }
  if (!auth.admin && newFile) {
    firstPatch.submitted_at = new Date().toISOString();
    firstPatch.review_note = flagged ? "Held for suspicious file: " + flagged : null;
  }
  const { data: updated, error: ue } = await db.from("mirsa_tools_items").update(firstPatch)
    .eq("id", id).eq("status", status).select("id");
  if (ue || !updated?.length) {
    if (newFile) await db.storage.from(BUCKET).remove([newFile.storage_path]);
    return json({ error: ue ? "server_error" : "state_changed" }, ue ? 500 : 409);
  }
  if (needsTwoStep) {
    const { data: published, error: pe } = await db.from("mirsa_tools_items").update({
      status: "approved", reviewed_at: new Date().toISOString(),
      review_note: flagged ? `admin edit (${flagged})` : "admin edit",
    }).eq("id", id).eq("status", "pending_review").select("id");
    if (pe || !published?.length) {
      // The content edit is saved; the item is safely pending_review.
      if (flagged) console.error("tools_store_admin_edit_flagged", flagged);
      return json({ ok: true, status: "pending_review", id });
    }
    if (flagged) console.error("tools_store_admin_edit_flagged", flagged);
  }
  // --- Storage cleanup, after the row update succeeded: the old sealed file,
  // the staged replacement, and the deleted previews' rows and objects.
  if (deleteIds.length) await db.from("mirsa_tools_previews").delete().in("id", deleteIds);
  const removals: string[] = [];
  if (newFile) removals.push(row.storage_path, replacePath!);
  for (const pid of deleteIds) removals.push(existing.find((x) => x.id === pid)!.storage_path);
  if (removals.length) await db.storage.from(BUCKET).remove(removals);
  // Display order: one update per preview whose position changed.
  for (let i = 0; i < order.length; i++) {
    const current = remaining.find((p) => p.id === order[i])!;
    if (Number(current.sort_order ?? 0) !== i) {
      await db.from("mirsa_tools_previews").update({ sort_order: i }).eq("id", current.id);
    }
  }
  return json({ ok: true, status: finalStatus, id });
}

Deno.serve(async (req) => {
  try {
    if (req.method !== "POST") return json({ error: "method" }, 405);
    let body;
    try { body = JSON.parse(new TextDecoder().decode(await readBounded(req.body, 16_384))); }
    catch (e) { return json({ error: "bad_request" }, String((e as Error).message) === "body_too_large" ? 413 : 400); }
    if (!body || typeof body !== "object" || Array.isArray(body)) return json({ error: "bad_request" }, 400);
    const action = String(body.action ?? "");
    if (action === "admin_pending" || action === "admin_review" || action === "admin_alerts" || action === "admin_ack_alert" || action === "admin_whoami") {
      if (!isAdmin(req)) return json({ error: "forbidden" }, 403);
      // Patch #14: the server is the single source of truth for admin status.
      // The app gates the Publish label and the review queue on this call
      // instead of trusting a locally stored token.
      if (action === "admin_whoami") return json({ is_admin: true });
      if (action === "admin_alerts") {
        const { data, error } = await db.from("mirsa_tools_alerts").select("*").is("acknowledged_at", null).order("created_at").limit(100);
        return error ? json({ error: "server_error" }, 500) : json({ alerts: data });
      }
      if (action === "admin_ack_alert") {
        if (!UUID_RE.test(String(body.id))) return json({ error: "bad_request" }, 400);
        const { error } = await db.from("mirsa_tools_alerts").update({ acknowledged_at: new Date().toISOString() }).eq("id", body.id);
        return error ? json({ error: "server_error" }, 500) : json({ ok: true });
      }
      return action === "admin_pending" ? await adminPending() : await adminReview(body);
    }
    // Patch #13: item edits carry their own dual auth (admin token or owner
    // JWT), so they run before the user-JWT gate below.
    if (action === "item_edit" || action === "item_get" || action === "preview_begin" || action === "preview_commit") {
      switch (action) {
        case "item_edit": return await itemEdit(req, body);
        case "item_get": return await itemGet(req, body);
        case "preview_begin": return await previewBegin(req, body);
        case "preview_commit": return await previewCommit(req, body);
      }
    }
    const u = await user(req);
    if (!u) return json({ error: "unauthorized" }, 401);
    if (!(await allow(u.id, action))) return json({ error: "rate_limited" }, 429);
    switch (action) {
      case "list": return await list(body, u.id);
      case "my_uploads": return await myUploads(u.id);
      case "rate": return await rate(body, u.id);
      case "download": return await download(body, u.id);
      case "upload_begin": return await uploadBegin(req, body, u.id);
      case "upload_commit": return await uploadCommit(req, body, u.id);
      default: return json({ error: "bad_request" }, 400);
    }
  } catch (e) {
    console.error("tools_store_err"); // Never log signed URLs, tokens or untrusted exception text.
    return json({ error: "server_error" }, 500);
  }
});
