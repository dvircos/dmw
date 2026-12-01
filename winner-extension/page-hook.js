(() => {
  if (window.__mordoWinnerHookInstalled) return;
  window.__mordoWinnerHookInstalled = true;
  const emit=(data,meta)=>{try{window.postMessage({__mordo_bridge:"winner-capture",payload:JSON.stringify(data),meta},location.origin);}catch(_){}};
  const isLineUrl=url=>/\/publicapi\/Get(?:C|D)MobileLine(?:[/?]|$)/i.test(String(url||""));
  const isJson=(type,url)=>isLineUrl(url) || (/json/i.test(type||"") && /winner\.co\.il/i.test(String(url||"")));
  const originalFetch=window.fetch;
  if(originalFetch) window.fetch=async function(...args){
    const response=await originalFetch.apply(this,args);
    try{
      const clone=response.clone(), url=response.url||args[0]||"", type=clone.headers.get("content-type")||"";
      if(isJson(type,url)) clone.text().then(text=>{try{emit(JSON.parse(text),{transport:"fetch",url:String(url),contentType:type});}catch(_){}}).catch(()=>{});
    }catch(_){}
    return response;
  };
  const xo=XMLHttpRequest.prototype.open, xs=XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.open=function(method,url,...rest){this.__mordo_url=String(url||"");this.__mordo_method=String(method||"GET");return xo.call(this,method,url,...rest);};
  XMLHttpRequest.prototype.send=function(...args){
    this.addEventListener("load",()=>{
      try{
        const type=this.getResponseHeader("content-type")||"",url=this.responseURL||this.__mordo_url||"";
        if(!isJson(type,url))return;
        let data;
        if(this.responseType==="json") data=this.response;
        else data=JSON.parse(this.responseText);
        if(data&&typeof data==="object")emit(data,{transport:"xhr",url,contentType:type});
      }catch(_){}
    });
    return xs.apply(this,args);
  };
})();