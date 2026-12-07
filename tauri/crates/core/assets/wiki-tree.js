(function(){var nav=document.getElementById('nav');if(!nav)return;var k='wiki-folds',saved={};
try{saved=JSON.parse(localStorage.getItem(k)||'{}')}catch(e){}
nav.querySelectorAll('details.fold').forEach(function(d){var n=d.dataset.f;if(n in saved)d.open=!!saved[n];
  d.addEventListener('toggle',function(){saved[n]=d.open;try{localStorage.setItem(k,JSON.stringify(saved))}catch(e){}})});
function sync(){var on=nav.querySelector('a.on');if(on){var d=on.closest('details');if(d&&!d.open)d.open=true}}
new MutationObserver(sync).observe(nav,{subtree:true,attributes:true,attributeFilter:['class']});sync()})();