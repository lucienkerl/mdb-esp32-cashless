-- Push over the VMflow Push Relay (self-hosted servers without their own
-- Apple/Firebase keys). The app registers its token with the relay itself and
-- gives this server only the relay's device id plus its encryption keys
-- (p256dh/auth, the same columns web push uses). See docs/push-relay.md.

ALTER TABLE public.push_subscriptions
  ADD COLUMN IF NOT EXISTS delivery text NOT NULL DEFAULT 'direct',
  ADD COLUMN IF NOT EXISTS relay_device_id text;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'push_subscriptions_delivery_check') THEN
    ALTER TABLE public.push_subscriptions
      ADD CONSTRAINT push_subscriptions_delivery_check CHECK (delivery IN ('direct', 'relay'));
  END IF;
END $$;

-- One row per relay binding: a binding belongs to exactly one device.
CREATE UNIQUE INDEX IF NOT EXISTS push_subscriptions_relay_device_id_key
  ON public.push_subscriptions (relay_device_id)
  WHERE relay_device_id IS NOT NULL;
