// Only the public build has a homepage. Native hosts keep their pairing entry.
import { savedPair } from "./pairing.js";

async function openPage() {
  const fragment = location.hash.slice(1);
  const invite = /^[a-f0-9]{64}$/i.test(fragment);
  const template = document.querySelector<HTMLTemplateElement>("#homepage")!;
  if (location.pathname !== "/" || invite ||
      (location.search !== "?explore" && await savedPair())) {
    template.remove();
    await Promise.all([import("./app.js"), import("./ocean.js"), import("./reef.js")]);
    return;
  }
  document.querySelector<HTMLLinkElement>('link[rel="stylesheet"]')!.disabled = true;
  document.querySelector<HTMLLinkElement>("#site-style")!.media = "all";
  document.querySelector<HTMLMetaElement>('meta[name="color-scheme"]')!.content = "light";
  document.querySelector<HTMLMetaElement>('meta[name="theme-color"]')!.content = "#a5dfff";
  document.body.removeAttribute("data-state");
  document.body.className = "site";
  document.body.replaceChildren(template.content);
  if (fragment) document.getElementById(fragment)?.scrollIntoView({behavior: "instant"});
  await import("./lagoon/dive.js");
}

void openPage();
