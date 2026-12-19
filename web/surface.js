// A camera-height grid follows the large waves. Smaller wind ripples and
// cloud noise share one repeating, mipmapped texture.
function spectrum() {
  const size = 256, data = new Uint8ClampedArray(size * size * 4);
  const x = new Float32Array(size * size), z = new Float32Array(size * size);
  const sine = Float32Array.from({ length: size }, (_, i) => Math.sin(2 * Math.PI * i / size));
  let seed = 79813;
  function random() {
    seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
    return seed / 4294967296;
  }
  for (let i = 0; i < 48; i++) {
    const angle = (random() - 0.47) * 2.45;
    const k = 6 * 8 ** random();
    const a = Math.round(k * Math.sin(angle)), b = Math.round(k * Math.cos(angle));
    const offset = Math.floor(random() * size);
    for (let row = 0, j = 0; row < size; row++) {
      let phase = offset + b * row;
      for (let col = 0; col < size; col++, j++, phase += a) {
        const slope = sine[phase & 255] / k;
        x[j] += slope * a;
        z[j] += slope * b;
      }
    }
  }
  for (let j = 0; j < x.length; j++) {
    data[j * 4] = 128 + 12 * x[j];
    data[j * 4 + 1] = 128 + 12 * z[j];
    data[j * 4 + 2] = random() * 255;
    data[j * 4 + 3] = random() * 255;
  }
  return new Uint8Array(data.buffer);
}

function grid() {
  const cols = 256, rows = 160;
  // Reserve the first three vertices for the full-screen sky triangle.
  const vertices = new Float32Array((rows + 1) * (cols + 1) * 2 + 6);
  vertices.set([-1,-1, 3,-1, -1,3]);
  const indices = new Uint16Array(rows * cols * 6);
  let index = 0;
  // Draw rows back-to-front, avoiding a depth buffer.
  for (let j = 0, i = 3; j <= rows; j++) {
    for (let k = 0; k <= cols; k++, i++) {
      vertices[2 * i] = 2 * k / cols - 1;
      vertices[2 * i + 1] = 1 - j / rows;
      if (j === rows || k === cols) continue;
      const next = i + cols + 1;
      indices[index++] = i;
      indices[index++] = i + 1;
      indices[index++] = next;
      indices[index++] = next;
      indices[index++] = i + 1;
      indices[index++] = next + 1;
    }
  }
  return { vertices, indices };
}

const vertex = `
precision highp float;
uniform float time;
uniform vec2 res;
uniform bool sky;
uniform float eye;
attribute vec2 uv;
varying vec3 world;
varying vec3 slope;

// Deep-water dispersion. Horizontal displacement sharpens crests and
// stretches troughs. Fade out each band before the mesh undersamples it.
void swell(vec2 p, vec2 k, float amplitude, float phase, inout vec3 pos) {
  float freq = length(k);
  float t = dot(p,k) + time * sqrt(9.81*freq) + phase;
  float a = amplitude * (1.-smoothstep(52.,136.,freq*p.y));
  float rise = a*sin(t);
  float run = a*cos(t);
  pos.y += rise;
  pos.xz += .72*run*k/freq;
  slope.xy -= run*k;
  slope.z += .72*freq*rise;
}

void main() {
  if (sky) {
    gl_Position = vec4(uv,0.,1.);
    return;
  }
  float aspect = res.x/res.y;
  float lens = max(.96,.54*aspect);
  float z = lens*.94 / pow(1.-.982*uv.y,1.7);
  vec2 p = vec2(uv.x*(z*aspect*.53/lens + .42),z);
  vec3 pos = vec3(p.x,-eye,p.y);
  slope = vec3(0.);
  swell(p,vec2( .29, .72),.141,.82,pos);
  swell(p,vec2(-.52,1.08),.091,3.54,pos);
  swell(p,vec2(1.11,1.23),.064,4.76,pos);
  swell(p,vec2(-.75,2.24),.043,.31,pos);
  swell(p,vec2(1.08,3.25),.036,2.73,pos);
  swell(p,vec2(-2.87,3.66),.022,1.25,pos);
  swell(p,vec2(3.12,5.69),.014,5.81,pos);
  swell(p,vec2(-.43,8.35),.009,3.98,pos);
  world = pos;
  gl_Position = vec4(2.*lens*pos.x/aspect,.16*pos.z + 2.*lens*pos.y,
                     pos.z - .5,pos.z);
}`;

