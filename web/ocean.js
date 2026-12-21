// Tileable swell heights, surface slopes and suspended specks share one texture.
// Precompute the expensive noise once instead of per pixel per animation frame.
function swell() {
  const size = 256;
  const h = new Float32Array(size * size);
  const bytes = new Uint8ClampedArray(h.length * 4);
  let seed = 937;
  const random = () => (seed = Math.imul(seed, 1664525) + 1013904223 >>> 0) / 4294967296;
  const fade = t => t * t * (3 - 2 * t);
  const mix = (a, b, t) => a + (b - a) * t;
  for (let n = 4, scale = 0.63; n <= 128; n *= 2, scale *= 0.54) {
    const grid = Float32Array.from({ length: n * n }, random);
    const at = (x, y) => grid[(x % n) + (y % n) * n];
    for (let i = 0; i < h.length; i++) {
      const x = (i % size) * n / size, y = Math.floor(i / size) * n / size;
      const a = Math.floor(x), b = Math.floor(y);
      const u = fade(x - a), v = fade(y - b);
      h[i] += scale * (mix(mix(at(a, b), at(a + 1, b), u),
        mix(at(a, b + 1), at(a + 1, b + 1), u), v) - 0.5);
    }
  }
  for (let i = 0; i < h.length; i++) {
    const row = i & 0xff00;
    bytes[4 * i] = 128 + h[i] * 370;
    bytes[4 * i + 1] = 128 + 1600 * (h[row | ((i + 1) & 255)] - h[row | ((i - 1) & 255)]);
    bytes[4 * i + 2] = 128 + 1600 * (h[(i + 256) & 65535] - h[(i - 256) & 65535]);
    bytes[4 * i + 3] = random() > 0.998 ? random() * 255 : 0;
  }
  return bytes;
}

const fragment = `
precision highp float;
uniform sampler2D sea;
uniform float time;
uniform vec2 res;

void main() {
  vec2 uv = gl_FragCoord.xy / res;
  float y = 1.0 - uv.y;
  vec2 p = vec2((uv.x - .33) * res.x / res.y, y - .14);
  float r = length(p);
  vec2 flow = vec2(time * .009, time * .004);
  float cloud = texture2D(sea, p*.39 + flow*.25).r;
  float haze = exp(-2.2 * y - 1.05 * abs(p.x));
  vec3 water = vec3(.002,.022,.069) + haze * vec3(.012,.54,.67) * (.79 + .4*cloud);

  // Perspective intersection with the underside of wind-driven waves.
  float horizon = .405 - .085*p.x*p.x;
  vec2 coord = vec2(p.x,.92) * .27 / max(.035, horizon - y);
  vec3 swell = texture2D(sea, coord * vec2(.37,.63) + flow).rgb - .5;
  coord += .072*swell.gb + .035*swell.r;
  vec3 ripples = texture2D(sea, coord * vec2(.83,1.27) - flow.yx*1.35).rgb - .5;
  mat2 rot = mat2(.8,.6,-.6,.8);
  vec3 fine = texture2D(sea, rot*coord*2.7 + flow*2.).rgb - .5;
  vec2 slope = .73*swell.gb + .53*ripples.gb + .31*(fine.gb*rot);
  float mask = 1. - smoothstep(.16, horizon + .035, y + .064*swell.r);
  float window = .24 - y - .2*p.x*p.x + .42*slope.y + .1*swell.r;
  float transmission = smoothstep(-.06,.08,window);
  vec2 bend = p + slope*vec2(.73,.38);
  float glint = exp(-48.*dot(bend,bend));
  float reflection = smoothstep(.06,.3,slope.y + .23*ripples.r);
  vec3 surface = vec3(.002,.065,.139) + vec3(.005,.36,.38)*(.45+swell.r+.42*ripples.r);
  surface += vec3(.045,.47,.44)*transmission*(.52+.75*cloud);
  surface += vec3(.18,.37,.31)*reflection + vec3(1.,.98,.8)*glint*1.43;
  water = mix(water,surface,mask);

  // Project turbulence into a fan. Separate broad and sharp shafts soften
  // with depth as if scattered by progressively more suspended material.
  float ray = (p.x + .047) / (.21 + y);
  vec2 beam = vec2(ray, time*.012);
  float wide = texture2D(sea, beam*vec2(.47,.8) + .41).r;
  float mid = texture2D(sea, beam*vec2(1.48,-1.2) + .067*wide).r;
  float thin = texture2D(sea, beam*vec2(4.4,1.7) + .053*mid).r;
  float shafts = pow(max(.0,.57*wide+.31*mid+.19*thin), 3.);
  shafts *= exp(-1.25*ray*ray - 2.8*y) * smoothstep(.07,.31,y);
  water += vec3(.27,1.26,1.42)*shafts*2.75;
  float glow = exp(-5.4*r);
  water += vec3(.19,.62,.56)*glow + vec3(1.,.91,.73)*exp(-17.*r)*1.8;
  water += vec3(1.,1.,.98)*exp(-53.*r)*4.;

  float dust = texture2D(sea, p*1.55 + flow.yx*.37).a;
  dust += .38*texture2D(sea, p*.57 - flow*.24).a;
  water += vec3(.56,.91,1.)*dust*(.2+1.6*haze);
  water *= 1. - .44*smoothstep(.33,1.13,length(vec2(p.x*.71,y)));
  gl_FragColor = vec4(water,1.);
}`;

