function refresh(){
  chrome.storage.local.get("winnerSyncState",obj=>{
    const x=obj.winnerSyncState||{};
    document.getElementById("status").textContent=(x.lastStatus||"התוסף מוכן. פתח את Winner ורענן את העמוד.")+(x.lastSeenAt?" ("+x.lastSeenAt+")":"");
    document.getElementById("captured").textContent=Number(x.captured||0);
    document.getElementById("sent").textContent=Number(x.sent||0);
    document.getElementById("updated").textContent=Number(x.updated||0);
    document.getElementById("pending").textContent=Array.isArray(x.pendingMatches)?x.pendingMatches.length:0;
    document.getElementById("markets").textContent=Number(x.marketsUpdated||0);
    document.getElementById("pendingMarkets").textContent=Array.isArray(x.pendingMarkets)?x.pendingMarkets.length:0;
    const scan=x.lastScanAt?new Date(x.lastScanAt).toLocaleString("he-IL"):"טרם בוצעה סריקה";
    document.getElementById("scan").textContent=scan;
  });
}
refresh();chrome.storage.onChanged.addListener((changes,area)=>{if(area==="local"&&changes.winnerSyncState)refresh();});