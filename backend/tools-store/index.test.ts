// No network or real credentials. Runs the real handler with a fake Supabase HTTP boundary.
import assert from "node:assert/strict";
Deno.env.set("SUPABASE_URL", "https://test.invalid");
Deno.env.set("SUPABASE_SERVICE_ROLE_KEY", "test-service-role");
Deno.env.set("TOOLS_STORE_ADMIN_TOKEN", "test-admin-token-at-least-24-chars");
let handler: (r: Request) => Promise<Response>;
const originalServe = Deno.serve;
(Deno as any).serve = (fn: typeof handler) => { handler = fn; };
await import("./index.ts");
(Deno as any).serve = originalServe;

const uid = "11111111-1111-1111-1111-111111111111";
const id = "22222222-2222-2222-2222-222222222222";
const other = "33333333-3333-3333-3333-333333333333";
let route: (url: URL, init: RequestInit) => Response;
let calls: { url: URL; init: RequestInit }[] = [];
const originalFetch = globalThis.fetch;
const response = (v: unknown, status = 200) => new Response(JSON.stringify(v), { status, headers: { "content-type": "application/json" } });
function reset(fn: typeof route) {
  calls = []; route = fn;
  globalThis.fetch = ((input: string | URL | Request, init: RequestInit = {}) => {
    const url = new URL(typeof input === "object" && "url" in input ? input.url : String(input));
    calls.push({ url, init });
    if (url.pathname === "/auth/v1/user") return Promise.resolve(response({ id: uid, role: "authenticated" }));
    return Promise.resolve(route(url, init));
  }) as typeof fetch;
}
async function request(body: unknown, admin = false, auth = true, adminToken?: string) {
  const headers: Record<string, string> = { "content-type": "application/json" };
  if (auth) headers.authorization = "Bearer test.jwt.signature";
  if (adminToken !== undefined) headers["x-admin-token"] = adminToken;
  else if (admin) headers["x-admin-token"] = "test-admin-token-at-least-24-chars";
  const r = await handler!(new Request("https://edge.invalid", { method: "POST", headers, body: JSON.stringify(body) }));
  return { status: r.status, body: await r.json() };
}
const row = { id, storage_path: "uploads/test/a.dylib", file_size: 4, file_ext: "dylib", file_name: "a.dylib", status: "uploading" };

