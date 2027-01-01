import { expect, it, vi } from 'vitest';
import { fitLogo, prepareLogo, readLogoHeader, transparentLogoBounds, MAX_LOGO_BYTES, MAX_LOGO_SOURCE_BYTES } from './LogoImage';

function png(width: number, height: number) {
  const bytes = new Uint8Array(33);
  const data = new DataView(bytes.buffer);
  data.setUint32(0, 0x89504e47); data.setUint32(4, 0x0d0a1a0a);
  data.setUint32(8, 13); data.setUint32(12, 0x49484452);
  data.setUint32(16, width); data.setUint32(20, height);
  return bytes;
}
function jpeg(width: number, height: number) {
  return new Uint8Array([0xff, 0xd8, 0xff, 0xc0, 0, 8, 8, height >> 8, height & 255, width >> 8, width & 255, 1]);
}
function webp(width: number, height: number, animated = false) {
  const bytes = new Uint8Array(30);
  const data = new DataView(bytes.buffer);
  data.setUint32(0, 0x52494646); data.setUint32(4, 22, true); data.setUint32(8, 0x57454250);
  data.setUint32(12, 0x56503858); data.setUint32(16, 10, true); bytes[20] = animated ? 2 : 0;
  for (let i = 0; i < 3; i++) { bytes[24 + i] = ((width - 1) >> (i * 8)) & 255; bytes[27 + i] = ((height - 1) >> (i * 8)) & 255; }
  return bytes;
}

it('detects the three accepted image formats from bytes rather than filename', () => {
  expect(readLogoHeader(png(2170, 725))).toEqual({ mime: 'image/png', width: 2170, height: 725 });
  expect(readLogoHeader(jpeg(640, 320))).toEqual({ mime: 'image/jpeg', width: 640, height: 320 });
  expect(readLogoHeader(webp(800, 300))).toEqual({ mime: 'image/webp', width: 800, height: 300 });
});
it('rejects unknown, malformed, animated, tiny and excessive-dimension source images before decode', () => {
  expect(() => readLogoHeader(new Uint8Array([60, 115, 118, 103, 62]))).toThrow(/valid PNG/);
  expect(() => readLogoHeader(new Uint8Array([255, 216, 255, 192]))).toThrow(/valid PNG/);
  expect(() => readLogoHeader(webp(800, 300, true))).toThrow(/non-animated/);
  expect(() => readLogoHeader(png(64, 63))).toThrow(/at least 64/);
  expect(() => readLogoHeader(png(8193, 100))).toThrow(/8192/);
  expect(() => readLogoHeader(png(8192, 8192))).toThrow(/32 megapixels/);
  expect(readLogoHeader(png(160, 64)).height).toBe(64);
});
it('preserves the aspect ratio of the reported ACME logo without enlarging small images', () => {
  expect(fitLogo(2170, 725)).toEqual({ width: 2048, height: 684 });
  expect(fitLogo(725, 2170)).toEqual({ width: 684, height: 2048 });
  expect(fitLogo(160, 64)).toEqual({ width: 160, height: 64 });
});
it('prepares only the normalized PNG and reduces dimensions again if the encoded size exceeds 1 MiB', async () => {
  const source = new File([jpeg(2170, 725)], 'logo.jpg', { type: 'image/jpeg' });
  Object.defineProperty(source, 'arrayBuffer', { value: async () => jpeg(2170, 725).buffer });
  const close = vi.fn();
  vi.stubGlobal('createImageBitmap', vi.fn().mockResolvedValue({ width: 2170, height: 725, close }));
  const drawImage = vi.fn();
  const context = { drawImage, imageSmoothingQuality: 'low' } as unknown as CanvasRenderingContext2D;
  vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockReturnValue(context);
  vi.spyOn(HTMLCanvasElement.prototype, 'toBlob')
    .mockImplementationOnce(callback => callback(new Blob([new Uint8Array(MAX_LOGO_BYTES + 1)], { type: 'image/png' })))
    .mockImplementationOnce(callback => callback(new Blob([png(1638, 547)], { type: 'image/png' })));
  const result = await prepareLogo(source);
  expect(result).toMatchObject({ width: 1638, height: 547, reduced: true, cropped: false, lowResolution: false });
  expect(result.file).toMatchObject({ name: 'organization-logo.png', type: 'image/png' });
  expect(result.file.size).toBeLessThanOrEqual(MAX_LOGO_BYTES);
  expect(drawImage.mock.calls.map(call => call.slice(3))).toEqual([[2048, 684], [1638, 547]]);
  expect(close).toHaveBeenCalledOnce();
});
it('rejects an excessive source byte size before decoding', async () => {
  const source = new File(['test'], 'logo.png', { type: 'image/png' });
  Object.defineProperty(source, 'size', { value: MAX_LOGO_SOURCE_BYTES + 1 });
  const decode = vi.fn(); vi.stubGlobal('createImageBitmap', decode);
  await expect(prepareLogo(source)).rejects.toThrow(/20 MiB/);
  expect(decode).not.toHaveBeenCalled();
});

