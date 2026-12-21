// All sound is synthesized in this tab after a user gesture.
(() => {
  const button = document.querySelector('#water')
  const mute = document.querySelector('.silence')
  let offscreen = false
  new IntersectionObserver(([entry]) => {
    offscreen = !entry.isIntersecting
    mute.hidden = !offscreen || !sound
  }).observe(button)
  mute.onclick = stop
  const surface = document.querySelector('.surface')
  const clamp = x => Math.max(0, Math.min(1, x))
  const smooth = x => x * x * (3 - 2 * x)
  let sound, progress = 0, cameraActive = false

  function stop() {
    const turn = sound
    if (!turn) return
    mute.hidden = true
    sound = undefined
    clearTimeout(turn.timer)
    button.setAttribute('aria-pressed', 'false')
    button.title = 'Play water sounds'
    const {ctx, master} = turn
    master.gain.cancelScheduledValues(ctx.currentTime)
    master.gain.setTargetAtTime(0, ctx.currentTime, .036)
    setTimeout(() => ctx.close().catch(() => {}), 250)
  }

  async function start() {
    const ctx = new AudioContext()
    const master = ctx.createGain()
    const turn = sound = {ctx, master}
    master.gain.value = 0
    master.connect(ctx.destination)
    await ctx.resume()
    if (sound !== turn) return

    const level = (bus, volume) => {
      const node = ctx.createGain()
      node.gain.value = volume
      node.connect(bus)
      return node
    }
    const sky = level(master, 0), deep = level(master, 0)
    const noise = ctx.createBuffer(1, ctx.sampleRate * 5, ctx.sampleRate)
    const samples = noise.getChannelData(0)
    for (let i=0; i<samples.length; ++i) samples[i] = Math.random() * 2 - 1
    const pan = value => {
      const node = ctx.createStereoPanner()
      node.pan.value = value
      return node
    }
    // Offset each loop independently. Modulate both cutoff and wave intensity.
    function wash(bus, low, high, rate, side, volume) {
      const source = ctx.createBufferSource()
      source.buffer = noise
      source.loop = true
      const hp = ctx.createBiquadFilter(), lp = ctx.createBiquadFilter()
      hp.type = 'highpass'
      hp.frequency.value = low
      lp.frequency.value = high
      lp.Q.value = -.5
      const gain = level(bus, volume)
      source.connect(hp).connect(lp).connect(pan(side)).connect(gain)
      if (rate) {
        const lfo = ctx.createOscillator()
        lfo.frequency.value = rate
        lfo.connect(level(lp.frequency, high * .35))
        lfo.connect(level(gain.gain, volume * .37))
        lfo.start()
      }
      source.start(0, Math.random() * noise.duration)
      return gain.gain
    }
    wash(sky, 65, 390, .081, -.65, .42)
    wash(sky, 90, 490, .103, .6, .35)
    wash(sky, 620, 3400, .159, .24, .047)
    wash(sky, 510, 2100, .227, -.42, .067)
    wash(deep, 36, 165, .047, -.5, .31)
    wash(deep, 50, 230, .073, .5, .23)

    function envelope(gain, t, attack, release, strength) {
      gain.setValueAtTime(0, t)
      gain.linearRampToValueAtTime(strength, t + attack)
      gain.exponentialRampToValueAtTime(.00001, t + attack + release)
    }
    function bubbles(bus, t, side, count, duration, amount) {
      const stereo = pan(side)
      stereo.connect(bus)
      for (let i=0; i<count; i++) {
        const tone = ctx.createOscillator(), gain = level(stereo, 0)
        const at = t + Math.random() * duration
        const hz = 230 + Math.random() ** 2 * 930
        tone.frequency.setValueAtTime(hz, at)
        tone.frequency.exponentialRampToValueAtTime(hz * 1.48, at + .095)
        envelope(gain.gain, at, .004, .12, amount * (.4 + Math.random() * .6))
        tone.connect(gain)
        tone.start(at)
        tone.stop(at + .13)
      }
    }

    const breath = wash(deep, 270, 1600, 0, -.1, 0)
    const exhale = wash(deep, 105, 650, 0, .08, 0)
    function breathe() {
      if (sound !== turn) return
      const t = ctx.currentTime
      envelope(breath, t, 1.13, 1.52, .083)
      envelope(exhale, t + 2.15, .41, 2.45, .115)
      bubbles(deep, t + 2.35, Math.random() * .6 - .3, 18, 1.6, .014)
      turn.timer = setTimeout(breathe, 5600 + Math.random() * 1300)
    }
    const spray = pan(0)
    spray.connect(master)
    const foam = wash(spray, 400, 4900, 0, 0, 0)
    const surge = wash(spray, 76, 630, 0, 0, 0)
    let last = -1
    turn.splash = (x, strength) => {
      const t = ctx.currentTime
      if (t - last < .09) return
      last = t
      spray.pan.setTargetAtTime(x * 1.6 - .8, t, .01)
      foam.cancelScheduledValues(t)
      surge.cancelScheduledValues(t)
      envelope(surge, t, .028, .87, .64 * strength)
      envelope(foam, t, .063, 1.22, .21 * strength)
      bubbles(master, t + .052, x - .5, 14, .42, .033 * strength)
    }
    let submerged
    turn.mix = depth => {
      const t = ctx.currentTime
      const fraction = smooth(clamp((depth - .29) / .48))
      if (submerged === false && depth >= .59) turn.splash(.5, .87)
      if (submerged === undefined || depth >= .59 || depth < .36) submerged = depth >= .59
      sky.gain.setTargetAtTime(Math.cos(fraction * Math.PI / 2), t, .105)
      deep.gain.setTargetAtTime(Math.sin(fraction * Math.PI / 2), t, .16)
    }
    turn.mix(progress)
    breathe()
    master.gain.setTargetAtTime(.39, ctx.currentTime, .32)
    button.setAttribute('aria-pressed', 'true')
    mute.hidden = !offscreen
    button.title = 'Mute water sounds'
  }

  function update(value) {
    if (progress === value) return
    progress = value
    sound?.mix?.(progress)
  }
  window.addEventListener('lagoondepth', ({detail}) => {
    cameraActive = true
    update(detail.progress)
  })
  // Static fallback when WebGL is unavailable.
  const fallback = () => {
    if (!cameraActive) update(smooth(clamp(scrollY / (surface.clientHeight * .84))))
  }
  fallback()
  window.addEventListener('scroll', fallback, {passive:true})
  window.addEventListener('lagoonsplash', ({detail}) => sound?.splash?.(detail.x, detail.strength))
  button.onclick = () => sound ? stop() : start().catch(stop)
  document.addEventListener('visibilitychange', () => { if (document.hidden) stop() })
  window.addEventListener('pagehide', stop)
  window.addEventListener('quiet', stop)
})()