function ocean(canvas) {
  const gl = canvas.getContext("webgl", { alpha: false, antialias: false, depth: false, powerPreference: "low-power" });
  if (!gl) return;
  const program = gl.createProgram();
  function attach(type, source) {
    const shader = gl.createShader(type);
    gl.shaderSource(shader, source);
    gl.compileShader(shader);
    gl.attachShader(program, shader);
    gl.deleteShader(shader);
  }
  attach(gl.VERTEX_SHADER, "attribute vec2 pos; void main(){ gl_Position=vec4(pos,0.,1.); }");
  attach(gl.FRAGMENT_SHADER, fragment);
  gl.linkProgram(program);
  if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
    canvas.hidden = true;
    return;
  }
  gl.useProgram(program);
  const pos = gl.getAttribLocation(program, "pos");
  gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
  gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1,-1, 3,-1, -1,3]), gl.STATIC_DRAW);
  gl.enableVertexAttribArray(pos);
  gl.vertexAttribPointer(pos, 2, gl.FLOAT, false, 0, 0);
  gl.bindTexture(gl.TEXTURE_2D, gl.createTexture());
  gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, 256, 256, 0, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array(swell().buffer));
  gl.generateMipmap(gl.TEXTURE_2D);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR);
  const time = gl.getUniformLocation(program, "time");
  const res = gl.getUniformLocation(program, "res");
  const reduced = matchMedia("(prefers-reduced-motion: reduce)");
  let frame, last = 0, clock = 0;
  function paint(now) {
    if (document.body.classList.contains("site") || document.hidden || gl.isContextLost() || document.body.classList.contains("above")) return;
    if (!document.body.classList.contains("paused")) frame = requestAnimationFrame(paint);
    if (last && now - last < 1000 / 31) return;
    clock += last ? Math.min(.1, (now - last) / 1000) : 0;
    last = now;
    gl.uniform1f(time, clock);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
  }
  function resize() {
    cancelAnimationFrame(frame);
    const w = canvas.clientWidth || innerWidth, h = canvas.clientHeight || innerHeight;
    const ratio = Math.min(devicePixelRatio, 2, Math.sqrt(1400000 / (w*h)));
    canvas.width = Math.round(w * ratio);
    canvas.height = Math.round(h * ratio);
    gl.viewport(0, 0, canvas.width, canvas.height);
    gl.uniform2f(res, canvas.width, canvas.height);
    last = 0;
    paint(performance.now());
  }
  const controller = new AbortController();
  const options = { signal: controller.signal };
  window.addEventListener("oceanchange",resize,options);
  window.addEventListener("depthchange",resize,options);
  window.addEventListener("resize", resize, options);
  reduced.addEventListener("change", resize, options);
  document.addEventListener("visibilitychange", resize, options);
  canvas.addEventListener("webglcontextlost", event => {
    event.preventDefault();
    controller.abort();
    cancelAnimationFrame(frame);
    canvas.addEventListener("webglcontextrestored", () => ocean(canvas), { once: true });
  }, options);
  resize();
}

const canvas = document.getElementById("ocean");
if (canvas && !document.body.classList.contains("site")) ocean(canvas);

export {};
