// Keep quoted text and escape sequences byte-for-byte. Strip only syntax
// that parseStrings skips, even when comments contain quoted examples.
export function compactStrings(source) {
  return source.replace(/"(?:\\[\s\S]|[^"\\])*"|\/\*[\s\S]*?\*\/|\/\/[^\n]*|\s+/g,
    token => token.startsWith('"') ? token : "");
}
