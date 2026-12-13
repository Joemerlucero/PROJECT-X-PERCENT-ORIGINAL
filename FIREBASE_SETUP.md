# Firebase setup

1. In Firebase Console, open **Authentication → Sign-in method** and enable **Email/Password** and **Google**.
2. In Google provider settings, choose a support email and save.
3. Create a **Cloud Firestore** database.
4. Publish the rules in `firestore.rules` from **Firestore Database → Rules**.
5. Add `joemerlucero.github.io` and any custom website domain under **Authentication → Settings → Authorized domains**.
6. Register a test account. Firebase sends an email verification link; verify it and choose **I've verified** in the app. Alternatively, choose **Continue with Google** to sign in with a Google account.

The browser app stores only the signed-in user's profile, preferences, and game scores in `users/{uid}`. Firestore rules do not allow client-written balances or withdrawal records. Game rewards and cash-outs are intentionally disabled until a trusted backend is deployed; do not enable payouts using client-side balance logic.

The Firebase web configuration in `index.html` is public client configuration, not a service-account credential. Restrict its API key to the required Firebase APIs and your deployed website domains in Google Cloud Console.
