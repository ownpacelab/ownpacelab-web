(() => {
  const settings = document.currentScript.dataset;
  const login = document.getElementById('login');
  const profile = document.getElementById('letter-profile');
  const status = document.getElementById('letter-auth-status');
  if (new URLSearchParams(location.search).get('login') === 'failed') {
    status.textContent = '로그인이 완료되지 않았어요. 다시 시도해주세요.';
  }
  if (!window.supabase) return;
  const db = window.supabase.createClient(settings.url,settings.key,{auth:{flowType:'pkce'}});
  db.auth.getSession().then(async ({data}) => {
    if (!data.session) return;
    const {data:account} = await db.auth.getUser();
    if (account.user) {
      login.hidden = true;
      profile.hidden = false;
    }
  }).catch(() => {});
  login.addEventListener('click',async () => {
    if (login.disabled) return;
    login.disabled = true;
    try {
      sessionStorage.setItem('ownpace-login-return','letter');
      const {error} = await db.auth.signInWithOAuth({provider:'kakao',options:{
        redirectTo:new URL('../kakao/?page=letter',location.href).href,
        queryParams:{scope:'profile_nickname'}
      }});
      if (error) throw error;
    } catch {
      try { sessionStorage.removeItem('ownpace-login-return'); } catch {}
      status.textContent = '카카오 로그인을 시작하지 못했어요. 다시 시도해주세요.';
      login.disabled = false;
    }
  });
})();
