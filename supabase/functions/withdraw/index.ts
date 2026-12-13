// PROJECT X PERCENT — Supabase Edge Function "withdraw".
//
// The player requests a cash-out. The Firebase ID token is checked with Google,
// then the amount is taken off the balance at once and a Pending row is made.
//
// Secrets needed (Supabase Dashboard -> Edge Functions -> Secrets):
//   FIREBASE_WEB_API_KEY   the apiKey from firebaseConfig in index.html
// SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are set by Supabase itself.

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const CORS_HEADERS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

const ALLOWED_METHODS = new Set(['GCash', 'Maya', 'Bank Transfer']);
const MIN_WITHDRAWAL_PHP = 100;

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...CORS_HEADERS, 'Content-Type': 'application/json' },
  });
}

async function verifyFirebaseToken(idToken: string, apiKey: string) {
  const res = await fetch(
    `https://identitytoolkit.googleapis.com/v1/accounts:lookup?key=${apiKey}`,
    {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ idToken }),
    },
  );
  if (!res.ok) return null;
  const data = await res.json();
  const user = data?.users?.[0];
  if (!user || user.emailVerified !== true) return null;
  return user as { localId: string; email?: string };
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS_HEADERS });
  if (req.method !== 'POST') return json({ error: 'method_not_allowed' }, 405);

  const authHeader = req.headers.get('Authorization') || '';
  const idToken = authHeader.startsWith('Bearer ') ? authHeader.slice(7) : '';
  if (!idToken) return json({ error: 'missing_token' }, 401);

  const firebaseApiKey = Deno.env.get('FIREBASE_WEB_API_KEY');
  if (!firebaseApiKey) return json({ error: 'server_misconfigured' }, 500);

  const user = await verifyFirebaseToken(idToken, firebaseApiKey);
  if (!user) return json({ error: 'unauthorized' }, 401);

  const db = createClient(
    Deno.env.get('SUPABASE_URL')!,
    Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,
  );

  let body: {
    action?: string;
    amount?: number;
    paymentMethod?: string;
    accountNumber?: string;
  } = {};
  try {
    body = await req.json();
  } catch (_error) {
    return json({ error: 'invalid_json' }, 400);
  }

  if (body.action === 'mine') {
    const { data, error } = await db
      .from('withdrawals')
      .select('id, amount_php, payment_method, account_number, status, reference_number, admin_note, created_at, reviewed_at')
      .eq('firebase_uid', user.localId)
      .order('created_at', { ascending: false })
      .limit(20);
    if (error) return json({ error: 'read_failed', detail: error.message }, 500);
    return json({ withdrawals: data ?? [] });
  }

  if (body.action === 'request') {
    const amount = Number(body.amount);
    const method = String(body.paymentMethod || '');
    const account = String(body.accountNumber || '').trim();

    if (!Number.isFinite(amount) || amount < MIN_WITHDRAWAL_PHP) {
      return json({ error: 'minimum_withdrawal', minimum: MIN_WITHDRAWAL_PHP }, 400);
    }
    if (!ALLOWED_METHODS.has(method)) return json({ error: 'invalid_method' }, 400);
    if (account.length < 5 || account.length > 40) {
      return json({ error: 'invalid_account' }, 400);
    }

    const rounded = Math.round(amount * 100) / 100;
    const { data, error } = await db.rpc('request_withdrawal', {
      p_uid: user.localId,
      p_email: user.email ?? null,
      p_amount: rounded,
      p_method: method,
      p_account: account,
    });

    if (error) {
      const message = error.message || '';
      if (message.includes('insufficient_balance')) {
        return json({ error: 'insufficient_balance' }, 400);
      }
      if (message.includes('minimum_withdrawal')) {
        return json({ error: 'minimum_withdrawal', minimum: MIN_WITHDRAWAL_PHP }, 400);
      }
      return json({ error: 'request_failed', detail: message }, 500);
    }

    const { data: balanceRow } = await db
      .from('balances')
      .select('balance_php')
      .eq('firebase_uid', user.localId)
      .maybeSingle();

    return json({
      id: data,
      amountPhp: rounded,
      balancePhp: Number(balanceRow?.balance_php ?? 0),
    });
  }

  return json({ error: 'invalid_action' }, 400);
});
