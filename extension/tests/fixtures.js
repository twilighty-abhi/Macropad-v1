// HTML fixtures mimicking Google Meet / Zoom web client markup (hashed classes,
// accessible labels). Each page includes a tiny "site" script that behaves like
// the real buttons (toggles labels on click) and window.site* hooks for tests.
"use strict";

const MEET_SCRIPT = `
<script>
(function(){
  function q(s){return document.querySelector(s);}
  function setMic(on){var b=q('#mic');b.setAttribute('data-is-muted',on?'false':'true');
    var l=(on?'Turn off microphone':'Turn on microphone')+' (\\u2318 + d)';b.setAttribute('aria-label',l);b.setAttribute('data-tooltip',l);}
  function setCam(on){var b=q('#cam');b.setAttribute('data-is-muted',on?'false':'true');
    var l=(on?'Turn off camera':'Turn on camera')+' (\\u2318 + e)';b.setAttribute('aria-label',l);b.setAttribute('data-tooltip',l);}
  function setHand(up){var b=q('#hand');if(!b)return;b.setAttribute('aria-label',(up?'Lower hand':'Raise hand')+' (ctrl + \\u2318 + h)');b.setAttribute('aria-pressed',up?'true':'false');}
  window.siteClicks=[];
  document.addEventListener('click',function(e){var b=e.target.closest('button,[role=button]');if(!b)return;window.siteClicks.push(b.id||b.textContent.trim());
    if(b.id==='mic')setMic(b.getAttribute('data-is-muted')==='true');
    if(b.id==='cam')setCam(b.getAttribute('data-is-muted')==='true');
    if(b.id==='hand')setHand(b.getAttribute('aria-pressed')!=='true');
    if(b.id==='leave'){var t=q('#toolbar');t.parentNode.removeChild(t);document.title='Meet';q('#ended').hidden=false;}
  },true);
  // Simulate the user pressing the site's own shortcut (Cmd+D / Cmd+E).
  window.siteMicToggle=function(){setMic(q('#mic').getAttribute('data-is-muted')==='true');};
  window.siteCamToggle=function(){setCam(q('#cam').getAttribute('data-is-muted')==='true');};
  var m=/[?&]autotoggle=(\\d+)/.exec(location.search); if(m) setTimeout(window.siteMicToggle,+m[1]);
})();
</script>`;

function meet(o) {
  o = Object.assign({ inCall: true, mic: true, cam: true, hand: false, title: "Meet - abc-defg-hij" }, o);
  const micL = (o.mic ? "Turn off microphone" : "Turn on microphone") + " (⌘ + d)";
  const camL = (o.cam ? "Turn off camera" : "Turn on camera") + " (⌘ + e)";
  const handL = (o.hand ? "Lower hand" : "Raise hand") + " (ctrl + ⌘ + h)";
  const devices = `
    <div jsname="Kj0dLd" class="U26fgb"><span data-is-tooltip-wrapper="true">
      <button id="mic" class="VfPpkd-Bz112c-LgbsSe yHy1rc eT1oJ tWDL4c" jscontroller="soHxf" aria-label="${micL}" data-tooltip="${micL}" data-is-muted="${!o.mic}"><i class="google-material-icons">${o.mic ? "mic" : "mic_off"}</i></button></span>
      <button class="VfPpkd-Bz112c-LgbsSe" aria-label="Audio settings"><i>more_vert</i></button>
    </div>
    <div class="U26fgb"><button id="cam" class="VfPpkd-Bz112c-LgbsSe yHy1rc eT1oJ" aria-label="${camL}" data-tooltip="${camL}" data-is-muted="${!o.cam}"><i>${o.cam ? "videocam" : "videocam_off"}</i></button>
      <button aria-label="Video settings"><i>more_vert</i></button></div>`;
  const body = o.inCall
    ? `<div id="toolbar" class="Tmb7Fd" role="region" aria-label="Call controls">${devices}
      <button aria-label="Turn on captions (c)"><i>closed_caption</i></button>
      <button id="hand" aria-label="${handL}" aria-pressed="${o.hand}" data-tooltip="${handL}"><i>front_hand</i></button>
      <button aria-label="Present now"><i>present_to_all</i></button>
      <button aria-label="More options"><i>more_vert</i></button>
      <button id="leave" class="VfPpkd-Bz112c-LgbsSe yHy1rc eT1oJ jh0Tpd Gt6sbf" aria-label="Leave call" data-tooltip="Leave call"><i>call_end</i></button>
      <div class="r6xAKc"><button aria-label="Meeting details">info</button><button aria-label="Chat with everyone">chat</button></div>
     </div><div id="ended" hidden><h1>You left the meeting</h1><button>Rejoin</button><button>Return to home screen</button></div>`
    : `<div class="lobby">${devices}<h1>Ready to join?</h1>
      <div role="button" class="UywwFc-LgbsSe" tabindex="0"><span>Join now</span></div>
      <button><span>Other ways to join</span></button></div>`;
  return `<!doctype html><html><head><meta charset="utf-8"><title>${o.title}</title></head><body>${body}${MEET_SCRIPT}</body></html>`;
}

