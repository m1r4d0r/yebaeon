(function(){'use strict';
 // 악보 마스터(akbomaster.com) 연동. 두 길이 있다.
 // 1) [악보 마스터에서 만들기]가 악보 마스터를 새 탭으로 연다(이 탭이 opener로 남는다). 그 창이 인사(akbo-hello)하면 곡 제목을 알려 주고(yebaeon-hello),
 //    보낸 PPTX(akbo-pptx)를 PPT 가져오기(악보 용도·악보찬양·짝)로 연다. 메시지는 이 탭이 연 창에서, 악보 마스터 주소로부터 온 것만 받는다.
 // 2) 악보 마스터의 예배온용 주소에서 [예배온 문서로 보내기]를 누르면 악보 마스터가 이 Studio를 ?from=akbo 로 새 탭에 연다.
 //    이 탭은 준비됐다고 알리고(yebaeon-ready), 연 창(opener)이 보낸 PPTX를 입장한 뒤 같은 가져오기 창으로 연다.
 // 어느 쪽이든 받으면 yebaeon-got으로 답한다. 저장은 가져오기 창의 [문서 추가]가 한다.
 const api={origin:'https://akbomaster.com'},PPTX='application/vnd.openxmlformats-officedocument.presentationml.presentation',LOCAL=/^http:\/\/(127\.0\.0\.1|localhost)(:\d+)?$/;
 let win=null,ctx=null;
 async function receive(data,{name='',pairWith=null}={}){
  const I=window.YebaeonPPTImport;if(!I)return false;
  const title=String(data.title||ctx?.title||'악보').normalize('NFC').replace(/[\\/:*?"<>|]/g,' ').trim().slice(0,140)||'악보';
  window.focus();
  await I.openFor({name,pairWith,fresh:true});
  if(!I.dialog.open)return false;
  await I.read(new File([data.bytes],title+'.pptx',{type:PPTX}));
  return true;}
 function open({name='',pairWith=null}={}){
  name=String(name||'').normalize('NFC');ctx={name,title:name.replace(/\s*\(악보\)\s*$/,''),pairWith};
  const url=new URL('/',api.origin);url.searchParams.set('from','yebaeon');
  if(LOCAL.test(location.origin))url.searchParams.set('yo',location.origin);
  win=window.open(url.href,'akbomaster');
  if(!win){window.YebaeonEditor?.status?.('악보 마스터 탭을 열지 못했습니다. 브라우저의 팝업 차단을 풀어 주세요.');return false;}
  return true;}
 addEventListener('message',async e=>{
  if(!win||e.source!==win||e.origin!==api.origin||!e.data||typeof e.data!=='object')return;
  if(e.data.type==='akbo-hello'){win.postMessage({type:'yebaeon-hello',title:ctx?.title||''},api.origin);return;}
  if(e.data.type!=='akbo-pptx'||!(e.data.bytes instanceof ArrayBuffer))return;
  if(await receive(e.data,{name:ctx?.name||'',pairWith:ctx?.pairWith||null}))win.postMessage({type:'yebaeon-got'},api.origin);
 });
 // 2)의 길: 악보 마스터가 이 탭을 열었을 때
 (()=>{
  const q=new URLSearchParams(location.search),opener=window.opener;if(q.get('from')!=='akbo'||!opener)return;
  const given=q.get('akbo'),from=LOCAL.test(location.origin)&&given&&LOCAL.test(given)?given:api.origin;
  let pending=null,busy=false;
  const take=async()=>{if(!pending||busy||!window.YebaeonCloud?.authenticated())return;busy=true;const data=pending;pending=null;try{if(await receive(data)&&!opener.closed)opener.postMessage({type:'yebaeon-got'},from);}finally{busy=false;}};
  addEventListener('message',e=>{if(e.source!==opener||e.origin!==from||!e.data||e.data.type!=='akbo-pptx'||!(e.data.bytes instanceof ArrayBuffer))return;pending=e.data;take();});
  addEventListener('yebaeonsession',e=>{if(e.detail.authenticated)take();});
  history.replaceState(history.state,'',location.pathname+location.hash);
  opener.postMessage({type:'yebaeon-ready'},from);
 })();
 window.YebaeonAkboMaster={open,get origin(){return api.origin;},set origin(value){api.origin=String(value);}};
})();
