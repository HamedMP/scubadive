const shots: Record<string, [string, string]> = {
  live: ["Live", "Scubadive Live Home on Mac with the Start Live button"],
  phone: ["Phone", "Phone pairing, screen sharing and audio input controls"],
  history: [
    "History",
    "Sample Mac Live session showing the conversation, app activity and diagnostics",
  ],
  settings: [
    "Settings",
    "Keychain status, call duration, Live mode and caption controls",
  ],
  guide: [
    "Getting started",
    "Getting started with microphone, screen and phone setup",
  ],
};

export function openSite(fragment: string) {
  // Browsers can eagerly fetch lazy images when the landing template is
  // mounted. Start loading only as the visitor approaches the screenshots.
  const previews = document.querySelectorAll<HTMLImageElement>(
    "#site img[data-src]",
  );
  const load = (img: HTMLImageElement) => {
    // A user may already have chosen another tab in the Mac preview.
    if (!img.hasAttribute("src")) img.src = img.dataset.src!;
    delete img.dataset.src;
  };
  if ("IntersectionObserver" in window) {
    const observer = new IntersectionObserver(
      (entries) => {
        for (const entry of entries) {
          if (!entry.isIntersecting) continue;
          observer.unobserve(entry.target);
          load(entry.target as HTMLImageElement);
        }
      },
      { rootMargin: "640px 0px" },
    );
    previews.forEach((img) => observer.observe(img));
  } else previews.forEach(load);

  const shot = document.querySelector<HTMLImageElement>("#shot")!;
  const caption = document.querySelector(".mac-preview figcaption span")!;
  const choices =
    document.querySelectorAll<HTMLButtonElement>("#site [data-shot]");
  const reduced = matchMedia("(prefers-reduced-motion: reduce)");
  const moving = () =>
    !reduced.matches && !document.body.classList.contains("paused");
  const timing = { duration: 210, easing: "cubic-bezier(.2,.8,.2,1)" };
  let selection = 0;
  let failed = false;
  shot.addEventListener("error", () => {
    if (selection === 0) {
      failed = true;
      caption.textContent = "Screenshot unavailable. Select Live to retry.";
    }
  });
  for (const button of choices) {
    button.addEventListener("click", async (event) => {
      if (!failed && button.getAttribute("aria-expanded") === "true") return;
      failed = false;
      const request = ++selection;
      const animate = moving() && event.detail !== 0;
      const positions = Array.from(
        choices,
        (item) => item.getBoundingClientRect().top,
      );
      for (const item of choices) {
        const expanded = item === button;
        item.setAttribute("aria-expanded", String(expanded));
        const panel = document.getElementById(
          item.getAttribute("aria-controls")!,
        )!;
        panel.hidden = !expanded;
        if (expanded && animate)
          panel.animate([{ opacity: 0 }, { opacity: 1 }], timing);
        item.getAnimations().forEach((effect) => effect.cancel());
      }
      if (animate) {
        const offsets = Array.from(
          choices,
          (item, i) => positions[i] - item.getBoundingClientRect().top,
        );
        choices.forEach((item, i) => {
          if (offsets[i])
            item.animate(
              [
                { transform: "translateY(" + offsets[i] + "px)" },
                { transform: "none" },
              ],
              timing,
            );
        });
      }
      // Decode first. A slower response must never replace a newer selection.
      const key = button.dataset.shot!;
      const [title, alt] = shots[key];
      const next = new Image();
      next.src = "/shots/" + key + ".png";
      try {
        await next.decode();
      } catch {
        if (request === selection) {
          failed = true;
          caption.textContent = "Screenshot unavailable. Select " + title + " to retry.";
        }
        return;
      }
      if (request !== selection) return;
      if (animate && moving() && shot.naturalWidth && shot.src !== next.src) {
        const old = shot.cloneNode() as HTMLImageElement;
        old.removeAttribute("id");
        old.className = "previous";
        old.alt = "";
        shot.parentElement!.querySelector(".previous")?.remove();
        shot.after(old);
        old.animate([{ opacity: 1 }, { opacity: 0 }], timing).onfinish = () =>
          old.remove();
      }
      shot.src = next.src;
      shot.alt = alt;
      caption.textContent = title;
    });
  }

  const scene = document.getElementById("explore")!;
  scene.prepend(document.getElementById("reef")!);
  window.dispatchEvent(new Event("depthchange"));
  if ("ResizeObserver" in window) {
    new ResizeObserver(() =>
      window.dispatchEvent(new Event("depthchange")),
    ).observe(scene);
  }
  if ("IntersectionObserver" in window) {
    const visibility = new IntersectionObserver(([entry]) => {
      document.body.classList.toggle("away", !entry.isIntersecting);
      window.dispatchEvent(new Event("depthchange"));
    });
    visibility.observe(scene);
    const reveal = new IntersectionObserver((entries) => {
      for (const entry of entries) {
        if (!entry.isIntersecting) continue;
        reveal.unobserve(entry.target);
        if (moving())
          entry.target.animate(
            [
              { opacity: 0.4, transform: "translateY(15px)" },
              { opacity: 1, transform: "none" },
            ],
            { ...timing, duration: 390 },
          );
      }
    });
    document
      .querySelectorAll("#site section figure")
      .forEach((figure) => reveal.observe(figure));
  }
  if (fragment && fragment !== "explore")
    document.getElementById(fragment)?.scrollIntoView({ behavior: "instant" });
}
