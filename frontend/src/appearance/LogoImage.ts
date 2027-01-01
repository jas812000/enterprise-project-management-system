// Source images are decoded locally. Only bounded, static PNG bytes are uploaded.
export const MAX_LOGO_SOURCE_BYTES = 20 * 1024 * 1024;
export const MAX_LOGO_SOURCE_DIMENSION = 8192;
export const MAX_LOGO_SOURCE_PIXELS = 32_000_000;
export const MIN_LOGO_DIMENSION = 64;
export const MAX_LOGO_DIMENSION = 2048;
export const MAX_LOGO_BYTES = 1024 * 1024;

type ImageSize = { width: number; height: number };
type CropBounds = ImageSize & { x: number; y: number };
type ImageHeader = ImageSize & { mime: 'image/png' | 'image/jpeg' | 'image/webp' };
export type PreparedLogo = ImageSize & { file: File; reduced: boolean; cropped: boolean; lowResolution: boolean };
// Ignore only near-invisible outer-margin artifacts (at most 2/255 opacity).
const LOGO_MARGIN_ALPHA = 2;
const invalidImage = 'Choose a valid PNG, JPEG or WebP image.';

function jpegSize(bytes: Uint8Array, view: DataView): ImageSize {
  let offset = 2;
  while (offset + 4 <= bytes.length && bytes[offset] === 0xff) {
    while (bytes[offset] === 0xff) offset += 1;
    if (offset >= bytes.length) break;
    const marker = bytes[offset++];
    if (marker === 0xd9 || marker === 0xda || offset + 2 > bytes.length) break;
    const length = view.getUint16(offset);
    if (length < 2 || offset + length > bytes.length) break;
    if ((marker >= 0xc0 && marker <= 0xcf) && ![0xc4, 0xc8, 0xcc].includes(marker)) {
      if (length < 8) break;
      return { height: view.getUint16(offset + 3), width: view.getUint16(offset + 5) };
    }
    offset += length;
  }
  throw new Error(invalidImage);
}

function webpSize(bytes: Uint8Array, view: DataView): ImageSize {
  if (bytes.length < 25 || view.getUint32(4, true) + 8 !== bytes.length) throw new Error(invalidImage);
  const type = String.fromCharCode(...bytes.subarray(12, 16));
  const length = view.getUint32(16, true);
  if (length + 20 > bytes.length) throw new Error(invalidImage);
  if (type === 'VP8X' && length >= 10) {
    if (bytes[20] & 2) throw new Error('Choose a non-animated logo image.');
    return { width: 1 + bytes[24] + bytes[25] * 256 + bytes[26] * 65536,
      height: 1 + bytes[27] + bytes[28] * 256 + bytes[29] * 65536 };
  }
  if (type === 'VP8L' && length >= 5 && bytes[20] === 0x2f) {
    const packed = view.getUint32(21, true);
    return { width: (packed & 0x3fff) + 1, height: ((packed >>> 14) & 0x3fff) + 1 };
  }
  if (type === 'VP8 ' && length >= 10 && bytes[23] === 0x9d && bytes[24] === 1 && bytes[25] === 0x2a) {
    return { width: view.getUint16(26, true) & 0x3fff, height: view.getUint16(28, true) & 0x3fff };
  }
  throw new Error(invalidImage);
}

function validateSize({ width, height }: ImageSize) {
  if (width < MIN_LOGO_DIMENSION || height < MIN_LOGO_DIMENSION) {
    throw new Error('Logo width and height must each be at least 64 pixels. A higher resolution is recommended for reports.');
  }
  if (width > MAX_LOGO_SOURCE_DIMENSION || height > MAX_LOGO_SOURCE_DIMENSION || width * height > MAX_LOGO_SOURCE_PIXELS) {
    throw new Error('Choose an image no larger than 8192 × 8192 pixels and 32 megapixels.');
  }
}

export function readLogoHeader(bytes: Uint8Array): ImageHeader {
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  let header: ImageHeader;
  if (bytes.length >= 33 && view.getUint32(0) === 0x89504e47 && view.getUint32(4) === 0x0d0a1a0a
      && view.getUint32(8) === 13 && view.getUint32(12) === 0x49484452) {
    header = { mime: 'image/png', width: view.getUint32(16), height: view.getUint32(20) };
  } else if (bytes.length >= 4 && view.getUint16(0) === 0xffd8) {
    header = { mime: 'image/jpeg', ...jpegSize(bytes, view) };
  } else if (bytes.length >= 20 && view.getUint32(0) === 0x52494646 && view.getUint32(8) === 0x57454250) {
    header = { mime: 'image/webp', ...webpSize(bytes, view) };
  } else throw new Error(invalidImage);
  validateSize(header);
  return header;
}

export function fitLogo(width: number, height: number, maximum = MAX_LOGO_DIMENSION): ImageSize {
  const scale = Math.min(1, maximum / Math.max(width, height));
  return { width: Math.max(1, Math.round(width * scale)), height: Math.max(1, Math.round(height * scale)) };
}

