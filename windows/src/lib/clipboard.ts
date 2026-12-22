export function canvasPNG(canvas: HTMLCanvasElement): Promise<Blob> {
  return new Promise<Blob>((resolve, reject) => {
    canvas.toBlob((blob) => (blob ? resolve(blob) : reject(new Error("toBlob failed"))), "image/png");
  });
}

/**
 * 写进剪贴板。ClipboardItem 直接收 Promise：在点击的同一拍里调用 clipboard.write，
 * 不会因为画图耗时丢掉用户手势；不支持 Promise 的环境再等图画完重写一次。
 */
export async function writePNG(render: () => Promise<Blob>): Promise<boolean> {
  if (typeof ClipboardItem === "undefined" || !navigator.clipboard?.write) return false;
  let blob: Promise<Blob>;
  try {
    blob = render();
  } catch (err) {
    console.error(err);
    return false;
  }
  blob.catch(() => undefined);
  try {
    await navigator.clipboard.write([new ClipboardItem({ "image/png": blob })]);
    return true;
  } catch {
    try {
      const resolved = await blob;
      await navigator.clipboard.write([new ClipboardItem({ "image/png": resolved })]);
      return true;
    } catch (err) {
      console.error(err);
      return false;
    }
  }
}
