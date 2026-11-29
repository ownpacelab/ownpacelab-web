// Confirms a Toss Payments payment and marks the order paid.
// Deploy as Edge Function "toss-confirm" (Supabase dashboard → Edge Functions → Deploy new → Via editor).
// Secret: TOSS_SECRET_KEY (Edge Functions → Secrets). Never put it in the website code.
// SUPABASE_URL, SUPABASE_ANON_KEY and SUPABASE_SERVICE_ROLE_KEY are provided by Supabase.
import { createClient } from "npm:@supabase/supabase-js@2.89.0";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const reply = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (request.method !== "POST") return reply(405, { error: "method" });

  let input: { paymentKey?: string; orderId?: string; amount?: number };
  try { input = await request.json(); } catch { return reply(400, { error: "body" }); }
  const { paymentKey, orderId } = input;
  const amount = Number(input.amount);
  if (!paymentKey || !orderId || !Number.isInteger(amount)) return reply(400, { error: "input" });

  const url = Deno.env.get("SUPABASE_URL")!;
  // Who is asking: only the member who made the order can confirm it.
  const asUser = createClient(url, Deno.env.get("SUPABASE_ANON_KEY")!, {
    global: { headers: { Authorization: request.headers.get("Authorization") ?? "" } },
  });
  const { data: own } = await asUser.from("orders").select("id,amount_krw,status,method").eq("order_code", orderId).maybeSingle();
  if (!own) return reply(404, { error: "order" });
  if (own.status === "paid") return reply(200, { status: "paid" });
  if (own.method !== "toss" || own.amount_krw !== amount) return reply(400, { error: "amount" });

  const secret = Deno.env.get("TOSS_SECRET_KEY");
  if (!secret) return reply(500, { error: "config" });
  const toss = await fetch("https://api.tosspayments.com/v1/payments/confirm", {
    method: "POST",
    headers: { Authorization: "Basic " + btoa(secret + ":"), "Content-Type": "application/json", "Idempotency-Key": paymentKey },
    body: JSON.stringify({ paymentKey, orderId, amount }),
  });
  const payment = await toss.json().catch(() => ({}));
  if (!toss.ok || payment.status !== "DONE") {
    return reply(402, { error: "toss", code: payment.code ?? null, message: payment.message ?? null });
  }

  const admin = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
  const { data, error } = await admin.rpc("toss_mark_paid", { p_order_code: orderId, p_payment_key: paymentKey, p_amount: amount });
  if (error) return reply(500, { error: "record", message: error.message, paymentKey });
  return reply(200, { status: data?.status ?? "paid", kind: data?.kind ?? null, method: payment.method ?? null });
});
