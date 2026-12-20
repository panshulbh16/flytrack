# Staged challenge rollout

Cloudflare dashboard → Turnstile → Add widget → Managed → flightnudge.com. Use a different widget for staging.
Set the public key in GitHub Settings → Secrets and variables → Actions → Variables → TURNSTILE_SITE_KEY.
Set TURNSTILE_SECRET in Supabase → Edge Functions → Secrets. Leave TURNSTILE_ENFORCE unset until the new Pages artifact and function are deployed and challenged submissions work in staging. Then set it to true. Verify missing, replayed and incorrect tokens return 403. Unset the flag to roll back. Never log tokens.

Web checkout is closed. The non-shipped fixture sends gotrue_meta_security.captcha_token to Supabase Auth when its form has data-sitekey and the shared flightChallenge helper is loaded. When restoring checkout extract that helper from waitlist.js, load it before checkout, allow the challenge script and frame and test both providers. Supabase → Authentication → Bot and Abuse Protection → Enable CAPTCHA → Turnstile uses its own widget secret for OTP verification. Do not enable project-wide until every native OTP and signup client also supplies tokens. Waitlist enforcement is independent.
