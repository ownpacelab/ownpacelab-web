(() => {
  const settings = document.currentScript.dataset;
  const login = document.getElementById('login');
  const profile = document.getElementById('account');
  const status = document.getElementById('letter-auth-status');
  if (new URLSearchParams(location.search).get('login') === 'failed') {
    status.textContent = '로그인이 완료되지 않았어요. 다시 시도해주세요.';
  }
  if (!window.supabase) return;
  const db = window.supabase.createClient(settings.url,settings.key,{auth:{flowType:'pkce'}});
  // The letter page reads locked letters with the same signed-in client.
  window.ownpaceDb = db;
  document.dispatchEvent(new CustomEvent('ownpace:db',{detail:db}));
  db.auth.getSession().then(async ({data}) => {
    if (!data.session) return;
    const {data:account} = await db.auth.getUser();
    const user = account.user;
    if (!user) return;
    const nickname = user.user_metadata?.full_name || user.user_metadata?.name || '오운랩 회원';
    document.getElementById('profile-name').textContent = nickname;
    document.getElementById('profile-initial').textContent = Array.from(nickname.trim())[0] || 'O';
    login.hidden = true;
    profile.hidden = false;
    const [coaching,enrolled] = await Promise.all([
      db.from('pilot_classes').select('id').eq('coach_id',user.id).limit(1),
      db.from('pilot_enrollments').select('season_id').eq('student_id',user.id).limit(1)
    ]);
    document.getElementById('profile-manage').hidden = document.getElementById('staff-link').hidden = !coaching.data?.length;
    document.getElementById('profile-classes').hidden = document.getElementById('my-class-link').hidden = !enrolled.data?.length;
  }).catch(() => {});
  document.getElementById('header-logout').addEventListener('click',async () => {
    const {error} = await db.auth.signOut({scope:'local'});
    if (error) status.textContent = '로그아웃하지 못했어요. 다시 시도해주세요.';
    else location.reload();
  });
  login.addEventListener('click',async () => {
    if (login.disabled) return;
    login.disabled = true;
    try {
      const reading = /^\/(?:letter|timer)(?:\.html)?$/.test(location.pathname);
      for (const key of ['ownpace-listing-return','ownpace-root-return','ownpace-page-return']) sessionStorage.removeItem(key);
      if (reading) {
        const next = new URL(location.href);
        next.searchParams.delete('login');
        sessionStorage.setItem('ownpace-page-return',next.pathname + next.search + next.hash);
      }
      sessionStorage.setItem('ownpace-login-return','home');
      const {error} = await db.auth.signInWithOAuth({provider:'kakao',options:{
        redirectTo:new URL('../kakao/?page=letter',document.baseURI).href,
        queryParams:{scope:'profile_nickname'}
      }});
      if (error) throw error;
    } catch {
      try {
        sessionStorage.removeItem('ownpace-login-return');
        sessionStorage.removeItem('ownpace-page-return');
      } catch {}
      status.textContent = '카카오 로그인을 시작하지 못했어요. 다시 시도해주세요.';
      login.disabled = false;
    }
  });
})();