const ZOOM_SCRIPT = `
<script>
(function(){
  function q(s){return document.querySelector(s);}
  function setMic(on){var b=q('#zmic');b.setAttribute('aria-label',on?'mute my microphone':'unmute my microphone');b.querySelector('span').textContent=on?'Mute':'Unmute';}
  function setCam(on){var b=q('#zcam');b.setAttribute('aria-label',on?'stop my video':'start my video');b.querySelector('span').textContent=on?'Stop Video':'Start Video';}
  window.siteClicks=[];
  document.addEventListener('click',function(e){var b=e.target.closest('button,[role=button]');if(!b)return;window.siteClicks.push(b.id||b.textContent.trim());
    if(b.id==='zmic')setMic(b.getAttribute('aria-label')==='unmute my microphone');
    if(b.id==='zcam')setCam(b.getAttribute('aria-label')==='start my video'?true:false);
    if(b.id==='zreact'){q('#zreactions').hidden=!q('#zreactions').hidden;}
    if(b.id==='zhand'){var up=b.textContent.trim()==='Raise Hand';b.textContent=up?'Lower Hand':'Raise Hand';b.setAttribute('aria-label',up?'Lower Hand':'Raise Hand');q('#zreactions').hidden=true;}
    if(b.id==='zleave'){q('#zdialog').hidden=false;}
    if(b.id==='zleaveconfirm'){var f=q('#zfooter');f.parentNode.removeChild(f);q('#zdialog').hidden=true;q('#zended').hidden=false;}
    if(b.id==='zcancel'){q('#zdialog').hidden=true;}
  },true);
  window.siteMicToggle=function(){setMic(q('#zmic').getAttribute('aria-label')==='unmute my microphone');};
})();
</script>`;

function zoom(o) {
  o = Object.assign({ inCall: true, mic: true, cam: false, hand: false, title: "Zoom Meeting" }, o);
  const mic = `<button id="zmic" type="button" class="join-audio-container__btn" aria-label="${o.mic ? "mute my microphone" : "unmute my microphone"}"><svg class="SvgAudio"></svg><span class="footer-button__button-label">${o.mic ? "Mute" : "Unmute"}</span></button>`;
  const cam = `<button id="zcam" type="button" class="send-video-container__btn" aria-label="${o.cam ? "stop my video" : "start my video"}"><svg></svg><span class="footer-button__button-label">${o.cam ? "Stop Video" : "Start Video"}</span></button>`;
  const body = o.inCall
    ? `<div id="wc-container-left"><div class="meeting-app"><div id="zfooter" class="footer" role="toolbar">
        <div class="footer__inner">${mic}${cam}
        <button type="button" class="footer-button-base__button ax-outline" aria-label="open the participants list pane,[3] particpants"><span>Participants</span></button>
        <div class="participants-section"><button type="button" aria-label="Mute All">Mute All</button></div>
        <button type="button" aria-label="open the chat pane"><span>Chat</span></button>
        <button type="button" aria-label="Share Screen"><span>Share Screen</span></button>
        <button id="zreact" type="button" aria-label="Reactions"><span>Reactions</span></button>
        <div id="zreactions" class="reaction-picker" ${o.hand ? "" : "hidden"}>
          <button type="button" aria-label="Clapping Hands">👏</button>
          <button id="zhand" type="button" aria-label="${o.hand ? "Lower Hand" : "Raise Hand"}">${o.hand ? "Lower Hand" : "Raise Hand"}</button></div>
        <div class="footer__leave-btn-container"><button id="zleave" type="button" class="footer__leave-btn ax-outline-blue-important" aria-label="Leave">Leave</button></div>
       </div></div>
       <div id="zdialog" class="zm-modal" role="dialog" hidden><div>Are you sure you want to leave this meeting?</div>
         <button id="zleaveconfirm" type="button" class="zm-btn zm-btn--danger">Leave Meeting</button>
         <button id="zcancel" type="button">Cancel</button></div>
       <div id="zended" hidden>This meeting has been ended by host</div></div></div>`
    : `<div class="preview-meeting-info"><h1>Enter Meeting Info</h1>
        <input id="input-for-name" placeholder="Your Name"><span>End-to-end encrypted</span>
        <div class="preview-video__control">${mic}${cam}</div>
        <button type="button" class="preview-join-button">Join</button></div>`;
  return `<!doctype html><html><head><meta charset="utf-8"><title>${o.title}</title></head><body>${body}${ZOOM_SCRIPT}</body></html>`;
}


