// Supabase Dashboard -> Project Settings -> API
// Сюда ТОЛЬКО публичный anon / publishable ключ. Никогда service_role или sb_secret_...
window.NOVA_CONFIG = {
  SUPABASE_URL: 'https://YOUR_PROJECT_REF.supabase.co',   // без /rest/v1/
  SUPABASE_ANON_KEY: 'YOUR_ANON_PUBLIC_KEY'
};
