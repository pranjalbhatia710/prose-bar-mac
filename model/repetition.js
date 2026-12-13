// Repetition can express grammar, a name, emphasis or a spoken digit.
// Keep the counts, regardless of punctuation or capitalization in the edit.
function lostRepetition(source, draft) {
  if (source === draft || source.length > 12000 || draft.length > 12000) return false
  const pairs = text => {
    const out = new Map()
    for (const m of text.matchAll(/\b([a-z]+)(?=[, \t]+\1\b)/gi)) {
      const word = m[1].toLowerCase()
      const title = /^[A-Z][a-zA-Z]+[, \t]+[A-Z]/.test(text.slice(m.index,m.index+2*word.length+6))
      if (title || /^(is|am|are|was|were|be|been|had|have|has|can|could|will|would|shall|should|must|might|may|do|does|did|in|that|please|so|no|not|very|really|much|way|wait|like|bye|old|long|zero|one|two|three|four|five|six|seven|eight|nine)$/.test(word))
        out.set(word, (out.get(word) || 0) + 1)
    }
    return out
  }
  const expected = pairs(source)
  if (!expected.size) return false
  const counts = new Map()
  for (const m of draft.matchAll(/\b([a-z]+)(?=[, \t]+\1\b)/gi)) {
    const word = m[1].toLowerCase()
    counts.set(word,(counts.get(word) || 0) + 1)
  }
  for (const [word,total] of expected) if ((counts.get(word) || 0) < total) return true
  return false
}
