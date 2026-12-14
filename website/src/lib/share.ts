/**
 * Shareable links: page state, compressed, in the URL fragment (after #),
 * which browsers never send to a server.
 */

const toBase64Url = (bytes: Uint8Array) => {
  // In pieces: spreading a large array into one call overflows the stack.
  let binary = "";
  for (let i = 0; i < bytes.length; i += 0x8000) binary += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(binary).replaceAll("+", "-").replaceAll("/", "_").replace(/=+$/, "");
};
const fromBase64Url = (s: string) => Uint8Array.from(atob(s.replaceAll("-", "+").replaceAll("_", "/")), (c) => c.charCodeAt(0));

async function pipe(bytes: Uint8Array, stream: CompressionStream | DecompressionStream): Promise<Uint8Array> {
  return new Uint8Array(await new Response(new Blob([bytes as BlobPart]).stream().pipeThrough(stream)).arrayBuffer());
}

/** JSON state as a compact URL-safe string. */
export async function encodeState(state: unknown): Promise<string> {
  return toBase64Url(await pipe(new TextEncoder().encode(JSON.stringify(state)), new CompressionStream("deflate-raw")));
}

/** The longest link state read (compressed, base64url characters): a longer one is not decompressed. */
export const MAX_SHARED_LENGTH = 1024 * 1024;
/** The most state a link may hold once decompressed (bytes of JSON text): decompressing stops past it. */
export const MAX_SHARED_BYTES = 2 * 1024 * 1024;

/** `bytes` inflated, at most `max` bytes of it: undefined as soon as there is more (the rest is never decompressed). */
async function inflate(bytes: Uint8Array, max: number): Promise<Uint8Array | undefined> {
  const reader = new Blob([bytes as BlobPart]).stream().pipeThrough(new DecompressionStream("deflate-raw")).getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.length;
    if (total > max) {
      await reader.cancel().catch(() => undefined);
      return undefined;
    }
    chunks.push(value);
  }
  const out = new Uint8Array(total);
  let at = 0;
  for (const chunk of chunks) {
    out.set(chunk, at);
    at += chunk.length;
  }
  return out;
}

/** The JSON state back, or undefined if the string is damaged or holds more than a link may (the page then starts as it would without one). */
export async function decodeState(text: string): Promise<unknown> {
  if (text.length > MAX_SHARED_LENGTH) return undefined;
  try {
    const bytes = await inflate(fromBase64Url(text), MAX_SHARED_BYTES);
    return bytes === undefined ? undefined : (JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(bytes)) as unknown);
  } catch {
    return undefined;
  }
}

/** Copy the current address, and say so on the button for a moment. */
export async function copyLink(button: HTMLElement): Promise<void> {
  try {
    await navigator.clipboard.writeText(location.href);
    button.dataset.done = "Link copied";
  } catch {
    button.dataset.done = "Copy the address bar";
  }
  setTimeout(() => delete button.dataset.done, 1800);
}

/** Copy a text, and say so on the button for a moment. */
export async function copyText(button: HTMLElement, text: string): Promise<void> {
  try {
    await navigator.clipboard.writeText(text);
    button.dataset.done = "Copied";
  } catch {
    button.dataset.done = "Couldn't copy";
  }
  setTimeout(() => delete button.dataset.done, 1500);
}
