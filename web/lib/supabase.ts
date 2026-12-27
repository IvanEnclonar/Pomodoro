import { createClient } from '@supabase/supabase-js'

const url = process.env.NEXT_PUBLIC_SUPABASE_URL
const key = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY

/** Null when the two settings are missing, so the page can say so instead of crashing. */
export const supabase = url && key ? createClient(url, key, { auth: { persistSession: false } }) : null
