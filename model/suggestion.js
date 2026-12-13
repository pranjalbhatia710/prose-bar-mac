// Explicit review only. Never preprocess a request or insert this automatically.
function cleanupPreview(source, channel, model) {
  if (source.length > 3000 || !source.trim() ||
      /[\n\r\t"'“”‘’\x60@#<>:/\\]|\b(?:spell|spelled|literally|pronounce|named|name|quote|word|term|acronym|typed)\b/i.test(source.replace(/(\p{L})['’](?=\p{L})/gu,'$1')) ||
      /\b(?:can\s+can|will\s+Will|may\s+May)\b/.test(source) ||
      /\b(?:Um|Uh|Erm),\s+/.test(source)) return source
  let text = Cleanup.edit(source,model)
  if (text === source) return source
  // When a removed hesitation had two commas, preserve neither comma.
  // Only repair a unique boundary whose unchanged prefix and suffix match exactly.
  const pause = /,\s+(?:um+|uh+|erm+|uhm+),\s+/gi
  for (const m of source.matchAll(pause)) {
    const before = source.slice(0,m.index), after = source.slice(m.index+m[0].length)
    if (text === before+', '+after) text = before+' '+after
  }
  const flags = ProseDesk.issues({...ProseDesk.defaults(),channel,draft:source,result:text})
  return flags.length ? source : text
}
