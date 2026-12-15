#!/bin/bash
set -euo pipefail
umask 022
B=/var/www/html/atak
S=$B/scripts/oregon
D=$B/data/oregon
K=$B/data/kml/oregon
[[ $EUID == 0 ]] || { echo 'Run as root on Debian'; exit 1; }
for c in python3 curl flock; do command -v "$c" >/dev/null; done
for f in fetch_odot_cameras.py fetch_odot_rwis.py build_kml.py; do test -s "$S/$f" || { echo "Missing $S/$f"; exit 1; }; done
test -r /etc/oregon-tak.env
backup=$(mktemp -d /root/oregon-backup.XXXXXXXX)
for p in scripts/oregon data/oregon data/kml/oregon assets/oregon oregon.html; do if [[ -e $B/$p ]]; then mkdir -p "$backup/$(dirname "$p")"; cp -a "$B/$p" "$backup/$p"; fi; done
if [[ -e /etc/cron.d/oregon-tak ]]; then cp -a /etc/cron.d/oregon-tak "$backup/cron"; fi
echo "Backup: $backup"
mkdir -p "$D" "$K" "$B/assets/oregon"
cat > "$S/fetch_nws.py" <<'PY'
import json, os, tempfile
from pathlib import Path
from urllib.request import Request,urlopen
from datetime import datetime,timezone
from concurrent.futures import ThreadPoolExecutor
D=Path(__file__).resolve().parents[2]/'data/oregon'
def get(url):
    if not url.startswith('https://api.weather.gov/'): raise ValueError('Unexpected NWS URL')
    with urlopen(Request(url,headers={'User-Agent':'Oregon road dashboard (tim.workisboring.com)','Accept':'application/geo+json'}),timeout=25) as r: return json.load(r)
def save(name,data):
    fd,p=tempfile.mkstemp(dir=D)
    try:
        with os.fdopen(fd,'w') as f: json.dump(data,f,allow_nan=False)
        os.chmod(p,0o644); os.replace(p,D/name)
    finally:
        if os.path.exists(p): os.unlink(p)
now=datetime.now(timezone.utc).isoformat()
errors=[]
try:
    a=get('https://api.weather.gov/alerts/active?area=OR')
    a['metadata']={'generated':now,'source':'NWS','scope':'Statewide Oregon; alerts without geometry remain in dashboard only'}
    save('nws-alerts.geojson',a)
except Exception as e: errors.append('Alerts: '+str(e))
places=[('Brookings',42.0526,-124.2839),('Gold Beach',42.4073,-124.4218),('Port Orford',42.7457,-124.4973),('Bandon',43.119,-124.408),('Coos Bay',43.3665,-124.2179),('Reedsport',43.7023,-124.0968),('Florence',43.9826,-124.0998),('Yachats',44.3112,-124.1048),('Newport',44.6368,-124.0535),('Lincoln City',44.9582,-124.0179),('Van Duzer corridor vicinity',45.025,-123.77),('McMinnville',45.2101,-123.1987)]
def forecast(p):
    n,lat,lon=p
    props={'name':n}
    try:
        point=get(f'https://api.weather.gov/points/{lat},{lon}')['properties']
        data=get(point['forecastHourly'])['properties']; props.update({'periods':data['periods'][:24],'updated':data.get('updateTime'),'status':'available'})
    except Exception as e: props.update({'status':'unavailable','error':str(e)})
    return {'type':'Feature','geometry':{'type':'Point','coordinates':[lon,lat]},'properties':props}
