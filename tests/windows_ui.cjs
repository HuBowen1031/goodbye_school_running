// 运行内置页面和真实 Python 侧车。仅设备、静置时间和网络底图由替身接管。
const assert = require("node:assert/strict");
const path = require("node:path");
const { spawn } = require("node:child_process");
const { createInterface } = require("node:readline");
const { chromium } = require("playwright-core");
const root = path.resolve(__dirname, "..");

async function main() {
  const browser = await chromium.launch({executablePath: process.env.CHROME, headless:true});
  const child = spawn(process.env.VRUN_PYTHON || "python", ["-u", "tests/sidecar_stub.py"], {
    cwd:root, env:{...process.env,PYTHONPATH:"src",PYTHONUTF8:"1"},stdio:["pipe","pipe","inherit"]
  });
  try {
    const page = await browser.newPage({viewport:{width:1220,height:762}});
    const errors = [];
    page.setDefaultTimeout(8000);
    page.on("pageerror", error => errors.push(error.message));
    page.on("console", msg => {if (msg.type()==="error") errors.push(msg.text());});
    const messages=[];
    let config={};
    const receive = e => page.evaluate(data=>window.fromWorker({data}),e);
    createInterface({input:child.stdout}).on("line",line=>receive(JSON.parse(line)).catch(()=>{}));
    await page.exposeFunction("bridge", msg => {
      messages.push(msg);
      if (msg.command==="ready") return receive({event:"ready",...config});
      if (msg.command==="ui.checked") return;
      if (msg.command!=="route.save") child.stdin.write(JSON.stringify(msg)+"\n");
    });
    await page.addInitScript(()=>{
      window.chrome.webview={postMessage:window.bridge, addEventListener:(_,cb)=>window.fromWorker=cb};
    });
    await page.route("https://vrun.local/**",r=>{
      const file=path.basename(new URL(r.request().url()).pathname);
      return r.fulfill({path:path.join(root,"app/VRun.Windows/web",file.startsWith("leaflet.")?"leaflet":"",file)});
    });
    await page.route("https://tile.openstreetmap.org/**",r=>r.fulfill({
      contentType:"image/svg+xml",body:'<svg xmlns="http://www.w3.org/2000/svg" width="256" height="256"><rect width="256" height="256" fill="#e4ecec"/></svg>'}));
    await page.goto("https://vrun.local/index.html");
    const click = id=>page.locator("#"+id).click();
    const wait = text=>page.waitForFunction(s=>document.getElementById("state").textContent===s,text);
    await page.waitForFunction(()=>document.getElementById("eta").textContent==="18:09");
    await click("pen");
    const before = await page.evaluate(()=>[map.getZoom(),map.getCenter().lat,map.getCenter().lng]);
    for(const [x,y] of [[670,345],[750,290],[830,375]]) await page.mouse.click(x,y);
    assert.deepEqual(await page.evaluate(()=>[map.getZoom(),map.getCenter().lat,map.getCenter().lng]),before);
    assert.equal(await page.evaluate(()=>points.length),3);
    await page.keyboard.press("Control+z");
    assert.equal(await page.evaluate(()=>points.length),2);
    await page.keyboard.press("Escape");
    await click("tools");await click("scale");
    assert(Math.abs(await page.evaluate(()=>lengthM)-3000)<.001);
    await click("distOptions button:nth-child(2)");
    await page.fill("#distance","650");
    await click("tools");await click("trim");
    assert(Math.abs(await page.evaluate(()=>lengthM)-650)<.01);
    await click("tools");await click("export");
    assert.equal(messages.at(-1).command,"route.save");
    await click("tools");await click("clear");
    await click("goto");
    await page.fill("#point","30.628212,104.084842");
    await page.selectOption("#pointCrs","gcj");
    await click("append");
    const start=await page.evaluate(()=>points[0]);
    assert(Math.abs(start[0]-30.630627135)<1e-7 && Math.abs(start[1]-104.082311618)<1e-7);
    await click("pen");
    await page.mouse.click(780,345);
    await click("pen");
    await click("refresh");
    await page.waitForSelector("#dot.on");
    await click("rate button:last-child");
    await click("noise button:first-child");
    if (process.env.VRUN_SCREEN) await page.screenshot({path:process.env.VRUN_SCREEN});
    for (const platform of ["ios","android"]) {
      if (platform==="android") await click("platform button:last-child");
      await page.waitForSelector("#dot.on");
      await click("primary"); await wait("起点已预置");
      assert(await page.isDisabled("#platform button:first-child"));
      assert(await page.isDisabled("#pen"));
      assert.deepEqual(messages.filter(m=>m.command==="route.set").at(-1).points[0],start);
      await click("primary"); await wait("正在运行");
      await page.waitForFunction(()=>document.getElementById("progress").value>0);
      await click("primary"); await wait("已暂停");
      await click("primary"); await wait("正在运行");
      await click("stop"); await wait("已停止");
      assert(await page.isDisabled("#platform button:last-child"));
      await click("cleanup"); await wait("已清除模拟定位");
      assert(!await page.isDisabled("#pen"));
    }
    await page.setViewportSize({width:942,height:602});
    assert(await page.evaluate(()=>document.querySelector(".tools").getBoundingClientRect().right <
      document.querySelector(".actions").getBoundingClientRect().left));
    // 重启待清理状态必须优先于上一次平台偏好，清理失败时仍保持锁定。
    config={recovery:"ios",tiles:"https://tile.openstreetmap.org/{z}/{x}/{y}.png",
            attribution:"测试底图",crs:"gcj02"};
    await page.reload();
    await wait("上次清理未确认");
    assert(await page.isDisabled("#pen"));
    assert.equal(await page.locator("#crs").textContent(),"GCJ-02");
    await receive({event:"device",connected:false,cleared:false,error:"模拟断线"});
    assert(await page.isDisabled("#platform button:last-child"));
    await click("cleanup"); await wait("已清除模拟定位");
    assert(!await page.isDisabled("#pen"));
    await click("pen");
    await page.mouse.click(560,300);
    assert(await page.evaluate(()=>{
      const p=map.containerPointToLatLng([560-$("map").getBoundingClientRect().left,300]);
      return Geo.distance(Geo.gcj(points[0]),[p.lat,p.lng])<.01;
    }));
    await page.evaluate(()=>localStorage.setItem("platform","android"));
    let since=messages.length;
    config={iphone:true};
    await page.reload();
    await page.waitForSelector("#dot.on");
    assert.deepEqual(messages.slice(since).filter(m=>m.command.startsWith("device.")),
      [{command:"device.status",platform:"ios"}]);
    since=messages.length;
    config={iphone:true,recovery:"android"};
    await page.reload();
    await wait("上次清理未确认");
    assert.equal(await page.evaluate(()=>state.platform),"android");
    config={diagnostic:true,iphone:true};
    await page.reload();
    await page.waitForFunction(()=>document.getElementById("eta").textContent==="18:09");
    assert.equal(messages.at(-1).command,"ui.checked");
    assert(!messages.slice(since).some(m=>m.command.startsWith("device.") || m.command.startsWith("run.")));
    assert.deepEqual(errors,[]);
    console.log("通过：地图视口、坐标、缩放、裁剪、预估、跨平台会话和清理");
  } finally {
    child.stdin.end();
    await browser.close();
  }
}
main().catch(e=>{ console.error(e); process.exitCode=1; });
