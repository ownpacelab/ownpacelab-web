// Sends the Kakao 알림톡 "복습 레터 공개 안내" when a letter opens, through Solapi.
// Deploy as Edge Function "letter-notify" with "Verify JWT" OFF (it checks its own secret).
// A database cron job calls it every 10 minutes (db/letters_notify_cron.sql).
//
// Secrets (Edge Functions → Secrets). Never put them in the website code, the repo or chat:
//   SOLAPI_API_KEY, SOLAPI_API_SECRET  Solapi console → 개발/연동 → API Key
//   SOLAPI_PF_ID                        Solapi 카카오 채널 pfId (KA01PF...)
//   SOLAPI_TEMPLATE_ID                  approved template id (KA01TP...)
//   LETTER_NOTIFY_SECRET                any long random string; the cron job sends the same one
//   LETTER_NOTIFY_LIVE                  "on" to really send. Anything else is a dry run.
// SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are provided by Supabase.
//
// Body (all optional):
//   {}                         send what is due (dry run unless LETTER_NOTIFY_LIVE=on)
//   {"test_to":"01012345678"}  send one sample message to that number only, to check the template
import { createClient } from "npm:@supabase/supabase-js@2.89.0";

// The template's button is https://ownpacelab.com/#{링크}; only the path is sent, so the site
// can move pages later without a new template review.
const LETTER_PATH = (slug: string) => `letter.html?letter=${encodeURIComponent(slug)}`;
const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

type Due = { slug: string; user_id: string; name: string; phone: string; course: string; title: string };

// +821012345678 / 821012345678 / 010-1234-5678 → 01012345678
function krPhone(raw: string): string | null {
  let d = raw.replace(/[^0-9]/g, "");
  if (d.startsWith("82")) d = "0" + d.slice(2);
  return /^01[016789][0-9]{7,8}$/.test(d) ? d : null;
}

