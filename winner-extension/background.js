const STORE_KEY="winnerSyncState";
const SUPABASE_URL="https://ahotbinmjzdhipgfvdvm.supabase.co";
const SUPABASE_ANON_KEY="sb_publishable_9alEkNLqytkCZFvWSTjL1Q_9Cr89j5G";
const DEFAULTS={captured:0,sent:0,updated:0,lastStatus:"התוסף מוכן. פתח את Winner; הסריקה תתבצע כל שעה.",pendingMatches:[],pendingMarkets:[],marketsSent:0,marketsUpdated:0,knownMarkets:[],knownMatches:[],inFlightRequestId:null,inFlightAt:0,inFlightMatches:[],lastAttemptAt:0,lastSeenAt:null,lastHttpStatus:null,pausedNoMatch:false,lastScanAt:null,lastChangeAt:null,session:null};
let queue=Promise.resolve();
let delivering=false;
let deliveringMarkets=false;
let tokenRefreshPromise=null;
async function readState(){const x=await chrome.storage.local.get(STORE_KEY);return {...DEFAULTS,...(x[STORE_KEY]||{})};}
async function writeState(s){s.lastSeenAt=new Date().toLocaleTimeString("he-IL");await chrome.storage.local.set({[STORE_KEY]:s});}
function key(m){return \`\${m.winner_event_id||""}|\${m.kickoff}|\${m.home_team}|\${m.away_team}\`;}

function isAllowedMarket(m){
  if(![240,1100].includes(Number(m?.sId)))return false;
  const label=String(m?.mp||"").toLocaleLowerCase("he");
  const mop=Number(m?.mop);
  if(mop===10002||/תוצאת המשחק|תוצאת סיום|full.?time result|match result|1\s*x\s*2/i.test(label))return false;
  return /הימור יתרון|יתרון אסיאתי|handicap|asian handicap/i.test(label)
    ||/מעל\s*\/\s*מתחת|מעל\/מתחת|מעל\s+מתחת|סך שערים|כמות שערים|total goals|over\s*\/\s*under|over.?under/i.test(label)
    ||/שתי הקבוצות.*(יבקיעו|להבקיע)|שתי הקבוצות להבקיע|both teams to score|\bbtts\b/i.test(label);
}
async function migrateMarketQueue(s){
  if(Number(s.marketFilterVersion||0)>=2)return s;
  s.knownMarkets=(s.knownMarkets||[]).filter(isAllowedMarket);
  s.pendingMarkets=[];
  s.marketFilterVersion=2;
  await writeState(s);
  return s;
}

function merge(oldList,newList){
  const map=new Map((oldList||[]).map(x=>[key(x),x]));let changed=false;
  for(const x of newList||[]){
    if(!x?.home_team||!x?.away_team||!x?.kickoff)continue;
    const k=key(x),old=map.get(k);
    if(!old||old.home_odds!==x.home_odds||old.draw_odds!==x.draw_odds||old.away_odds!==x.away_odds)changed=true;
    map.set(k,{...(old||{}),...x});
  }
  return {matches:[...map.values()].slice(-500),changed};
}
async function deliverPending(force=false){
  if(delivering)return;
  delivering=true;
  try{
    const s=await readState();
    if(!s.pendingMatches.length)return;
    if(s.pausedNoMatch && !force)return;
    if(s.inFlightRequestId && Date.now()-Number(s.inFlightAt||0)<30000)return;
    if(!force && Date.now()-Number(s.lastAttemptAt||0)<60000)return;
    if(s.inFlightRequestId){s.inFlightRequestId=null;s.inFlightAt=0;s.inFlightMatches=[];}
    const requestId=\`\${Date.now()}-\${crypto.randomUUID()}\`;
    const batch=s.pendingMatches.map(m=>({...m}));
    s.inFlightRequestId=requestId;s.inFlightAt=Date.now();s.lastAttemptAt=Date.now();s.inFlightMatches=batch;s.sent+=batch.length;
    s.lastStatus=\`מעדכן \${batch.length} משחקים חדשים או משתנים ב־Supabase...\`;await writeState(s);
    try{
      const accessToken=await getValidAccessToken(s);
      if(!accessToken) throw new Error("אין התחברות פעילה שמורה. פתח את האפליקציה והתחבר פעם אחת.");
      await handleSupabaseImport({requestId,accessToken,matches:batch});
    }catch(err){
      s.inFlightRequestId=null;s.inFlightAt=0;s.inFlightMatches=[];
      s.lastStatus=\`לא ניתן לסנכרן ל־Supabase: \${String(err?.message||err)}. המשחקים נשמרו לניסיון הבא.\`;await writeState(s);
    }
  }finally{delivering=false;}
}
async function getValidAccessToken(s){
  const current=await readState();
  const session=current.session||s.session;
  if(!session?.refreshToken) return null;
  if(session.accessToken && Number(session.expiresAt||0)>Date.now()+120000) return session.accessToken;
  if(tokenRefreshPromise) return tokenRefreshPromise;
  tokenRefreshPromise=(async()=>{
    const latest=await readState();
    const active=latest.session||session;
    if(!active?.refreshToken) return null;
    if(active.accessToken && Number(active.expiresAt||0)>Date.now()+120000) return active.accessToken;
    const response=await fetch(\`\${SUPABASE_URL}/auth/v1/token?grant_type=refresh_token\`,{
      method:"POST",headers:{"Content-Type":"application/json","apikey":SUPABASE_ANON_KEY},
      body:JSON.stringify({refresh_token:active.refreshToken})
    });
    const body=await response.json().catch(()=>({}));
    if(!response.ok || !body.access_token || !body.refresh_token) throw new Error(body.message||\`רענון התחברות נכשל (HTTP \${response.status})\`);
    const next={refreshToken:body.refresh_token,accessToken:body.access_token,expiresAt:Date.now()+Number(body.expires_in||3600)*1000};
    const fresh=await readState();fresh.session=next;await writeState(fresh);
    return next.accessToken;
  })();
  const pending=tokenRefreshPromise;
  try{return await pending;}
  finally{if(tokenRefreshPromise===pending)tokenRefreshPromise=null;}
}

async function handleSupabaseImport(msg){
  const s=await readState();
  if(!msg.accessToken||!Array.isArray(msg.matches)){
    await handleImportResult({requestId:msg.requestId,ok:false,updated:0,error:"חסרים פרטי התחברות או נתוני משחקים."});return;
  }
  s.lastStatus=\`מתבצעת פנייה ישירה ל־Supabase עבור \${msg.matches.length} משחקים...\`;await writeState(s);
  try{
    const response=await fetch(\`\${SUPABASE_URL}/rest/v1/rpc/import_winner_odds\`,{
      method:"POST",
      headers:{"Content-Type":"application/json","apikey":SUPABASE_ANON_KEY,"Authorization":\`Bearer \${msg.accessToken}\`},
      body:JSON.stringify({p_matches:msg.matches})
    });
    const body=await response.text();
    let data;try{data=JSON.parse(body);}catch(_){data={raw:body};}
    if(!response.ok){
      await handleImportResult({requestId:msg.requestId,ok:false,updated:0,error:\`HTTP \${response.status}: \${data?.message||data?.error_description||data?.hint||body||"שגיאת שרת"}\`,httpStatus:response.status});
      return;
    }
    await handleImportResult({requestId:msg.requestId,ok:true,updated:Number(data?.updated??data?.[0]?.updated??0),processed:Number(data?.processed??msg.matches.length),received:Number(data?.received??msg.matches.length),unmatchedSamples:Array.isArray(data?.unmatched_samples)?data.unmatched_samples:null,httpStatus:response.status});
  }catch(err){
    await handleImportResult({requestId:msg.requestId,ok:false,updated:0,error:"שגיאת רשת מול Supabase: "+String(err?.message||err)});
  }
}

async function deliverMarkets(force=false){
  if(deliveringMarkets)return;
  deliveringMarkets=true;
  try{
    let s=await readState();
    s=await migrateMarketQueue(s);
    s.pendingMarkets=(s.pendingMarkets||[]).filter(isAllowedMarket);
    const batch=s.pendingMarkets.map(x=>({...x}));
    if(!batch.length)return;
    const accessToken=await getValidAccessToken(s);
    if(!accessToken)throw new Error("אין התחברות פעילה. פתח את האפליקציה והתחבר פעם אחת.");
    let saved=0;
    for(let i=0;i<batch.length;i+=100){
      const chunk=batch.slice(i,i+100);
      const response=await fetch(\`\${SUPABASE_URL}/rest/v1/rpc/import_winner_markets\`,{
        method:"POST",
        headers:{"Content-Type":"application/json","apikey":SUPABASE_ANON_KEY,"Authorization":\`Bearer \${accessToken}\`},
        body:JSON.stringify({p_markets:chunk})
      });
      const body=await response.text();
      let data;try{data=JSON.parse(body);}catch(_){data={raw:body};}
      if(!response.ok)throw new Error(\`HTTP \${response.status}: \${data?.message||data?.hint||body||"שגיאת שרת"}\`);
      saved+=Number(data?.saved??0);
    }
    const fresh=await readState();
    const sentIds=new Set(batch.map(x=>String(x.mId)));
    fresh.pendingMarkets=(fresh.pendingMarkets||[]).filter(x=>!sentIds.has(String(x.mId)));
    fresh.marketsSent=Number(fresh.marketsSent||0)+batch.length;
    fresh.marketsUpdated=Number(fresh.marketsUpdated||0)+saved;
    fresh.lastStatus=\`סונכרנו \${saved} שווקי הימור מ-Winner. \${fresh.pendingMarkets.length} שווקים ממתינים.\`;
    await writeState(fresh);
  }catch(err){
    const fresh=await readState();
    fresh.lastStatus=\`שגיאה בסנכרון שווקי הימור: \${String(err?.message||err)}. הנתונים נשמרו לניסיון חוזר.\`;
    await writeState(fresh);
  }finally{deliveringMarkets=false;}
}

async function handleImportResult(msg){
  const s=await readState();
  if(msg.requestId&&s.inFlightRequestId&&msg.requestId!==s.inFlightRequestId)return;
  const batch=s.inFlightMatches||[];
  s.inFlightRequestId=null;s.inFlightAt=0;s.inFlightMatches=[];
  s.lastHttpStatus=msg.httpStatus??null;
  if(!msg.ok){
    s.lastStatus=\`Supabase לא אישר את העדכון: \${msg.error||"שגיאה לא ידועה"}. \${s.pendingMatches.length} משחקים נשמרו לניסיון חוזר.\`;
    await writeState(s);return;
  }
  const updated=Math.max(0,Number(msg.updated||0));s.updated+=updated;
  if(updated>=batch.length){
    s.pausedNoMatch=false;
    const sentKeys=new Set(batch.map(m=>\`\${key(m)}|\${m.home_odds}|\${m.draw_odds}|\${m.away_odds}\`));
    s.pendingMatches=s.pendingMatches.filter(m=>!sentKeys.has(\`\${key(m)}|\${m.home_odds}|\${m.draw_odds}|\${m.away_odds}\`));
    s.lastStatus=\`Supabase אישר עדכון של \${updated} משחקים. \${s.pendingMatches.length} משחקים נוספים ממתינים.\`;
  }else if(Array.isArray(msg.unmatchedSamples)){
    const unmatchedKeys=new Set(msg.unmatchedSamples.map(key));
    const sentByKey=new Map(batch.map(m=>[key(m),m]));
    s.pendingMatches=(s.pendingMatches||[]).filter(m=>{
      const sent=sentByKey.get(key(m));
      if(!sent)return true;
      const unchanged=sent.home_odds===m.home_odds&&sent.draw_odds===m.draw_odds&&sent.away_odds===m.away_odds;
      return !unchanged||unmatchedKeys.has(key(m));
    });
    s.pausedNoMatch=s.pendingMatches.length>0;
    s.lastStatus=\`Supabase עדכן \${updated} משחקים; \${msg.unmatchedSamples.length} משחקים לא הותאמו ונשארו בתור לבדיקה. \${s.pendingMatches.length} משחקים ממתינים.\`;
  }else{
    s.pausedNoMatch=true;
    s.lastStatus=\`Supabase קיבל \${Number(msg.processed||batch.length)} משחקים והחזיר HTTP \${msg.httpStatus||200}, אך עדכן \${updated} בלבד. עצרתי ניסיונות חוזרים כדי לא להציף את השרת. יש לבדוק התאמת שמות/שעות וסטטוס upcoming. הנתונים נשמרו.\`;
  }
  await writeState(s);
  if(updated>=batch.length&&s.pendingMatches.length)deliverPending(true);
}
async function processMessage(msg,sender,sendResponse){
  const senderUrl=String(sender?.url||"");
  const fromApp=senderUrl.startsWith("https://dvircos.github.io/dmw/");
  const fromWinner=/^https:\/\/(www\.)?winner\.co\.il\//i.test(senderUrl);
  if(["APP_SESSION_UPDATE","APP_SESSION_CLEAR"].includes(msg?.type)&&!fromApp)return;
  if(["WINNER_DIAGNOSTIC","WINNER_CAPTURE_STATS","WINNER_ODDS","WINNER_MARKETS"].includes(msg?.type)&&!fromWinner)return;
  if(msg?.type==="WINNER_DIAGNOSTIC"){const s=await readState();s.lastStatus=msg.status||s.lastStatus;await writeState(s);return;}
  if(msg?.type==="WINNER_CAPTURE_STATS"){const s=await readState();s.captured=Number(msg.complete||0);s.lastStatus=\`Winner החזיר \${msg.marketRows} שווקים; זוהו \${s.captured} משחקי 1X2 מלאים.\`;await writeState(s);return;}
  if(msg?.type==="WINNER_ODDS"){
    const s=await readState();
    const known= new Map((s.knownMatches||[]).map(x=>[key(x),x]));
    const changed=[];
    for(const m of msg.matches||[]){
      if(!m?.home_team||!m?.away_team||!m?.kickoff)continue;
      const k=key(m),old=known.get(k);
      const different=!old || old.home_odds!==m.home_odds || old.draw_odds!==m.draw_odds || old.away_odds!==m.away_odds;
      if(different) changed.push(m);
      known.set(k,{...(old||{}),...m});
    }
    s.knownMatches=[...known.values()].slice(-700);
    s.captured=s.knownMatches.length;
    s.lastScanAt=new Date().toISOString();
    if(changed.length){
      const merged=merge(s.pendingMatches,changed);s.pendingMatches=merged.matches;s.pausedNoMatch=false;
      s.lastChangeAt=s.lastScanAt;
      s.lastStatus=\`נמצאו \${changed.length} משחקים חדשים או שינויים ביחסים. \${s.pendingMatches.length} ממתינים להעברה.\`;
    } else {
      s.lastStatus=\`הסריקה הסתיימה: לא נמצאו משחקים חדשים או שינויים ביחסים. \${s.knownMatches.length} משחקים במעקב.\`;
    }
    await writeState(s);
    if(changed.length) await deliverPending(true);
    sendResponse?.({ok:true,changed:changed.length,queued:s.pendingMatches.length});return;
  }
  if(msg?.type==="WINNER_MARKETS"){
    let s=await readState();
    s=await migrateMarketQueue(s);
    const known=new Map((s.knownMarkets||[]).map(x=>[String(x.mId),x]));
    const pending=new Map((s.pendingMarkets||[]).map(x=>[String(x.mId),x]));
    let changed=0;
    for(const market of msg.markets||[]){
      if(market?.mId==null||!isAllowedMarket(market))continue;
      const id=String(market.mId),old=known.get(id);
      if(!old||JSON.stringify(old)!==JSON.stringify(market)){changed++;pending.set(id,market);known.set(id,market);}
    }
    s.knownMarkets=[...known.values()].slice(-5000);
    s.pendingMarkets=[...pending.values()].slice(-3000);
    s.lastStatus=changed?\`נמצאו \${changed} שווקים חדשים או שינויים ביחסים. מעביר אותם לאפליקציה...\`:\`הסריקה הסתיימה: לא נמצאו שינויים ב-\${(msg.markets||[]).length} שווקים.\`;
    await writeState(s);
    if(changed)await deliverMarkets(true);
    sendResponse?.({ok:true,changed,queued:(await readState()).pendingMarkets.length});return;
  }
  if(msg?.type==="APP_SESSION_UPDATE"){
    const s=await readState();
    if(msg.refreshToken){s.session={refreshToken:msg.refreshToken,accessToken:msg.accessToken||null,expiresAt:Number(msg.expiresAt||0)};s.lastStatus="פרטי התחברות נשמרו לתוסף. ניתן לסגור את האפליקציה.";await writeState(s);}
    return;
  }
  if(msg?.type==="APP_SESSION_CLEAR"){
    const s=await readState();s.session=null;s.lastStatus="המשתמש התנתק מהאפליקציה. יש להתחבר מחדש כדי לסנכרן.";await writeState(s);return;
  }
  if(msg?.type==="SUPABASE_IMPORT"){await handleSupabaseImport(msg);return;}
  if(msg?.type==="APP_IMPORT_RESULT"){await handleImportResult(msg);return;}
  if(msg?.type==="GET_SYNC_STATUS"){sendResponse?.({ok:true,state:await readState()});return;}
}
chrome.runtime.onMessage.addListener((msg,sender,sendResponse)=>{
  queue=queue.then(()=>processMessage(msg,sender,sendResponse)).catch(async err=>{
    const s=await readState();s.lastStatus=\`שגיאת תוסף: \${String(err?.message||err)}\`;await writeState(s);sendResponse?.({ok:false,error:String(err?.message||err)});
  });
  return true;
});
chrome.tabs.onUpdated.addListener((id,info,tab)=>{if(info.status==="complete"&&tab.url?.startsWith("https://dvircos.github.io/dmw/"))deliverPending(true);});
chrome.tabs.onActivated.addListener(()=>deliverPending(false));
chrome.alarms.create("winner-sync-retry",{periodInMinutes:5});
chrome.alarms.create("winner-hourly-scan",{periodInMinutes:60,delayInMinutes:60});
async function triggerHourlyScan(){
  const tabs=await chrome.tabs.query({url:["https://www.winner.co.il/*","https://winner.co.il/*"]});
  const tab=tabs.find(t=>t.id!=null&&t.active)||tabs.find(t=>t.id!=null);
  if(!tab){const s=await readState();s.lastStatus="אין כרגע לשונית Winner פתוחה. הסריקה תתבצע כשהאתר יהיה פתוח.";await writeState(s);return;}
  try{
    await chrome.tabs.sendMessage(tab.id,{type:"WINNER_SCAN_NOW"});
    const s=await readState();s.lastStatus="נשלחה בקשת סריקה ללשונית Winner הפתוחה.";await writeState(s);
  }catch(_){
    try{await chrome.tabs.reload(tab.id);}catch(__){}
    const s=await readState();s.lastStatus="מרענן את Winner כדי ליזום סריקה שעתית.";await writeState(s);
  }
}
chrome.alarms.onAlarm.addListener(alarm=>{
  if(alarm.name==="winner-sync-retry"){deliverPending(false);deliverMarkets(false);}
  if(alarm.name==="winner-hourly-scan")triggerHourlyScan();
});
chrome.runtime.onStartup.addListener(()=>{deliverPending(true);deliverMarkets(true);triggerHourlyScan();});
chrome.runtime.onInstalled.addListener(()=>{chrome.alarms.create("winner-hourly-scan",{periodInMinutes:60,delayInMinutes:1});deliverPending(true);deliverMarkets(true);triggerHourlyScan();});