import './water.js'
import {startSurface} from './surface.js'
const $ = s=>document.querySelector(s), $$=s=>Array.from(document.querySelectorAll(s))
const root=document.documentElement, reduce=matchMedia('(prefers-reduced-motion: reduce)')
const pause=$('#pause'),menu=$('.menu'),listen=$('#listen')
let still=false
function motion(value) {
  still=value
  root.classList.toggle('paused',still)
  pause.setAttribute('aria-pressed',still)
  pause.textContent=still?'▶  Play':'Ⅱ  Pause'
  document.getAnimations().filter(a=>!a.animationName).forEach(a=>a.finish())
}
motion(reduce.matches)
reduce.addEventListener('change',()=>motion(reduce.matches))
pause.onclick=()=>motion(!still)
listen.onclick=()=>{
  const playing=listen.getAttribute('aria-pressed')==='true'
  listen.setAttribute('aria-pressed',!playing)
  listen.setAttribute('aria-label',(playing?'Pause':'Play')+' listening example')
  listen.querySelector('span').textContent=playing?'Listening':'Paused'
}
menu.onclick=()=>menu.setAttribute('aria-expanded',menu.getAttribute('aria-expanded')==='false')
document.addEventListener('click',e=>{if(!menu.contains(e.target))menu.setAttribute('aria-expanded','false')})
document.addEventListener('keydown',e=>{if(e.key==='Escape'&&menu.getAttribute('aria-expanded')==='true'){menu.setAttribute('aria-expanded','false');menu.focus()}})

const mac=$('.mac'),layer=n=>mac.querySelector('[data-layer="'+n+'"]')
const fit=new ResizeObserver(([entry])=>{
  mac.style.setProperty('--zoom',entry.contentRect.width/839.2)
  const small=matchMedia('(max-width:740px)').matches
  for (const b of [layer(1449),layer(1450)]) b.tabIndex=small?-1:0
})
fit.observe(mac)
const examples=[
 ['Opened Calendar','Found Design review · Thu 2:00 PM','Drag it to Friday, 3:00 PM?','Move the design review to Friday at three.','Moved to Friday at 3:00 PM'],
 ['Opened Notes','Started a new note','Add the packing list?','Start a packing list in Notes.','Saved the list in Notes'],
 ['Opened Photos','Found Saturday’s pictures','Show the photos?','Find Saturday’s photos for Mum.','Opened Saturday’s photos']
]
let index=0
const trail=$$('.trail li span'),statusBtn=$('.status'),alt=$('.alt-app')
function stage(i){
  index=i
  delete mac.dataset.state
  $$('.examples button').forEach((b,j)=>b.setAttribute('aria-pressed',i===j))
  trail.forEach((s,j)=>s.textContent=examples[i][j])
  $('.speech p').textContent=examples[i][3]
  $('.status span').textContent='Asks first'
  statusBtn.title='Try this example'
  $('.trail li:last-child b').textContent='?'
  layer(1439).textContent='I’ll drag it to Friday, 3:00 PM. Allow?'
  alt.hidden=!i
  $('.mobchoice').classList.remove('settled')
  $('.mac-art').classList.toggle('alt',!!i)
  if(i)alt.innerHTML=i===1?'<h3>Notes</h3><p>New note</p>':'<h3>Photos</h3><p>Saturday · Beach trip</p>'
  $('.sr').textContent=examples[i][2]
}
function respond(yes){
  if(mac.dataset.state){stage(index);return}
  mac.dataset.state=yes?'done':'declined'
  const result=yes?examples[index][4]:'No changes made'
  if(index===0)layer(1439).textContent=result
  else if(yes)alt.innerHTML=index===1?'<h3>Packing list</h3><p>○　Swimsuit</p><p>○　Mask and snorkel</p><p>○　Towel</p>':'<h3>Saturday · Beach trip</h3><img src="/art/hero-ArtDirectionDaylight.png" alt="Turquoise surf">'
  trail[2].textContent=result
  $('.sr').textContent=result
  $('.trail li:last-child b').textContent=yes?'✓':'×'
  $('.status span').textContent='Replay'
  statusBtn.title='Replay this example'
  $('.mobchoice').classList.add('settled')
}
layer(1449).onclick=$('.mobchoice button').onclick=()=>respond(false)
layer(1450).onclick=$('.mobchoice button:last-child').onclick=statusBtn.onclick=()=>respond(true)
$$('.examples button').forEach((el,i)=>el.onclick=()=>{
  stage(i)
  if($('.demo').getBoundingClientRect().top<0) $('.demo').scrollIntoView({block:'center'})
})
stage(0)
const toggle=$('[role=switch]')
toggle.onclick=()=>{
  const on=toggle.getAttribute('aria-checked')==='true'
  toggle.setAttribute('aria-checked',!on)
  $$('.note button').forEach(b=>b.disabled=on)
}
$$('.note button').forEach(b=>b.onclick=()=>{
  const undone=b.closest('.note').classList.toggle('undone')
  b.textContent=undone?'Undo':'Forget'
})
const reveal=new IntersectionObserver(entries=>{
 for(const e of entries) if(e.isIntersecting){
   reveal.unobserve(e.target)
   if(still) continue
   const items=e.target.matches('.demo')?$$('.trail li,.speech'):[e.target]
   items.forEach((n,i)=>n.animate([{opacity:0,translate:'0 24px'},{opacity:1,translate:'0 0'}],{duration:520,delay:i*400,fill:'backwards',easing:'cubic-bezier(.15,.7,.25,1)'}))
 }
},{threshold:.28})
$$('.demo,.chart,.notes,.pocket,#setup li').forEach(n=>reveal.observe(n))

