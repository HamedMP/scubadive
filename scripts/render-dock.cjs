// One editable mark, with the appropriate outer mask for each platform.
const { chromium } = require("playwright-core");
const { readFileSync, writeFileSync } = require("node:fs");
(async () => {
  require("node:fs").mkdirSync("target/screens", { recursive: true });
  const browser = await chromium.launch({
    executablePath: process.env.CHROMIUM,
  });
  try {
    const page = await browser.newPage({
      viewport: { width: 1024, height: 1024 },
    });
    const icon = readFileSync("brand/Dock.svg", "utf8");
    for (const mac of [true, false]) {
      const size = mac ? 824 : 1024;
      const svg = mac
        ? icon
        : icon.replace(
            /<rect .*?\/>/,
            '<rect width="1024" height="1024" fill="url(#depth)"/>',
          );
      await page.setContent(
        "<style>body{display:grid;place-items:center;margin:0;height:100vh}svg{width:" +
          size +
          "px;height:auto}</style>" +
          svg,
      );
      await page.screenshot({
        path: mac
          ? "brand/Mac.png"
          : "ios/Scubadive/Assets.xcassets/AppIcon.appiconset/AppIcon.png",
        omitBackground: mac,
      });
    }
    // The full tile in the app, the transparent mark on glass and in the notch.
    const pearl = icon.replace(/^  <rect .*?\/>\n/m, "")
      .replace('viewBox="0 0 1024 1024"', 'viewBox="98 80 852 852"');
    writeFileSync("web/favicon.svg", pearl
      .replace('stroke="#d4f7ff" stroke-width="6"', 'stroke="#092249" stroke-width="32"'));
    for (const [svg, path] of [[icon, "web/shots/badge.png"], [pearl, "brand/Pearl.png"]]) {
      await page.setContent("<style>body{margin:0}svg{width:512px;height:512px}</style>" + svg);
      await page.screenshot({path, omitBackground: true, clip: {x: 0, y: 0, width: 512, height: 512}});
    }
    await page.setContent(
      "<style>body{height:220px;margin:0;background:#39a4eb;display:flex;align-items:center;gap:12px;padding:24px}svg{height:auto;filter:drop-shadow(0 2px 3px #00234c77)}</style>" +
        [32, 54, 110, 220]
          .map((size) => icon.replace('width="1024"', 'width="' + size + '"'))
          .join(""),
    );
    await page.screenshot({
      path: "target/screens/icons.png",
      clip: { x: 0, y: 0, width: 500, height: 270 },
    });
  } finally {
    await browser.close();
  }
})();
