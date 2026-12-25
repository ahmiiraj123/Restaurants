/* Reference presentation only: native form values and kitchen handlers remain authoritative. */
(() => {
  const tabs = document.querySelector('.ref-lane-tabs');
  if (tabs) tabs.addEventListener('click',e=>{
    const button=e.target.closest('[data-ref-lane]'); if(!button) return;
    const lane=button.dataset.refLane;
    tabs.querySelectorAll('button').forEach(b=>b.setAttribute('aria-pressed',String(b===button)));
    document.getElementById('board').dataset.refLane=lane;
  });
  for (const id of ['foodRating','serviceRating']) {
    const select=document.getElementById(id);
    if (!select || select.tagName!=='SELECT') continue;
    const stars=document.createElement('div');
    stars.className='ref-stars';
    stars.setAttribute('role','group');stars.setAttribute('aria-label',id==='foodRating'?'Food rating':'Service rating');
    const sync=()=>stars.querySelectorAll('button').forEach(b=>{
      b.setAttribute('aria-pressed',String(b.value===select.value));
      b.classList.toggle('filled',Number(b.value)<=Number(select.value));
    });
    for (let n=1;n<=5;n++) {
      const b=document.createElement('button');b.type='button';b.value=String(n);
      b.setAttribute('aria-label',n+' out of 5 stars');
      b.innerHTML='<svg viewBox="0 0 24 24" aria-hidden="true"><path d="m12 2 3 6.3 7 .9-5.1 5 1.3 7L12 18l-6.2 3.2 1.3-7L2 9.2l7-.9Z"/></svg>';
      b.addEventListener('click',()=>{select.value=b.value;select.dispatchEvent(new Event('change',{bubbles:true}));sync()});
      stars.append(b);
    }
    select.after(stars);select.hidden=true;select.addEventListener('change',sync);sync();
  }
})();