const fragment = `
precision highp float;
uniform sampler2D field;
uniform vec2 res;
uniform float time;
uniform bool sky;
uniform float eye;
varying vec3 world;
varying vec3 slope;

float noise(vec2 p) {
  vec2 f = fract(p);
  return texture2D(field,(floor(p) + f*f*(3.-2.*f)+.5)/256.).b;
}

float cirrus(vec2 p) {
  float n = .52*noise(p);
  const mat2 rotation = mat2(1.72,1.03,-1.03,1.72);
  for(int i=0;i<5;i++){
    p = rotation*p + 9.1;
    n += (.26*exp2(-float(i)))*noise(p);
  }
  return n;
}

vec3 atmosphere(vec3 d, float sun) {
  vec3 zenith = vec3(.015,.31,.72);
  vec3 horizon = vec3(.66,.83,.965);
  vec3 air = mix(zenith,horizon,exp(-max(0.,d.y)*6.));
  return air + vec3(1.,.86,.57)*(.135*pow(sun,9.)+.36*pow(sun,85.));
}

void main() {
  vec2 uv = gl_FragCoord.xy/res;
  float aspect = res.x/res.y;
  float lens = max(.96,.54*aspect);
  vec3 sun = normalize(vec3(.26*aspect,.225,lens));
  vec3 d = normalize(vec3((uv.x-.5)*aspect,uv.y-.58,lens));
  vec3 color;
  if (sky) {
    float facing = max(dot(d,sun),0.);
    color = atmosphere(d,facing);
    if (d.y > .001) {
      vec2 p = d.xz / (d.y + .035);
      p.x += time*.003;
      float cloud = cirrus(p*vec2(.65,1.54));
      float streak = cirrus(p*vec2(2.2,5.6) + cloud*1.52);
      float opacity = smoothstep(.44,.78,cloud+.21*(streak-.5));
      color = mix(color, vec3(.98,.985,1.) + .155*pow(facing,14.),
                  opacity*smoothstep(.0,.075,d.y)*.77);
      float r = length(d-sun);
      color += vec3(1.,.89,.63)*(.65*exp(-23.*r)+1.4*exp(-110.*r));
      color += 4.*(1.-smoothstep(.013,.016,r));
    }
  } else {
    vec2 p = world.xz;
    float dist = length(world);
    vec2 wind = time*vec2(.049,.154);
    vec2 a = texture2D(field,p*.21+wind*.81).rg-.5;
    vec2 b = texture2D(field,p*.49-wind*vec2(.7,-1.3)+.014*a).rg-.5;
    vec2 c = texture2D(field,p*1.38+wind*2.15+.018*b).rg-.5;
    vec2 ripples = .46*a+.36*b+.30*c;
    float crest = slope.z;
    vec2 gradient = slope.xy / max(.43,1.-crest) + ripples*(1.+.45*crest);
    vec3 n = normalize(vec3(gradient.x,1.,gradient.y));
    vec3 reflection = reflect(d,n);
    float facing = max(dot(reflection,sun),0.);
    float view = clamp(-dot(n,d),0.,1.);
    float fresnel = .021+.979*pow(1.-view,5.);
    // The pixel footprint grows at the horizon. Blend unresolved glints
    // into the ocean's average reflectance instead of a perfect mirror.
    float distant = smoothstep(7.,65.,dist);
    fresnel = mix(fresnel,.23,distant*.88);
    float backlight = smoothstep(-.15,.42,world.y+eye+.22*crest)*max(dot(d.xz,sun.xz),0.);
    vec3 body = vec3(.001,.025,.048)+vec3(.001,.273,.242)*backlight;
    body += vec3(0.,.059,.063)*max(0.,dot(n,sun));
    vec3 skyLight = atmosphere(reflection,facing);
    skyLight = mix(skyLight, vec3(.08,.27,.39), .54*distant);
    color = mix(body,skyLight*vec3(.76,.97,1.),fresnel*.82);
    vec3 scatter = vec3(.005,.12,.116) * smoothstep(.08,.38,world.y+eye+.27*crest);
    color += scatter*exp(-.12*dist);
    float halfAngle = max(0.,dot(n,normalize(sun-d)));
    float glitter = pow(halfAngle,mix(1100.,95.,distant))*mix(25.,.11,distant)
                   + pow(halfAngle,175.)*.34;
    color += vec3(1.,.91,.73)*glitter*(.3+fresnel);
    float glintPath = exp(-65.*pow(abs(d.x-sun.x),2.));
    vec2 bands = vec2(p.x * 64./(p.y+18.),p.y*2.7+time*1.6);
    float chop = .6*noise(bands)+.4*noise(bands*2.7);
    vec3 farSea = vec3(.024,.215,.305) * (.49+chop);
    farSea += vec3(.21,.32,.4)*smoothstep(.48,.79,chop);
    farSea += vec3(1.,.88,.67)*glintPath*(.15+1.7*smoothstep(.57,.84,chop));
    color = mix(color,farSea,smoothstep(8.,34.,dist));
    color = mix(color,vec3(.55,.79,.9),1.-exp(-.004*dist));
  }
  gl_FragColor = vec4(pow(max(color,vec3(0.)),vec3(.55)),1.);
}`;

