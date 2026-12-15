#!/bin/bash
set -euo pipefail
B=/var/www/html/atak
S=$B/scripts/oregon
[[ $EUID == 0 ]] || exit 1
exec 9>/run/lock/oregon-tak.lock
flock -w 180 9
backup=$(mktemp -d /root/oregon-trip-backup.XXXXXXXX)
cp -a "$B/oregon.html" "$B/assets/oregon/dashboard.js" "$B/assets/oregon/dashboard.css" "$S/fetch_nws.py" "$backup/"
echo "Backup: $backup"
python3 - "$B" <<'PY'
import sys, pathlib, ast
b=pathlib.Path(sys.argv[1]); p=b/'scripts/oregon/fetch_nws.py'; s=p.read_text(); assert "['periods'][:24]" in s
s=s.replace("['periods'][:24]","['periods'][:168]")
ast.parse(s)
h=b/'oregon.html'; html=h.read_text(); assert '<div id="map"' in html and 'trip.js' not in html
html=html.replace('<div id="map"','<section><h2>Saturday, December 19 — travel forecast</h2><label for="departure">Departure (Pacific time)</label> <input id="departure" type="time" value="08:00"> <label for="delay">Extra stops (minutes, distributed across trip)</label> <input id="delay" type="number" min="0" max="600" value="0"><p>US-101 north to Lincoln City, then OR-18 east to McMinnville. Arrival estimates are not navigation instructions.</p><div id="trip" aria-live="polite"></div></section><div id="map"').replace('</main>','<script defer src="assets/oregon/trip.js"></script></main>')
p.write_text(s); h.write_text(html)
PY
cat > "$B/assets/oregon/trip.js" <<'JS'
(()=>{
const stops=[['Brookings',0],['Gold Beach',40],['Port Orford',75],['Bandon',110],['Coos Bay',140],['Reedsport',180],['Florence',210],['Yachats',240],['Newport',285],['Lincoln City',315],['Van Duzer corridor vicinity',360],['McMinnville',420]];
const root=document.getElementById('trip'), dep=document.getElementById('departure'), delay=document.getElementById('delay');let data;
const fmt=new Intl.DateTimeFormat('en-US',{timeZone:'America/Los_Angeles',hour:'numeric',minute:'2-digit'});
function add(parent,tag,t){let e=document.createElement(tag);e.textContent=t;parent.append(e);return e;}
function render(){root.replaceChildren();if(!data){add(root,'p','Forecast data unavailable.');return;}let age=(Date.now()-Date.parse(data.metadata?.generated))/60000;add(root,'p',Number.isFinite(age)&&age>=0?`Downloaded ${Math.round(age)} minutes ago${age>90?' — STALE':''}`:'Download age unknown');let start=Date.parse('2026-12-19T'+dep.value+':00-08:00');if(!Number.isFinite(start))return;let table=add(root,'table','');let head=add(table,'thead',''), tr=add(head,'tr','');for(let t of ['Location','Estimated arrival','Air forecast','Conditions'])add(tr,'th',t).scope='col';let body=add(table,'tbody','');for(let [name,m] of stops){let at=start+(m+Math.max(0,Math.min(600,Number(delay.value)||0))*m/420)*60000;let f=data.features.find(f=>f.properties.name===name)?.properties;let period=f?.periods?.find(p=>Date.parse(p.startTime)<=at&&at<Date.parse(p.endTime));let row=add(body,'tr','');add(row,'th',name).scope='row';add(row,'td',fmt.format(at));add(row,'td',period?`${period.temperature}°${period.temperatureUnit}`:'Unavailable');let cold=period&&(period.temperatureUnit==='F'?period.temperature<=35:period.temperatureUnit==='C'&&period.temperature<=1.7);add(row,'td',period?`${period.shortForecast}; wind ${period.windSpeed||'unknown'}${cold?' — near/below freezing air temperature':''}`:'No matching forecast');}}
async function load(){try{let r=await fetch('data/oregon/nws-forecasts.geojson',{cache:'no-store'});if(!r.ok)throw Error();data=await r.json();}catch{data=null;}render();}dep.addEventListener('input',render);delay.addEventListener('input',render);load();setInterval(load,900000);
})();
JS
cat >> "$B/assets/oregon/dashboard.css" <<'CSS'
#trip{overflow-x:auto}#trip table{border-collapse:collapse;width:100%}#trip th,#trip td{text-align:left;padding:.55rem;border-bottom:1px solid #b9c6bc}#trip thead{background:#e2e8e3}#departure,#delay{font:inherit;padding:.4rem;margin:.4rem}#delay{width:6rem}
CSS
# Release lock before invoking existing updater.
flock -u 9
"$S/update.sh" nws || echo 'WARNING: NWS update failed; inspect output and retry.'
echo 'Trip forecast panel installed. Existing map remains regional; no new road geometry or restrictions feed installed.'
