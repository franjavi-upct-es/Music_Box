// Music Box sandbox · control page of the firmware simulator (GET /)
#pragma once

static const char* const PAGE = R"PAGE(<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>Music Box firmware (sandbox)</title><style>
body{margin:0;font:15px system-ui,sans-serif;background:#f6f1ea;color:#2b2420}main{max-width:760px;margin:auto;padding:16px}
h1{font-family:Georgia,serif;margin:4px 0}h2{font-size:12px;text-transform:uppercase;letter-spacing:.07em;color:#7a6f66;margin:20px 0 8px}
.card{background:#fff;border-radius:14px;padding:12px 14px;box-shadow:0 1px 2px #0001}
button{min-height:44px;border:0;border-radius:12px;padding:0 14px;font:600 14px system-ui;background:#efe6dc;cursor:pointer;margin:2px}
.muted{color:#7a6f66;font-size:13px}table{width:100%;border-collapse:collapse}td{padding:6px 4px;border-bottom:1px solid #eee5db;vertical-align:top}
.moods{display:flex;gap:12px;justify-content:center;margin:6px 0 10px}.mood{display:flex;flex-direction:column;align-items:center;gap:8px}
.led{width:18px;height:18px;border-radius:50%;background:#e2d9cf}.led.red{background:#e53935;box-shadow:0 0 10px #e53935}
.led.green{background:#43a047;box-shadow:0 0 10px #43a047}
input[type=range]{width:220px;vertical-align:middle}
.disk{display:inline-block;font-size:26px;color:#7a6f66;margin:0 8px}.disk.on{color:#2b2420;animation:spin 1.8s linear infinite}
@keyframes spin{to{transform:rotate(360deg)}}
.mood button{width:110px;min-height:64px;font-size:15px}pre{white-space:pre-wrap;margin:0;font-size:12px}
.row{display:flex;flex-wrap:wrap;gap:4px;align-items:center}
</style></head><body><main>
<h1>Music Box <span id="serial"></span> <span class="muted">firmware sandbox</span></h1><div class="muted" id="sub"></div>
<h2>The box</h2><div class="card">
 <div class="moods">
  <div class="mood"><span class="led" id="l0"></span><button onclick="post('/buttons/mood/1')">😢 BT1 Sad</button></div>
  <div class="mood"><span class="led" id="l1"></span><button onclick="post('/buttons/mood/2')">😐 BT2 Neutral</button></div>
  <div class="mood"><span class="led" id="l2"></span><button onclick="post('/buttons/mood/3')">😊 BT3 Happy</button></div>
 </div>
 <div class="row">POT1 volume <input type="range" id="vol" min="-1" max="100" onchange="post('/knob',{value:+this.value})">
  <span id="volv" class="muted"></span></div>
 <div class="row">POT2 feeling <input type="range" id="feel" min="0" max="100" onchange="post('/feeling',{value:+this.value})">
  <span id="feelv" class="muted"></span></div>
 <div class="row">NFC card <input id="uid" placeholder="04:A3:5B:1C" style="height:36px;width:150px">
  <button onclick="post('/nfc/tap',{uid:$('uid').value.trim()})">Put on the reader</button>
  <button onclick="post('/nfc/lift')">Lift it off</button><span id="cards" class="muted"></span></div>
 <div class="row">Disk motor <span id="motor" class="disk">◉</span><span id="motort" class="muted"></span></div>
 <div class="row"><button onclick="post('/buttons/pair-combo')">Hold BT1 + BT3 3 s (pairing)</button>
 <button onclick="post('/sync')">Sync now</button><button onclick="post('/rtc',{shift_s:-3600})">RTC −1 h</button>
 <button onclick="post('/rtc',{shift_s:3600})">RTC +1 h</button><button onclick="confirm('Factory reset?')&&post('/reset')">Factory reset</button></div>
 <div id="now" style="margin-top:8px"></div></div>
<h2>Family messages on the box</h2><div class="card"><table id="msgs"></table></div>
<h2>Routines (reminders)</h2><div class="card"><table id="routines"></table></div>
<h2>NFC cards</h2><div class="card"><table id="cardt"></table></div>
<h2>Library on the box</h2><div class="card"><table id="lib"></table></div>
<h2>Events waiting for the server</h2><div class="card"><pre id="queue"></pre></div>
<h2>Log</h2><div class="card"><pre id="log"></pre></div>
</main><script>
const $=id=>document.getElementById(id);
let dragging=false;document.addEventListener('pointerdown',e=>dragging=e.target.type==='range');document.addEventListener('pointerup',()=>setTimeout(()=>dragging=false,300));
const post=(p,b)=>fetch(p,{method:'POST',body:b?JSON.stringify(b):undefined}).then(r=>r.json()).then(refresh);
const esc=s=>String(s??'').replace(/[&<>"]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]));
const row=c=>'<tr>'+c.map(x=>'<td>'+x+'</td>').join('')+'</tr>';
const hhmm=m=>String(m/60|0).padStart(2,'0')+':'+String(m%60).padStart(2,'0');
const DAYS=['Mon','Tue','Wed','Thu','Fri','Sat','Sun'];
function refresh(){fetch('/state').then(r=>r.json()).then(s=>{
 $('serial').textContent=s.serial;
 $('sub').textContent=[(s.cloud?'linked':'not linked'),(s.wifi?'Wi-Fi '+s.wifi:'no Wi-Fi'),
  'clock '+(s.clock.known?s.clock.local_time+' local ('+s.clock.iso+')':'unknown')+(s.clock.quiet_now?' · quiet hours':''),
  'last sync '+(s.last_sync?(s.last_sync.ok?'ok':'FAILED: '+s.last_sync.error):'never'),
  s.pairing.active?'PAIRING '+(s.pairing.confirmed?'(confirmed)':'(press a button)')+' '+s.pairing.seconds_left+' s':''].filter(Boolean).join(' · ');
 s.leds.forEach((c,i)=>$('l'+i).className='led '+c);
 if(!dragging){$('vol').value=s.host.knob;$('feel').value=s.host.feeling_knob;}
 $('volv').textContent=s.host.knob<0?'(no knob: '+s.volume+'%)':s.host.knob+'% → '+s.volume+'%';
 $('feelv').textContent=s.host.feeling_knob+'%'+(s.mood_recording?' · recording '+s.mood_recording.mood+' '+s.mood_recording.intensity+'%':'');
 $('cards').textContent=(s.disk_on_reader?' on the reader: '+s.disk_on_reader:' reader empty')+(s.card_playing?' · playing its content':'');
 $('motor').className='disk'+(s.motor?' on':''); $('motort').textContent=s.motor?'spinning (GPIO25)':'stopped';
 $('cardt').innerHTML=s.cards.map(c=>row(['<code>'+esc(c.uid)+'</code>',esc(c.mode==='category'?'category '+c.category:c.content_kind+' · '+c.content_label),
  '<button onclick="post(\'/nfc/tap\',{uid:\''+esc(c.uid)+'\'})">Put on</button>'])).join('')||'<tr><td class=muted>None</td></tr>';
 $('now').textContent=(s.player?(s.player.paused?'Paused: ':'Playing: ')+s.player.title+(s.player.routine_id?' (routine)':'')+(s.mood_playlist?' ('+s.mood_playlist+' playlist)':''):'Nothing playing')
   +(s.stopped_by?' · stopped by BT'+s.stopped_by.button+' ('+s.stopped_by.mood+'): press it to resume, another to change':'')
   +(s.music_waiting?' · music continues after the messages':'')
   +(s.mood?' · last mood: '+s.mood.last+(s.mood.intensity!=null?' ('+s.mood.intensity+'%)':'')+' '+s.mood.at:'')+' · volume '+s.volume+'%';
 $('msgs').innerHTML=s.messages.map(m=>row([esc(m.title)+'<div class=muted>from '+esc(m.sender_name||'family')+' · '+(m.duration_ms/1000).toFixed(1)+' s'+(m.scheduled_for?' · scheduled '+m.scheduled_for:'')+'</div>',
  m.played?'Played'+(m.expires_in_s!==null?'<div class=muted>deleted in '+m.expires_in_s+' s</div>':''):(m.due?'Delivered':'Waiting for its time'),
  '<button onclick="post(\'/play/message/'+m.id+'\')">Play</button>'])).join('')||'<tr><td class=muted>None</td></tr>';
 $('routines').innerHTML=s.routines.map(r=>row([esc(r.name)+'<div class=muted>'+r.content_kind+' · '+esc(r.content_label)+'</div>',
  hhmm(r.minute_of_day)+'<div class=muted>'+r.weekdays.map(d=>DAYS[d-1]).join(' ')+'</div>',
  r.duration_min+' min · '+r.missed_policy+(r.ran_today?'<div class=muted>ran today</div>':'')])).join('')||'<tr><td class=muted>None</td></tr>';
 $('lib').innerHTML=s.library.map(a=>row([esc(a.title),a.category,'<button onclick="post(\'/play/audio/'+a.audio_id+'\')">Play</button>'])).join('')||'<tr><td class=muted>None</td></tr>';
 $('queue').textContent=s.queue.map(e=>JSON.stringify(e)).join('\n')||'(none)';
 $('log').textContent=s.log.map(l=>(l.at>1e12?new Date(l.at).toLocaleTimeString():'')+'  '+l.text).join('\n');
})}
setInterval(refresh,1000);refresh();
</script></body></html>)PAGE";