async function hex(buf: ArrayBuffer) {
  return [...new Uint8Array(buf)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

async function solapiAuth(key: string, secret: string) {
  const date = new Date().toISOString();
  const salt = crypto.randomUUID().replace(/-/g, "");
  const k = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const sig = await hex(await crypto.subtle.sign("HMAC", k, new TextEncoder().encode(date + salt)));
  return `HMAC-SHA256 apiKey=${key}, date=${date}, salt=${salt}, signature=${sig}`;
}

function message(to: string, d: Pick<Due, "name" | "course" | "title" | "slug">) {
  const env = Deno.env.toObject();
  const m: Record<string, unknown> = {
    to,
    type: "ATA",
    kakaoOptions: {
      pfId: env.SOLAPI_PF_ID,
      templateId: env.SOLAPI_TEMPLATE_ID,
      disableSms: true,
      variables: {
        "#{이름}": d.name.slice(0, 20),
        "#{과정}": d.course,
        "#{제목}": d.title.slice(0, 60),
        "#{링크}": LETTER_PATH(d.slug),
      },
    },
  };
  if (env.SOLAPI_SENDER) m.from = env.SOLAPI_SENDER;
  return m;
}

type Result = { status: "accepted" | "failed" | "retry" | "unknown"; failed: Set<string>; error?: string };
async function send(messages: Record<string, unknown>[]): Promise<Result> {
  const env = Deno.env.toObject();
  try {
    const res = await fetch("https://api.solapi.com/messages/v4/send-many/detail", {
      method: "POST",
      headers: { "Content-Type": "application/json", Authorization: await solapiAuth(env.SOLAPI_API_KEY, env.SOLAPI_API_SECRET) },
      body: JSON.stringify({ messages }),
      signal: AbortSignal.timeout(12_000),
    });
    const body = await res.json().catch(() => null);
    if (res.status === 429) return { status: "retry", failed: new Set(), error: "provider rate limit" };
    if ([400, 401, 403, 422].includes(res.status)) return { status: "failed", failed: new Set(), error: "provider rejected " + res.status };
    if (!res.ok || !Array.isArray(body?.failedMessageList) || !body?.groupInfo?.groupId) {
      return { status: "unknown", failed: new Set(), error: "provider acceptance not confirmed" };
    }
    const failed = new Set<string>(body.failedMessageList.map((f: { to?: string }) => krPhone(f.to ?? "") ?? ""));
    const numbers = new Set(messages.map(m => m.to));
    if ([...failed].some(phone => !numbers.has(phone)) ||
        messages.some(m => failed.has(m.to as string) && messages.filter(other => other.to === m.to).length > 1)) {
      return { status: "unknown", failed: new Set(), error: "provider results could not be matched" };
    }
    return { status: "accepted", failed, error: "recipient rejected by provider" };
  } catch {
    return { status: "unknown", failed: new Set(), error: "provider acceptance not confirmed" };
  }
}

Deno.serve(async (req) => {
  const env = Deno.env.toObject();
  if (req.method !== "POST") return json(405, { error: "POST only" });
  if (!env.LETTER_NOTIFY_SECRET || req.headers.get("x-notify-secret") !== env.LETTER_NOTIFY_SECRET) return json(401, { error: "unauthorized" });
  for (const k of ["SOLAPI_API_KEY", "SOLAPI_API_SECRET", "SOLAPI_PF_ID", "SOLAPI_TEMPLATE_ID"]) {
    if (!env[k]) return json(500, { error: `missing secret ${k}` });
  }
  const input = await req.json().catch(() => ({}));

  if (typeof input?.test_to === "string") {
    const to = krPhone(input.test_to);
    if (!to) return json(400, { error: "bad phone" });
    const r = await send([message(to, { name: "테스트", course: "기본기", title: "테스트 레터", slug: "straight-week-1" })]);
    const accepted = r.status === "accepted" && !r.failed.size;
    return json(accepted ? 200 : 502, { test: true, ok: accepted, error: accepted ? undefined : r.error });
  }

  const db = createClient(env.SUPABASE_URL, env.SUPABASE_SERVICE_ROLE_KEY, { auth: { persistSession: false } });
  const { data, error } = await db.rpc("letter_notify_due");
  if (error) return json(500, { error: error.message });
  const due = (data ?? []) as Due[];
  const live = env.LETTER_NOTIFY_LIVE === "on";
  if (!live) {
    return json(200, { dry_run: true, would_send: due.length, letters: [...new Set(due.map((d) => d.slug))] });
  }

  const stale = await db.rpc("letter_notify_mark_stale");
  if (stale.error) return json(500, { error: "could not reconcile stale send attempts" });

  const report: Record<string, Record<string, number>> = {};
  const bySlug = new Map<string, Due[]>();
  for (const d of due) {
    if (!bySlug.has(d.slug)) bySlug.set(d.slug, []);
    bySlug.get(d.slug)!.push(d);
  }
  // Keep each run bounded and leave remaining recipients unclaimed for the next run.
  let remaining = 500;
  for (const [slug, rows] of bySlug) {
    for (let i = 0; i < rows.length && remaining > 0; i += 100) {
      const slice = rows.slice(i, i + Math.min(100, remaining));
      remaining -= slice.length;
      const { data: claimed, error: ce } = await db.rpc("letter_notify_claim", { p_slug: slug, p_users: slice.map(x => x.user_id) });
      if (ce) return json(500, { error: "could not claim notifications", report });
      const mine = new Set((claimed ?? []) as string[]);
      const todo = slice.filter(x => mine.has(x.user_id));
      const bad = todo.filter(x => !krPhone(x.phone));
      const ready = todo.filter(x => krPhone(x.phone));
      const counts = report[slug] ??= {};
      const done = async (items: Due[], status: string, reason?: string) => {
        if (!items.length) return true;
        const result = await db.rpc("letter_notify_done", { p_slug: slug, p_users: items.map(x => x.user_id), p_status: status, p_error: reason });
        if (result.error) return false;
        counts[status] = (counts[status] ?? 0) + items.length;
        return true;
      };
      if (!await done(bad, "skipped", "phone")) return json(500, { error: "could not record result", report });
      if (!ready.length) continue;
      const result = await send(ready.map(x => message(krPhone(x.phone)!, x)));
      if (result.status !== "accepted") {
        if (!await done(ready, result.status, result.error)) return json(500, { error: "could not record result", report });
        continue;
      }
      const sent = ready.filter(x => !result.failed.has(krPhone(x.phone)!));
      const failed = ready.filter(x => result.failed.has(krPhone(x.phone)!));
      if (!await done(sent, "sent") || !await done(failed, "failed", result.error)) {
        return json(500, { error: "could not record result", report });
      }
    }
    if (remaining === 0) break;
  }
  return json(200, { report });
});
