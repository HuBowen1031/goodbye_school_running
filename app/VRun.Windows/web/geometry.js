"use strict";
// 内部和 JSON 文件一律使用 [纬度, 经度]、WGS-84。与 src/vrun/geo.py 共用参考点测试。
const Geo = (() => {
  const pi = Math.PI, sin = Math.sin, rad = pi / 180;
  function valid(p) {
    return Array.isArray(p) && p.length === 2 && p.every(Number.isFinite) &&
      Math.abs(p[0]) <= 85.05112878 && Math.abs(p[1]) <= 180;
  }
  function gcj([lat, lon]) {
    if (lon < 72.004 || lon > 137.8347 || lat < .8293 || lat > 55.8271) return [lat,lon];
    const x = lon-105, y = lat-35, r = lat*rad, e = .00669342162296594323, a = 6378245;
    const m = 1-e*sin(r)**2, k = Math.sqrt(m);
    const base = (20*sin(6*x*pi)+20*sin(2*x*pi))*2/3;
    let dy = -100+2*x+3*y+.2*y*y+.1*x*y+.2*Math.sqrt(Math.abs(x))+base;
    dy += (20*sin(y*pi)+40*sin(y*pi/3)+160*sin(y*pi/12)+320*sin(y*pi/30))*2/3;
    let dx = 300+x+2*y+.1*x*x+.1*x*y+.1*Math.sqrt(Math.abs(x))+base;
    dx += (20*sin(x*pi)+40*sin(x*pi/3)+150*sin(x*pi/12)+300*sin(x*pi/30))*2/3;
    return [lat+dy*m*k/(a*(1-e)*rad), lon+dx*k/(a*Math.cos(r)*rad)];
  }
  function gps([lat, lon]) {
    let p = [lat,lon];
    for (let i=0; i<6; i++) {
      const q = gcj(p);
      p = [p[0]+(lat-q[0]), p[1]+(lon-q[1])];
    }
    return p;
  }
  function distance([a,b],[c,d]) {
    const h = Math.min(1, sin((c-a)*rad/2)**2+Math.cos(a*rad)*Math.cos(c*rad)*sin((d-b)*rad/2)**2);
    return 12742017.6*Math.atan2(Math.sqrt(h), Math.sqrt(1-h));
  }
  const length = ps => ps.reduce((total,p,i) => i ? total+distance(ps[i-1],p) : 0, 0);
  const lerp = (a,b,t) => a.map((x,i) => x+(b[i]-x)*t);
  function scale(ps, target) {
    let factor = 1;
    for (let i=0; i<8; i++) {
      const result = ps.map(p => lerp(ps[0],p,factor));
      if (!result.every(valid)) break;
      const actual = length(result);
      if (Math.abs(actual-target) < 1e-6) return result;
      factor *= target/actual;
    }
    throw new Error("缩放后超出范围，请调整目标距离");
  }
  function trim(ps, target) {
    for (let i=1; i<ps.length; i++) {
      const d = distance(ps[i-1],ps[i]);
      if (target <= d && d > 0) {
        // 经纬度线性插值对应的弧长并非严格线性，二分到毫米以内。
        let low=0, high=1;
        for (let j=0;j<34;j++) {
          const t=(low+high)/2;
          if (distance(ps[i-1],lerp(ps[i-1],ps[i],t))<target) low=t;
          else high=t;
        }
        return [...ps.slice(0,i),lerp(ps[i-1],ps[i],(low+high)/2)];
      }
      target -= d;
    }
    return ps;
  }
  return {valid, gcj, gps, distance, length, scale, trim};
})();
