(() => {
  const send = (type, extra={}) => { try { chrome.runtime.sendMessage({type, ...extra}); } catch (_) {} };
  chrome.runtime.onMessage.addListener((msg) => {
    if (msg?.type === "WINNER_SCAN_NOW") {
      window.location.reload();
    }
  });
  const clean = v => String(v ?? "").normalize("NFKC")
    .replace(/[\u200e\u200f\u202a-\u202e\u2066-\u2069\u00ad]/g, "")
    .replace(/\s+/g, " ").trim();
  const priceNum = v => {
    const n = Number(String(v ?? "").replace(",", ".").trim());
    return Number.isFinite(n) && n >= 1.01 && n <= 99.99 ? n : null;
  };
  const marketPriceNum = v => {
    const n = Number(String(v ?? "").replace(",", ".").trim());
    return Number.isFinite(n) && n >= 1.01 && n <= 999.99 ? n : null;
  };
  const seen = new Map();
  const TEAM_ALIASES = {
    hbeersheva:"hapoelbeersheva", hapoelbeersheva:"hapoelbeersheva", hapoelbeershevafc:"hapoelbeersheva", הפועלבארשבע:"hapoelbeersheva", בארשבע:"hapoelbeersheva",
    sakhnin:"bneisakhnin", bneisakhnin:"bneisakhnin", ihudbneisakhnin:"bneisakhnin", בניסכנין:"bneisakhnin",
    netanya:"maccabinetanya", maccabinetanya:"maccabinetanya", מכבינתניה:"maccabinetanya", נתניה:"maccabinetanya",
    hull:"hullcity", hullcity:"hullcity", האל:"hullcity", האלסיטי:"hullcity",
    aek:"aekathens", aekathens:"aekathens", אאקאתונה:"aekathens",
    asroma:"asroma", roma:"asroma", רומא:"asroma",
    bayern:"bayernmunich", bayernmunich:"bayernmunich", באיירןמינכן:"bayernmunich",
    clubbrugge:"clubbrugge", clubbruggekv:"clubbrugge", קלאברוז:"clubbrugge",
    depacoruna:"deportivolacoruna", deportivolacoruna:"deportivolacoruna", דפורטיבולהקורוניה:"deportivolacoruna",
    feyenoord:"feyenoord", פיינורד:"feyenoord",
    galatasaray:"galatasaray", גלאטסראיי:"galatasaray", גלאטסראי:"galatasaray",
    napoli:"napoli", נאפולי:"napoli",
    psg:"psg", parissaintgermain:"psg", פריזסןזמן:"psg", "פריזסןז׳רמן":"psg",
    rbleipzig:"rbleipzig", לייפציג:"rbleipzig", רבלייפציג:"rbleipzig",
    sabahbaku:"sabahfc", sabahfc:"sabahfc", סבאחבאקו:"sabahfc",
    slaviaprague:"slaviaprague", slaviapraha:"slaviaprague", סלביהפראג:"slaviaprague",
    sportingcp:"sportingcp", sportinglisbon:"sportingcp", ספורטינגליסבון:"sportingcp",
    viking:"viking", vikingfk:"viking", ויקינג:"viking"
  };
  function teamKey(value) {
    const raw=clean(value).toLocaleLowerCase("he").normalize("NFKD").replace(/[\u0300-\u036f]/g,"").replace(/[^\p{L}\p{N}]/gu,"");
    return TEAM_ALIASES[raw]||raw;
  }
  function isSoccerMarket(market) {
    return [240, 1100].includes(Number(market?.sId));
  }
  let responseCount = 0;
  let rowCount = 0;

  function extract(root) {
    const rows = root?.markets || root?.lines?.u || root?.u || [];
    if (!Array.isArray(rows)) return [];
    rowCount += rows.length;
    const out = [];
    for (const market of rows) {
      const mp = clean(market?.mp);
      const mop = Number(market?.mop);
      const fullTime = mop === 10002 ||
        (/1\s*x\s*2/i.test(mp) && /(תוצאת סיום|full.?time|match result)/i.test(mp) &&
         !/(מחצית ראשונה|first half|מחצית\s*\/\s*סיום)/i.test(mp));
      if (!fullTime || !isSoccerMarket(market)) continue;
      const event = clean(market?.desc);
      const parts = event.split(/\s+[-–—]\s+/);
      if (parts.length < 2) continue;
      const home = clean(parts.shift()), away = clean(parts.join(" - "));
      if (!home || !away) continue;
      const prices = {home_odds:null, draw_odds:null, away_odds:null};
      for (const o of Array.isArray(market.outcomes) ? market.outcomes : []) {
        const label = clean(o?.desc).toLocaleLowerCase("he");
        const price = priceNum(o?.price);
        if (price == null) continue;
        if (label === "x" || label === "תיקו" || label === "draw") prices.draw_odds = price;
        else if (label === "1" || teamKey(label) === teamKey(home)) prices.home_odds = price;
        else if (label === "2" || teamKey(label) === teamKey(away)) prices.away_odds = price;
      }
      const kickoff = kickoffISO(market.e_date, market.m_hour);
      if (!kickoff) continue;
      const key = \`\${market.eId || ""}|\${home}|\${away}|\${kickoff}\`;
      const old = seen.get(key) || {};
      const merged = {
        winner_event_id: market.eId ?? old.winner_event_id,
        winner_market_id: market.mId ?? old.winner_market_id,
        home_team: home, away_team: away, kickoff,
        home_odds: prices.home_odds ?? old.home_odds ?? null,
        draw_odds: prices.draw_odds ?? old.draw_odds ?? null,
        away_odds: prices.away_odds ?? old.away_odds ?? null
      };
      seen.set(key, merged);
      if (merged.home_odds != null && merged.draw_odds != null && merged.away_odds != null) out.push(merged);
    }
    return out;
  }

  function isAllowedFootballMarket(market) {
    if (!isSoccerMarket(market)) return false;
    const label = clean(market?.mp).toLocaleLowerCase("he");
    const mop = Number(market?.mop);
    if (mop === 10002 || /תוצאת המשחק|תוצאת סיום|full.?time result|match result|1\s*x\s*2/i.test(label)) return false;
    const handicap = /הימור יתרון|יתרון אסיאתי|handicap|asian handicap/i.test(label);
    const totals = /מעל\s*\/\s*מתחת|מעל\/מתחת|מעל\s+מתחת|סך שערים|כמות שערים|total goals|over\s*\/\s*under|over.?under/i.test(label);
    const btts = /שתי הקבוצות.*(יבקיעו|להבקיע)|שתי הקבוצות להבקיע|both teams to score|\bbtts\b/i.test(label);
    return handicap || totals || btts;
  }

  function extractSupportedMarkets(root) {
    const rows = root?.markets || root?.lines?.u || root?.u || [];
    if (!Array.isArray(rows)) return [];
    const out = [];
    for (const market of rows) {
      if (!isAllowedFootballMarket(market)) continue;
      const mop = Number(market?.mop);
      const mp = clean(market?.mp);
      const event = clean(market?.desc);
      const parts = event.split(/\s+[-–—]\s+/);
      if (parts.length < 2 || !kickoffISO(market.e_date, market.m_hour)) continue;
      const outcomes = (Array.isArray(market.outcomes) ? market.outcomes : [])
        .map(o => ({ desc: clean(o?.desc), price: marketPriceNum(o?.price), spread: clean(o?.spread), team: o?.team ?? null }))
        .filter(o => o.desc && o.price != null);
      if (outcomes.length < 2) continue;
      out.push({
        mId: market.mId, eId: market.eId, mop, mp,
        desc: event, league: clean(market.league), country: clean(market.country),
        e_date: market.e_date, m_hour: market.m_hour, sId: market.sId,
        outcomes
      });
    }
    return out;
  }

  function kickoffISO(dateCode, timeCode) {
    const d=String(dateCode ?? ""), t=String(timeCode ?? "");
    if (!/^\d{6}$/.test(d) || !/^\d{4}$/.test(t)) return null;
    const yy=Number(d.slice(0,2)), mo=Number(d.slice(2,4)), day=Number(d.slice(4,6));
    const h=Number(t.slice(0,2)), mi=Number(t.slice(2,4));
    if (mo<1||mo>12||day<1||day>31||h>23||mi>59) return null;
    const calendarCheck=new Date(Date.UTC(2000+yy,mo-1,day,h,mi));
    if(calendarCheck.getUTCFullYear()!==2000+yy||calendarCheck.getUTCMonth()!==mo-1||calendarCheck.getUTCDate()!==day)return null;
    const target=calendarCheck.getTime(); let utc=target;
    const fmt=new Intl.DateTimeFormat("en-GB",{timeZone:"Asia/Jerusalem",year:"numeric",month:"2-digit",day:"2-digit",hour:"2-digit",minute:"2-digit",hourCycle:"h23"});
    for(let i=0;i<3;i++){
      const p=Object.fromEntries(fmt.formatToParts(new Date(utc)).filter(x=>x.type!=="literal").map(x=>[x.type,Number(x.value)]));
      utc += target-Date.UTC(p.year,p.month-1,p.day,p.hour,p.minute);
    }
    return new Date(utc).toISOString();
  }

  function handle(payload, meta={}) {
    const rows=payload?.markets || payload?.lines?.u || payload?.u;
    if (!Array.isArray(rows)) return;
    responseCount++;
    const matches=extract(payload);
    const markets=extractSupportedMarkets(payload);
    const fresh = matches;
    send("WINNER_CAPTURE_STATS",{responseCount,rowCount,marketRows:rows.length,complete:[...seen.values()].filter(x=>x.home_odds!=null&&x.draw_odds!=null&&x.away_odds!=null).length,supportedMarkets:markets.length,source:String(meta.url||"").slice(0,180)});
    if(fresh.length) send("WINNER_ODDS",{matches:fresh,responseCount,complete:[...seen.values()].filter(x=>x.home_odds!=null&&x.draw_odds!=null&&x.away_odds!=null).length});
    if(markets.length) send("WINNER_MARKETS",{markets,responseCount});
    if(!fresh.length && !markets.length) send("WINNER_DIAGNOSTIC",{status:\`נתוני משחקים נקלטו (\${rows.length} שווקים בתגובה). עד כה \${seen.size} משחקי כדורגל מלאים; לא נמצאו שווקים נתמכים בתגובה זו.\`});
  }

  window.addEventListener("message",e=>{
    if(e.source!==window || e.origin!==location.origin || e.data?.__mordo_bridge!=="winner-capture") return;
    if(e.data.meta?.transport==="hook") {
      send("WINNER_DIAGNOSTIC",{status:"חיבור ההאזנה לעמוד Winner הותקן. ממתין לנתוני משחקים."});
      return;
    }
    try {
      const payload=JSON.parse(e.data.payload);
      handle(payload,e.data.meta||{});
    } catch(err) {
      send("WINNER_DIAGNOSTIC",{status:"התקבלה הודעה מהאתר אך פענוח ה־JSON נכשל: "+String(err?.message||err)});
    }
  });
  send("WINNER_DIAGNOSTIC",{status:"התוסף מאזין לתעבורת Winner."});
})();