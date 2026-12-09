// Mark every page in the agent-controlled profile, so the compositor's tab
// slot says "Agent — …" even while the daily browser tab is in front.
(() => {
  const PREFIX = "Agent — ";

  const apply = () => {
    const current = document.title || "";
    // The extension's own start page is already named for humans.
    if (current === "Agent Browser" || current.startsWith(PREFIX)) return;
    document.title = PREFIX + current;
  };

  const watch = () => {
    const title = document.querySelector("title");
    if (title) {
      new MutationObserver(apply).observe(title, {
        childList: true,
        characterData: true,
        subtree: true,
      });
    }
    if (document.head) {
      new MutationObserver(apply).observe(document.head, {
        childList: true,
        characterData: true,
        subtree: true,
      });
    }
    apply();
  };

  if (document.readyState === "loading") {
    const timer = setInterval(() => {
      if (!document.querySelector("title")) return;
      clearInterval(timer);
      watch();
    }, 50);
    document.addEventListener("DOMContentLoaded", watch, { once: true });
  } else {
    watch();
  }
})();
