// Optional veto for the existing pauseGuard hook. No new deletion candidates.
// A possible filler is presumed meaningful unless a local pause pattern fits.
const PauseEvidence = (() => {
  const subject = /^(i|you|we|they|he|she|it)$/
  const operator = /^(do|does|did|can|could|would|should|will|may|might|must|shall|have|has|had|am|is|are|was|were)$/
  const contracted = /^(?:i|we|you|they|he|she|it)'(?:ll|d|ve|re|s|m)$/
  const opening = /^(?:a|an|the|this|that|these|those|what|why|when|where|who|how)$/

  function veto(tokens, i) {
    const raw = tokens[i].raw
    if (!/^(?:um+|uh+|uhm+|erm+),?$/.test(raw) || i+1===tokens.length) return true
    const at = j => (tokens[j]?.word || '').replace(/’/g,"'")
    const left = at(i-1), before = at(i-2), right = at(i+1)
    const comma = raw.endsWith(',')
    if (i===0) return !(comma && (subject.test(right) || contracted.test(right) ||
      operator.test(right) || opening.test(right)))
    // Preserve ambiguous unit suffixes and avoid crossing sentence boundaries.
    const prior = tokens[i-1].raw
    if (/[0-9.!?;:]$/.test(prior)) return true
    if (prior.endsWith(',') && comma) return false
    if (prior.endsWith(',')) return true
    if (contracted.test(left)) return false
    if (i<2 || /[.!?;:,]$/.test(tokens[i-2].raw)) return true
    return !((subject.test(before) && operator.test(left)) ||
      (operator.test(before) && subject.test(left)))
  }
  return {veto}
})()
