// Browsa's orb: Mac/Sources/Views/EmptyOrb.metal and OrbColors.swift, line for line, for a web page. Keep them the same.
const ORB_FRAG = `#version 300 es
precision highp float;
uniform vec2 size; uniform float turn, calm; uniform vec4 seed, form, tone; uniform vec3 ramp[11], next[11]; uniform float pour; out vec4 o;
const float at[11] = float[11](0.,.10,.22,.34,.46,.60,.70,.78,.86,.93,1.);
const float solid[11] = float[11](0.,.30,.80,.95,1.,1.,1.,1.,1.,1.,1.);
float grain(vec2 p){ vec3 q=fract(vec3(p.xyx)*.1031); q+=dot(q,q.yzx+33.33); return fract((q.x+q.y)*q.z); }
float poured=0.;
vec4 paint(int i){ return vec4(mix(ramp[i],next[i],poured),solid[i]); }
vec4 color(float x){ x=clamp(x,0.,1.); int i=0; while(i<9 && x>at[i+1]) i++;
  int n0=max(i-1,0), n1=i, n2=i+1, n3=min(i+2,10);
  vec4 c0=paint(n0), c1=paint(n1), c2=paint(n2), c3=paint(n3);
  float wide=at[i+1]-at[i], t=(x-at[i])/wide, t2=t*t, t3=t2*t;
  vec4 a=(c2-c0)/(at[n2]-at[n0])*wide, b=(c3-c1)/(at[n3]-at[n1])*wide;
  return clamp((2.*t3-3.*t2+1.)*c1+(t3-2.*t2+t)*a+(3.*t2-2.*t3)*c2+(t3-t2)*b,0.,1.); }
vec2 stir(vec2 p, vec2 s){ for(int k=1;k<4;k++){ float i=float(k), way=(k%2==0?-turn:turn)+s.x*i; p+=form.y/i*sin(i*1.35*p.yx+s*(1.+.7*i)+.9*vec2(cos(way),sin(way))); } return p; }
float fold(vec2 w, float angle, vec2 mid, float curl, out float soft){ vec2 d=vec2(cos(angle),sin(angle)), v=w-mid; float along=dot(v,vec2(-d.y,d.x)); soft=mix(.012,.6,smoothstep(-.7,.8,along)); return dot(v,d)+curl*along*along; }
float over(float under, float top, float line, float soft, float pixel){ float sharp=1.-smoothstep(.02,.5,soft); top+=form.z*1.05*exp(-max(line,0.)/.26)*sharp; under*=1.-.8*exp(min(line,0.)/.30)*sharp; soft=max(soft,pixel); return mix(under,top,smoothstep(-soft,soft,line)); }
float height(vec2 p, float pixel){ vec2 w=stir(p,seed.xy)-stir(vec2(0.),seed.xy), u=stir(p*.9,seed.zw)-stir(vec2(0.),seed.zw);
  float a=.5+.5*sin(form.x*(w.x+.55*w.y)+seed.x*3.+.8*sin(turn+seed.y)), b=.5+.5*sin(form.x*1.15*(u.x-.5*u.y)+seed.z*3.+.8*cos(turn)), soft;
  float l1=fold(w*.55+p*.45, seed.w+turn+.5*sin(turn), .16*vec2(cos(seed.z-turn),sin(seed.z-turn)), .45*sin(turn+seed.x), soft);
  float h=over(.10+.72*a,.52+.52*b,l1,soft,pixel); if(tone.z<=0.) return h;
  float l2=fold(u*.55+p*.45, seed.w+2.4-turn, .34*vec2(cos(turn+seed.w+2.),sin(turn+seed.w+2.)), .8+.3*sin(2.*turn), soft);
  float c=1.06-.74*smoothstep(0.,1.1,l2)+.22*sin(form.x*1.3*(u.y+w.x)+seed.y); return mix(h,over(h,c,l2,soft,pixel),tone.z); }
vec2 drift(vec2 p, vec2 s, float time){ for(int k=1;k<4;k++){ float i=float(k); p+=form.y/i*sin(i*1.35*p.yx+s*(1.+.7*i)+vec2(.13,-.11)*time*(.6+.4*i)); } return p; }
float sheet(vec2 p, vec2 s, float time){ vec2 w=drift(p+s,s.yx,time); return .5+.5*sin(form.x*(w.x+.55*w.y)+s.x*3.); }
float simple(vec2 p, float time, float pixel){ vec2 v=drift(p*.8+seed.yz,seed.wx,time)-seed.yz; float angle=seed.x*2.7+seed.w; vec2 d=vec2(cos(angle),sin(angle)); float line=dot(v,d);
  float soft=mix(.012,.6,smoothstep(-.9,.7,dot(v,vec2(-d.y,d.x)))), crest=form.z*exp(min(line,0.)/.24)*(1.-smoothstep(.02,.35,soft)); soft=max(soft,pixel);
  return mix(sheet(p,seed.xy,time)+crest, sheet(p*.9,seed.zw,time), smoothstep(-soft,soft,line)); }
void main(){ vec2 pos=vec2(gl_FragCoord.x,size.y-gl_FragCoord.y); float R=min(size.x,size.y)*.5-1.; vec2 q=(pos-size*.5)/R; float d=length(q), cover=1.-smoothstep(1.-1./R,1.+.5/R,d); if(cover<=0.){ o=vec4(0.); return; }
  float z=sqrt(max(1.-d*d,0.)), wide=.55+.75*z, pixel=2./R*(1./wide+.75*d*d/(max(z,.02)*wide*wide));
  float h=tone.w>.5?height(q/wide,pixel):simple(q/wide,turn*48./6.2831853,pixel);
  h=min(h,1.2)*(1.-calm*(1.-smoothstep(.56,.96,d))); h=mix(h,form.w,pow(1.-z,1.7));
  // Not in the app: a second colour rising through the liquid as pour goes from 0 to 1.
  poured=smoothstep(-.22,.22,q.y+.30*h-1.45+pour*2.9);
  vec4 c=color(mix(tone.x,tone.y,h)); vec3 deep=color(.20).rgb, wall=mix(deep*.16,deep*.75,.75*pow(1.-z,1.4));
  vec3 body=c.rgb*c.a+wall*(1.-c.a)+(grain(pos)-.5)/160.; o=vec4(clamp(body,0.,1.),1.)*cover; }`;