// Preserve visible artwork, including antialiased edges above the margin opacity threshold.
// Pixels within the resulting crop are not altered; opaque backgrounds are never inferred.
export function transparentLogoBounds(data: Uint8ClampedArray, width: number, height: number): CropBounds {
  let left = width;
  let right = -1;
  let top = height;
  let bottom = -1;
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      if (data[(y * width + x) * 4 + 3] > LOGO_MARGIN_ALPHA) {
        left = Math.min(left, x);
        right = Math.max(right, x);
        top = Math.min(top, y);
        bottom = Math.max(bottom, y);
      }
    }
  }
  if (right < 0) throw new Error('This logo is completely transparent or nearly invisible. Choose an image with visible artwork.');
  const cropWidth = Math.max(right - left + 1, Math.min(width, MIN_LOGO_DIMENSION));
  const cropHeight = Math.max(bottom - top + 1, Math.min(height, MIN_LOGO_DIMENSION));
  return {
    x: Math.min(left, Math.max(0, Math.min(width - cropWidth, Math.floor((left + right + 1 - cropWidth) / 2)))),
    y: Math.min(top, Math.max(0, Math.min(height - cropHeight, Math.floor((top + bottom + 1 - cropHeight) / 2)))),
    width: cropWidth, height: cropHeight,
  };
}

function drawLogo(source: CanvasImageSource, size: ImageSize): HTMLCanvasElement {
  const canvas = document.createElement('canvas');
  canvas.width = size.width;
  canvas.height = size.height;
  const context = canvas.getContext('2d');
  if (!context) throw new Error('Unable to prepare the logo in this browser.');
  context.imageSmoothingQuality = 'high';
  context.drawImage(source, 0, 0, size.width, size.height);
  return canvas;
}

function trimTransparentMargins(canvas: HTMLCanvasElement): HTMLCanvasElement {
  const context = canvas.getContext('2d');
  if (!context) throw new Error('Unable to prepare the logo in this browser.');
  const { width, height } = canvas;
  const bounds = transparentLogoBounds(context.getImageData(0, 0, width, height).data, width, height);
  if (bounds.width === width && bounds.height === height) return canvas;
  const cropped = document.createElement('canvas');
  cropped.width = bounds.width;
  cropped.height = bounds.height;
  const croppedContext = cropped.getContext('2d');
  if (!croppedContext) throw new Error('Unable to prepare the logo in this browser.');
  croppedContext.drawImage(canvas, bounds.x, bounds.y, bounds.width, bounds.height, 0, 0, bounds.width, bounds.height);
  return cropped;
}

function encode(canvas: HTMLCanvasElement): Promise<Blob> {
  return new Promise((resolve, reject) => canvas.toBlob(blob => {
    if (blob && blob.type === 'image/png') resolve(blob);
    else reject(new Error('Unable to prepare the PNG logo. Try another image.'));
  }, 'image/png'));
}

export async function prepareLogo(file: File): Promise<PreparedLogo> {
  if (file.size === 0 || file.size > MAX_LOGO_SOURCE_BYTES) throw new Error('Choose an image no larger than 20 MiB.');
  const bytes = new Uint8Array(await file.arrayBuffer());
  const header = readLogoHeader(bytes);
  let bitmap: ImageBitmap;
  try { bitmap = await createImageBitmap(new Blob([file], { type: header.mime })); }
  catch { throw new Error('Unable to open this image. Choose a valid PNG, JPEG or WebP file.'); }
  try {
    validateSize(bitmap);
    const initialSize = fitLogo(bitmap.width, bitmap.height);
    let canvas = drawLogo(bitmap, initialSize);
    // Read pixels only on a bounded (at most 2048 × 2048) canvas. JPEG has no alpha.
    const normalized = header.mime === 'image/jpeg' ? canvas : trimTransparentMargins(canvas);
    const cropped = normalized !== canvas;
    const source = cropped ? normalized : bitmap;
    canvas = normalized;
    let size = { width: canvas.width, height: canvas.height };
    let reduced = initialSize.width !== bitmap.width || initialSize.height !== bitmap.height;
    while (size.width >= MIN_LOGO_DIMENSION && size.height >= MIN_LOGO_DIMENSION) {
      const blob = await encode(canvas);
      if (blob.size <= MAX_LOGO_BYTES) {
        return { ...size, file: new File([blob], 'organization-logo.png', { type: 'image/png' }),
          reduced, cropped, lowResolution: Math.max(size.width, size.height) < 600 || Math.min(size.width, size.height) < 200 };
      }
      size = fitLogo(source.width, source.height, Math.floor(Math.max(size.width, size.height) * 0.8));
      reduced = true;
      if (size.width >= MIN_LOGO_DIMENSION && size.height >= MIN_LOGO_DIMENSION) canvas = drawLogo(source, size);
    }
    throw new Error('This image cannot be prepared within the logo storage limit without making it too small. Choose a simpler image.');
  } finally { bitmap.close(); }
}
