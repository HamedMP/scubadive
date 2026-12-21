// The same clock drives the sea, the hulls and the spray. Sailcloth is shaded
// once, then sampled in narrow strips for broken reflections.
function vessel(motor) {
  const tile=document.createElement('canvas')
  tile.width=272; tile.height=300
  const g=tile.getContext('2d')
  g.translate(136,294)
  g.scale(2,2)
  function shape(path,color,stroke,width=1) {
    const p=new Path2D(path)
    if(color){g.fillStyle=color;g.fill(p)}
    if(stroke){g.strokeStyle=stroke;g.lineWidth=width;g.stroke(p)}
  }
  const shade=(x,w,...colors)=>{
    const gradient=g.createLinearGradient(x,0,x+w,0)
    colors.forEach((c,i)=>gradient.addColorStop(i/(colors.length-1),c))
    return gradient
  }
  const rig='#45617a'
  if(!motor){
    shape('M-51 -9 L4 -137 L54 -9 M4 -137 L4 -8 M-49 -24 L6 -20',null,rig,1)
    shape('M1 -132 Q-26 -97 -47 -26 L1 -23Z',shade(-46,48,'#ffc980','#fff5d5','#faf8ec','#c0d0d6'),'#cc9b62',.62)
    shape('M9 -124 Q44 -63 47 -18 Q33 -17 9 -15Z',shade(9,39,'#9bbed0','#f7f6e8','#fffff6','#efdfbc'),'#9bb2b4',.55)
    shape('M-43 -38 L1 -35 L1 -31 L-45 -34Z','#ff8353')
    shape('M-40 -46 L1 -43 M-31 -66 L1 -64 M-20 -89 L1 -87 M10 -81 L29 -82 M9 -56 L39 -59 M9 -32 L44 -36',null,'#719bb23b',.8)
    shape('M4 -136 L-15 -131 L4 -127 Z','#fa6644')
    shape('M-26 -10 L-17 -17 L1 -17 L18 -9Z','#fcf7e9')
    shape('M-23 -11 L-17 -15 L-3 -15 L1 -11Z','#365575')
  }else{
    shape('M-44 -12 L-38 -19 L-27 -20 L-17 -30 L11 -30 L33 -14 L50 -13Z','#fffaf0')
    shape('M-29 -19 L-17 -28 L8 -28 L24 -18Z','#284967')
    shape('M-15 -28 L-19 -19 M2 -28 L4 -19 M-16 -31 L-20 -40',null,'white',2)
    shape('M-22 -32 L-4 -46 L5 -45 L16 -31 Z','#fff')
    shape('M-15 -35 L-6 -44 L2 -44 L10 -35Z',rig)
    shape('M-25 -45 L8 -46 M-5 -54 L-6 -46',null,'white',2)
  }
  shape('M-57 -12 Q-12 -7 59 -14 L48 -2 Q12 4 -51 -1 Z',shade(-56,110,'#809aaf','#e8f4ed','#fff','#dde5de'))
  shape('M-56 -10 Q-22 -6 56 -12 L51 -6 Q10 -2 -54 -4Z','#173f62')
  shape('M-53 -3 Q-19 0 49 -5 L45 -1 Q10 2 -51 -1 Z','#38627b')
  return tile
}

export function harbour(surface){
  const overlay=document.createElement('canvas')
  surface.append(overlay)
  overlay.className='harbour ready'
  const c=overlay.getContext('2d')
  const boats=[vessel(false),vessel(true)]
  let width,height,scale
  const bursts=[]
  function resize(){
    const density=Math.min(1.6,devicePixelRatio)
    if(width===surface.clientWidth&&height===surface.clientHeight&&scale===density)return
    width=surface.clientWidth; height=surface.clientHeight
    scale=density
    overlay.width=width*scale;overlay.height=height*scale
    c.scale(scale,scale)
  }
  resize()
  new ResizeObserver(resize).observe(surface)
  function cruise(t,water,x,sz,phase,motor,direction){
    const ship=boats[Number(motor)]
    const y=water+sz*(.093+.026*Math.sin(phase+t*2.7)+.018*Math.sin(phase-t*4.3))
    c.save()
    c.translate(x*width,y)
    c.scale(direction*sz/120,sz/120)
    const fade=width>740?Math.min(1,Math.max(0,(x-.35)/.09)):1
    c.globalAlpha=(motor?.69:.92)*fade
    for(let i=0;i<32;i++){
      const delta=5*i
      const h=Math.sin(t*4+i*43)
      c.fillStyle=i%3?'#fbffffb0':'#07597a96'
      c.fillRect(-54-delta*(motor?1.4:.52)+5*h,h*2+i*.14,(14+8*h)*(1-i/32),1.2)
    }
    c.save()
    c.rotate(.029*Math.sin(phase+t*2.83))
    c.drawImage(ship,-68,-147,136,150)
    c.restore()
    c.globalAlpha=.36*fade
    for(let i=0;i<16;i++){
      const delta=(8+i*.8)*Math.sin(i*18+t*5)
      c.drawImage(ship,0,290-i*12,272,8,-68+delta,1+i*2,136,1.8)
    }
    c.restore()
  }
  function splash(x,y,strength,t){
    if(bursts.length>=4)bursts.shift()
    const drops=Array.from({length:104},()=>{
      const a=Math.random()*Math.PI*2
      const v=75+Math.random()*180
      return {x:v*Math.cos(a),z:.28*v*Math.sin(a),v:60+Math.random()*335,r:.5+Math.random()**3*2.5}
    })
    bursts.push({x,y,strength,t,drops})
  }
  function spray(t,b){
    const age=t-b.t
    c.save()
    c.translate(width*b.x,height*b.y)
    c.scale(b.strength,b.strength)
    for(const d of b.drops){
      if(age>d.v/530)continue
      const x=d.x*age, y=age*(d.z-d.v+530*age)
      const vy=1060*age-d.v
      c.globalAlpha=Math.min(1,age*45,(d.v/530-age)*12)
      c.beginPath()
      c.ellipse(x,y,d.r,d.r+.009*Math.abs(vy),Math.atan2(-d.x,vy),0,2*Math.PI)
      c.fillStyle='#cef7fbcf';c.fill()
      c.strokeStyle='#00567971';c.lineWidth=.6;c.stroke()
      c.fillStyle='white';c.fillRect(x-d.r*.55,y-d.r,d.r,d.r)
    }
    c.restore()
  }
  let previousTop=0,previousHeight=0
  function draw(t,line,depth){
    // Avoid clearing the full retina overlay while only the horizon moves.
    if(previousHeight)c.clearRect(0,previousTop,width,previousHeight)
    previousHeight=0
    const mobile=width<=740
    const scale=Math.min(1.35,Math.max(.68,width/1400))
    const opacity=String(Math.max(0,Math.min(1,(.71-depth)*4)))
    if(overlay.style.opacity!==opacity)overlay.style.opacity=opacity
    if(opacity==="0")return
    previousTop=bursts.length?0:Math.floor(line*height)-115
    previousHeight=bursts.length?height:165
    const drift=(x,rate)=>((x+.15+t*rate)%1.3+1.3)%1.3-.15
    cruise(t,line*height,drift(mobile?.75:.61,.008),scale*60,.8,false,1)
    cruise(t,line*height,drift(mobile?.15:.947,-.022),scale*42,2,true,-1)
    if(!mobile)cruise(t,line*height,drift(.444,-.0048),scale*25,1.5,false,-1)
    while(bursts.length&&t-bursts[0].t>.8)bursts.shift()
    bursts.forEach(b=>spray(t,b))
  }
  return {draw,splash}
}
