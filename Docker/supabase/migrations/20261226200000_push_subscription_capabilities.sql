-- Which push types the app on a device understands, as it reports them to
-- register-push. NULL = an app from before this column: it keeps getting the
-- types it always got, but no newer ones such as `whatsapp`
-- (functions/_shared/push-capabilities.ts).
ALTER TABLE public.push_subscriptions
  ADD COLUMN IF NOT EXISTS capabilities text[];
