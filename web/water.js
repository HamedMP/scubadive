// Local ambience has no connection to the capture graph.
const button = document.querySelector("#water");
let sound;
function stop() {
  const turn = sound;
  if (!turn) return;
  sound = undefined;
  clearTimeout(turn.timer);
  button.setAttribute("aria-pressed","false");
  button.title="Play water sounds";
  turn.master.gain.cancelScheduledValues(turn.ctx.currentTime);
  turn.master.gain.setTargetAtTime(0,turn.ctx.currentTime,.045);
  setTimeout(()=>turn.ctx.close().catch(()=>{}),300);
}
async function start() {
  const ctx = new AudioContext();
  const master = ctx.createGain();
  const turn = sound = {ctx,master};
  master.gain.value=0;
  master.connect(ctx.destination);
  await ctx.resume();
  if(sound!==turn) return;
  button.setAttribute("aria-pressed","true");
  button.title="Mute water sounds";
  // Different rates and cutoff cycles keep the stereo swells out of phase.
  for(const [hz,rate,pan,volume] of [[180,.084,-.5,.65],[265,.063,.52,.45],[790,.135,0,.085]]){
    const source=ctx.createBufferSource();
    source.buffer=ctx.createBuffer(1,ctx.sampleRate*3,ctx.sampleRate);
    const noise=source.buffer.getChannelData(0);
    for(let i=0;i<noise.length;i++)noise[i]=Math.random()*2-1;
    source.loop=true;
    const wave=ctx.createBiquadFilter(),low=ctx.createBiquadFilter();
    wave.type="lowpass";wave.frequency.value=hz;
    low.type="highpass";low.frequency.value=55;
    const lfo=ctx.createOscillator(),swing=ctx.createGain(),level=ctx.createGain(),stereo=ctx.createStereoPanner();
    lfo.frequency.value=rate;swing.gain.value=hz*.45;
    lfo.connect(swing).connect(wave.frequency);
    stereo.pan.value=pan;level.gain.value=volume;
    source.connect(low).connect(wave).connect(level).connect(stereo).connect(master);
    lfo.start();source.start();
  }
  master.gain.setTargetAtTime(.42,ctx.currentTime,.36);
  function bubbles(){
    if(sound!==turn)return;
    const start=ctx.currentTime;
    const pan=Math.random()*1.5-.75;
    for(let i=0;i<2+Math.random()*5;i++){
      const tone=ctx.createOscillator(),gain=ctx.createGain(),stereo=ctx.createStereoPanner();
      const t=start+Math.random()*.55, hz=320+Math.random()*620;
      tone.frequency.setValueAtTime(hz,t);
      tone.frequency.exponentialRampToValueAtTime(hz*1.36,t+.095);
      gain.gain.setValueAtTime(0,t);
      gain.gain.linearRampToValueAtTime(.012+Math.random()*.02,t+.006);
      gain.gain.exponentialRampToValueAtTime(.00001,t+.135);
      stereo.pan.value=pan;
      tone.connect(gain).connect(stereo).connect(master);
      tone.start(t);tone.stop(t+.14);
    }
    turn.timer=setTimeout(bubbles,2400+Math.random()*4900);
  }
  bubbles();
}
button.onclick=()=>sound?stop():start().catch(stop);
document.addEventListener("visibilitychange",()=>{if(document.hidden)stop()});
window.addEventListener("pagehide",stop);
window.addEventListener("quiet",stop);
