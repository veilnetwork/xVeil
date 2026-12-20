if ("serviceWorker" in navigator)
  navigator.serviceWorker.register("./sw.js").catch(() => {});

// Share only the UI language with the documentation on this origin.
globalThis.xveilLanguage = (choice) => {
  const key = "xveil.site.language";
  let code = choice ?? document.documentElement.lang;
  try {
    if (choice === "en" || choice === "ru") localStorage.setItem(key, choice);
    else code = localStorage.getItem(key) ?? code;
  } catch { /* Language switching also works without persistent storage. */ }
  document.documentElement.lang = code === "en" ? "en" : "ru";
  return document.documentElement.lang;
};
// A link from a translated guide also works when storage is disabled.
// Remove the hint so a later reload respects a change made inside the app.
const launchUrl = new URL(location.href);
const requestedLanguage = launchUrl.searchParams.get("lang");
if (requestedLanguage === "ru" || requestedLanguage === "en") {
  globalThis.xveilLanguage(requestedLanguage);
  launchUrl.searchParams.delete("lang");
  history.replaceState(history.state, "", launchUrl);
} else {
  globalThis.xveilLanguage();
}
