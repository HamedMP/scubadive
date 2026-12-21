// Backlit shoals at several distances, with tail strokes offset by fish.
const canvas=document.getElementById("reef");
const c=canvas.getContext("2d");
const motion=document.getElementById("motion");
const reduced=matchMedia("(prefers-reduced-motion: reduce)");
let w,h,last=0,t=0,raf;
let seed=2026;
const random=()=>((seed=Math.imul(seed,1664525)+1013904223>>>0)/4294967296);
const shoal=Array.from({length:69},(_,i)=>({x:random(),y:random(),k:random(),z:i%3}));
function fish(x,y,s,a,f){
  c.save();
  c.translate(x,y);c.rotate(a);c.scale(s,s);
  c.beginPath();c.moveTo(1,0);
  c.bezierCurveTo(.8,-.25,.25,-.32,.08,-.28);
  c.lineTo(-.19,-.45);c.lineTo(-.16,-.25);
  c.quadraticCurveTo(-.52,-.17,-.87,-.04);
  c.lineTo(-.91-f*.4,-.31);c.lineTo(-.94-f*.24,0);c.lineTo(-.97-f*.36,.32);
  c.lineTo(-.86,.04);c.quadraticCurveTo(-.55,.14,-.3,.19);
  c.lineTo(-.42,.27);c.lineTo(-.1,.22);c.bezierCurveTo(.5,.31,.89,.16,1,0);
  c.fill();c.restore();
}
function render(now){
  if(document.hidden || document.body.matches(".above,.away"))return;
  if(!document.body.classList.contains("paused"))raf=requestAnimationFrame(render);
  if(last && now-last<15)return;
  if(last)t+=Math.min(.1,(now-last)/1000);
  last=now;c.clearRect(0,0,w,h);
  const u=document.body.classList.contains("site") ? Math.min(w/1050,h/440) : Math.min(w/1350,h/900);
  for(const p of shoal){
    const far=p.z===0;
    const x=(((p.x*.54 + t*(.015+.002*p.z) + (far?.59:-.07))%1.35)-.05)*w;
    const y=h*((far?.24:.44)+p.y*.094 + .035*Math.sin(6*x/w+p.y)+.018*Math.sin(.63*t+5*p.k));
    const s=(far?4:6+p.z*2)*(.54+p.k)*u;
    c.fillStyle=far?"#0026394f":p.z===1?"#00263d62":"#001e30a6";
    fish(x,y,s,.08*Math.sin(6*p.k+t)+.18*Math.cos(6*x/w),.7+.3*Math.sin(5.5*t+19*p.x));
  }
}
function resize(){
  w=canvas.clientWidth;h=canvas.clientHeight;
  const scale=Math.min(1.6,devicePixelRatio,Math.sqrt(1500000/(w*h)));
  canvas.width=w*scale;canvas.height=h*scale;c.setTransform(scale,0,0,scale,0,0);
  cancelAnimationFrame(raf);last=0;render(performance.now());
}
function pause(stop){
  document.body.classList.toggle("paused",stop);
  motion.setAttribute("aria-label",stop?"Play underwater animation":"Pause underwater animation");
  motion.textContent=stop?"▶":"Ⅱ";
  window.dispatchEvent(new Event("oceanchange"));
  resize();
}
motion.onclick=()=>pause(!document.body.classList.contains("paused"));
reduced.onchange=()=>pause(reduced.matches);
addEventListener("resize",resize);
addEventListener("depthchange",resize);
document.addEventListener("visibilitychange",resize);
pause(reduced.matches);

export {};
