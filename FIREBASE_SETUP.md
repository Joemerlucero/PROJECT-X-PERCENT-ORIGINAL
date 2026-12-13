# Firebase setup

1. In Firebase Console, open **Authentication → Sign-in method** and enable **Email/Password**.
2. Create a **Cloud Firestore** database.
3. Publish the rules in `firestore.rules` from **Firestore Database → Rules**.
4. Add the site’s deployed domain under **Authentication → Settings → Authorized domains**.
5. Register a test account. Firebase sends an email verification link; verify it and choose **I've verified** in the app.

The browser app stores only the signed-in user's profile, preferences, and game scores in `users/{uid}`. Firestore rules do not allow client-written balances or withdrawal records. Game rewards and cash-outs are intentionally disabled until a trusted backend is deployed; do not enable payouts using client-side balance logic.

The Firebase web configuration in `index.html` is public client configuration, not a service-account credential. Restrict its API key to the required Firebase APIs and your deployed website domains in Google Cloud Console.