Deno.test("real handler security regressions with mocked Supabase", async () => {
  try {
    reset(() => { throw new Error("unexpected DB"); });
    assert.equal((await request({ action: "admin_pending" })).status, 403);
    assert.equal((await request({ action: "download", id }, false, false)).status, 401);
    assert.equal((await request({ action: "list", q: "x".repeat(17_000) })).status, 413);

    // Patch #14: admin_whoami — valid token -> 200 {is_admin: true} with no
    // user JWT and no DB access; wrong or missing token -> 403.
    reset(() => { throw new Error("unexpected DB"); });
    const whoami = await request({ action: "admin_whoami" }, true, false);
    assert.equal(whoami.status, 200, JSON.stringify(whoami));
    assert.equal(whoami.body.is_admin, true);
    assert.equal((await request({ action: "admin_whoami" }, false, true, "wrong-token")).status, 403);
    assert.equal((await request({ action: "admin_whoami" })).status, 403);

    reset((url) => {
      assert.equal(url.pathname, "/rest/v1/rpc/mirsa_tools_allow");
      return response({ message: "database unavailable" }, 500);
    });
    assert.equal((await request({ action: "download", id })).status, 500);
    assert.ok(!calls.some(c => c.url.pathname.includes("storage")));

    reset((url) => {
      if (url.pathname.includes("rpc/")) return response(true);
      assert.equal(url.searchParams.get("status"), "eq.approved");
      return response(null);
    });
    assert.equal((await request({ action: "download", id })).status, 404);
    assert.ok(!calls.some(c => c.url.pathname.includes("storage")));

    reset((url) => {
      assert.equal(url.searchParams.get("uploader"), "eq." + uid);
      assert.equal(url.searchParams.get("id"), "eq." + other);
      return response(null);
    });
    assert.equal((await request({ action: "upload_commit", id: other })).status, 404);

    for (const suspicious of [false, true]) {
      let sealed = "";
      reset((url, init) => {
        if (url.pathname === "/rest/v1/mirsa_tools_items" && init.method !== "PATCH") return response(row);
        if (url.pathname.endsWith("/copy")) {
          sealed = JSON.parse(String(init.body)).destinationKey;
          assert.ok(sealed.startsWith("review/" + id + "/"));
          return response({ Key: sealed });
        }
        if (url.pathname.endsWith("/list/mirsa-tools")) return response([{ name: row.file_name, metadata: { size: 4 } }]);
        if (url.pathname.includes("/object/sign/")) return response({ signedURL: "/object/sign/mirsa-tools/" + sealed + "?token=test" });
        if (url.pathname.includes("/storage/v1/object/sign/") || url.pathname.includes("/object/sign/")) throw new Error("unexpected");
        if (url.pathname === "/rest/v1/mirsa_tools_items" && init.method === "PATCH") {
          const patch = JSON.parse(String(init.body));
          assert.equal(patch.storage_path, sealed);
          assert.equal(patch.status, suspicious ? "held" : "pending_review");
          assert.equal(url.searchParams.get("status"), "eq.uploading");
          return response([{ id }]);
        }
        if (url.pathname === "/storage/v1/object/mirsa-tools" && init.method === "DELETE") return response([]);
        throw new Error("unexpected " + url.pathname);
      });
      // Signed URL fetch uses the same path as createSignedUrl, distinguished by method.
      const baseRoute = route;
      route = (url, init) => {
        if (url.pathname.includes("/object/sign/") && (!init.method || init.method === "GET")) {
          assert.equal((init.headers as Record<string,string>).Range, "bytes=0-511");
          return new Response(suspicious ? new Uint8Array([35,33,47,98]) : new Uint8Array([0xcf,0xfa,0xed,0xfe]));
        }
        return baseRoute(url, init);
      };
      const result = await request({ action: "upload_commit", id });
      assert.equal(result.status, 200, JSON.stringify(result));
      assert.equal(result.body.status, suspicious ? "held" : "pending_review");
    }

    // Patch #12: admin self-publish — a valid admin token approves at upload_commit;
    // a missing or wrong token keeps the normal pending_review path.
    for (const adminToken of [undefined, "wrong-token", "test-admin-token-at-least-24-chars"]) {
      const isAdmin = adminToken === "test-admin-token-at-least-24-chars";
      let sealed = "";
      const patches: { patch: any; status: string | null }[] = [];
      reset((url, init) => {
        if (url.pathname === "/rest/v1/mirsa_tools_items" && init.method !== "PATCH") return response(row);
        if (url.pathname.endsWith("/copy")) {
          sealed = JSON.parse(String(init.body)).destinationKey;
          return response({ Key: sealed });
        }
        if (url.pathname.endsWith("/list/mirsa-tools")) return response([{ name: row.file_name, metadata: { size: 4 } }]);
        if (url.pathname.includes("/object/sign/")) return response({ signedURL: "/object/sign/mirsa-tools/" + sealed + "?token=test" });
        if (url.pathname === "/rest/v1/mirsa_tools_items" && init.method === "PATCH") {
          const patch = JSON.parse(String(init.body));
          patches.push({ patch, status: url.searchParams.get("status") });
          return response([{ id }]);
        }
        if (url.pathname === "/storage/v1/object/mirsa-tools" && init.method === "DELETE") return response([]);
        throw new Error("unexpected " + url.pathname);
      });
      const baseRoute = route;
      route = (url, init) => {
        if (url.pathname.includes("/object/sign/") && (!init.method || init.method === "GET")) {
          return new Response(new Uint8Array([0xcf, 0xfa, 0xed, 0xfe]));
        }
        return baseRoute(url, init);
      };
      const result = await request({ action: "upload_commit", id }, false, true, adminToken);
      assert.equal(result.status, 200, JSON.stringify(result));
      assert.equal(result.body.status, isAdmin ? "approved" : "pending_review");
      assert.equal(patches.length, isAdmin ? 2 : 1, "admin publishes in a second update, others in one");
      assert.equal(patches[0].patch.status, "pending_review");
      assert.equal(patches[0].patch.storage_path, sealed);
      assert.equal(patches[0].status, "eq.uploading");
      if (isAdmin) {
        assert.equal(patches[1].patch.status, "approved");
        assert.equal(patches[1].status, "eq.pending_review", "guard only allows approved from pending_review");
        assert.ok(patches[1].patch.reviewed_at);
        assert.equal(patches[1].patch.review_note, "admin self-publish");
      }
    }

    reset(() => response({ ...row, storage_path: "review/test/a", status: "held" }));
    assert.equal((await request({ action: "admin_review", id, decision: "approve", file_reviewed: true, note: "reviewed" }, true)).status, 409);
    assert.ok(!calls.some(c => c.init.method === "PATCH"));
    reset(() => response({ ...row, storage_path: "review/test/a", status: "pending_review" }));
    assert.equal((await request({ action: "admin_review", id, decision: "approve" }, true)).status, 409);
    assert.ok(!calls.some(c => c.init.method === "PATCH"));

    // Patch #12: approval needs previews_reviewed too, in the same request as file_reviewed.
    reset((url, init) => {
      if (url.pathname === "/rest/v1/mirsa_tools_items" && init.method === "PATCH") {
        const patch = JSON.parse(String(init.body));
        assert.equal(patch.status, "approved");
        return response([{ id }]);
      }
      return response({ ...row, storage_path: "review/test/a", status: "pending_review" });
    });
    assert.equal((await request({ action: "admin_review", id, decision: "approve", file_reviewed: true, note: "reviewed" }, true)).status, 409);
    assert.ok(!calls.some(c => c.init.method === "PATCH"));
    const approved = await request({ action: "admin_review", id, decision: "approve", file_reviewed: true, previews_reviewed: true, note: "reviewed" }, true);
    assert.equal(approved.status, 200, JSON.stringify(approved));
    assert.equal(approved.body.status, "approved");
    assert.ok(calls.some(c => c.init.method === "PATCH"));

    // Patch #12: admin_pending returns file_sha256 and signed preview URLs per item.
    const pendingRow = {
      ...row, category: "tweaks", title: "T", description: "See github.com/o/r", target_app: null,
      version: "1", author_name: null, file_name: "a.dylib", file_ext: "dylib", file_size: 4,
      file_sha256: "b".repeat(64), storage_path: "review/test/a", status: "pending_review",
      review_note: null, submitted_at: "2026-01-01T00:00:00Z", uploader_device: "dev-1",
    };
    reset((url, init) => {
      if (url.pathname === "/rest/v1/mirsa_tools_items") return response([pendingRow]);
      if (url.pathname === "/rest/v1/mirsa_tools_previews") return response([{
        id: "p1", item_id: id, kind: "image", content_type: "image/jpeg", file_name: "preview-1.jpg",
        file_size: 10, storage_path: "review-previews/x/p1/preview-1.jpg", status: "uploaded",
        source: "uploader", width: 100, height: 100,
      }]);
      if (url.pathname === "/storage/v1/object/sign/mirsa-tools") {
        const body = JSON.parse(String(init.body ?? "{}"));
        const paths = Array.isArray(body.paths) ? body.paths : [];
        // storage-js builds the usable URL as storageUrl + signedURL, like the real server does.
        return response(paths.map((p: string) => ({ path: p, signedURL: "/object/sign/mirsa-tools/" + p + "?token=test" })));
      }
      throw new Error("unexpected " + url.pathname);
    });
    const pending = await request({ action: "admin_pending" }, true);
    assert.equal(pending.status, 200, JSON.stringify(pending));
    assert.equal(pending.body.items.length, 1);
    assert.equal(pending.body.items[0].file_sha256, "b".repeat(64));
    assert.equal(pending.body.items[0].review_url, "https://test.invalid/storage/v1/object/sign/mirsa-tools/review/test/a?token=test");
    assert.equal(pending.body.items[0].previews.length, 1);
    assert.equal(pending.body.items[0].previews[0].url, "https://test.invalid/storage/v1/object/sign/mirsa-tools/review-previews/x/p1/preview-1.jpg?token=test");
    assert.equal(pending.body.items[0].previews[0].kind, "image");

    reset((url) => {
      assert.equal(url.pathname, "/rest/v1/mirsa_tools_alerts");
      assert.equal(url.searchParams.get("acknowledged_at"), "is.null");
      return response([{ id, reason: "header_mismatch" }]);
    });
    assert.equal((await request({ action: "admin_alerts" }, true)).body.alerts.length, 1);

    // Patch #13 correction: an admin upload always publishes, even when the
    // file was flagged header_mismatch (reason in the note); only a size
    // mismatch stays held.
    for (const flagCase of ["header", "size"] as const) {
      let sealed = "";
      const patches: { patch: any; status: string | null }[] = [];
      reset((url, init) => {
        if (url.pathname === "/rest/v1/mirsa_tools_items" && init.method !== "PATCH") return response(row);
        if (url.pathname.endsWith("/copy")) {
          sealed = JSON.parse(String(init.body)).destinationKey;
          return response({ Key: sealed });
        }
        if (url.pathname.endsWith("/list/mirsa-tools")) {
          return response([{ name: row.file_name, metadata: { size: flagCase === "size" ? 5 : 4 } }]);
        }
        if (url.pathname.includes("/object/sign/")) return response({ signedURL: "/object/sign/mirsa-tools/" + sealed + "?token=test" });
        if (url.pathname === "/rest/v1/mirsa_tools_items" && init.method === "PATCH") {
          const patch = JSON.parse(String(init.body));
          patches.push({ patch, status: url.searchParams.get("status") });
          return response([{ id }]);
        }
        if (url.pathname === "/storage/v1/object/mirsa-tools" && init.method === "DELETE") return response([]);
        throw new Error("unexpected " + url.pathname);
      });
      const baseRoute = route;
      route = (url, init) => {
        if (url.pathname.includes("/object/sign/") && (!init.method || init.method === "GET")) {
          return new Response(new Uint8Array([35, 33, 47, 98])); // script bytes -> header_mismatch
        }
        return baseRoute(url, init);
      };
      const result = await request({ action: "upload_commit", id }, false, true, "test-admin-token-at-least-24-chars");
      assert.equal(result.status, 200, JSON.stringify(result));
      if (flagCase === "header") {
        assert.equal(result.body.status, "approved");
        assert.equal(patches.length, 2);
        assert.equal(patches[0].patch.status, "pending_review", "first update must be pending_review so the guard allows approval");
        assert.equal(patches[1].patch.status, "approved");
        assert.ok(String(patches[1].patch.review_note).includes("header_mismatch"));
      } else {
        assert.equal(result.body.status, "held");
        assert.equal(patches.length, 1);
        assert.equal(patches[0].patch.status, "held");
      }
    }

    // Patch #13: item_edit / item_get / preview_begin / preview_commit.
    const p1 = "44444444-4444-4444-4444-444444444444";
    const p2 = "55555555-5555-5555-5555-555555555555";
    const editRow = {
      id, category: "tweaks", title: "Old title", description: "Old desc", target_app: null, version: "1.0",
      file_name: "a.dylib", file_size: 4, file_sha256: null, status: "approved",
      review_note: null, preview_path: `review-previews/${id}/${p1}/preview-1.jpg`,
      storage_path: `review/${id}/a.dylib`, uploader: uid, uploader_device: "dev-1",
    };
    const previewRows = [
      { id: p1, item_id: id, kind: "image", content_type: "image/jpeg", file_name: "preview-1.jpg", file_size: 10, storage_path: `review-previews/${id}/${p1}/preview-1.jpg`, status: "uploaded", source: "uploader", width: 100, height: 100, sort_order: 0, created_at: "2026-01-01T00:00:00Z" },
      { id: p2, item_id: id, kind: "image", content_type: "image/png", file_name: "preview-2.png", file_size: 20, storage_path: `review-previews/${id}/${p2}/preview-2.png`, status: "uploaded", source: "uploader", width: 200, height: 200, sort_order: 1, created_at: "2026-01-02T00:00:00Z" },
    ];
    const editMock = (overrides: { row?: any; previews?: any[]; headerBytes?: number[]; stagedSize?: number; listName?: string } = {}) => {
      const patches: { patch: any; status: string | null }[] = [];
      const previewPatches: any[] = [];
      const deletedPreviewIds: (string | null)[] = [];
      const insertedPreviews: any[] = [];
      let stagedPath = "";
      let sealed = "";
      const rowData = overrides.row ?? editRow;
      const prevData = overrides.previews ?? previewRows;
      const headerBytes = overrides.headerBytes ?? [0xcf, 0xfa, 0xed, 0xfe];
      const stagedSize = overrides.stagedSize ?? 8;
      reset((url, init) => {
        if (url.pathname.includes("rpc/mirsa_tools_allow")) return response(true);
        if (url.pathname === "/rest/v1/mirsa_tools_items" && init.method !== "PATCH") return response(rowData);
        if (url.pathname === "/rest/v1/mirsa_tools_previews" && init.method === "POST") {
          insertedPreviews.push(JSON.parse(String(init.body)));
          return response([]);
        }
        if (url.pathname === "/rest/v1/mirsa_tools_previews" && init.method === "DELETE") {
          deletedPreviewIds.push(url.searchParams.get("id"));
          return response([]);
        }
        if (url.pathname === "/rest/v1/mirsa_tools_previews" && init.method === "PATCH") {
          previewPatches.push(JSON.parse(String(init.body)));
          return response([{ id: "p" }]);
        }
        if (url.pathname === "/rest/v1/mirsa_tools_previews") return response(prevData);
        if (url.pathname === "/storage/v1/object/sign/mirsa-tools") {
          const body = JSON.parse(String(init.body ?? "{}"));
          const paths = Array.isArray(body.paths) ? body.paths : [];
          return response(paths.map((p: string) => ({ path: p, signedURL: "/object/sign/mirsa-tools/" + p + "?token=test" })));
        }
        if (url.pathname.includes("/upload/sign/")) {
          stagedPath = decodeURIComponent(url.pathname.split("/upload/sign/mirsa-tools/")[1]);
          return response({ url: "/object/upload/sign/mirsa-tools/" + stagedPath + "?token=test" });
        }
        if (url.pathname.endsWith("/copy")) {
          sealed = JSON.parse(String(init.body)).destinationKey;
          return response({ Key: sealed });
        }
        if (url.pathname.endsWith("/list/mirsa-tools")) {
          return response([{ name: overrides.listName ?? "b.dylib", metadata: { size: stagedSize } }]);
        }
        if (url.pathname.includes("/object/sign/")) return response({ signedURL: "/object/sign/mirsa-tools/" + stagedPath + "?token=test" });
        if (url.pathname === "/rest/v1/mirsa_tools_items" && init.method === "PATCH") {
          const patch = JSON.parse(String(init.body));
          patches.push({ patch, status: url.searchParams.get("status") });
          return response([{ id }]);
        }
        if (url.pathname === "/storage/v1/object/mirsa-tools" && init.method === "DELETE") return response([]);
        throw new Error("unexpected " + url.pathname);
      });
      const baseRoute = route;
      route = (url, init) => {
        if (url.pathname.includes("/object/sign/") && (!init.method || init.method === "GET")) {
          return new Response(new Uint8Array(headerBytes));
        }
        return baseRoute(url, init);
      };
      return { patches, previewPatches, deletedPreviewIds, insertedPreviews, staged: () => stagedPath, sealed: () => sealed };
    };

    // item_get: owner sees the item with signed previews and the cover flag;
    // a non-owner gets 403; an admin also sees the uploader device.
    {
      const m = editMock();
      const got = await request({ action: "item_get", id });
      assert.equal(got.status, 200, JSON.stringify(got));
      assert.equal(got.body.item.title, "Old title");
      assert.equal(got.body.item.previews.length, 2);
      assert.equal(got.body.item.previews[0].is_cover, true);
      assert.equal(got.body.item.previews[1].is_cover, false);
      assert.ok(got.body.item.previews[0].url.includes("review-previews/" + id + "/" + p1));
      assert.equal(got.body.item.uploader_device, undefined);
      assert.equal(got.body.item.storage_path, undefined);
      void m;
    }
    editMock({ row: { ...editRow, uploader: other } });
    assert.equal((await request({ action: "item_get", id })).status, 403);
    {
      const adminGot = await request({ action: "item_get", id }, true);
      assert.equal(adminGot.status, 200, JSON.stringify(adminGot));
      assert.equal(adminGot.body.item.uploader_device, "dev-1");
    }
    assert.equal((await request({ action: "item_get", id }, false, false)).status, 401);
    assert.equal((await request({ action: "item_get", id: "nope" })).status, 400);

    // item_edit: unauthenticated 401, non-owner 403, bad title 400.
    editMock();
    assert.equal((await request({ action: "item_edit", id, title: "New" }, false, false)).status, 401);
    editMock({ row: { ...editRow, uploader: other } });
    assert.equal((await request({ action: "item_edit", id, title: "New" })).status, 403);
    editMock();
    assert.equal((await request({ action: "item_edit", id, title: "x" })).status, 400);
    assert.equal((await request({ action: "item_edit", id: "nope", title: "New" })).status, 400);

    // item_edit: uploader metadata-only edit keeps the item approved.
    {
      const m = editMock();
      const r = await request({ action: "item_edit", id, title: "New title", version: "2.0" });
      assert.equal(r.status, 200, JSON.stringify(r));
      assert.equal(r.body.status, "approved");
      assert.equal(m.patches.length, 1);
      assert.equal(m.patches[0].patch.title, "New title");
      assert.equal(m.patches[0].patch.version, "2.0");
      assert.equal(m.patches[0].patch.status, "approved");
      assert.ok(!("submitted_at" in m.patches[0].patch));
    }

    // item_edit: admin metadata-only edit of an approved item publishes at once.
    {
      const m = editMock();
      const r = await request({ action: "item_edit", id, title: "Admin title" }, true);
      assert.equal(r.status, 200, JSON.stringify(r));
      assert.equal(r.body.status, "approved");
      assert.equal(m.patches.length, 1);
      assert.equal(m.patches[0].patch.review_note, "admin edit");
      assert.ok(m.patches[0].patch.reviewed_at);
    }

    // item_edit: file replacement, two phases. Uploader, clean file -> pending_review.
    {
      const m = editMock();
      const staged = await request({ action: "item_edit", id, replace_file_name: "b.dylib", replace_file_size: 8 });
      assert.equal(staged.status, 200, JSON.stringify(staged));
      assert.ok(staged.body.replace_path.startsWith(`uploads/edit/${id}/`));
      assert.ok(staged.body.upload_url.includes("token=test"));
      assert.equal(m.patches.length, 0, "staging changes nothing on the item");
      const r = await request({ action: "item_edit", id, replace_file_name: "b.dylib", replace_file_size: 8, replace_path: staged.body.replace_path });
      assert.equal(r.status, 200, JSON.stringify(r));
      assert.equal(r.body.status, "pending_review");
      assert.equal(m.patches.length, 1);
      assert.equal(m.patches[0].patch.status, "pending_review");
      assert.equal(m.patches[0].patch.storage_path, m.sealed());
      assert.ok(m.patches[0].patch.submitted_at);
      assert.equal(m.patches[0].patch.review_note, null);
    }

    // item_edit: uploader file replacement with a flagged file -> held.
    {
      const m = editMock({ headerBytes: [35, 33, 47, 98] });
      const staged = await request({ action: "item_edit", id, replace_file_name: "b.dylib", replace_file_size: 8 });
      const r = await request({ action: "item_edit", id, replace_file_name: "b.dylib", replace_file_size: 8, replace_path: staged.body.replace_path });
      assert.equal(r.status, 200, JSON.stringify(r));
      assert.equal(r.body.status, "held");
      assert.equal(m.patches[0].patch.status, "held");
      assert.ok(String(m.patches[0].patch.review_note).includes("header_mismatch"));
    }

    // item_edit: admin file replacement publishes, even when flagged (patch #13
    // correction); the reason is in the note.
    for (const flagged of [false, true]) {
      const m = editMock({ headerBytes: flagged ? [35, 33, 47, 98] : [0xcf, 0xfa, 0xed, 0xfe] });
      const staged = await request({ action: "item_edit", id, replace_file_name: "b.dylib", replace_file_size: 8 }, true);
      const r = await request({ action: "item_edit", id, replace_file_name: "b.dylib", replace_file_size: 8, replace_path: staged.body.replace_path }, true);
      assert.equal(r.status, 200, JSON.stringify(r));
      assert.equal(r.body.status, "approved");
      assert.equal(m.patches.length, 2, "file change goes through pending_review first (guard)");
      assert.equal(m.patches[0].patch.status, "pending_review");
      assert.equal(m.patches[1].patch.status, "approved");
      assert.equal(m.patches[1].patch.review_note, flagged ? "admin edit (header_mismatch)" : "admin edit");
    }

    // item_edit: size mismatch on the staged file stops the replacement for everyone.
    {
      const m = editMock({ stagedSize: 9 });
      const staged = await request({ action: "item_edit", id, replace_file_name: "b.dylib", replace_file_size: 8 });
      const r = await request({ action: "item_edit", id, replace_file_name: "b.dylib", replace_file_size: 8, replace_path: staged.body.replace_path });
      assert.equal(r.status, 409, JSON.stringify(r));
      assert.equal(r.body.error, "size_mismatch");
      assert.equal(m.patches.length, 0, "nothing is changed on the item");
    }

    // item_edit: wrong extension for the category is rejected at staging.
    editMock();
    assert.equal((await request({ action: "item_edit", id, replace_file_name: "b.ipa", replace_file_size: 8 })).status, 400);

    // item_edit: preview reorder + icon move the cover to the first image.
    {
      const m = editMock();
      const r = await request({ action: "item_edit", id, preview_order: [p2, p1], icon_preview_id: p2 });
      assert.equal(r.status, 200, JSON.stringify(r));
      assert.equal(r.body.status, "approved");
      assert.equal(m.patches[0].patch.preview_path, previewRows[1].storage_path);
      assert.deepEqual(m.previewPatches.map((p) => p.sort_order), [0, 1]);
    }

    // item_edit: deleting a preview removes its row; the cover falls back to
    // the first remaining image.
    {
      const m = editMock();
      const r = await request({ action: "item_edit", id, delete_preview_ids: [p2] });
      assert.equal(r.status, 200, JSON.stringify(r));
      assert.equal(m.deletedPreviewIds.length, 1);
      assert.ok(String(m.deletedPreviewIds[0]).includes(p2));
      assert.equal(m.patches[0].patch.preview_path, previewRows[0].storage_path);
      assert.equal(m.previewPatches.length, 0, "no reorder needed for one remaining preview");
    }

    // item_edit: unknown preview ids and a video as icon are rejected.
    editMock();
    assert.equal((await request({ action: "item_edit", id, delete_preview_ids: ["66666666-6666-6666-6666-666666666666"] })).status, 400);
    editMock({ previews: [{ ...previewRows[0], kind: "video", file_name: "preview-1.mp4" }, previewRows[1]] });
    assert.equal((await request({ action: "item_edit", id, icon_preview_id: p1 })).status, 400);

    // preview_begin / preview_commit: happy path, caps, and ownership.
    {
      const m = editMock({ previews: [] });
      const begun = await request({ action: "preview_begin", id, file_name: "shot.jpg", file_size: 1000, content_type: "image/jpeg" });
      assert.equal(begun.status, 200, JSON.stringify(begun));
      assert.ok(begun.body.preview_id);
      assert.ok(begun.body.path.startsWith(`review-previews/${id}/${begun.body.preview_id}/preview-1.jpg`));
      assert.ok(begun.body.upload_url.includes("token=test"));
      void m;
    }
    editMock({ previews: [previewRows[0], previewRows[1], { ...previewRows[0], id: "77777777-7777-7777-7777-777777777777" }, { ...previewRows[0], id: "88888888-8888-8888-8888-888888888888" }] });
    assert.equal((await request({ action: "preview_begin", id, file_name: "shot.jpg", file_size: 1000 })).body.error, "too_many_previews");
    editMock({ previews: [{ ...previewRows[0], kind: "video", file_name: "preview-1.mp4" }] });
    assert.equal((await request({ action: "preview_begin", id, file_name: "clip.mp4", file_size: 1000, content_type: "video/mp4" })).body.error, "too_many_videos");
    editMock({ previews: [] });
    assert.equal((await request({ action: "preview_begin", id, file_name: "a.gif", file_size: 1000 })).body.error, "bad_preview_type");
    editMock({ row: { ...editRow, uploader: other } });
    assert.equal((await request({ action: "preview_begin", id, file_name: "shot.jpg", file_size: 1000 })).status, 403);
    {
      const m = editMock({ previews: [], listName: "preview-1.jpg" });
      const committed = await request({ action: "preview_commit", id, preview_id: p1, width: 100, height: 100 });
      assert.equal(committed.status, 200, JSON.stringify(committed));
      assert.equal(committed.body.preview_id, p1);
      assert.equal(committed.body.sort_order, 0);
      assert.equal(m.insertedPreviews.length, 1);
      assert.equal(m.insertedPreviews[0].status, "uploaded");
      assert.equal(m.insertedPreviews[0].kind, "image");
      assert.equal(m.insertedPreviews[0].width, 100);
    }
    editMock({ previews: [], listName: "preview-1.jpg", stagedSize: 0 });
    assert.equal((await request({ action: "preview_commit", id, preview_id: p1 })).body.error, "preview_missing");
  } finally { globalThis.fetch = originalFetch; }
});
