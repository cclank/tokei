import { invoke } from "@tauri-apps/api/core";
import { canvasPNG, writePNG } from "../../../lib/clipboard";
import { inTauri } from "../../../lib/collector";
import type { ReceiptMeta } from "./schema";

interface ReceiptImage {
  slide: string;
  index: number;
  canvas: HTMLCanvasElement;
}

export async function copyReceipt(canvas: HTMLCanvasElement): Promise<void> {
  if (!(await writePNG(() => canvasPNG(canvas)))) throw new Error("PNG clipboard unavailable");
}

/** Some embedded WebViews only support text sharing. Keep the PNG copy
 * action available everywhere and offer the picker only for file shares. */
export function canShareReceipt(): boolean {
  try {
    return typeof navigator.share === "function" &&
      navigator.canShare?.({ files: [new File([], "Tokei.png", { type: "image/png" })] }) === true;
  } catch { return false; }
}

export async function shareReceipt(canvas: HTMLCanvasElement, year: number, wholeYear: boolean) {
  const blob = await canvasPNG(canvas);
  const file = new File([blob], `Tokei-${year}-${wholeYear ? "long" : "page"}.png`, { type: "image/png" });
  if (!navigator.canShare?.({ files: [file] })) throw new Error("PNG sharing unavailable");
  try {
    await navigator.share({ files: [file] });
  } catch (error) {
    if (!(error instanceof DOMException && error.name === "AbortError")) throw error;
  }
}

export async function copyCaption(text: string): Promise<void> {
  await navigator.clipboard.writeText(text);
}

export async function saveReceipts(
  year: number,
  format: ReceiptMeta["format"],
  slides: ReceiptImage[],
): Promise<void> {
  if (!Number.isInteger(year) || year < 1000 || year > 9999 || !slides.length || slides.length > 10) {
    throw new Error("Invalid receipt set");
  }
  for (const { canvas, slide, index } of slides) {
    if (canvas.width !== 1080 || canvas.height !== (format === "story" ? 1920 : 1350) ||
        !/^[a-z]{1,16}$/.test(slide) || !Number.isInteger(index) || index < 0 || index >= 10) {
      throw new Error("Invalid receipt page");
    }
  }
  // Capture every canvas before awaiting any encoding. A subsequent privacy
  // change or year selection cannot substitute another page mid-export.
  const images = await Promise.all(slides.map(({ canvas }) => canvasPNG(canvas)));
  if (inTauri) {
    // One binary IPC request keeps the set together without turning several
    // megabytes of PNGs into JSON arrays of individual byte values.
    const pages = slides.map(({ slide, index }, i) => ({ slide, index, size: images[i].size }));
    await invoke("save_wrapped", await new Blob(images).arrayBuffer(), {
      headers: { "x-tokei-receipts": JSON.stringify({ year, format, pages }) },
    });
    return;
  }

  // Browser development builds have no access to the native Downloads folder.
  const shape = format === "story" ? "9x16" : "4x5";
  slides.forEach(({ slide, index }, i) => {
    const link = document.createElement("a");
    link.href = URL.createObjectURL(images[i]);
    link.download = `Tokei-Wrapped-${year}-${String(index + 1).padStart(2, "0")}-${slide}-${shape}.png`;
    link.click();
    setTimeout(() => URL.revokeObjectURL(link.href), 30_000);
  });
}
