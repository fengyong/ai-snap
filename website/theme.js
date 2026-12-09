/* AISnap 官网脚本:主题记忆 + 导航玻璃态 + 滚动入场 + 数字计数 + 移动菜单(<4KB) */
(function () {
'use strict';
var d = document, w = window, root = d.documentElement;
var rm = w.matchMedia('(prefers-reduced-motion: reduce)');

/* 导航滚动玻璃态(>8px) */
var nav = d.getElementById('siteNav');
function onScroll() { nav.classList.toggle('scrolled', w.scrollY > 8); }
w.addEventListener('scroll', onScroll, { passive: true });
onScroll();

/* 移动端汉堡菜单 */
var burger = d.getElementById('navBurger');
burger.addEventListener('click', function () {
  var open = nav.classList.toggle('nav-open');
  burger.setAttribute('aria-expanded', open ? 'true' : 'false');
  burger.setAttribute('aria-label', open ? '关闭菜单' : '打开菜单');
});
d.querySelectorAll('.nav-panel a').forEach(function (a) {
  a.addEventListener('click', function () {
    nav.classList.remove('nav-open');
    burger.setAttribute('aria-expanded', 'false');
  });
});

/* 主题切换(localStorage 记忆,aria 同步) */
var tbtn = d.getElementById('themeBtn');
function syncThemeBtn() {
  var dark = root.dataset.theme !== 'light';
  tbtn.setAttribute('aria-pressed', dark ? 'true' : 'false');
  tbtn.setAttribute('aria-label', dark ? '切换到亮色模式' : '切换到暗色模式');
}
tbtn.addEventListener('click', function () {
  var t = root.dataset.theme === 'light' ? 'dark' : 'light';
  root.dataset.theme = t;
  try { localStorage.setItem('aisnap-theme', t); } catch (e) {}
  syncThemeBtn();
});
syncThemeBtn();

/* 滚动入场:IntersectionObserver,threshold 0.15,进入一次即停 */
var reveals = [].slice.call(d.querySelectorAll('.reveal'));
if (!('IntersectionObserver' in w) || rm.matches) {
  reveals.forEach(function (el) { el.classList.add('in'); });
} else {
  var io = new IntersectionObserver(function (es) {
    es.forEach(function (e) {
      if (e.isIntersecting) { e.target.classList.add('in'); io.unobserve(e.target); }
    });
  }, { threshold: 0.15 });
  reveals.forEach(function (el) { io.observe(el); });
}

/* 数字滚动计数:1400ms,easeOutExpo,千分位;0 不动画;reduced-motion 直接终值 */
function fmt(n) { return n.toLocaleString('en-US'); }
function runCount(el) {
  var target = parseInt(el.getAttribute('data-count'), 10);
  if (!target) return;               /* 0 依赖单元:不动画(保持原值,随 reveal 淡入) */
  if (rm.matches) { el.textContent = fmt(target); return; }
  var t0 = null;
  function step(ts) {
    if (!t0) t0 = ts;
    var p = Math.min((ts - t0) / 1400, 1);
    var e = p === 1 ? 1 : 1 - Math.pow(2, -10 * p);
    el.textContent = fmt(Math.round(target * e));
    if (p < 1) requestAnimationFrame(step);
  }
  requestAnimationFrame(step);
}
var band = d.querySelector('.numbers-grid');
var nums = d.querySelectorAll('[data-count]');
if (band && nums.length) {
  if (!('IntersectionObserver' in w)) return;
  nums.forEach(function (el) { el.textContent = '0'; });
  var io2 = new IntersectionObserver(function (es) {
    es.forEach(function (e) {
      if (e.isIntersecting) { nums.forEach(runCount); io2.disconnect(); }
    });
  }, { threshold: 0.3 });
  io2.observe(band);
}
})();