function pixels(width: number, height: number, left: number, top: number, right: number, bottom: number, alpha = 255) {
  const data = new Uint8ClampedArray(width * height * 4);
  for (let y = top; y < bottom; y++) {
    for (let x = left; x < right; x++) data[(y * width + x) * 4 + 3] = alpha;
  }
  return data;
}

it('crops fully transparent margins and retains partially transparent boundary pixels above the margin threshold', () => {
  expect(transparentLogoBounds(pixels(300, 200, 10, 20, 190, 150, 3), 300, 200))
    .toEqual({ x: 10, y: 20, width: 180, height: 130 });
});

it('does not crop opaque backgrounds or artwork touching opposite edges', () => {
  expect(transparentLogoBounds(pixels(300, 200, 0, 0, 300, 200), 300, 200))
    .toEqual({ x: 0, y: 0, width: 300, height: 200 });
});

it('retains enough transparent padding to preserve minimum stored dimensions', () => {
  expect(transparentLogoBounds(pixels(160, 64, 12, 8, 148, 56), 160, 64))
    .toEqual({ x: 12, y: 0, width: 136, height: 64 });
  expect(transparentLogoBounds(pixels(100, 100, 97, 97, 100, 100), 100, 100))
    .toEqual({ x: 36, y: 36, width: 64, height: 64 });
});

it('rejects a completely transparent logo', () => {
  expect(() => transparentLogoBounds(new Uint8ClampedArray(64 * 64 * 4), 64, 64))
    .toThrow(/completely transparent/);
});

it('uploads only the trimmed static PNG while keeping the original file untouched', async () => {
  const source = new File([png(300, 200)], 'padded.png', { type: 'image/png' });
  Object.defineProperty(source, 'arrayBuffer', { value: async () => png(300, 200).buffer });
  const close = vi.fn();
  vi.stubGlobal('createImageBitmap', vi.fn().mockResolvedValue({ width: 300, height: 200, close }));
  const drawImage = vi.fn();
  const context = { drawImage, getImageData: vi.fn().mockReturnValue({ data: pixels(300, 200, 10, 20, 190, 150) }) } as unknown as CanvasRenderingContext2D;
  vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockReturnValue(context);
  vi.spyOn(HTMLCanvasElement.prototype, 'toBlob').mockImplementation(callback => callback(new Blob([png(180, 130)], { type: 'image/png' })));
  const result = await prepareLogo(source);
  expect(result).toMatchObject({ width: 180, height: 130, reduced: false, cropped: true, lowResolution: true });
  expect(drawImage).toHaveBeenLastCalledWith(expect.any(HTMLCanvasElement), 10, 20, 180, 130, 0, 0, 180, 130);
  expect(result.file.name).toBe('organization-logo.png');
  expect(source.name).toBe('padded.png');
  expect(close).toHaveBeenCalledOnce();
});

it('ignores near-invisible outer-margin artifacts without losing visible antialiased edges', () => {
  const data = pixels(2048, 684, 45, 81, 1524, 608);
  const alpha = (x: number, y: number, value: number) => { data[(y * 2048 + x) * 4 + 3] = value; };
  alpha(43, 50, 1);
  alpha(1994, 653, 1);
  alpha(1900, 40, 2);
  alpha(44, 100, 3);
  expect(transparentLogoBounds(data, 2048, 684)).toEqual({ x: 44, y: 81, width: 1480, height: 527 });
  expect(data[(100 * 2048 + 44) * 4 + 3]).toBe(3);
  expect(data[(653 * 2048 + 1994) * 4 + 3]).toBe(1);
});

it('rejects a logo containing only near-invisible pixels', () => {
  expect(() => transparentLogoBounds(pixels(64, 64, 0, 0, 64, 64, 2), 64, 64))
    .toThrow(/nearly invisible/);
});
