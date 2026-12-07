// Inlined synchronously in <head>, before styles and body are painted.
(() => {
  const key = "ion-theme";
  const root = document.documentElement;
  const media = window.matchMedia("(prefers-color-scheme: dark)");
  const normalize = (value) =>
    ["light", "dark", "system"].includes(value) ? value : "system";
  let preference = "system";
  try {
    preference = normalize(localStorage.getItem(key));
  } catch {
    /* Storage can be blocked. */
  }
  const apply = () => {
    const theme =
      preference === "system" ? (media.matches ? "dark" : "light") : preference;
    root.dataset.theme = theme;
    root.dataset.themePreference = preference;
    root.style.colorScheme = theme;
    root.style.backgroundColor = theme === "dark" ? "#070c0a" : "#f7f8f3";
    document
      .querySelector('meta[name="theme-color"]')
      ?.setAttribute("content", theme === "dark" ? "#070c0a" : "#f7f8f3");
    const control = document.querySelector("[data-theme-toggle]");
    if (control) {
      const modes = ["system", "light", "dark"];
      const next = modes[(modes.indexOf(preference) + 1) % modes.length];
      const zh = control.dataset.locale === "zh";
      const names = zh
        ? { system: "跟随系统", light: "浅色", dark: "深色" }
        : { system: "System", light: "Light", dark: "Dark" };
      const label = zh
        ? `当前：${names[preference]}；点击切换为${names[next]}`
        : `Current: ${names[preference]}; switch to ${names[next]}`;
      control.setAttribute("aria-label", label);
      control.setAttribute("title", label);
    }
  };
  apply();
  media.addEventListener("change", () => {
    if (preference === "system") apply();
  });
  window.addEventListener("storage", (event) => {
    if (event.key === key || event.key === null) {
      preference = normalize(event.newValue);
      apply();
    }
  });
  document.addEventListener(
    "DOMContentLoaded",
    () => {
      apply();
      document
        .querySelector("[data-theme-toggle]")
        ?.addEventListener("click", () => {
          const modes = ["system", "light", "dark"];
          preference = modes[(modes.indexOf(preference) + 1) % modes.length];
          try {
            localStorage.setItem(key, preference);
          } catch {
            /* Keep the choice for this page. */
          }
          apply();
        });
    },
    { once: true },
  );
})();
