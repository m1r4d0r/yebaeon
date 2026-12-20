(function(){'use strict';
 // 악보 마스터(akbomaster.com) 연동. [악보 마스터에서 만들기]가 악보 마스터를 새 탭으로 연다(이 탭이 opener로 남는다).
 // 악보 마스터가 인사(akbo-hello)하면 곡 제목을 알려 주고(yebaeon-hello), 보낸 PPTX(akbo-pptx)를 PPT 가져오기(악보 용도·악보찬양)로 연다.
 // 메시지는 이 탭이 연 창에서, 악보 마스터 주소로부터 온 것만 받는다. 저장은 가져오기 창의 [문서 추가]가 한다.
 const api={origin:'https://akbomaster.com'},PPTX='application/vnd.openxmlformats-officedocument.presentationml.presentation';
 let win=null,ctx=null;
 function open({name='',pairWith=null}={}){
  name=String(name||'').normalize('NFC');ctx={name,title:name.replace(/\s*\(악보\)\s*$/,''),pairWith};
  const url=new URL('/',api.origin);url.searchParams.set('from','yebaeon');
  if(/^http:\/\/(127\.0\.0\.1|localhost)(:\d+)?$/.test(location.origin))url.searchParams.set('yo',location.origin);
  win=window.open(url.href,'akbomaster');
  if(!win){window.YebaeonEditor?.status?.('악보 마스터 탭을 열지 못했습니다. 브라우저의 팝업 차단을 풀어 주세요.');return false;}
  return true;}
 addEventListener('message',async e=>{
  if(!win||e.source!==win||e.origin!==api.origin||!e.data||typeof e.data!=='object')return;
  if(e.data.type==='akbo-hello'){win.postMessage({type:'yebaeon-hello',title:ctx?.title||''},api.origin);return;}
  if(e.data.type!=='akbo-pptx'||!(e.data.bytes instanceof ArrayBuffer))return;
  const I=window.YebaeonPPTImport;if(!I)return;
  const title=String(e.data.title||ctx?.title||'악보').normalize('NFC').replace(/[\\/:*?"<>|]/g,' ').trim().slice(0,140)||'악보';
  window.focus();
  await I.openFor({name:ctx?.name||'',pairWith:ctx?.pairWith||null,fresh:true});
  if(!I.dialog.open)return;
  await I.read(new File([e.data.bytes],title+'.pptx',{type:PPTX}));
  win.postMessage({type:'yebaeon-got'},api.origin);
 });
 window.YebaeonAkboMaster={open,get origin(){return api.origin;},set origin(value){api.origin=String(value);}};
})();
