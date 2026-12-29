"use strict";
const $ = id => document.getElementById(id);
const host = window.chrome?.webview;
const send = (command, fields={}) => host.postMessage({command,...fields});
const pad = n => String(n).padStart(2,"0");
function clock(t) {
  const n = Math.round(t);
  return (n>=3600 ? Math.floor(n/3600)+":" : "")+pad(Math.floor(n/60)%60)+":"+pad(n%60);
}
const meters = m => m >= 1000 ? (m/1000).toFixed(2)+" km" : Math.round(m)+" 米";
const state = {platform:"ios", axis:"speed", speed:10, rate:1, noise:"realistic",
  ready:false, connected:false, phase:"idle", pending:"", dirty:false, drawing:false};
let points = [], undo = [], lengthM = 0, current, gcjTiles = false, estimateTimer, bannerTimer;
const locked = () => state.dirty || state.pending === "route.set";
const busy = () => state.pending !== "";
const validTarget = () => $("distance").checkValidity() && $("distance").valueAsNumber > 0;
const projection = p => gcjTiles ? Geo.gcj(p) : p;
const map = L.map("map", {zoomControl:false, attributionControl:false, doubleClickZoom:false,
  minZoom:3, maxZoom:20, worldCopyJump:true}).setView([30.63,104.08231],16);
L.control.scale({imperial:false, maxWidth:95}).addTo(map);
const route = L.layerGroup().addTo(map);
const trace = L.polyline([], {color:"#ef872d", weight:4,interactive:false}).addTo(map);

