// The mockup's ink drawing, text for text (P9.8).
// `renderer` falls back to the film through `useFilm`, which the sign-in page sets.
let useFilm = () => {};
export function onFilm(f) { useFilm = f; }

const inkVS=`layout(location=0) in vec4 knot;
layout(location=1) in vec4 path;
layout(location=2) in vec4 layer;
uniform float time;
uniform vec2 gate;
out vec2 material;
out float load;
out float radius;
out float depth;

float sat(float x){return clamp(x,0.,1.);}
float ease(float a,float b,float x){return smoothstep(a,b,x);}
mat2 rot(float v){float c=cos(v),s=sin(v);return mat2(c,s,-s,c);}
// A succession of shear flows in 3D. Each step has unit Jacobian,
// so folds form by displacement, without inflating or deleting matter.
vec3 curl(vec3 p,float sc,float strength,float t){
   vec3 q=p/sc;
   q.x+=strength*sin(q.y+t*.7+sin(q.z+.3*t));
   q.y+=strength*sin(q.z-.51*t+cos(q.x*.87-t));
   q.z+=strength*sin(q.x+t*.56+sin(q.y*.89-t*.4));
   return q*sc;
}
vec3 eddy(vec3 p, vec2 c, float r, float theta){
   vec2 d=p.xy-c;
   float a=theta*exp(-(dot(d,d)+.20*p.z*p.z)/(r*r));
   p.xy=c+rot(a)*d;
   return p;
}
void main(){
  float v=layer.x, j=layer.y, seed=layer.z, side=sign(layer.w);
  float s=path.z,u=path.w;
  bool head=abs(layer.w)>9. && abs(layer.w)<15.;
  bool wisp=abs(layer.w)>15.;
  float t=time;
  float phase=seed*1.738+j*2.39996;
  float ht=t-(side<0.?.27:0.);
  float intensity=knot.w;
  vec2 P=knot.xy,T=path.xy;
  float width=knot.z*.82;
  float front=0.;
  float m=s;
  
  if(head){
    float run=clamp(ht/5.3,0.,1.);
    float dist=(side>0.?1240.:2090.)*(1.-pow(1.-run,1.85))-147.;
    float x=dist-s;
    float ry=side>0.?97.:96.;
    float beat=side>0.?.32:1.27;
    float ramp=ease(-140.,740.,x);
    float y=side>0.?136.+291.*ramp:618.+360.*ease(0.,375.,x)-390.*ease(530.,1050.,x)-145.*ease(1050.,1700.,x);
    y+=ry*sin(x*.008-ht*.85+beat)*(.28+.6*ramp);
    float a=1.-ease(0.,284.,s);
    float b=5.1*a+ht*.52+beat;
    float bulb=(45.+43.*run)*a;
    x+=bulb*cos(b);
    y+=bulb*sin(b);
    P=vec2(side>0.?x:2624.-x,y);
    T=vec2(-side,.33*cos(x*.008-ht*.85+beat));
    T=normalize(T);
    width=(30.+a*26.+18.*sin(s*.014-ht))*mix(1.,1.6,run);
    intensity=.83*ease(0.,46.,s)*(1.-ease(420.,1170.,s))*(.77+.41*a)*(1.-ease(3.03,5.84,ht));
    m=dist-s;
    front=1.;
  }else{
    float dist=side>0.?P.x:(2624.-P.x)*.54;
    float k=clamp(dist/980.,0.,1.);
    float delay=.13*sin(seed*75.)+j*.091;
    float arrival=.58+3.76*pow(k,1.31)+.23*sin(P.y*.013+seed)+delay;
    if(seed==1.||seed==5.||seed==4.)arrival-=.54;
    if(wisp)arrival+=.66;
    if(side<0. && dist>465.)arrival-=.25*ease(465.,735.,dist);
    float age=ht-arrival;
    float collect=ease(0.,2.26,age);
    intensity*=ease(-.32,1.07,age)*mix(.22,1.,collect);
    float unsettled=1.-ease(-.35,2.6,age);
    float f=unsettled*(.3+.7*ease(60.,500.,dist));
    float drift=side>0.? 127.+314.*ease(0.,790.,P.x):618.+360.*ease(0.,210.,dist)-390.*ease(275.,570.,dist)-145.*ease(570.,905.,dist);
    vec2 start=vec2(P.x-side*(115.+61.*sin(.007*s+seed)),drift+104.*sin(P.x*.007+t*.57+seed)+54.*cos(.012*s+seed));
    P=mix(P,start,f);
    float relax=(1.-ease(2.65,7.1,ht))*(.42+.58*k);
    P+=relax*vec2(77.*sin(.009*P.y+seed+ht*.72),72.*cos(.007*P.x-seed+ht*.8));
    width*=1.+.57*relax;
    front=relax;
  }
  if(intensity<.00001){intensity=0.;}
  if(wisp)intensity*=1.90;
  float drift=t*.255+3.04*(1.-exp(-.42*t));
  float l=m*.012+phase;
  float angle=phase+l*.54+drift*.34+1.37*sin(l*.73-drift*.67);
  float spread=1.+.19*sin(l+drift)+.17*cos(.032*m-phase-drift);
  float radial=(v+.21*sin(l*.94-drift)+.16*sin(l*.52+drift+v*3.))*spread;
  float theta=angle+.86*sin(v*3.1+phase+m*.008-drift*.59)+.85*v;
  vec2 section=rot(theta)*vec2(1.56*radial,.48*sin(v*2.9+l*.8-drift));
  section+=vec2(.48*sin(phase+m*.031-drift),.43*cos(l*.85+drift));
  vec2 norm=vec2(-T.y,T.x);
  vec3 p=vec3(P+width*(norm*section.x+.35*T*section.y),section.y*width+34.*sin(m*.008+seed+drift*.41)+12.*j);
  vec3 q=curl(p,113.,.115+.27*front,drift*.73);
  q=curl(q.yzx,49.,.16+.24*front,drift*1.04).zxy;
  q=curl(q.zxy,21.,.202+.08*front,drift*1.31).yzx;
  q=curl(q,9.8,.205,drift*1.6);
  q=curl(q.zxy,4.6,.203,drift*1.88).yzx;
  q=curl(q.yzx,2.1,.175,drift*2.1).zxy;
  q=mix(p,q,wisp?.29:1.);
  float wave=sin(drift*.93);
  q=eddy(q,vec2(210.+12.*wave,477.),42.,1.52+.44*wave);
  q=eddy(q,vec2(508.,308.+9.*wave),38.,-1.42-.45*wave);
  q=eddy(q,vec2(1130.,226.),53.,1.22+.63*wave);
  q=eddy(q,vec2(1519.,326.),41.,-1.68+.58*wave);
  q=eddy(q,vec2(712.,609.),48.,.59-.32*wave);
  q=eddy(q,vec2(138.,249.),44.,1.21+.46*wave);
  q=eddy(q,vec2(1582.,567.),55.,-1.26-.53*wave);
  q.xy=(q.xy-vec2(887.,444.))*(1.+q.z*.00024);
  q.x-=425.;
  gl_Position=vec4(q.xy*vec2(2.,-2.)/gate,0.,1.);
  material=vec2(s,v);
  radius=width;
  depth=q.z;
  load=intensity*ease(.06,.54,ht)*(.86+.14*sin(l+drift+v*2.9))*(j==0.?1.:j==1.?.63:j==2.?.46:.3);
}
`, inkFS=`in vec2 material;
in float load;
in float radius;
in float depth;
uniform float scale;
out vec4 color;
void main(){
   vec2 dx=dFdx(material),dy=dFdy(material);
   float density=abs(dx.x*dy.y-dx.y*dy.x)*scale*scale*radius;
   float f=1.-smoothstep(.41,1.,abs(material.y));
   f*=.9+.50*exp(-pow(abs(material.y-.27)*10.,2.))+.19*cos(material.y*31.+sin(material.x*.021));
   float a=.239*load*f*pow(5.*density/(5.+density),.68)*clamp(1.+depth*.0016,.5,1.45);
   color=vec4(a);
}
`, outVS=`out vec2 uv;
void main(){
  uv=vec2((gl_VertexID<<1)&2,gl_VertexID&2);
  gl_Position=vec4(uv*2.-1.,0.,1.);
}
`, outFS=`in vec2 uv;
uniform sampler2D tex;
uniform vec2 pixel;
out vec4 color;
float tap(float x,float y){return texture(tex,uv+pixel*vec2(x,y)).r;}
void main(){
  float v=tap(0.,0.)*.22+.195*(tap(.69,.69)+tap(-.69,-.69)+tap(.69,-.69)+tap(-.69,.69));
  float soft=(tap(2.,2.)+tap(2.,-2.)+tap(-2.,2.)+tap(-2.,-2.))*.25;
  v=.84*v+.16*soft;
  float c=1.-exp(-1.93*pow(v,1.10));
  color=vec4(mix(vec3(.925,.922,.906),vec3(.094,.094,.106),1.-pow(1.-c,2.)),1.);
}
`;
// Each knot encodes x, y, radius and pigment load. Inlet branches share
// knots but peel off in depth. Coordinates are in a 1774 x 888 film gate.
function geometry(detail=1) {
const V=[], I=[];
function stream(flow,seed,knots,layers=3,kind=0){
 let pts=[], l=0;
 for(let k=0;k<knots.length-1;k++){
   let b=knots[k], c=knots[k+1],a=knots[k-1]||b,d=knots[k+2]||c;
   let n=Math.max(10,Math.ceil(Math.hypot(b[0]-c[0],b[1]-c[1])/2.25*detail));
   for(let i=0;i<n+(k===knots.length-2?1:0);i++){
     let t=i/n, f=t*t,g=t*f;
     let p=b.map((x,j)=> x+(c[j]-x)*(3*f-2*g)+.5*((c[j]-a[j])*(g-2*f+t)+(d[j]-x)*(g-f)));
     if(pts.length)l+=Math.hypot(pts.at(-1)[0]-p[0],pts.at(-1)[1]-p[1]);
     pts.push([...p,l]);
   }
 }
 const m=kind===2?Math.ceil(9*detail):Math.ceil(37*detail);
 for(let z=0;z<layers;z++){
   for(let j=0;j<pts.length;j++){
     let b=pts[j],a=pts[j-1]||b,c=pts[j+1]||b;
     let len=Math.hypot(c[0]-a[0],c[1]-a[1])||1;
     let idx=V.length/12;
     for(let i=0;i<=m;i++){
       V.push(b[0],b[1],Math.max(.4,b[2]),Math.max(0,b[3]),
       (c[0]-a[0])/len,(c[1]-a[1])/len,b[4],b[4]/l,
       2*i/m-1,z,seed,flow+Math.sign(flow)*kind*10);
       if(j){I.push(idx+i-m-1,idx+i);}
     }
     if(j) I.push(4294967295);
   }
 }
}
// Leading vortices, released at the two edges
for(let s of [1,-1])stream(s,s===1?3:8,[[0,0,30,1],[360,0,45,1],[850,0,48,1],[1180,0,36,1]],4,1);
// feeder strokes
stream(1,1,[[-150,70,8,.2],[-30,89,25,.43],[60,129,29,.5],[126,210,41,.47],[210,280,72,.35],[286,276,42,.71],[358,255,30,.34],[467,275,31,.1],[562,333,19,0]]);
stream(1,4,[[-130,104,25,.1],[4,118,15,.24],[68,175,38,.17],[148,272,65,.18],[236,353,48,.15],[312,315,19,.45],[365,203,33,.19],[397,124,49,.02],[331,70,5,0]],2);
stream(-1,5,[[2850,500,16,.2],[2664,605,42,.46],[2544,724,62,.66],[2450,862,43,.5],[2290,983,41,.28],[2090,951,51,.19],[1876,731,30,.17],[1754,615,22,.33],[1679,571,28,.43],[1580,594,45,.31],[1464,539,37,.32],[1366,508,34,.18],[1295,414,22,.04],[1240,392,29,0]]);
// The double turn of s
stream(1,2,[[644,351,12,0],[515,299,37,.15],[440,273,31,.63],[361,266,30,1.05],[300,292,37,1.16],[283,344,32,.87],[333,383,23,.81],[420,407,35,.92],[467,446,34,1.01],[429,496,29,.97],[362,525,32,.6],[264,510,44,.44],[198,503,32,.3],[161,464,26,.05],[121,438,8,0]]);
stream(1,9,[[146,425,18,0],[195,518,18,.19],[282,469,50,.3],[339,505,43,.15],[454,521,24,.1],[496,451,25,.23],[550,441,45,.11],[601,386,5,0]],2);
// y
stream(1,6,[[394,331,18,0],[499,267,28,.08],[571,301,30,.32],[624,358,34,.64],[661,419,34,.78],[719,469,30,.65],[771,478,37,.27],[902,425,30,.14],[975,316,12,0]]);
stream(1,4.65,[[856,261,7,0],[822,270,14,.16],[800,301,24,.68],[783,392,27,.82],[726,494,29,1.17],[676,588,46,.94],[621,673,37,.92],[531,744,23,.89],[406,768,48,.27],[240,742,22,.03],[153,769,7,0]]);
stream(1,2.32,[[121,677,19,0],[341,788,10,.11],[499,734,28,.23],[652,576,27,.29],[720,535,42,.18],[842,625,38,.14],[920,642,20,.08],[1030,604,6,0]],2);
// n
stream(-1,2.5,[[778,328,16,0],[902,271,19,.11],[940,306,18,.33],[931,409,41,.4],[896,522,30,.52],[910,478,30,.7],[976,361,28,.96],[1051,295,31,1.16],[1127,316,36,1.03],[1152,397,32,.79],[1132,486,28,.43],[1177,525,42,.28],[1231,495,22,.16],[1314,411,24,0]]);
stream(-1,12,[[798,554,23,0],[891,497,62,.09],[966,333,88,.17],[1050,304,69,.16],[1175,233,56,.17],[1284,240,12,.06],[1345,311,5,0]],2);
// c
stream(-1,7,[[1710,530,6,0],[1606,484,19,.1],[1501,539,23,.41],[1414,546,28,.95],[1336,524,32,.78],[1273,449,43,.85],[1294,377,34,.8],[1358,322,30,1],[1441,294,29,.86],[1502,310,23,.49],[1562,342,26,.09],[1635,297,12,0]]);
stream(-1,10,[[1900,418,5,.04],[1691,480,13,.17],[1566,530,28,.26],[1420,544,35,.21],[1275,429,44,.29],[1159,297,25,.27],[1080,226,59,.14],[996,258,37,.15],[926,345,20,0]],2);
// suspended filaments
stream(1,3.5,[[49,894,5,0],[73,796,1.5,.3],[178,740,1.1,.56],[263,737,1.4,.34],[399,780,6,.26],[523,759,9,.28],[607,688,12,.37],[670,564,17,.05],[689,487,18,0]],2,2);
stream(1,11,[[177,1,3,0],[250,62,5,.14],[206,155,4,.15],[233,237,10,.34],[332,288,12,.17],[449,216,19,.09],[487,160,14,0]],2,2);
stream(-1,3.47,[[934,420,18,0],[1020,284,21,.15],[1110,225,9,.19],[1234,125,5,.1],[1412,103,2,.18],[1519,81,1.3,.27],[1582,5,2,.12],[1695,-40,9,0]],2,2);
stream(1,12.78,[[641,503,6,0],[758,578,29,.08],[880,644,8,.22],[924,601,2,.3],[953,580,3,.19],[970,635,2,.02],[945,686,6,0]],2,2);
// The thinnest trailing edges of the liquid catch the backlight
stream(1,14.2,[[-52,160,4,.04],[41,174,2,.15],[174,287,3,.22],[230,295,10,.1],[339,259,7,.12],[455,315,5,0]],1,2);
stream(1,5.32,[[151,488,4,0],[248,462,2,.09],[326,521,2,.21],[450,496,4,.21],[458,447,6,.23],[398,417,6,.2],[323,399,2,.17],[242,354,2,0]],1,2);
stream(1,7.72,[[415,222,1,0],[534,302,4,.1],[615,327,5,.22],[691,460,7,.14],[845,459,3,.08],[942,402,1,0]],1,2);
stream(1,10.1,[[789,306,6,0],[748,482,4,.17],[622,696,5,.29],[541,737,8,.14],[449,721,3,.09],[411,662,1,.11],[427,619,1,.25],[515,591,4,0]],1,2);
stream(-1,1.38,[[881,449,2,0],[948,384,4,.16],[1049,323,3,.28],[1157,223,4,.15],[1188,220,1,.14],[1244,288,1,0]],1,2);
stream(-1,5.44,[[1722,500,1,0],[1552,513,1,.17],[1453,529,2,.25],[1380,556,4,.35],[1270,470,4,.14],[1254,386,1,.15],[1300,296,1,0]],1,2);
stream(-1,10.4,[[1950,486,2,0],[1751,550,3,.21],[1644,568,1,.22],[1489,564,3,.18],[1399,506,6,.16],[1346,387,1,0]],1,2);
stream(-1,6.1,[[2940,683,32,0],[2690,710,30,.14],[2520,751,43,.27],[2400,893,33,.16],[2190,1006,33,.24],[1960,861,17,.13],[1815,602,25,.11],[1627,499,17,0]],2);
stream(-1,9.3,[[2780,500,3,.05],[2532,775,4,.3],[2430,937,4,.18],[2230,1010,2,.19],[1940,831,6,.13],[1724,630,8,.03],[1615,530,3,0]],1,2);
return [new Float32Array(V),new Uint32Array(I)]
}