export function startSurface(canvas) {
  const gl = canvas.getContext("webgl", {
    alpha: false, antialias: false, depth: false, powerPreference: "low-power"
  });
  if (!gl) return null;
  let program, buffer, elements, texture, time, sky, res, count, eyeLocation;
  let height = 1.15;
  function build() {
    program = gl.createProgram();
    function attach(type, source) {
      const shader = gl.createShader(type);
      gl.shaderSource(shader, source);
      gl.compileShader(shader);
      gl.attachShader(program, shader);
      gl.deleteShader(shader);
    }
    attach(gl.VERTEX_SHADER, vertex);
    attach(gl.FRAGMENT_SHADER, fragment);
    gl.linkProgram(program);
    if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
      gl.deleteProgram(program);
      return false;
    }
    gl.useProgram(program);
    const mesh = grid();
    buffer = gl.createBuffer();
    gl.bindBuffer(gl.ARRAY_BUFFER, buffer);
    gl.bufferData(gl.ARRAY_BUFFER, mesh.vertices, gl.STATIC_DRAW);
    const uv = gl.getAttribLocation(program, "uv");
    gl.enableVertexAttribArray(uv);
    gl.vertexAttribPointer(uv, 2, gl.FLOAT, false, 0, 0);
    elements = gl.createBuffer();
    gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, elements);
    count = mesh.indices.length;
    gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, mesh.indices, gl.STATIC_DRAW);
    texture = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, texture);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, 256, 256, 0, gl.RGBA, gl.UNSIGNED_BYTE, spectrum());
    gl.generateMipmap(gl.TEXTURE_2D);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR);
    res = gl.getUniformLocation(program, "res");
    sky = gl.getUniformLocation(program, "sky");
    time = gl.getUniformLocation(program, "time");
    eyeLocation = gl.getUniformLocation(program, "eye");
    return true;
  }
  if (!build()) return null;

  const doc = canvas.ownerDocument, view = doc.defaultView;
  const reduced = view.matchMedia("(prefers-reduced-motion: reduce)");
  const controller = new AbortController();
  const options = { signal: controller.signal };
  let paused = reduced.matches, disposed = false, lost = false, frame = 0, last = 0, elapsed = 0;
  function draw() {
    gl.uniform1f(time, elapsed);
    gl.uniform1f(eyeLocation, height);
    gl.uniform1i(sky, 1);
    // The sea covers everything below this line, including tilted troughs.
    gl.enable(gl.SCISSOR_TEST);
    const edge = Math.floor(gl.drawingBufferHeight * .57);
    gl.scissor(0, edge, gl.drawingBufferWidth, gl.drawingBufferHeight - edge);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
    gl.disable(gl.SCISSOR_TEST);
    gl.uniform1i(sky, 0);
    gl.drawElements(gl.TRIANGLES, count, gl.UNSIGNED_SHORT, 0);
  }
  function tick(now) {
    frame = view.requestAnimationFrame(tick);
    if (now - last < 1000 / 31) return;
    elapsed += Math.min(.09, (now-last) / 1000);
    last = now;
    draw();
  }
  function refresh() {
    view.cancelAnimationFrame(frame);
    if (disposed || lost || doc.hidden) return;
    const w = canvas.clientWidth || view.innerWidth;
    const h = canvas.clientHeight || view.innerHeight;
    const scale = Math.min(view.devicePixelRatio || 1, 2, Math.sqrt(1100000 / (w*h)));
    const width = Math.max(1, Math.round(w * scale)), height = Math.max(1, Math.round(h * scale));
    if (canvas.width !== width || canvas.height !== height) {
      canvas.width = width;
      canvas.height = height;
    }
    gl.viewport(0,0,width,height);
    gl.uniform2f(res,width,height);
    draw();
    last = view.performance.now();
    if (!paused) frame = view.requestAnimationFrame(tick);
  }
  view.addEventListener("resize", refresh, options);
  doc.addEventListener("visibilitychange", refresh, options);

  canvas.addEventListener("webglcontextlost", event => {
    event.preventDefault();
    lost = true;
    view.cancelAnimationFrame(frame);
  }, options);
  canvas.addEventListener("webglcontextrestored", () => {
    lost = !build();
    refresh();
  }, options);
  refresh();
  return {
    // Lower the camera toward the water while scrolling. The projected grid
    // still covers the bottom of the frame down to about 0.6.
    setEye(value) {
      const next = Math.max(.65, Math.min(1.15, value));
      if (Math.abs(next - height) < .002 || disposed || lost) return;
      height = next;
      if (paused) draw();
    },
    setPaused(value) {
      if (paused === value || disposed) return;
      paused = value;
      refresh();
    },
    dispose() {
      if (disposed) return;
      disposed = true;
      controller.abort();
      view.cancelAnimationFrame(frame);
      gl.useProgram(null);
      gl.deleteTexture(texture);
      gl.deleteBuffer(buffer);
      gl.deleteBuffer(elements);
      gl.deleteProgram(program);
    }
  };
}
