// Both languages work as plain links. Remember an explicit choice on return
// to the home directory, without redirecting links to individual guides.
(() => {
  const links = document.querySelectorAll('.languages a');
  const current = document.documentElement.lang;
  const key = 'xveil.site.language';
  try {
    if (location.pathname.endsWith('/') && current === 'ru' &&
        !location.hash && localStorage.getItem(key) === 'en') {
      location.replace('index.en.html' + location.search);
      return;
    }
  } catch { /* Storage is optional. */ }
  for (const link of links) {
    link.addEventListener('click', () => {
      try { localStorage.setItem(key, link.lang); } catch { /* Private browsing. */ }
    });
  }
  function updateSection() {
    let slug;
    try { slug = decodeURIComponent(location.hash.slice(1)); }
    catch { return; }
    const section = document.getElementById(slug);
    // Older links to a bilingual document can identify the other language.
    if (slug && !section && [...document.querySelectorAll('[data-alt]')].some(h => h.dataset.alt === slug)) {
      const alternate = document.querySelector('link[rel="alternate"]');
      location.replace(alternate.href + location.hash);
      return;
    }
    for (const link of links) {
      link.hash = (link.lang === current ? section?.id : section?.dataset.alt) || '';
    }
  }
  updateSection();
  window.addEventListener('hashchange', updateSection);
})();
