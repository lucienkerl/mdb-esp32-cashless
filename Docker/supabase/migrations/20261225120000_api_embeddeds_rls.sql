-- api_embeddeds ran with its owner's rights, so the row-level security of
-- embeddeds did not apply: any role with access to the view could read and,
-- because the view is updatable, change the devices of every company.
-- Run it with the caller's rights and only allow signed-in callers to read.
ALTER VIEW public.api_embeddeds SET (security_invoker = true);
REVOKE ALL ON public.api_embeddeds FROM anon, authenticated;
GRANT SELECT ON public.api_embeddeds TO authenticated;
