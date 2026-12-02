// TOSS_SECRET_KEY is required in Supabase Secrets. Keep the card UI off until
// provider sandbox and reconciliation tests pass.
import { createClient } from "npm:@supabase/supabase-js@2.89.0";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const reply = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

type Attempt = {payment_key: string; order_code: string; amount_krw: number};
type Payment = {status?: string; paymentKey?: string; orderId?: string; totalAmount?: number};

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (request.method !== "POST") return reply(405, { error: "method" });
  const input = await request.json().catch(() => null);
  if (!input || typeof input !== "object") return reply(400, { error: "input" });

  const url = Deno.env.get("SUPABASE_URL")!;
  const authorization = request.headers.get("Authorization") ?? "";
  const asUser = createClient(url, Deno.env.get("SUPABASE_ANON_KEY")!, {
    global: { headers: { Authorization: authorization } },
    auth: { persistSession: false },
  });
  const { data: { user } } = await asUser.auth.getUser();
  if (!user) return reply(401, { error: "unauthorized" });

  const secret = Deno.env.get("TOSS_SECRET_KEY");
  if (!secret) return reply(503, { error: "config" });
  const admin = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
  const headers = { Authorization: "Basic " + btoa(secret + ":"), "Content-Type": "application/json" };
  const requestPayment = async (path: string, options: RequestInit = {}): Promise<Payment | null> => {
    try {
      const response = await fetch("https://api.tosspayments.com/v1/payments/" + path, {
        ...options, headers: { ...headers, ...options.headers }, signal: AbortSignal.timeout(5000),
      });
      return response.ok ? await response.json() : null;
    } catch {
      return null;
    }
  };
  const settle = async (attempt: Attempt, payment: Payment | null) => {
    if (payment?.status !== "DONE" || payment.paymentKey !== attempt.payment_key ||
        payment.orderId !== attempt.order_code || payment.totalAmount !== attempt.amount_krw) return null;
    const { data, error } = await admin.rpc("toss_mark_paid", {
      p_order_code: attempt.order_code, p_payment_key: attempt.payment_key, p_amount: attempt.amount_krw,
    });
    return error ? null : data;
  };
  const lookup = (attempt: Attempt) => requestPayment(encodeURIComponent(attempt.payment_key));

  if (input.recover === true) {
    const { data, error } = await admin.rpc("toss_open_attempts", { p_user: user.id });
    if (error) return reply(503, { error: "record" });
    const attempts = (data ?? []) as Attempt[];
    let recovered = 0;
    for (const attempt of attempts) if (await settle(attempt, await lookup(attempt))) recovered++;
    return reply(200, { recovered, pending: attempts.length - recovered });
  }

  const { paymentKey, orderId, amount } = input;
  if (typeof paymentKey !== "string" || !/^[a-zA-Z0-9_=-]{1,200}$/.test(paymentKey) ||
      typeof orderId !== "string" || !/^[a-zA-Z0-9_-]{6,64}$/.test(orderId) ||
      !Number.isSafeInteger(amount) || amount <= 0) return reply(400, { error: "input" });
  const attempt = { payment_key: paymentKey, order_code: orderId, amount_krw: amount };
  const { error: recordError } = await admin.rpc("toss_record_attempt", {
    p_user: user.id, p_order_code: orderId, p_key: paymentKey, p_amount: amount,
  });
  if (recordError) return reply(409, { error: "order" });
  const approved = await requestPayment("confirm", {
    method: "POST",
    headers: { "Idempotency-Key": paymentKey },
    body: JSON.stringify({ paymentKey, orderId, amount }),
  });
  const order = await settle(attempt, approved?.status === "DONE" ? approved : await lookup(attempt));
  return order ? reply(200, { status: "paid", kind: order.kind }) : reply(202, { status: "pending" });
});