with ThreadPoolExecutor(max_workers=3) as pool: features=list(pool.map(forecast,places))
if any(f['properties']['status']=='available' for f in features): save('nws-forecasts.geojson',{'type':'FeatureCollection','metadata':{'generated':now,'source':'NWS'},'features':features})
else: errors.append('All forecasts failed; retaining previous file')
for e in errors: print(e)
if errors: raise SystemExit(1)
PY
cat > "$S/update.sh" <<'SH'
#!/bin/bash
set -uo pipefail
B=/var/www/html/atak; S=$B/scripts/oregon; D=$B/data/oregon; K=$B/data/kml/oregon
exec 9>/run/lock/oregon-tak.lock
flock -n 9 || exit 0
set -a; source /etc/oregon-tak.env; set +a
rc=0
build(){ python3 "$S/build_kml.py" "$D/$1.geojson" "$K/$1.kml" --name "$2" || rc=1; }
case ${1:-weather} in
 cameras) if python3 "$S/fetch_odot_cameras.py"; then build odot-cameras 'ODOT cameras'; else rc=1; fi;;
 weather) if python3 "$S/fetch_odot_rwis.py"; then build odot-rwis 'ODOT RWIS'; else rc=1; fi;;
 nws) python3 "$S/fetch_nws.py" || rc=1; if [[ -s $D/nws-alerts.geojson ]]; then build nws-alerts 'NWS Oregon alerts'; fi;;
 *) exit 2;;
