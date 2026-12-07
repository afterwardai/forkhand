(function(){
var $=function(s,r){return (r||document).querySelector(s)},$$=function(s,r){return Array.prototype.slice.call((r||document).querySelectorAll(s))};
var pages=$$('.pg'),links=$$('#nav a'),current=null,results=$('#results'),holder=$('#pages'),q=$('#q'),rail=$('#rail');
var titleToId={};links.forEach(function(a){titleToId[a.textContent.trim().toLowerCase()]=a.getAttribute('data-go')});
function show(id,quiet){
  if(!pages.some(function(p){return p.getAttribute('data-id')===id}))id=pages[0].getAttribute('data-id');
  current=id;results.hidden=true;holder.hidden=false;
  pages.forEach(function(p){p.hidden=p.getAttribute('data-id')!==id});
  links.forEach(function(a){a.classList.toggle('on',a.getAttribute('data-go')===id)});
  if(!quiet){try{history.replaceState(null,'','#'+id)}catch(e){}}
  window.scrollTo(0,0);var shown=pages.filter(function(p){return p.getAttribute('data-id')===id})[0];buildRail(shown);if(window.__mm)window.__mm(shown);
}
function buildRail(p){
  var t=$('.toc',p),items=[];try{items=JSON.parse(t.textContent)}catch(e){}
  rail.innerHTML=items.length?'<p>On this page</p>'+items.map(function(i){return '<a href="#'+i[0]+'" data-sec="'+i[0]+'">'+i[1].replace(/</g,'&lt;')+'</a>'}).join(''):'';
  $$('a',rail).forEach(function(a){a.addEventListener('click',function(ev){ev.preventDefault();var el=document.getElementById(a.getAttribute('data-sec'));if(el)el.scrollIntoView({behavior:'smooth',block:'start'})})});
}
window.addEventListener('scroll',function(){
  var secs=$$('.block[id]',$('.pg:not([hidden])')||document),best=null;
  secs.forEach(function(s){if(s.getBoundingClientRect().top<140)best=s.id});
  $$('a',rail).forEach(function(a){a.classList.toggle('on',a.getAttribute('data-sec')===best)});
},{passive:true});
document.addEventListener('click',function(ev){
  var a=ev.target.closest&&ev.target.closest('[data-go]');
  if(a){ev.preventDefault();q.value='';show(a.getAttribute('data-go'))}
  var c=ev.target.closest&&ev.target.closest('.copy');
  if(c){var text=c.getAttribute('data-copy');if(text===null){var code=c.parentNode.querySelector('code');text=code?code.textContent:''}
    var done=function(){var o=c.textContent;c.textContent='Copied';setTimeout(function(){c.textContent=o},1400)};
    if(navigator.clipboard&&navigator.clipboard.writeText){navigator.clipboard.writeText(text).then(done,function(){fallback(text);done()})}else{fallback(text);done()}}
});
function fallback(t){var x=document.createElement('textarea');x.value=t;document.body.appendChild(x);x.select();try{document.execCommand('copy')}catch(e){}document.body.removeChild(x)}
// Search across every page.
var index=pages.map(function(p){return {id:p.getAttribute('data-id'),title:$('h1',p).textContent,group:p.getAttribute('data-group'),text:p.textContent.replace(/\s+/g,' ')}});
function esc(s){return s.replace(/[&<>]/g,function(c){return {'&':'&amp;','<':'&lt;','>':'&gt;'}[c]})}
function search(){
  var v=q.value.trim().toLowerCase();
  links.forEach(function(a){a.style.display=!v||a.getAttribute('data-title').indexOf(v)>-1?'':'none'});
  if(!v){results.hidden=true;holder.hidden=false;return}
  var hits=index.map(function(p){var i=p.text.toLowerCase().indexOf(v);var t=p.title.toLowerCase().indexOf(v)>-1;return i<0&&!t?null:{p:p,i:i,t:t}}).filter(Boolean).sort(function(a,b){return (b.t?1:0)-(a.t?1:0)});
  holder.hidden=true;results.hidden=false;rail.innerHTML='';
  var re=new RegExp(v.replace(/[.*+?^${}()|[\]\\]/g,'\\$&'),'ig');
  results.innerHTML='<h2>'+hits.length+(hits.length===1?' page matches':' pages match')+'</h2><p class="sub">for "'+esc(q.value.trim())+'"</p>'+(hits.length?hits.map(function(h){
    var s=Math.max(0,h.i-60),snip=h.i<0?'':(s>0?'…':'')+h.p.text.substr(s,190)+'…';
    return '<a href="#'+h.p.id+'" data-go="'+h.p.id+'"><b>'+esc(h.p.title)+'</b>'+(h.p.group?'<small>'+esc(h.p.group)+'</small>':'')+(snip?'<p>'+esc(snip).replace(re,function(m){return '<mark>'+m+'</mark>'})+'</p>':'')+'</a>'}).join(''):'<p class="sub">Nothing in the wiki mentions that. Try a shorter word.</p>');
}
q.addEventListener('input',search);
document.addEventListener('keydown',function(ev){
  var tag=(ev.target.tagName||'').toLowerCase();
  if(ev.key==='/'&&tag!=='input'&&tag!=='textarea'){ev.preventDefault();q.focus();q.select()}
  if(ev.key==='Escape'&&document.activeElement===q){q.value='';search();q.blur()}
});
// Filters for files and terms.
$$('.filter').forEach(function(f){f.addEventListener('input',function(){var v=f.value.trim().toLowerCase();
  $$('[data-t]',f.parentNode).forEach(function(r){r.style.display=!v||r.getAttribute('data-t').indexOf(v)>-1?'':'none'})})});
// The diagram: click a part to trace what it calls and what calls it.
$$('.svgbox').forEach(function(box){
  var data={};try{data=JSON.parse(box.getAttribute('data-nodes'))}catch(e){}
  var panel=box.parentNode.querySelector('.inspect'),nodes=$$('.gn',box),edges=$$('.ge',box);
  function name(id){return data[id]?data[id].label:id}
  function pick(id){
    box.classList.add('tracing');var out=[],inn=[];
    nodes.forEach(function(n){n.classList.remove('hit','sel')});edges.forEach(function(e){e.classList.remove('hit')});
    edges.forEach(function(e){var f=e.getAttribute('data-from'),t=e.getAttribute('data-to');
      if(f===id){e.classList.add('hit');out.push(t)}if(t===id){e.classList.add('hit');inn.push(f)}});
    nodes.forEach(function(n){var nid=n.getAttribute('data-id');if(nid===id){n.classList.add('hit','sel')}else if(out.indexOf(nid)>-1||inn.indexOf(nid)>-1)n.classList.add('hit')});
    var d=data[id]||{label:id,note:''},page=titleToId[d.label.toLowerCase()];
    function list(ids){return ids.length?'<ul>'+ids.map(function(i){return '<li><button type="button" data-pick="'+esc(i)+'">'+esc(name(i))+'</button></li>'}).join('')+'</ul>':'<p>Nothing.</p>'}
    panel.innerHTML='<h4>'+esc(d.label)+'</h4>'+(d.note?'<p>'+esc(d.note)+'</p>':'')+'<div class="lab">Calls</div>'+list(out)+'<div class="lab">Called by</div>'+list(inn)+(page&&page!==current?'<a class="open" href="#'+page+'" data-go="'+page+'">Open the '+esc(d.label)+' page</a>':'');
    $$('[data-pick]',panel).forEach(function(b){b.addEventListener('click',function(){pick(b.getAttribute('data-pick'))})});
  }
  nodes.forEach(function(n){n.addEventListener('click',function(ev){ev.stopPropagation();pick(n.getAttribute('data-id'))});
    n.addEventListener('keydown',function(ev){if(ev.key==='Enter'||ev.key===' '){ev.preventDefault();pick(n.getAttribute('data-id'))}})});
  box.addEventListener('click',function(){box.classList.remove('tracing');nodes.forEach(function(n){n.classList.remove('hit','sel')});edges.forEach(function(e){e.classList.remove('hit')});
    panel.innerHTML='<p class="empty">Pick a part of the diagram to read about it.</p>'});
});
var start=(location.hash||'').slice(1);show(titleToId[start]||start||pages[0].getAttribute('data-id'),true);
})();