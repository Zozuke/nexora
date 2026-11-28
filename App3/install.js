/* Nexora · instalación de la app (PWA). Se carga en <head> para no perder el evento de instalación. */
(function(){
  var ev=null;
  var ua=navigator.userAgent||'';
  var isIOS=/iPhone|iPad|iPod/i.test(ua)||(navigator.platform==='MacIntel'&&navigator.maxTouchPoints>1);
  var inApp=/FBAN|FBAV|Instagram|WhatsApp|Line\/|Messenger|TikTok|; wv\)/i.test(ua);
  var appName=(document.title||'Nexora').replace(/\s*[·|-].*$/,'')||'Nexora';

  function installed(){
    return (window.matchMedia&&matchMedia('(display-mode: standalone)').matches)||navigator.standalone===true;
  }
  function refresh(){
    var hide=installed();
    document.querySelectorAll('.nx-inst').forEach(function(b){b.style.display=hide?'none':''});
  }

  window.addEventListener('beforeinstallprompt',function(e){e.preventDefault();ev=e;refresh()});
  window.addEventListener('appinstalled',function(){ev=null;close();refresh();toast('✅ ¡App instalada! Búscala en tu pantalla de inicio.')});
  document.addEventListener('DOMContentLoaded',refresh);

  function css(){
    if(document.getElementById('nx-inst-css'))return;
    var s=document.createElement('style');s.id='nx-inst-css';
    s.textContent='#nxI{position:fixed;inset:0;z-index:100000;background:#000a;display:flex;align-items:flex-end;justify-content:center}'
    +'#nxI .b{background:#fff;color:#10281d;width:100%;max-width:480px;border-radius:24px 24px 0 0;padding:22px 20px calc(22px + env(safe-area-inset-bottom));font-family:system-ui,sans-serif;animation:nxUp .25s ease}'
    +'@keyframes nxUp{from{transform:translateY(40px);opacity:0}to{transform:none;opacity:1}}'
    +'#nxI h3{margin:0 0 4px;font-size:20px}#nxI p{margin:0 0 12px;color:#6b7f74;font-size:14px}'
    +'#nxI ol{margin:0 0 16px;padding:0;list-style:none;counter-item:s}#nxI li{display:flex;gap:12px;align-items:center;padding:11px 12px;background:#f4f8f5;border-radius:14px;margin-bottom:8px;font-size:15px;line-height:1.35}'
    +'#nxI li i{flex:none;width:28px;height:28px;border-radius:50%;background:#22e07a;color:#042415;font-style:normal;font-weight:800;display:flex;align-items:center;justify-content:center}'
    +'#nxI button{display:block;width:100%;border:0;border-radius:16px;padding:15px;font-size:16px;font-weight:700;background:linear-gradient(90deg,#22e07a,#0fb85c);color:#042415;cursor:pointer}'
    +'#nxT{position:fixed;left:50%;bottom:90px;transform:translateX(-50%);z-index:100001;background:#06281a;color:#fff;padding:12px 18px;border-radius:14px;font:600 14px system-ui;box-shadow:0 4px 18px #0005;max-width:90%;text-align:center}';
    document.head.appendChild(s);
  }
  function toast(t){
    css();var d=document.getElementById('nxT');if(d)d.remove();
    d=document.createElement('div');d.id='nxT';d.textContent=t;document.body.appendChild(d);
    setTimeout(function(){d.remove()},4500);
  }
  function close(){var m=document.getElementById('nxI');if(m)m.remove()}
  function guide(title,sub,steps){
    css();close();
    var m=document.createElement('div');m.id='nxI';
    m.innerHTML='<div class="b"><h3>'+title+'</h3><p>'+sub+'</p><ol>'
      +steps.map(function(s,i){return '<li><i>'+(i+1)+'</i><span>'+s+'</span></li>'}).join('')
      +'</ol><button type="button">Entendido</button></div>';
    m.addEventListener('click',function(e){if(e.target===m||e.target.tagName==='BUTTON')close()});
    document.body.appendChild(m);
  }

  /* Botón "Instalar": instala con un solo toque cuando el navegador lo permite */
  window.inst=async function(){
    if(installed()){toast('✅ Ya tienes la app instalada');return}
    if(ev){
      var p=ev;ev=null;
      try{
        p.prompt();
        var r=await p.userChoice;
        if(r&&r.outcome==='accepted')toast('⏳ Instalando '+appName+'…');
      }catch(e){}
      return;
    }
    if(inApp){
      guide('Ábrela en tu navegador','Desde esta aplicación no se puede instalar.',
        ['Toca los <b>tres puntos ⋮</b> o el botón <b>Compartir</b>','Elige <b>Abrir en el navegador</b> (Chrome o Safari)','Vuelve a tocar <b>Instalar</b>']);
    }else if(isIOS){
      guide('Instalar '+appName,'En iPhone se instala desde Safari en 3 pasos:',
        ['Toca el botón <b>Compartir</b> <b>⬆️</b> (abajo en Safari)','Baja y elige <b>Agregar a pantalla de inicio</b> ➕','Toca <b>Agregar</b>. ¡Listo!']);
    }else{
      guide('Instalar '+appName,'Casi listo, solo falta confirmarlo en tu navegador:',
        ['Toca los <b>tres puntos ⋮</b> de arriba','Elige <b>Instalar app</b> (o <b>Agregar a pantalla de inicio</b>)','Toca <b>Instalar</b>. ¡Listo!']);
    }
  };
})();
