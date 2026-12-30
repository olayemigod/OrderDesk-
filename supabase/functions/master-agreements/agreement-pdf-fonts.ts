// Bundled, licensed fonts; no external fetch or filesystem dependency.
import regular from './agreement-font-regular.ts';
import bold from './agreement-font-bold.ts';
import italic from './agreement-font-italic.ts';

export async function agreementPdfFontBytes(style: 'regular' | 'bold' | 'italic'): Promise<Uint8Array> {
  const encoded = { regular, bold, italic }[style];
  const compressed = Uint8Array.from(atob(encoded), (character) => character.charCodeAt(0));
  const stream = new Blob([compressed]).stream().pipeThrough(new DecompressionStream('gzip'));
  return new Uint8Array(await new Response(stream).arrayBuffer());
}
