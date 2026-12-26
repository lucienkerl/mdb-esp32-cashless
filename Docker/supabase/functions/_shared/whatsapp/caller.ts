/**
 * Who is calling, and for which company. Several companies share a server, so
 * every lookup in the WhatsApp functions goes through the company id returned
 * here — resolved by the same my_company_id() the RLS policies use, never taken
 * from the request.
 */
import { createClient, type SupabaseClient } from 'https://esm.sh/@supabase/supabase-js@2'

export interface Caller {
  /** Service role: bypasses RLS, always filter by companyId. */
  db: SupabaseClient
  /** Acts as the user: RLS applies. */
  asUser: SupabaseClient
  userId: string
  companyId: string
  role: 'admin' | 'viewer'
}

/** null = not signed in, 'no_company' = signed in without a company. */
export async function resolveCaller(req: Request): Promise<Caller | null | 'no_company'> {
  const url = Deno.env.get('SUPABASE_URL')!
  const auth = { persistSession: false, autoRefreshToken: false }
  const db = createClient(url, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth })
  const token = req.headers.get('Authorization')?.replace(/^Bearer\s+/i, '') ?? ''
  if (!token) return null
  const { data: { user }, error } = await db.auth.getUser(token)
  if (error || !user) return null

  const asUser = createClient(url, Deno.env.get('SUPABASE_ANON_KEY')!, {
    global: { headers: { Authorization: `Bearer ${token}` } }, auth,
  })
  const { data: companyId, error: companyError } = await asUser.rpc('my_company_id')
  if (companyError) throw companyError
  if (!companyId) return 'no_company'
  const { data: member, error: memberError } = await db
    .from('organization_members').select('role').eq('user_id', user.id).eq('company_id', companyId).maybeSingle()
  if (memberError) throw memberError
  if (!member) return 'no_company'
  return { db, asUser, userId: user.id, companyId, role: member.role }
}

/** The operator of the server can switch the feature off for everyone. */
export function whatsappEnabled(): boolean {
  return Deno.env.get('WHATSAPP_ENABLED') !== 'false'
}
