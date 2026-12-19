import {startSurface} from "./surface.js";

const shots: Record<string, [string,string]> = {
  live: ["Live","Scubadive Live Home on Mac with the Start Live button"],
  phone: ["Phone","Phone pairing, screen sharing and audio input controls"],
  history: ["History","Sample Mac Live session showing the conversation, app activity and diagnostics"],
  settings: ["Settings","Keychain status, spoken replies, captions and trusted phone control"],
  guide: ["Getting started","Getting started with microphone, screen and phone setup"]
};

export function openSite(fragment: string) {
  // Browsers can eagerly fetch lazy images when the landing template is
  // mounted. Start loading only as the visitor approaches the screenshots.
  const previews = document.querySelectorAll<HTMLImageElement>("#site img[data-src]");
  const load = (img: HTMLImageElement) => {
    // A user may already have chosen another tab in the Mac preview.
    if (!img.hasAttribute("src")) img.src = img.dataset.src!;
    delete img.dataset.src;
  };
  if ("IntersectionObserver" in window) {
    const observer = new IntersectionObserver(entries => {
      for (const entry of entries) {
        if (!entry.isIntersecting) continue;
        observer.unobserve(entry.target);
        load(entry.target as HTMLImageElement);
      }
    }, { rootMargin: "640px 0px" });
    previews.forEach(img => observer.observe(img));
  } else previews.forEach(load);

  const shot = document.querySelector<HTMLImageElement>("#shot")!;
  const caption = document.querySelector(".mac-preview figcaption span")!;
  const choices = document.querySelectorAll<HTMLButtonElement>("#site [data-shot]");
  for (const button of choices) {
    button.addEventListener("click", () => {
      for (const item of choices) {
        const expanded = item === button;
        item.setAttribute("aria-expanded", String(expanded));
        document.getElementById(item.getAttribute("aria-controls")!)!.hidden = !expanded;
      }
      const key = button.dataset.shot!;
      const [title, alt] = shots[key];
      shot.src = "/shots/" + key + ".png";
      shot.alt = alt;
      caption.textContent = title;
    });
  }

  if (fragment === "features" || fragment === "guides") document.getElementById(fragment)?.scrollIntoView();
  const surface = document.querySelector<HTMLElement>("#surface")!;
  const meniscus = document.querySelector<HTMLElement>("#meniscus")!;
  const canvas = surface.querySelector("canvas")!;
  const motion = document.querySelector("#motion")!;
  const reduced = matchMedia("(prefers-reduced-motion: reduce)");
  const sea = startSurface(canvas);
  if (!sea) canvas.hidden = true;
  const nav = document.querySelector<HTMLElement>("#site .horizon")!;
  const headline = document.querySelector<HTMLElement>("#site .headline")!;
  const descent = document.querySelector<HTMLElement>(".descent")!;
  const visor = descent.querySelector<HTMLElement>(".visor")!;
  const metres = descent.querySelector<HTMLElement>("#metres")!;
  const air = descent.querySelector<HTMLElement>("#air")!;
  const smooth = (fraction: number) => {
    const t = Math.min(1, Math.max(0, fraction));
    return t * t * (3 - 2 * t);
  };
  function dive(distance: number, progress: number, still: boolean) {
    // The mask and header share the same reversible scroll timeline. Leave
    // the final stretch for the header so it is fully back at #features.
    const clear = .86;
    const submerged = still ? window.scrollY > 12 : progress >= clear;
    const reveal = still ? 1 : submerged ? smooth((progress - clear) / (1 - clear))
      : Math.max(0, 1 - Math.max(0, window.scrollY) / nav.offsetHeight);
    nav.classList.toggle("submerged", submerged);
    nav.classList.toggle("out-of-view", reveal === 0);
    nav.style.setProperty("--nav-offset", (reveal - 1) * 100 + "%");

    // All values are illustrative and follow scroll position in both directions.
    const visible = !still && distance > .57 && progress < clear;
    descent.classList.toggle("in-view", visible);
    if (!visible) return;
    const wear = smooth((distance - .57) / .43);
    const leave = smooth((progress - .46) / (clear - .46));
    const submerge = smooth((distance - .67) / 1.1);
    visor.style.opacity = String(smooth(wear * 2.7) * (1 - leave));
    visor.style.transform = "translateY(" + (1 - wear) * -19 + "%) scale(" + (.8 + .2 * wear + .34 * leave) + ")";
    visor.style.setProperty("--fit", String(smooth((wear - .95) * 20)));
    // Clear the gauges before the first lines of copy rise through them.
    const gauges = smooth((distance - .9) / .14) * (1 - smooth((progress - .26) / .2));
    visor.style.setProperty("--boot", String(gauges));
    const depth = 18 * submerge;
    const pressure = Math.round(200 - 22 * submerge);
    metres.textContent = depth.toFixed(1);
    air.textContent = String(pressure);
    metres.closest<HTMLElement>(".gauge")!.style.setProperty("--reading", depth / 30 * 280 + "deg");
    air.closest<HTMLElement>(".gauge")!.style.setProperty("--reading", pressure / 200 * 280 + "deg");
  }
  let frame = 0;

  function depth() {
    frame = 0;
    const height = surface.offsetHeight;
    const belowWaterline = window.scrollY > height + meniscus.offsetHeight;
    const distance = window.scrollY / height;
    const progress = (window.scrollY - height) / Math.max(1, descent.offsetHeight);
    const hidden = distance <= 0 || document.getElementById("guides")!.getBoundingClientRect().top <= 0;
    const paused = document.body.classList.contains("paused");
    const still = paused || reduced.matches;
    dive(distance, progress, still);
    surface.classList.toggle("below", belowWaterline);
    headline.classList.toggle("below", distance > .48);
    // The waterline rises through the view, so the surface only fades at the very end.
    const blend = still ? Number(distance >= 1) : Math.max(0, Math.min(1, (distance - .9) / .1));
    // Sink the camera toward the water as the waterline approaches.
    const sink = still ? 0 : Math.max(0, Math.min(1, distance / .85));
    sea?.setEye(1.15 - .45 * sink * sink * (3 - 2 * sink));
    surface.style.opacity = String(1 - blend * blend * (3 - 2 * blend));
    sea?.setPaused(paused || blend === 1);
    // Pause both underwater renderers when hidden behind the surface or the opaque guides.
    if (hidden !== document.body.classList.contains("above")) {
      document.body.classList.toggle("above",hidden);
      window.dispatchEvent(new Event("depthchange"));
    }
    const label = paused ? "Play ocean animation" : "Pause ocean animation";
    if (motion.getAttribute("aria-label") !== label) motion.setAttribute("aria-label",label);
  }
  function schedule() {
    if (!frame) frame = requestAnimationFrame(depth);
  }
  const demo = document.querySelector<HTMLElement>(".live-demo");
  if (demo && !reduced.matches && "IntersectionObserver" in window) {
    demo.classList.add("await");
    const watch = new IntersectionObserver(entries => {
      if (!entries.some(entry => entry.isIntersecting)) return;
      demo.classList.replace("await", "play");
      watch.disconnect();
    });
    watch.observe(demo.querySelector("ol")!);
  }
  window.addEventListener("scroll",schedule,{passive:true});
  window.addEventListener("resize",schedule);
  window.addEventListener("oceanchange", () => {
    // When paused partway through a fade, settle on the selected word.
    // Keep both timelines aligned so resume cannot expose a second label.
    if (document.body.classList.contains("paused") && !reduced.matches) {
      const slot = headline.querySelector<HTMLElement>(".device-words")!;
      const animations = slot.getAnimations();
      const fade = animations.find(a => a instanceof CSSAnimation && a.animationName === "word-fade");
      const timing = fade?.effect?.getComputedTiming();
      if (timing?.currentIteration != null && getComputedStyle(slot).opacity !== "1") {
        const settled = (timing.currentIteration + .5) * Number(timing.duration);
        for (const animation of animations) animation.currentTime = settled;
      }
    }
    schedule();
  });
  depth();
}
