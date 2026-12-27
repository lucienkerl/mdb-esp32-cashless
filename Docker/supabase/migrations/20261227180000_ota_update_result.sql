-- Result of an OTA update. `status` used to stay 'triggered' forever; the
-- mqtt-webhook now moves it on what the device reports:
--   triggered   -> the command was sent
--   installed   -> the device restarted into the new firmware
--   failed      -> the device could not download or write it
--   rolled_back -> the new firmware did not work, the previous one runs again
--   unknown     -> sent before results were recorded

DO $$
BEGIN
  -- Only on the first run: later on, 'triggered' means "no answer yet".
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
     WHERE table_schema = 'public' AND table_name = 'ota_updates' AND column_name = 'finished_at'
  ) THEN
    ALTER TABLE public.ota_updates ADD COLUMN finished_at timestamptz;
    UPDATE public.ota_updates SET status = 'unknown'
     WHERE status = 'triggered' AND created_at < now() - interval '15 minutes';
  END IF;
END $$;

ALTER TABLE public.ota_updates ADD COLUMN IF NOT EXISTS running_version text;

COMMENT ON COLUMN public.ota_updates.status IS
  'triggered, installed, failed, rolled_back or unknown; set by mqtt-webhook (ota-result.ts).';
COMMENT ON COLUMN public.ota_updates.finished_at IS
  'When the device reported the current status. NULL while triggered.';
COMMENT ON COLUMN public.ota_updates.running_version IS
  'Firmware version on the device when it reported the result.';

-- The webhook looks up the newest update of a device.
CREATE INDEX IF NOT EXISTS ota_updates_embedded_created_idx
  ON public.ota_updates (embedded_id, created_at DESC);

-- The firmware page follows the results live.
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_publication_tables
     WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = 'ota_updates'
  ) THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.ota_updates;
  END IF;
END $$;