// A Meet call page that mutates like a real one: 24 participant tiles (each with
// its own buttons), ~3000 static nodes, live captions (nodes appended/removed every
// 50 ms), a clock, speaking indicators (class/style/aria-label churn on non-buttons)
// and a tile re-order every 3 s.
const BUSY_SCRIPT = `
<script>
(function(){
  var grid=document.getElementById('grid'), cap=document.getElementById('captions'), clock=document.getElementById('clock');
  var names=[];for(var i=0;i<24;i++)names.push('Person '+i);
  names.forEach(function(n,i){var t=document.createElement('div');t.className='tile dkjMxf';t.setAttribute('data-participant-id','p'+i);
    var h='';for(var k=0;k<8;k++)h+='<div class="a'+k+'"><div class="b"><span class="c">'+n+'</span></div></div>';
    t.innerHTML='<div class="koV58"><video muted></video>'+h+'<div class="lvl" aria-label="'+n+' is not speaking"></div>'+
      '<button aria-label="Pin '+n+' to your main screen"><i>keep</i></button>'+
      '<button aria-label="More options for '+n+'"><i>more_vert</i></button>'+
      '<button aria-label="Remove this tile"><i>close</i></button></div>';
    grid.appendChild(t);});
  var stat=document.getElementById('static'),h='';for(var j=0;j<600;j++)h+='<div class="s'+j+'"><span>x</span><span>y</span><i>z</i><b></b></div>';stat.innerHTML=h;
  var words='so I think we should ship the build on friday unless the test rig finds something weird again'.split(' '),w=0;
  setInterval(function(){
    for(var k=0;k<5;k++){var s=document.createElement('span');s.textContent=words[w++%words.length]+' ';cap.appendChild(s);}
    while(cap.childNodes.length>60)cap.removeChild(cap.firstChild);
    var tiles=grid.children,t=tiles[(w*7)%tiles.length];
    t.classList.toggle('speaking');t.style.outline=(w%2?'2px':'0px')+' solid blue';
    var lvl=t.querySelector('.lvl');lvl.setAttribute('aria-label',(w%3?'speaking':'not speaking'));
    t.querySelector('video').style.opacity=String((w%10)/10);
  },50);
  setInterval(function(){clock.textContent=new Date().toLocaleTimeString();},1000);
  setInterval(function(){grid.appendChild(grid.firstElementChild);},3000);
  window.busyTicks=0;
})();
</script>`;

function meetBusy() {
  const html = meet({});
  return html.replace("<body>", '<body><div id="clock"></div><div id="grid"></div><div id="captions" aria-live="polite"></div><div id="static" style="display:none"></div>')
    .replace("</body>", BUSY_SCRIPT + "</body>");
}

// Meet home page that later turns into a call without a page load (SPA pushState).
function meetLanding() {
  return `<!doctype html><html><head><meta charset="utf-8"><title>Google Meet</title></head><body>
  <h1>Video calls and meetings for everyone</h1><button>New meeting</button><input placeholder="Enter a code or link"><button>Join</button>
  <script>window.goToCall=function(){history.pushState({},'', '/spa-abcd-xyz');document.title='Meet - spa-abcd-xyz';
    document.body.innerHTML=${JSON.stringify(meet({}).replace(/^[\s\S]*<body>|<script>[\s\S]*$/g, ""))};};</script></body></html>`;
}

// A zoom.us marketing page (not a web-client meeting).
function zoomMarketing() {
  return `<!doctype html><html><head><meta charset="utf-8"><title>Zoom pricing</title></head><body>
  <h1>Plans & Pricing</h1><button>Sign up, it's free</button><a role="button">Leave</a><button>End</button>
  <script>setInterval(function(){var d=document.createElement('div');d.innerHTML='<button>x</button>';document.body.appendChild(d);if(document.body.children.length>50)document.body.removeChild(document.body.children[4]);},100);</script></body></html>`;
}

module.exports = { meet, zoom, meetBusy, meetLanding, zoomMarketing };

