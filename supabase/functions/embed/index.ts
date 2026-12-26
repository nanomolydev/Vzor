import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
}

serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders })

  const { text } = await req.json()
  if (!text) return new Response(JSON.stringify({ error: 'text required' }), { status: 400, headers: corsHeaders })

  const session = new Supabase.ai.Session('gte-small')
  const embedding = await session.run(text, { mean_pool: true, normalize: true })

  return new Response(JSON.stringify({ embedding: Array.from(embedding as Float32Array) }), {
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
  })
})
