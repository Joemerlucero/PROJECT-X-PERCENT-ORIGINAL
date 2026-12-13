// PROJECT X PERCENT — Supabase Edge Function "balance".
//
// Reads and credits a player's balance. The Firebase ID token is checked with
// Google before anything is read or written, so only the signed-in player can
// touch their own row.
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

// Keep this in sync with REWARD_PHP_PER_POINT in index.html.
const REWARD_PHP_PER_POINT = 0.01;
// A single round can never pay out more points than this.
const MAX_SCORE_PER_CALL = 5000;
const ALLOWED_GAMES = new Set(['flappy', 'piano']);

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
  if (!user) return null;
  return user as { localId: string; email?: string; emailVerified?: boolean };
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

  let body: { action?: string; game?: string; score?: number } = {};
  try {
    body = await req.json();
  } catch (_error) {
    return json({ error: 'invalid_json' }, 400);
  }

  // Makes the account visible in the admin panel as soon as it signs in, even
  // before the email is verified. Nothing is paid out here.
  if (body.action === 'register') {
    const { data, error } = await db.rpc('register_platform_user', {
      p_uid: user.localId,
      p_email: user.email ?? null,
      p_verified: user.emailVerified === true,
    });
    if (error) return json({ error: 'register_failed', detail: error.message }, 500);
    return json({ ok: true, balancePhp: Number(data ?? 0) });
  }

  // Everything else needs a verified email address.
  if (user.emailVerified !== true) return json({ error: 'email_unverified' }, 403);

  if (body.action === 'read') {
    // Creates the row with the welcome bonus on the first visit, then returns
    // the current balance. Safe to call on every page load.
    const { data, error } = await db.rpc('grant_welcome_bonus', {
      p_uid: user.localId,
      p_email: user.email ?? null,
      p_verified: true,
    });
    if (error) return json({ error: 'read_failed', detail: error.message }, 500);
    return json({ balancePhp: Number(data ?? 0) });
  }

  if (body.action === 'credit') {
    if (!body.game || !ALLOWED_GAMES.has(body.game)) return json({ error: 'invalid_game' }, 400);
    const points = Math.floor(Number(body.score) || 0);
    if (points <= 0) return json({ error: 'invalid_score' }, 400);

    const countedPoints = Math.min(points, MAX_SCORE_PER_CALL);
    const amount = countedPoints * REWARD_PHP_PER_POINT;

    const { data, error } = await db.rpc('credit_balance', {
      p_uid: user.localId,
      p_email: user.email ?? null,
      p_amount: amount,
      p_points: countedPoints,
    });
    if (error) return json({ error: 'credit_failed', detail: error.message }, 500);

    return json({
      balancePhp: Number(data ?? 0),
      creditedPhp: amount,
      points: countedPoints,
    });
  }

  return json({ error: 'invalid_action' }, 400);
});
