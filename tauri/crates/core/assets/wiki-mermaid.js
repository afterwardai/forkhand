window.__mm=function(page){
  if(!page)return;var nodes=Array.prototype.slice.call(page.querySelectorAll('pre.mermaid:not([data-processed])'));
  if(!nodes.length)return;
  if(!window.mermaid){nodes.forEach(function(n){var f=n.parentNode;if(!f.classList.contains('bad')&&window.__mmFailed){f.classList.add('bad');var w=document.createElement('p');w.className='why';w.textContent='The diagram library could not be loaded (no network), so this is the diagram as text.';f.appendChild(w)}});return}
  try{mermaid.initialize({startOnLoad:false,securityLevel:'strict',theme:'neutral',flowchart:{useMaxWidth:true}})}catch(e){}
  nodes.forEach(function(n,i){
    var src=n.textContent,id='mm'+Date.now()+'_'+i;
    mermaid.render(id,src).then(function(r){n.innerHTML=r.svg;n.setAttribute('data-processed','1')},function(){
      n.setAttribute('data-processed','1');var f=n.parentNode;f.classList.add('bad');var w=document.createElement('p');w.className='why';w.textContent='This diagram has a syntax error, so it is shown as text.';f.appendChild(w);
      var junk=document.getElementById('d'+id);if(junk)junk.remove()});
  });
};