const LAB = {
  of(h) { const v = [1, 3, 5].map((i) => parseInt(h.slice(i, i + 2), 16) / 255).map((c) => c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4);
    const l = Math.cbrt(0.4122214708 * v[0] + 0.5363325363 * v[1] + 0.0514459929 * v[2]), m = Math.cbrt(0.2119034982 * v[0] + 0.6806995451 * v[1] + 0.1073969566 * v[2]), s = Math.cbrt(0.0883024619 * v[0] + 0.2817188376 * v[1] + 0.6299787005 * v[2]);
    return [0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s, 1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s, 0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s]; },
  linear(L0, a, b) { const l = (L0 + 0.3963377774 * a + 0.2158037573 * b) ** 3, m = (L0 - 0.1055613458 * a - 0.0638541728 * b) ** 3, s = (L0 - 0.0894841775 * a - 1.291485548 * b) ** 3;
    return [4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s, -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s, -0.0041960863 * l - 0.7034186147 * m + 1.707614701 * s]; },
  fitted(L0, C, hue) { const lin = (c) => LAB.linear(L0, c * Math.cos(hue), c * Math.sin(hue)), fits = (c) => lin(c).every((v) => v > -0.0005 && v < 1.0005);
    if (!fits(C)) { let lo = 0, hi = C; for (let i = 0; i < 14; i++) { const m = (lo + hi) / 2; fits(m) ? (lo = m) : (hi = m); } C = lo; }
    return lin(C).map((v) => { v = Math.min(1, Math.max(0, v)); return v <= 0.0031308 ? 12.92 * v : 1.055 * v ** (1 / 2.4) - 0.055; }); },
};
// OrbColors.ramp(from:turn:)
const orbRamp = (hex, turn = 0.4) => {
  const [L0, a, b] = LAB.of(hex), C = Math.hypot(a, b), hue = Math.atan2(b, a), far = C < 0.02 ? 0 : Math.abs(turn), shift = far === 0 ? 0 : turn, R = Math.PI / 180, top = 0.97 - 0.06 * far;
  return [...[[0.18, 0.45, 10], [0.36, 0.8, 7], [0.56, 1, 4], [0.8, 1.05, 1]].map(([l, c, h]) => LAB.fitted(L0 * l, C * c, hue - shift * h * R)), [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16) / 255),
    ...[[0.42, 26, 0.95], [0.68, 58, 0.8], [0.86, 86, 0.62], [1, 116, 0.42], [0.92, 150, 0.45], [0.86, 185, 0.5]].map(([climb, h, keep]) => LAB.fitted(L0 + (Math.max(top, L0) - L0) * climb * (1 - 0.35 * far * Math.min(1, C * 6)), C * keep + far * Math.min(0.13, C) * (0.35 + 0.65 * (1 - keep)), hue + shift * h * R))];
};
const mixRamps = (a, b, f) => a.map((c, i) => c.map((v, j) => mix(v, b[i][j], f)));
// The standard icon's own colours (OrbColors' flame).
const FLAME = ["#1a0000", "#4a0300", "#8a0a02", "#d62a02", "#f06a02", "#eeaf03", "#e2d808", "#8ed81c", "#22c05a", "#2cb4c8", "#e8b8c4"].map((h) => [1, 3, 5].map((i) => parseInt(h.slice(i, i + 2), 16) / 255));
const FORMS = { folded: [1.6, 0.38, 0.4, 0.46, 0.06, 0.72, 1, 1], calm: [1.1, 0.38, 0.4, 0.46, 0.06, 0.72, 0, 1], simple: [1.5, 0.62, 0.6, 0.3773, 0.06, 0.68, 0, 0], first: [1.5, 0.62, 0.6, 0.3391, 0.02, 0.66, 0, 0] };
const SHAPES = { breaker: ["folded", [-2.866982, 0.195388, 2.137608, 1.209655], 28], canopy: ["folded", [-0.41721, -2.082524, -1.183483, -2.977177], 2.8], archway: ["folded", [1.251803, -2.094953, -1.0535, -1.153459], 23.7], harbour: ["simple", [2.763295, 1.076563, -2.652037, -2.90708], -2.8], sunrise: ["first", [-2.359003, 1.847815, 1.496567, -2.472589], 0] };
class Orb {
  constructor(pixels) {
    const c = this.canvas = document.createElement("canvas"); c.width = c.height = pixels; const g = this.g = c.getContext("webgl2", { premultipliedAlpha: true, preserveDrawingBuffer: true }), p = this.p = g.createProgram();
    for (const [k, s] of [[g.VERTEX_SHADER, `#version 300 es\nin vec2 a; void main(){ gl_Position=vec4(a,0.,1.); }`], [g.FRAGMENT_SHADER, ORB_FRAG]]) { const x = g.createShader(k); g.shaderSource(x, s); g.compileShader(x); if (!g.getShaderParameter(x, g.COMPILE_STATUS)) throw Error(g.getShaderInfoLog(x)); g.attachShader(p, x); }
    g.linkProgram(p); g.useProgram(p); g.bindBuffer(g.ARRAY_BUFFER, g.createBuffer()); g.bufferData(g.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), g.STATIC_DRAW); const a = g.getAttribLocation(p, "a"); g.enableVertexAttribArray(a); g.vertexAttribPointer(a, 2, g.FLOAT, false, 0, 0);
  }
  // `time` is in seconds after the shape's best moment.
  draw(shape, ramp, time = 0, calm = 0, next = ramp, pour = 0) {
    const g = this.g, u = (n) => g.getUniformLocation(this.p, n), [f, seed, at] = SHAPES[shape], form = FORMS[f], n = this.canvas.width;
    g.viewport(0, 0, n, n); g.clearColor(0, 0, 0, 0); g.clear(g.COLOR_BUFFER_BIT); g.uniform2f(u("size"), n, n); g.uniform1f(u("turn"), (at + time) / 48 * 2 * Math.PI); g.uniform1f(u("calm"), calm);
    g.uniform4f(u("seed"), ...seed); g.uniform4f(u("form"), ...form.slice(0, 4)); g.uniform4f(u("tone"), ...form.slice(4)); g.uniform3fv(u("ramp"), ramp.flat()); g.uniform3fv(u("next"), next.flat()); g.uniform1f(u("pour"), pour); g.drawArrays(g.TRIANGLES, 0, 3);
  }
}
