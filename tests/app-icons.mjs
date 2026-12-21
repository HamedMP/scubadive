import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";

// Compare the artwork inside the platform masks. The Mac tile has a 100 px
// margin, iOS supplies its own corners, and the in-app badge has baked corners.
export async function checkAppIcons(browser) {
  const page = await browser.newPage();
  try {
    const paths = [
      "brand/Dock.svg",
      "brand/Mac.png",
      "ios/Scubadive/Assets.xcassets/AppIcon.appiconset/AppIcon.png",
      "web/shots/badge.png",
      "web/apple-touch-icon.png",
    ];
    const sources = await Promise.all(paths.map(async path =>
      "data:image/" + (path.endsWith(".svg") ? "svg+xml" : "png") + ";base64," +
      (await readFile(path)).toString("base64")));
    const images = await page.evaluate(async urls => {
      const canvas = document.createElement("canvas");
      canvas.width = canvas.height = 180;
      const ctx = canvas.getContext("2d", { willReadFrequently: true });
      ctx.imageSmoothingQuality = "high";
      let reference;
      const decoded = await Promise.all(urls.map(async url => {
        const image = new Image();
        image.src = url;
        await image.decode();
        return image;
      }));
      return decoded.map((image, index) => {
        const margin = index === 1 ? 100 : 0;
        const side = image.width - 2 * margin;
        ctx.clearRect(0, 0, 180, 180);
        ctx.drawImage(image, margin, margin, side, side, 0, 0, 180, 180);
        const pixels = ctx.getImageData(0, 0, 180, 180).data;
        reference ??= pixels;
        let error = 0, count = 0;
        for (let y = 0; y < 180; y++) {
          for (let x = 0; x < 180; x++) {
            if ((x - 90) ** 2 + (y - 90) ** 2 > 85 ** 2) continue;
            const offset = (180 * y + x) * 4;
            for (let i = offset; i < offset + 3; i++) {
              error += Math.abs(pixels[i] - reference[i]);
              count++;
            }
          }
        }
        return { width: image.width, height: image.height, alpha: pixels[3], difference: error / count };
      });
    }, sources);
    for (const [i, image] of images.entries()) {
      const side = [1024, 1024, 1024, 512, 180][i];
      assert.deepEqual([image.width, image.height], [side, side], paths[i]);
      assert.equal(image.alpha, [0, 0, 255, 0, 255][i], paths[i]);
      assert(image.difference < 3, paths[i] + " differs from Dock.svg. Run node scripts/ios-art.mjs --avatar-only");
    }
  } finally {
    await page.close();
  }
}
