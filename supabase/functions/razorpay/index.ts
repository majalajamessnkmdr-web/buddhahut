// Buddha Hut — Razorpay online payments (UPI, cards, net banking, wallets)
//
// Deploy:
//   supabase secrets set RAZORPAY_KEY_ID=rzp_live_xxx RAZORPAY_KEY_SECRET=xxx RAZORPAY_WEBHOOK_SECRET=xxx
//   supabase functions deploy razorpay --no-verify-jwt
//
// Called by order.html with { action: 'ping' | 'create' | 'verify', ... }.
// Razorpay webhooks (payment.captured / order.paid) also POST here; they are
// recognised by the X-Razorpay-Signature header. Webhook URL:
//   https://<project-ref>.supabase.co/functions/v1/razorpay
//
// The amount is always read from the orders table — never from the browser —
// and an order is only marked paid after its Razorpay signature checks out.

import { createClient } from 'jsr:@supabase/supabase-js@2';

const KEY_ID = Deno.env.get('RAZORPAY_KEY_ID') ?? '';
const KEY_SECRET = Deno.env.get('RAZORPAY_KEY_SECRET') ?? '';
const WEBHOOK_SECRET = Deno.env.get('RAZORPAY_WEBHOOK_SECRET') ?? '';

const db = createClient(
  Deno.env.get('SUPABASE_URL')!,
  Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,
  { auth: { persistSession: false } },
);

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...CORS, 'Content-Type': 'application/json' },
  });
}

async function hmacSha256Hex(secret: string, message: string): Promise<string> {
  const key = await crypto.subtle.importKey(
    'raw', new TextEncoder().encode(secret),
    { name: 'HMAC', hash: 'SHA-256' }, false, ['sign'],
  );
  const sig = await crypto.subtle.sign('HMAC', key, new TextEncoder().encode(message));
  return [...new Uint8Array(sig)].map((b) => b.toString(16).padStart(2, '0')).join('');
}

function timingSafeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

async function loadOrder(orderId: string) {
  const { data, error } = await db.from('orders').select('*').eq('id', orderId).maybeSingle();
  if (error) throw new Error(error.message);
  return data;
}

async function markPaid(gatewayOrderId: string, paymentId: string) {
  const { error } = await db
    .from('orders')
    .update({ payment_status: 'paid', payment_ref: paymentId, payment_method: 'online' })
    .eq('gateway_order_id', gatewayOrderId)
    .neq('payment_status', 'paid');
  if (error) throw new Error(error.message);
}

async function createGatewayOrder(orderId: string) {
  const order = await loadOrder(orderId);
  if (!order) return json({ error: 'Order not found' }, 404);
  if (order.payment_status === 'paid') return json({ error: 'This order is already paid' }, 409);
  if (['cancelled', 'completed'].includes(order.status)) {
    return json({ error: 'This order can no longer be paid online' }, 409);
  }

  // Customer may have switched to "pay at counter" and back; either way
  // they are now paying online.
  if (order.payment_method !== 'online') {
    await db.from('orders').update({ payment_method: 'online' }).eq('id', order.id);
  }

  const amount = Math.round(Number(order.total) * 100); // paise
  let gatewayOrderId: string | null = order.gateway_order_id;

  // A Razorpay order accepts repeated attempts until one succeeds, so reuse it on retry.
  if (!gatewayOrderId) {
    const res = await fetch('https://api.razorpay.com/v1/orders', {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        Authorization: 'Basic ' + btoa(`${KEY_ID}:${KEY_SECRET}`),
      },
      body: JSON.stringify({
        amount,
        currency: 'INR',
        receipt: order.order_no,
        notes: { order_id: order.id, order_no: order.order_no },
      }),
    });
    const rzp = await res.json();
    if (!res.ok) {
      console.error('Razorpay order create failed', rzp);
      return json({ error: rzp?.error?.description ?? 'Could not start payment' }, 502);
    }
    gatewayOrderId = rzp.id as string;
    await db.from('orders').update({ gateway_order_id: gatewayOrderId }).eq('id', order.id);
  }

  return json({
    key_id: KEY_ID,
    razorpay_order_id: gatewayOrderId,
    amount,
    currency: 'INR',
    order_no: order.order_no,
    customer_name: order.customer_name,
    customer_phone: order.customer_phone,
  });
}

async function verifyPayment(body: Record<string, string>) {
  const { order_id, razorpay_order_id, razorpay_payment_id, razorpay_signature } = body;
  if (!order_id || !razorpay_order_id || !razorpay_payment_id || !razorpay_signature) {
    return json({ error: 'Missing payment details' }, 400);
  }
  const order = await loadOrder(order_id);
  if (!order || order.gateway_order_id !== razorpay_order_id) {
    return json({ error: 'Payment does not match this order' }, 400);
  }
  const expected = await hmacSha256Hex(KEY_SECRET, `${razorpay_order_id}|${razorpay_payment_id}`);
  if (!timingSafeEqual(expected, razorpay_signature)) {
    return json({ error: 'Payment signature is invalid' }, 400);
  }
  await markPaid(razorpay_order_id, razorpay_payment_id);
  return json({ ok: true });
}

// Backup path: if the customer closes the tab right after paying, the
// browser never calls `verify`, but Razorpay still notifies us here.
async function handleWebhook(req: Request, signature: string) {
  if (!WEBHOOK_SECRET) return json({ error: 'Webhook secret not configured' }, 500);
  const raw = await req.text();
  const expected = await hmacSha256Hex(WEBHOOK_SECRET, raw);
  if (!timingSafeEqual(expected, signature)) return json({ error: 'Bad signature' }, 400);

  const event = JSON.parse(raw);
  if (event.event === 'payment.captured' || event.event === 'order.paid') {
    const payment = event.payload?.payment?.entity;
    if (payment?.order_id && payment?.id) await markPaid(payment.order_id, payment.id);
  }
  return json({ ok: true });
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  if (req.method !== 'POST') return json({ error: 'Method not allowed' }, 405);

  try {
    const webhookSig = req.headers.get('x-razorpay-signature');
    if (webhookSig) return await handleWebhook(req, webhookSig);

    if (!KEY_ID || !KEY_SECRET) return json({ enabled: false, error: 'Online payments are not configured' }, 503);

    const body = await req.json().catch(() => ({}));
    switch (body.action) {
      case 'ping':
        return json({ enabled: true });
      case 'create':
        return await createGatewayOrder(String(body.order_id ?? ''));
      case 'verify':
        return await verifyPayment(body);
      default:
        return json({ error: 'Unknown action' }, 400);
    }
  } catch (err) {
    console.error(err);
    return json({ error: 'Something went wrong' }, 500);
  }
});
