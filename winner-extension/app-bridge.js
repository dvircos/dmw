// Runs on the app origin. It transfers the user's Supabase session to the extension
// so hourly Winner sync can continue even when the app tab is later closed.
function readSession() {
  try {
    for (let i=0;i<localStorage.length;i++) {
      const key=localStorage.key(i);
      if (!key || !key.endsWith("-auth-token")) continue;
      const parsed=JSON.parse(localStorage.getItem(key)||"null");
      const session=parsed?.currentSession || parsed?.session || parsed;
      if (session?.access_token && session?.refresh_token) {
        return {accessToken:session.access_token,refreshToken:session.refresh_token,expiresAt:Number(session.expires_at||0)*1000};
      }
    }
  } catch (_) {}
  return null;
}
let lastFingerprint="";
function syncSession(){
  const session=readSession();
  if(!session){
    if(lastFingerprint!=="signed-out"){
      lastFingerprint="signed-out";
      chrome.runtime.sendMessage({type:"APP_SESSION_CLEAR"}).catch(()=>{});
    }
    return;
  }
  const fingerprint=session.refreshToken;
  if(fingerprint===lastFingerprint)return;
  lastFingerprint=fingerprint;
  chrome.runtime.sendMessage({type:"APP_SESSION_UPDATE",...session}).catch(()=>{});
}
syncSession();
setInterval(syncSession,15000);
chrome.runtime.onMessage.addListener((msg)=>{
  if(msg?.type==="FORWARD_ODDS") syncSession();
});