function log(text, error=false) {
  const row = document.createElement("li"), time = document.createElement("time");
  time.textContent = new Date().toLocaleTimeString("zh-CN",{hour12:false});
  row.append(time,document.createTextNode(text));
  row.classList.toggle("danger",error);
  $("entries").prepend(row);
  if ($("entries").children.length > 250) $("entries").lastChild.remove();
}
function notify(message) {
  clearTimeout(bannerTimer);
  $("banner").textContent = message;
  $("banner").hidden = false;
  bannerTimer = setTimeout(() => $("banner").hidden = true, 5500);
  log(message,true);
}
function loadMap(config) {
  const custom = config.tiles && /^https:\/\//.test(config.tiles) &&
    ["{z}","{x}","{y}"].every(x => config.tiles.includes(x)) && config.attribution;
  gcjTiles = !!custom && config.crs === "gcj02";
  $("crs").textContent = gcjTiles ? "GCJ-02" : "WGS-84";
  if (custom) {
    $("attribution").textContent = config.attribution;
    $("attribution").removeAttribute("href");
    map.panTo(projection([30.63,104.08231]), {animate:false});
  }
  const layer = L.tileLayer(custom ? config.tiles : "https://tile.openstreetmap.org/{z}/{x}/{y}.png",
    {maxNativeZoom:19, maxZoom:20, updateWhenIdle:true, keepBuffer:2});
  layer.once("tileerror", () => notify("部分底图未加载，请检查网络。仍可输入坐标或导入路线。"));
  layer.addTo(map);
}
function marker(p,color,radius) {
  return L.circleMarker(projection(p),{radius, color:"white", weight:2.5, fillOpacity:1,
    fillColor:color, interactive:false});
}
function fit() {
  if (points.length === 1) map.panTo(projection(points[0]));
  if (points.length > 1) map.fitBounds(points.map(projection),
    {paddingTopLeft:[60,95],paddingBottomRight:[60,165],maxZoom:19,animate:false});
}
function edit(next, frame=false, save=true) {
  if (locked()) return;
  if (next.length > 5000 || !next.every(Geo.valid)) return notify("请使用有效的经纬度，最多 5000 个点");
  if (save) { undo.push(points); if (undo.length>100) undo.shift(); }
  points = next;
  lengthM = Geo.length(points);
  route.clearLayers();
  if (points.length>1) {
    const shape = points.map(projection);
    L.polyline(shape,{weight:8,color:"white",opacity:.75,interactive:false}).addTo(route);
    L.polyline(shape,{weight:4.5,color:"#176bea",interactive:false}).addTo(route);
    for (const p of points.slice(1)) marker(p,"#1261dd",5).addTo(route);
  }
  if (points.length) marker(points[0],"#10aa73",8).addTo(route);
  if (frame) fit();
  if (state.phase === "cleaned") state.phase = "idle";
  render();
}
function addPoint(p) {
  if (locked() || !Geo.valid(p)) return;
  if (points.length && Geo.distance(points.at(-1),p)<.05) return;
  edit([...points,p]);
  log("新增第 "+points.length+" 个点，路线长 "+meters(lengthM));
}
function hideMenus() { $("routeMenu").hidden = $("coords").hidden = true; }
function menu(id) {
  const open = $(id).hidden;
  hideMenus();
  $(id).hidden = !open;
}
map.on("click", e => {
  if (!$("coords").hidden || !$("routeMenu").hidden) return hideMenus();
  if (!state.drawing || locked()) return;
  const at = e.latlng.wrap(), p = [at.lat,at.lng];
  addPoint(gcjTiles ? Geo.gps(p) : p);
});
$("pen").onclick = () => { state.drawing=!state.drawing; hideMenus(); render(); };
$("undo").onclick = () => { if (!locked() && undo.length) edit(undo.pop(),false,false); };
$("fit").onclick = fit;
$("plus").onclick = () => map.zoomIn();
$("minus").onclick = () => map.zoomOut();
$("tools").onclick = () => menu("routeMenu");
$("goto").onclick = () => { menu("coords"); if (!$("coords").hidden) $("point").focus(); };
$("coords").onsubmit = e => { e.preventDefault(); locate(false); };
$("append").onclick = () => locate(true);
function locate(append) {
  const parts = $("point").value.trim().split(/[,，\s]+/);
  let p = parts.map(Number);
  if (parts.includes("") || !Geo.valid(p)) return notify("请按纬度、经度的顺序输入两个数值");
  if ($("pointCrs").value === "gcj") p = Geo.gps(p);
  map.setView(projection(p),Math.max(map.getZoom(),16),{animate:false});
  if (append) addPoint(p);
  hideMenus();
}
$("routeMenu").onclick = hideMenus;
$("clear").onclick = () => edit([]);
$("reverse").onclick = () => edit([...points].reverse());
$("loop").onclick = () => addPoint(points[0]);
for (const op of ["scale","trim"]) $(op).onclick = () => {
  if (locked() || !validTarget()) return;
  try { edit(Geo[op](points,$("distance").valueAsNumber),true); }
  catch (e) { notify(e.message); }
};
$("import").onclick = () => $("file").click();
$("file").onchange = async () => {
  const file = $("file").files[0];
  $("file").value = "";
  if (!file) return;
  try {
    if (file.size>1024*1024) throw Error();
    const data = JSON.parse(await file.text());
    if (data.version !== 1 || !Array.isArray(data.points) || data.points.length<2) throw Error();
    edit(data.points,true);
  } catch { notify("无效路线，请选择 VRun JSON 文件（不超过 1 MB）"); }
};
$("export").onclick = () => send("route.save",{points});
document.addEventListener("keydown", e => {
  if (e.key==="Escape") {
    state.drawing=false; $("log").hidden=true; hideMenus(); render();
  }
  if (e.ctrlKey && e.key.toLowerCase()==="z" && !e.target.matches("input,select")) {
    e.preventDefault(); $("undo").click();
  }
});
$("showLog").onclick = () => $("log").hidden = !$("log").hidden;
$("closeLog").onclick = () => $("log").hidden = true;
$("clearLog").onclick = () => $("entries").replaceChildren();

