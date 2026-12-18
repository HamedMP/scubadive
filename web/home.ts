import {startSurface} from "./surface.js";

const shots: Record<string, [string,string]> = {
  live: ["Live","Scubadive Live Home on Mac with the Start Live button"],
  phone: ["Phone","Phone pairing, screen sharing and audio input controls"],
  settings: ["Settings","Keychain status and separate controls for screen, browser and memory access"],
  guide: ["Getting started","Getting started with microphone, screen and phone setup"]
};

export function openSite(fragment: string) {
  const shot = document.querySelector<HTMLImageElement>("#shot")!;
  const caption = document.querySelector("#site figcaption span")!;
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
  const canvas = surface.querySelector("canvas")!;
  const motion = document.querySelector("#motion")!;
  const reduced = matchMedia("(prefers-reduced-motion: reduce)");
  const sea = startSurface(canvas);
  if (!sea) canvas.hidden = true;
  let frame = 0;

  function depth() {
    frame = 0;
    const distance = window.scrollY / surface.offsetHeight;
    const hidden = distance <= 0 || document.getElementById("guides")!.getBoundingClientRect().top <= 0;
    const paused = document.body.classList.contains("paused");
    const blend = paused || reduced.matches ? Number(distance >= 1) :
      Math.max(0, Math.min(1, (distance - .78) / .22));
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
  window.addEventListener("scroll",schedule,{passive:true});
  window.addEventListener("resize",schedule);
  window.addEventListener("oceanchange",schedule);
  depth();
}
