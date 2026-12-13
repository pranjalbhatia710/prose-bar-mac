// Repeated auxiliaries can be both a verb and a modal or head two clauses.
// Decline the whole suggestion if one occurs, even alongside an easy filler.
function reviewedCleanup(line, channel, model) {
  if (/\b(is|am|are|was|were|be|been|had|have|has|can|could|will|would|shall|should|must|might|may|do|does|did)[, \t]+\1\b/i.test(line)) return line
  return cleanupPreview(line, channel, model)
}
