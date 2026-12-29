// The Performance panel's status card: PerformanceGlow.metal, line for line, for a web page. Green only.
class Glow {
  constructor(w, h, scale = 3) {
    const c = this.canvas = document.createElement("canvas"); c.width = w * scale; c.height = h * scale; this.size = [w, h, scale];
    const g = this.g = c.getContext("webgl2", { preserveDrawingBuffer: true }), p = this.p = g.createProgram();
    const F = `#version 300 es
precision highp float; uniform vec2 size; uniform float time, scale; out vec4 o;
const vec3 c0=vec3(.525,.937,.675), c1=vec3(.29,.871,.502), c2=vec3(.02,.588,.412), c3=vec3(0.);
vec3 mod289(vec3 x){ return x-floor(x/289.)*289.; } vec2 mod289(vec2 x){ return x-floor(x/289.)*289.; } vec3 permute(vec3 x){ return mod289((x*34.+1.)*x); }
float snoise(vec2 v){ const vec4 C=vec4(.211324865405187,.366025403784439,-.577350269189626,.024390243902439); vec2 i=floor(v+dot(v,C.yy)), x0=v-i+dot(i,C.xx), i1=x0.x>x0.y?vec2(1.,0.):vec2(0.,1.);
  vec4 x12=x0.xyxy+C.xxzz; x12.xy-=i1; i=mod289(i); vec3 p=permute(permute(i.y+vec3(0.,i1.y,1.))+i.x+vec3(0.,i1.x,1.)), m=max(.5-vec3(dot(x0,x0),dot(x12.xy,x12.xy),dot(x12.zw,x12.zw)),0.); m=m*m; m=m*m;
  vec3 x=2.*fract(p*C.www)-1., h=abs(x)-.5, a0=x-floor(x+.5); m*=1.79284291400159-.85373472095314*(a0*a0+h*h); vec3 g; g.x=a0.x*x0.x+h.x*x0.y; g.yz=a0.yz*x12.xz+h.yz*x12.yw; return 130.*dot(m,g); }
void main(){ vec2 uv=gl_FragCoord.xy/scale/size, p=uv-.5; p.x*=size.x/size.y; p*=.64; float t=time*.1, breath=.5+.5*sin(time*.26);
  float n1=snoise(p*.4+vec2(t*.2,-t*.3)), n2=snoise(p*.55+vec2(-t*.15,t*.25)+n1*.25), n3=snoise(p*.75+vec2(t*.1,-t*.2)+n2*.2);
  vec3 col=c2*.12; float dist=length((uv-.5)*2.), vig=1.-smoothstep(.45,1.45,dist), lift=.08*breath;
  col=mix(col,c0,smoothstep(-.1-lift,.6,n1)*.6); col=mix(col,c1,smoothstep(-lift,.7,n2)*.55); col=mix(col,c2,smoothstep(-.3,.4,n3)*.6); col=mix(col,c3,smoothstep(0.,.7,n1*n2)*.5);
  col+=c1*(1.-smoothstep(0.,1.2,dist))*(.22+.08*breath); col=mix(col*.25,col,vig)*.8; o=vec4(clamp(col,0.,1.),1.); }`;
    for (const [k, s] of [[g.VERTEX_SHADER, `#version 300 es\nin vec2 a; void main(){ gl_Position=vec4(a,0.,1.); }`], [g.FRAGMENT_SHADER, F]]) { const x = g.createShader(k); g.shaderSource(x, s); g.compileShader(x); if (!g.getShaderParameter(x, g.COMPILE_STATUS)) throw Error(g.getShaderInfoLog(x)); g.attachShader(p, x); }
    g.linkProgram(p); g.useProgram(p); g.bindBuffer(g.ARRAY_BUFFER, g.createBuffer()); g.bufferData(g.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), g.STATIC_DRAW); const a = g.getAttribLocation(p, "a"); g.enableVertexAttribArray(a); g.vertexAttribPointer(a, 2, g.FLOAT, false, 0, 0);
  }
  draw(time) { const g = this.g, [w, h, s] = this.size, u = (n) => g.getUniformLocation(this.p, n); g.viewport(0, 0, w * s, h * s); g.uniform2f(u("size"), w, h); g.uniform1f(u("scale"), s); g.uniform1f(u("time"), time); g.drawArrays(g.TRIANGLES, 0, 3); }
}
