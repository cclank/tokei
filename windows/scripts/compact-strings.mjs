// Keep quoted text and escape sequences byte-for-byte. Strip only syntax
// that parseStrings skips, even when comments contain quoted examples.
export function compactStrings(source) {
  return source.replace(/"(?:\\[\s\S]|[^"\\])*"|\/\*[\s\S]*?\*\/|\/\/[^\n]*|\s+/g,
    token => token.startsWith('"') ? token : "");
}

// The three non-Chinese translations use English for missing entries. Merge at
// build time in English key order to preserve the collector's template priority.
export function withEnglishFallback(english, translated) {
  const merged = new Map();
  const assignment = /("(?:\\[\s\S]|[^"\\])*")="(?:\\[\s\S]|[^"\\])*";/gy;
  for (const source of [english, translated]) {
    const compact = compactStrings(source);
    assignment.lastIndex = 0;
    while (assignment.lastIndex < compact.length) {
      const entry = assignment.exec(compact);
      if (!entry) throw new Error("Unexpected .strings record while compiling translations");
      merged.set(entry[1], entry[0]);
    }
  }
  return [...merged.values()].join("");
}