// Use the original Scubadive ocean mesh, keeping the still for non-WebGL devices.
const surface=$('.surface'),canvas=$('.surface canvas')
function mountSea(){
  let ocean
  try { ocean=startSurface(canvas) } catch { return }
  if(!ocean)return
  let visible=true
  const copy=$('.hero>div:first-child p')
  let base=.55, line=.55, depth=0, height=1
  function measure(){
    height=surface.clientHeight
    const mobile=innerWidth<=740
    const textEnd=copy.getBoundingClientRect().bottom+scrollY
    base=Math.max(mobile ? .565 : .531, (textEnd+20)/surface.clientHeight)
    camera()
  }
  function camera(){
    const dive=Math.min(1,Math.max(0,scrollY/(height*.84)))
    const t=dive*dive*(3-2*dive)
    depth=t
    line=base+(still?0:.058*t)
    ocean.setView(line,still ? .56 : .56-.29*t,still ? 0 : depth)
    window.dispatchEvent(new CustomEvent('lagoondepth',{detail:{progress:depth}}))
  }
  function sync(){
    camera()
    ocean.setPaused(still||!visible)
  }
  const visibility=new IntersectionObserver(([entry])=>{visible=entry.isIntersecting;sync()})
  visibility.observe(surface)
  // Browser clicks include taps that did not become a scroll gesture.
  document.addEventListener('click',event=>{
    if(event.target.closest('button,a,input') || event.detail===0 || depth>.76)return
    const rect=surface.getBoundingClientRect()
    const x=(event.clientX-rect.left)/rect.width
    const y=(event.clientY-rect.top)/rect.height
    if(y<line || y>1 || x<0 || x>1)return
    const strength=Math.min(1,.55+(y-line)*2.1)*(innerWidth<=740?.79:1)
    if(!still)ocean.splash(x,y,strength)
    window.dispatchEvent(new CustomEvent('lagoonsplash',{detail:{x,y,strength}}))
  })
  window.addEventListener('scroll',()=>{if(visible)camera()},{passive:true})
  new ResizeObserver(measure).observe(surface)
  document.fonts.ready.then(measure)
  pause.addEventListener('click',sync)
  reduce.addEventListener('change',sync)
  measure()
  sync()
  canvas.classList.add('ready')
}
mountSea()

// Sunlight refracted by crossing ripples on the sand.
function seabed(){
 const floor=document.createElement('canvas')
 floor.className='sand'
 floor.width=840;floor.height=720
 const g=floor.getContext('webgl',{antialias:false,depth:false,alpha:false})
 if(!g)return
 const prog=g.createProgram()
 for (const [type,src] of [[g.VERTEX_SHADER,'attribute vec2 p; void main(){gl_Position=vec4(p,0.,1.);}'],
 [g.FRAGMENT_SHADER,`
 precision mediump float;
 uniform float t;
 void main(){
  vec2 uv=gl_FragCoord.xy/vec2(840.,720.);
  vec2 p=vec2(uv.x-.5,uv.y)*vec2(11.,5.)/(1.3-.76*uv.y);
  vec2 q=p+vec2(.21*sin(p.y*3.+t),.19*cos(p.x*3.-t));
  vec2 cell=floor(q);vec2 f=fract(q);
  vec2 nearest=vec2(8.);
  for(int j=-1;j<=1;j++){
   for(int i=-1;i<=1;i++){
    vec2 k=vec2(float(i),float(j));
    vec2 center=.5+.36*sin(t+vec2(1.16,.83)*dot(cell+k,vec2(47.1,13.3)));
    vec2 d=k+center-f;
    float l=dot(d,d);
    nearest=l<nearest.x?vec2(l,nearest.x):vec2(nearest.x,min(l,nearest.y));
   }
  }
  float shine=exp(-19.*abs(nearest.x-nearest.y));
  gl_FragColor=vec4(shine*vec3(.87,.99,1.),1.);
 }`]]){
   const shader=g.createShader(type);g.shaderSource(shader,src);g.compileShader(shader);g.attachShader(prog,shader)
 }
 g.linkProgram(prog)
 if(!g.getProgramParameter(prog,g.LINK_STATUS))return
 g.useProgram(prog)
 g.bindBuffer(g.ARRAY_BUFFER,g.createBuffer())
 g.bufferData(g.ARRAY_BUFFER,new Float32Array([-1,-1,3,-1,-1,3]),g.STATIC_DRAW)
 const p=g.getAttribLocation(prog,'p'),t=g.getUniformLocation(prog,'t')
 g.enableVertexAttribArray(p);g.vertexAttribPointer(p,2,g.FLOAT,false,0,0)
 let visible=false,last=0,frame=0
 function render(now){
   frame=0
   if(!visible||document.hidden||still)return
   if(now-last>48){
     last=now;g.uniform1f(t,now*.00074);g.drawArrays(g.TRIANGLES,0,3)
   }
   schedule()
 }
 function schedule(){if(!frame&&visible&&!document.hidden&&!still)frame=requestAnimationFrame(render)}
 $('.sea').append(floor)
 new IntersectionObserver(([entry])=>{visible=entry.isIntersecting;schedule()}).observe(floor)
 pause.addEventListener('click',schedule)
 reduce.addEventListener('change',schedule)
 document.addEventListener('visibilitychange',schedule)
}
const lazySand=new IntersectionObserver(([entry])=>{
 if(entry.isIntersecting){lazySand.disconnect();seabed()}
},{rootMargin:'500px'})
lazySand.observe($('#download'))
let frame=0
window.addEventListener('scroll',()=>{
 if(still||frame)return
 frame=requestAnimationFrame(()=>{
   const depth=scrollY/(document.documentElement.scrollHeight-innerHeight)
   $('.sea .life').style.setProperty('--shift',Math.round(40*Math.sin(depth*16))+'px')
   frame=0
 })
},{passive:true})