function choose(id, value) {
  for (const button of $(id).children) {
    const on = button.dataset.v===String(value);
    button.classList.toggle("active",on);
    button.setAttribute("aria-pressed",String(on));
  }
}
for (const group of ["platform","axis","rate","noise"]) {
  $(group).onclick = e => {
    const value=e.target.dataset.v;
    if (!value || locked() || (group==="platform" && busy())) return;
    state[group] = group === "rate" ? Number(value) : value;
    if (group==="platform") {
      state.connected=false;
      localStorage.setItem("platform",value);
      deviceLabel();
      query("device.status");
    }
    render(); estimate();
  };
}
for (const v of [7,8.5,10,12,14,16.5,3000,5000,10000,15000]) {
  const b = document.createElement("button");
  b.dataset.v=String(v);
  b.textContent=v<100 ? v : v/1000+" km";
  $(v<100?"speedOptions":"distOptions").append(b);
  b.onclick = () => {
    if (v<100) state.speed=v;
    else $("distance").value=v;
    estimate(); render();
  };
}
$("distance").oninput = () => { estimate(); render(); };
$("speed").oninput = () => {
  const t = Number($("speed").value)/1000;
  const value = state.axis==="speed" ? 6+11*t : 1/((1-t)/6+t/17);
  state.speed = Math.round(value*10)/10;
  estimate();
};
function params() {
  return {speed:state.speed,noise:state.noise,sample_rate:state.rate,seed:0};
}
function estimate() {
  const v = state.speed, pace = state.axis==="pace", distance=$("distance").valueAsNumber;
  $("speedLabel").textContent=v.toFixed(1);
  $("paceLabel").textContent=clock(3600/v);
  $("low").textContent=pace?"10:00 /km":"6 km/h";
  $("high").textContent=pace?"03:32 /km":"17 km/h";
  $("speed").value = 1000*(pace ? (1/6-1/v)/(1/6-1/17) : (v-6)/11);
  $("needle").style.left=(v-6)/11*100+"%";
  choose("speedOptions",v); choose("distOptions",distance);
  clearTimeout(estimateTimer);
  $("eta").textContent = validTarget() ? "≈ "+clock(distance*3.6/v*1.0055+3) : "—";
  $("verdict").textContent = validTarget() ? "正在计算…" : "请输入 1 至 100000 米的距离";
  if (validTarget() && state.ready) estimateTimer=setTimeout(() => send("estimate",{...params(),distance}),250);
}
function showEstimate(e) {
  if (e.speed_kmh!==state.speed || e.noise_level!==state.noise ||
      e.sample_rate!==state.rate || e.distance_m!==$("distance").valueAsNumber) return;
  $("eta").textContent=clock(e.eta_s);
  $("sigma").textContent="σ "+e.sigma_v.toFixed(2)+" km/h";
  for (const [id,band] of [["one",e.band_1sigma],["two",e.band_2sigma]]) {
    $(id).hidden=!band;
    if (band) {
      $(id).style.left=Math.max(0,band[0]-6)/11*100+"%";
      $(id).style.width=Math.max(0,Math.min(17,band[1])-Math.max(6,band[0]))/11*100+"%";
    }
  }
  const warnings = [...new Set(Object.values(e.verdict).filter(x=>x!=="✓"))];
  $("verdict").textContent = warnings.join(" · ") || "距离、时长和速度均在预设范围内";
  $("verdict").classList.toggle("good",!warnings.length);
}

