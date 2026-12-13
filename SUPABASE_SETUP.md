# Supabase balance setup

The app keeps **Firebase** for login and profile. **Supabase** stores the player balance.
Both run at the same time. Supabase free tier is enough for this.

## Current status
Steps 1 to 3 are already done on project `jmqrpxriloqvhhpdbxei`:
- `balances` table and `credit_balance` function exist (RLS on, no policies).
- The `balance` function is deployed with `--no-verify-jwt`.
- Secret `FIREBASE_WEB_API_KEY` is set.
- `SUPABASE_URL` and `SUPABASE_ANON_KEY` are filled in `index.html`.

Steps 1 to 4 below are for a new project, or for a re-deploy.

## 1. Create the project
1. Sign up at https://supabase.com and create a project. Save the database password.
2. Open **SQL Editor → New query**, paste all of `supabase/schema.sql`, and run it.
   This creates the `balances` table and the `credit_balance` function.

## 2. Add the server secret
Edge Functions → **Secrets** → add:

| Name | Value |
| --- | --- |
| `FIREBASE_WEB_API_KEY` | the `apiKey` value from `firebaseConfig` inside `index.html` |

`SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY` are added by Supabase itself.
Never put the service role key in `index.html`.

## 3. Deploy the balance function
Install the Supabase CLI, then from the project folder:

```bash
supabase login
supabase link --project-ref YOUR_PROJECT_REF
supabase functions deploy balance --no-verify-jwt
```

`--no-verify-jwt` is required. The function checks a **Firebase** ID token, not a Supabase one.

## 4. Fill in the two values in index.html
Find `SUPABASE_URL` and `SUPABASE_ANON_KEY` near the top of the main script, and set them
from Supabase **Project Settings → API**:

```js
const SUPABASE_URL = 'https://YOUR_PROJECT_REF.supabase.co';
const SUPABASE_ANON_KEY = 'YOUR_ANON_PUBLIC_KEY';
```

Until these are filled, the app still runs. The balance stays at ₱0 and no error shows.

## 5. Check it
1. Sign in with a verified account.
2. Play Flappy or the Piano game until the round ends.
3. A toast shows the amount added. Reload the page — the balance comes back from Supabase.
4. In Supabase **Table Editor → balances**, one row should exist per player.

## How the money is controlled
- `balances` has Row Level Security on and **no policies**. The browser cannot read or write it.
- Only the `balance` function uses the service role key inside the server.
- The function verifies the Firebase ID token with Google, so a player can only reach their own row.
- A round pays `REWARD_PHP_PER_POINT` (0.01) per point, and one call counts at most 5000 points.
- `credit_balance` runs as `SECURITY DEFINER` and is revoked from `anon` and `authenticated`.

### Known limit
The browser sends the score, and a player can change the score in the browser console.
The cap limits the damage, but it is not proof. For real payouts, check every score on the
server (replay the game on the server, or use a signed game seed) before you allow withdrawal.

## Costs
- Firebase free plan (Spark): no charge. Billing starts only if you move to Blaze.
- Supabase free tier: one project, enough for a small app. It pauses after a week of no use.