function renderer(canvas){
  const gl=canvas.getContext('webgl2',{alpha:false,depth:false,antialias:false,stencil:false,preserveDrawingBuffer:false});
  if(!gl) throw Error('WebGL 2 unavailable');
  const debug=gl.getExtension('WEBGL_debug_renderer_info');
  if(debug&&/swiftshader|llvmpipe|softpipe/i.test(gl.getParameter(debug.UNMASKED_RENDERER_WEBGL))){useFilm();return null;}
  function shader(type,code){
    const s=gl.createShader(type);
    gl.shaderSource(s,'#version 300 es\nprecision highp float;\n'+code);
    gl.compileShader(s);
    if(!gl.getShaderParameter(s,gl.COMPILE_STATUS))throw Error(gl.getShaderInfoLog(s));
    return s;
  }
  function link(vs,fs) {
    const program=gl.createProgram();
    for(const s of [shader(gl.VERTEX_SHADER,vs),shader(gl.FRAGMENT_SHADER,fs)]){
      gl.attachShader(program,s);gl.deleteShader(s);
    }
    gl.linkProgram(program);
    if(!gl.getProgramParameter(program,gl.LINK_STATUS)) throw Error(gl.getProgramInfoLog(program));
    return program;
  }
  const ink=link(inkVS,inkFS),screen=link(outVS,outFS);
  const get=(p,k)=>gl.getUniformLocation(p,k);
  const timer=get(ink,'time'),scale=get(ink,'scale'),pixel=get(screen,'pixel');
  gl.useProgram(ink);gl.uniform2f(get(ink,'gate'),2624,1312);
  gl.useProgram(screen);gl.uniform1i(get(screen,'tex'),0);
  const vao=gl.createVertexArray(),buf=gl.createBuffer(),ib=gl.createBuffer();
  const fp=!!(gl.getExtension('EXT_color_buffer_float')||gl.getExtension('EXT_color_buffer_half_float'));
  const fb=gl.createFramebuffer(), density=gl.createTexture();
  gl.bindTexture(gl.TEXTURE_2D,density);
  gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MIN_FILTER,gl.LINEAR);
  gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MAG_FILTER,gl.LINEAR);
  gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_WRAP_S,gl.CLAMP_TO_EDGE);
  gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_WRAP_T,gl.CLAMP_TO_EDGE);
  gl.disable(gl.DEPTH_TEST);gl.disable(gl.CULL_FACE);gl.disable(gl.DITHER);
  gl.blendFunc(gl.ONE,gl.ONE);
  const compact=matchMedia('(max-width: 780px)').matches;
  let quality=compact?1:2,count=0;
  function mesh(){
    const [v,i]=geometry([.41,.64,.89][quality]);
    count=i.length;
    gl.bindVertexArray(vao);
    gl.bindBuffer(gl.ARRAY_BUFFER,buf);
    gl.bufferData(gl.ARRAY_BUFFER,v,gl.STATIC_DRAW);
    gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER,ib);
    gl.bufferData(gl.ELEMENT_ARRAY_BUFFER,i,gl.STATIC_DRAW);
    for(let id=0;id<3;id++){
      gl.enableVertexAttribArray(id);
      gl.vertexAttribPointer(id,4,gl.FLOAT,false,48,id*16);
    }
    gl.bindVertexArray(null);
  }
  function resize(){
    const w=2*Math.round(Math.min([1280,1780,2480][quality],Math.max(720,canvas.clientWidth*Math.min(2,devicePixelRatio*1.42)))*.5);
    const h=w/2;
    canvas.width=w;canvas.height=h;
    gl.viewport(0,0,w,h);
    gl.bindTexture(gl.TEXTURE_2D,density);
    gl.bindFramebuffer(gl.FRAMEBUFFER,fb);
    gl.texImage2D(gl.TEXTURE_2D,0,fp?gl.R16F:gl.R8,w,h,0,gl.RED,fp?gl.HALF_FLOAT:gl.UNSIGNED_BYTE,null);
    gl.framebufferTexture2D(gl.FRAMEBUFFER,gl.COLOR_ATTACHMENT0,gl.TEXTURE_2D,density,0);
    if(gl.checkFramebufferStatus(gl.FRAMEBUFFER)!==gl.FRAMEBUFFER_COMPLETE) throw Error('Ink buffer incomplete');
    gl.bindFramebuffer(gl.FRAMEBUFFER,null);
    gl.useProgram(screen);gl.uniform2f(pixel,1/w,1/h);
    gl.useProgram(ink);gl.uniform1f(scale,w/2624);
  }
  function frame(t){
    gl.useProgram(ink);gl.uniform1f(timer,t);
    gl.bindFramebuffer(gl.FRAMEBUFFER,fb);
    gl.clear(gl.COLOR_BUFFER_BIT);gl.enable(gl.BLEND);gl.bindVertexArray(vao);
    gl.drawElements(gl.TRIANGLE_STRIP,count,gl.UNSIGNED_INT,0);
    gl.bindVertexArray(null);gl.disable(gl.BLEND);
    gl.bindFramebuffer(gl.FRAMEBUFFER,null);
    gl.useProgram(screen);gl.drawArrays(gl.TRIANGLES,0,3);
  }
  function reduce(){
    if(quality>0) {quality--;mesh();resize();return true} return false;
  }
  mesh();resize();
  return {frame,resize,reduce};
}

export { inkVS, inkFS, outVS, outFS, geometry, renderer };
