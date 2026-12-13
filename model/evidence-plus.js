// Post-evaluation revision. A list can use commas exactly like spoken pauses.
// Decline filler edits on the entire line if there is more than one such token.
function conservativePauseGuard(tokens, i) {
  if (tokens.some((token,j)=>j!==i && token.f)) return true
  if (tokens[i].raw.endsWith(',') && /^(and|or|nor)$/.test(tokens[i+1]?.word)) return true
  // A pause can also split an English subject and its auxiliary.
  if (/^(?:um+|uh+|uhm+|erm+)$/.test(tokens[i].raw) &&
      /^(i|you|we|they|he|she|it)$/i.test(tokens[i-1]?.raw || '') &&
      /^(do|does|did|can|could|would|should|will|may|might|must|shall|have|has|had|am|is|are|was|were)$/i.test(tokens[i+1]?.raw || ''))
    return false
  return PauseEvidence.veto(tokens,i)
}
