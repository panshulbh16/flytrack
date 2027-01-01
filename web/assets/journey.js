const nav=document.querySelector('#navigation'),menu=document.querySelector('.menu');
function toggleMenu(on){
  menu.setAttribute('aria-expanded',String(on));
  nav.classList.toggle('open',on);
}
menu.addEventListener('click',()=>toggleMenu(!nav.classList.contains('open')));
document.addEventListener('click',e=>{if(!menu.contains(e.target))toggleMenu(false)});
document.addEventListener('keydown',e=>{if(e.key==='Escape'&&nav.classList.contains('open')){toggleMenu(false);menu.focus()}});
const alerts=[
 ['Gate changed to 42B','Board at gate 42B instead of 29.'],
 ['Departure delayed','Now leaving at 8:40 am, 20 minutes later.'],
 ['Landed at Heathrow','Your family can see you’ve arrived.'],
 ['Bags on belt 7','Collect your luggage in Terminal 5.']
];
let index=0;
document.querySelectorAll('.controls button').forEach((btn,i)=>btn.addEventListener('click',()=>{
  index=(index+(i?1:-1)+alerts.length)%alerts.length;
  document.querySelector('#notice').textContent=alerts[index][0];
  document.querySelector('#message').textContent=alerts[index][1];
}));
menu.addEventListener('keydown',e=>{
 if(e.key==='Tab'&&!e.shiftKey&&nav.classList.contains('open')){
   e.preventDefault();nav.querySelector('a').focus();
 }
});
nav.addEventListener('keydown',e=>{
 if(e.key==='Tab'&&nav.classList.contains('open')){
  if(e.shiftKey&&e.target===nav.firstElementChild){e.preventDefault();menu.focus()}
  if(!e.shiftKey&&e.target===nav.lastElementChild){e.preventDefault();toggleMenu(false);document.querySelector('.intro a').focus()}
 }
});