function deviceLabel(message) {
  $("dot").classList.toggle("on",state.connected);
  $("device").textContent = state.connected ? state.deviceName+" · USB" : "未连接";
  $("deviceHint").textContent = message || (state.connected ? "已连接，可预置起点。" :
    state.platform==="android" ? "开启 USB 调试，选择 VRun 助手模拟位置并启动服务。" :
    "通过 USB 连接 iPhone，解锁并信任此电脑。");
}
function query(name, fields={}) {
  if (!state.ready) return;
  state.pending = name;
  send(name, name.startsWith("device.") ? {platform:state.platform} : fields);
  render();
}
const titles = {
  "device.status":"正在连接设备…", "device.cleanup":"等待清理确认…", "device.install":"请在手机上确认安装",
  "route.set":"正在校验路线…", "run.prepare":"起点静置中，约 15 秒", "run.start":"正在启动…",
  "run.pause":"正在暂停…", "run.stop":"正在停止…", "run.resume":"正在继续…",
  prepared:"起点已预置", running:"正在运行", paused:"已暂停", stopped:"已停止",
  cleaned:"已清除模拟定位", failed:"定位状态待确认", recovery:"上次清理未确认", fatal:"侧车不可用"
};
function render() {
  const pending = state.pending, active = ["prepared","running","paused"].includes(state.phase);
  const safe = !locked(), canEdit = safe && points.length>=2 && lengthM>0;
  for (const id of ["axis","noise","rate","platform"]) choose(id,state[id]);
  for (const element of document.querySelectorAll("aside button:not(#showLog),aside input"))
    element.disabled = !safe;
  for (const el of $("platform").children) el.disabled = !safe || busy();
  $("refresh").disabled=!state.ready || busy() || active;
  $("install").hidden=state.platform!=="android" || state.connected || !safe;
  $("install").disabled=!state.ready || busy();
  $("pen").disabled=!safe;
  $("pen").classList.toggle("active",state.drawing);
  $("map").classList.toggle("drawing",state.drawing);
  $("pen").querySelector("span").textContent=state.drawing?"完成绘制":"绘制路线";
  $("undo").disabled=!safe || !undo.length;
  $("fit").disabled=!points.length;
  $("clear").disabled=!safe || !points.length;
  $("import").disabled=$("append").disabled=!safe;
  $("export").disabled=points.length<2;
  $("scale").disabled=!canEdit || !validTarget();
  $("trim").disabled=$("scale").disabled || lengthM <= $("distance").valueAsNumber;
  $("reverse").disabled=!canEdit;
  $("loop").disabled=!canEdit || Geo.distance(points[0],points.at(-1))<.05;
  $("length").textContent=meters(lengthM);
  $("count").textContent=points.length+" 点";
  const idleTitle=state.drawing?"正在绘制":points.length<2?"绘制路线":lengthM<=10?"路线过短":"路线已就绪";
  $("state").textContent=titles[pending] || titles[state.phase] || idleTitle;
  $("hint").textContent=state.phase==="fatal"?"请重启 VRun，并确认定位已清理":
    pending==="device.install"?"安装完成后在开发者选项里授权模拟位置":
    pending==="device.cleanup"?"请保持 USB 连接":
    ["recovery","failed","stopped"].includes(state.phase)?"请连接原设备并点击紧急清理":
    state.dirty ? "路线 "+meters(lengthM)+" · "+state.speed.toFixed(1)+" km/h · "+state.rate+" Hz":
    state.phase==="cleaned"?"请在手机地图核对当前位置":
    state.drawing?"单击加点 · 拖动平移 · Ctrl+Z 撤销 · Esc 收笔":
    points.length<2?"点击左上角绘制路线，或导入路线文件":
    lengthM<=10?"请绘制超过 10 米的路线":!state.connected?"连接设备后即可预置起点":"将按图上 "+meters(lengthM)+" 运行，预置会改变手机定位";
  $("stop").hidden=!active && !["run.prepare","route.set"].includes(pending);
  $("stop").disabled=busy() && !["run.prepare","route.set"].includes(pending);
  $("cleanup").disabled=!state.ready || ["device.cleanup","device.install","device.status"].includes(pending);
  $("primary").textContent=({prepared:"开始",running:"暂停",paused:"继续"})[state.phase] || "预置起点";
  $("primary").disabled=busy() || !state.ready || !state.connected ||
    (!active && (!safe || lengthM<=10 || lengthM>100000));
  if (lengthM>100000 && safe) $("hint").textContent="路线超过 100 公里，请裁剪或缩短路线";
}
$("refresh").onclick=()=>query("device.status");
$("install").onclick=()=>query("device.install");
$("cleanup").onclick=()=>query("device.cleanup");
$("stop").onclick=()=>{
  if (state.pending==="route.set") { state.pending=""; render(); }
  else query("run.stop");
};
$("primary").onclick=()=>{
  const cmd=({prepared:"run.start",running:"run.pause",paused:"run.resume"})[state.phase];
  if (cmd) return query(cmd);
  if (busy() || locked() || lengthM<=10 || !state.connected) return;
  state.phase="idle";
  state.drawing=false;
  hideMenus();
  $("distance").value=String(Number(lengthM.toFixed(3)));
  estimate();
  query("route.set",{points});
};
function live(e) {
  if (!Geo.valid([e.lat,e.lon]) || !state.dirty || ["failed","recovery"].includes(state.phase)) return;
  const p = [e.lat,e.lon], at = projection(p);
  if (!current) current=marker(p,"#ed811e",7).addTo(map);
  current.setLatLng(at);
  trace.addLatLng(at);
  $("metrics").hidden=false;
  $("progress").value=e.target_m>0 ? Math.min(1,e.s/e.target_m) : 0;
  $("travel").textContent=meters(e.s);
  $("time").textContent=clock(e.t);
  $("actual").textContent=e.v_actual.toFixed(1)+" km/h";
  $("pace").textContent=e.v_actual>.1 ? clock(3600/e.v_actual)+" /km" : "—";
}
function transition(phase) {
  state.pending="";
  state.phase=phase;
  if (titles[phase]) log(titles[phase],phase==="failed");
  render();
}
function receive(e) {
  if (e.event==="ready") {
    state.ready=true;
    const connectPhone = e.iphone && !e.recovery && !e.diagnostic;
    state.platform=e.recovery || (!connectPhone && localStorage.getItem("platform")==="android" ? "android":"ios");
    if (e.recovery) {state.dirty=true; state.phase="recovery";}
    state.diagnostic=e.diagnostic;
    if (!e.diagnostic) loadMap(e);
    deviceLabel();
    log("计算引擎已连接");
    render(); estimate();
    if (connectPhone) query("device.status");
    return;
  }
  if (e.event==="fatal") {
    state.ready=false; state.connected=false; notify(e.message); deviceLabel(e.message);
    return transition("fatal");
  }
  if (e.event==="recovery") {
    state.platform=e.platform; state.dirty=true; state.connected=false; deviceLabel();
    return transition("recovery");
  }
  if (e.event==="estimate.result") {
    showEstimate(e);
    if (state.diagnostic && $("eta").textContent==="18:09" && map.getZoom()===16)
      send("ui.checked");
    return;
  }
  if (e.event==="error") {
    notify(e.message);
    if (e.code==="injection_degraded" || e.command==="estimate") return;
    if (state.pending==="device.cleanup" && e.command!=="device.cleanup") return;
    return transition(state.dirty?"failed":"idle");
  }
  if (e.event==="device" && typeof e.connected==="boolean") {
    state.connected=e.connected;
    state.deviceName=e.device_name || (state.platform==="ios"?"iPhone":"Android");
    deviceLabel(e.error || e.message);
    log(e.error || e.message || (e.connected?"设备已连接":"设备已断开"),!!e.error);
    if (typeof e.cleared==="boolean") {
      if (!e.cleared) {
        notify(e.error || "清理未确认，请保持连接后重试");
        return transition(state.dirty?"failed":"idle");
      }
      state.dirty=false;
      current?.remove(); current=null; trace.setLatLngs([]);
      $("metrics").hidden=true;
      return transition("cleaned");
    }
    if (state.pending==="device.cleanup") return;
    if (!state.connected && state.dirty) return transition("failed");
    if (["device.status","device.install"].includes(state.pending)) state.pending="";
    return render();
  }
  if (state.pending==="device.cleanup") return;
  // 会话层先发送阶段通知，再发送命令回执。必须等静置完成才能点开始。
  if (e.event==="device" && e.phase==="stopped" && state.dirty && state.pending!=="run.stop")
    return transition("stopped");
  if (e.event!=="progress") return;
  if (e.route_points && state.pending==="route.set") {
    state.dirty=true;
    return query("run.prepare",params());
  }
  if (typeof e.t==="number") return live(e);
  const expected = {"run.prepare":"prepared","run.start":"running","run.pause":"paused",
    "run.resume":"running","run.stop":"stopped"};
  if (e.phase && expected[state.pending]===e.phase) transition(e.phase);
}
if (host) {
  host.addEventListener("message", event => receive(event.data));
  send("ready");
} else {
  receive({event:"ready"});
  state.ready=false;
  deviceLabel("浏览器预览模式，设备操作需启动 VRun.exe");
  clearTimeout(estimateTimer);
  render();
}