esac
exit "$rc"
SH
chmod 755 "$S/update.sh"
cat > "$K/nws-alerts-network.kml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?><kml xmlns="http://www.opengis.net/kml/2.2"><NetworkLink><name>NWS Oregon alerts (mapped areas only)</name><Link><href>https://tim.workisboring.com/atak/data/kml/oregon/nws-alerts.kml</href><refreshMode>onInterval</refreshMode><refreshInterval>900</refreshInterval></Link></NetworkLink></kml>
XML
cat > "$B/oregon.html" <<'HTML'
<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Oregon coastal road dashboard</title><link rel="stylesheet" href="assets/oregon/dashboard.css"><link rel="stylesheet" href="https://unpkg.com/leaflet@1.9.4/dist/leaflet.css"><script defer src="https://unpkg.com/leaflet@1.9.4/dist/leaflet.js"></script><script defer src="assets/oregon/dashboard.js"></script><main><h1>Oregon coastal road dashboard</h1><p>Brookings · US-101 · Lincoln City · OR-18 · McMinnville</p><p class="warning">Not a road safety clearance. Air temperature is not pavement temperature. Check <a href="https://www.tripcheck.com/">official TripCheck road conditions and restrictions</a> before travel. No live restriction or charging feed is installed.</p><div id="map" aria-label="Monitoring locations map"></div><p><button id="refresh">Refresh data</button> · <a href="data/kml/oregon/odot-cameras-network.kml">Camera KML</a> · <a href="data/kml/oregon/odot-rwis-network.kml">RWIS KML</a> · <a href="data/kml/oregon/nws-alerts-network.kml">Weather alerts KML</a></p><div id="layers" aria-live="polite"></div></main></html>
HTML
cat > "$B/assets/oregon/dashboard.css" <<'CSS'
body{margin:0;background:#f5f7f4;color:#17251e;font:1rem/1.5 system-ui,sans-serif}main{max-width:1200px;margin:auto;padding:1rem}h1{line-height:1.2}a{color:#145738}button{font:inherit;padding:.6rem 1rem}a:focus-visible,button:focus-visible{outline:3px solid #8a4200;outline-offset:3px}.warning{background:#fff0ce;border-left:5px solid #9a5700;padding:1rem}#map{height:55vh;min-height:280px;background:#e2e8e3}section{background:white;border:1px solid #b9c6bc;margin:1rem 0;padding:1rem}details{border-top:1px solid #ddd;padding:.6rem}summary{cursor:pointer}img{max-width:100%;height:auto}
CSS
cat > "$B/assets/oregon/dashboard.js" <<'JS'
const layers=document.querySelector('#layers');let map,control,groups=[];
if(window.L){map=L.map('map').setView([43.9,-124],7);L.tileLayer('https://tile.openstreetmap.org/{z}/{x}/{y}.png',{attribution:'© OpenStreetMap contributors',maxZoom:19}).addTo(map);control=L.control.layers().addTo(map)}else document.querySelector('#map').textContent='Map unavailable; data lists remain available.';
const el=(tag,text,parent)=>{let e=document.createElement(tag);e.textContent=text;parent.append(e);return e};
function age(t){let n=(Date.now()-Date.parse(t))/60000;return Number.isFinite(n)&&n>=0?Math.round(n):null}
async function refresh(){layers.replaceChildren();for(const g of groups){map.removeLayer(g);control.removeLayer(g)}groups=[];for(const [file,title,limit] of [['odot-cameras','Traffic cameras',1500],['odot-rwis','Road weather',30],['nws-alerts','NWS alerts — statewide',30],['nws-forecasts','Hourly air forecasts',90]]){let s=el('section','',layers);el('h2',title,s);try{let r=await fetch('data/oregon/'+file+'.geojson',{cache:'no-store'});if(!r.ok)throw Error('HTTP '+r.status);let d=await r.json(),a=age(d.metadata?.generated);el('p',a===null?'Update time unknown':`Downloaded ${a} minutes ago${a>limit?' — STALE':''}`,s);let g=map?L.layerGroup().addTo(map):null;if(g){groups.push(g);control.addOverlay(g,title)}for(const f of d.features){let p=f.properties||{},n=p.name||p.headline||p.event||'Observation',box=el('details','',s);el('summary',n,box);let lines=[];if(file==='odot-rwis'){let t=age(p.observation_updated);lines.push(`Air: ${p.air_temperature_f??'Unknown'}${p.air_temperature_f!=null?' °F':''}; dew point: ${p.dewpoint_f??'Unknown'}; observation: ${t===null?'Unknown':t+' min ago'+(t>30?' — STALE':'')}; pavement temperature: not verified; icing risk unknown`)}else if(file==='nws-forecasts'){lines.push(p.status==='available'?p.periods.slice(0,12).map(x=>`${x.startTime}: ${x.temperature}°${x.temperatureUnit}, ${x.shortForecast}`).join('\n'):'Forecast unavailable')}else if(file==='nws-alerts'){lines.push(p.description||'',p.instruction||'',`Expires: ${p.expires||'Unknown'}`)}else{lines.push(p.description||'');if(p.image_url?.startsWith('https://')){let link=el('a','View camera image',box);link.href=p.image_url;link.target='_blank';link.rel='noopener'}}let pre=el('p',lines.join('\n'),box);pre.style.whiteSpace='pre-line';if(g&&f.geometry){let popup=document.createElement('div');el('strong',n,popup);el('p',lines.join(' ').slice(0,1500),popup);L.geoJSON(f).bindPopup(popup).addTo(g)}}if(!d.features.length)el('p','No records returned; check source for current conditions.',s)}catch(e){el('p','Unavailable: '+e.message,s)}}}
let busy=false;async function run(){if(busy)return;busy=true;try{await refresh()}finally{busy=false}}document.querySelector('#refresh').onclick=run;run();setInterval(run,900000);
JS
cat > /etc/cron.d/oregon-tak <<'CRON'
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
7 3 * * * root /var/www/html/atak/scripts/oregon/update.sh cameras >> /var/log/oregon-tak.log 2>&1
2,17,32,47 * * * * root /var/www/html/atak/scripts/oregon/update.sh weather >> /var/log/oregon-tak.log 2>&1
9,24,39,54 * * * * root /var/www/html/atak/scripts/oregon/update.sh nws >> /var/log/oregon-tak.log 2>&1
CRON
chmod 644 /etc/cron.d/oregon-tak
for mode in cameras weather nws; do "$S/update.sh" "$mode" || echo "WARNING: $mode update failed; inspect output"; done
python3 - "$K" <<'PY'
import sys, pathlib, xml.etree.ElementTree as E
for p in pathlib.Path(sys.argv[1]).glob('*.kml'):
    E.parse(p); print('XML OK:',p.name)
PY
echo 'Dashboard installed. Check cron service and public dashboard. ODOT restrictions/incidents and EV charging remain pending.'
