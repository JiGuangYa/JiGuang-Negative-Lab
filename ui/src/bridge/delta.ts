import type { StateDelta, StudioState } from './generated/studio'

// A full state always establishes a new base. Refuse stale indices even
// if the transport missed a navigation or a previous event.
export function applyDelta(previous: StudioState, delta: StateDelta): StudioState | undefined {
  if (previous.revision !== delta.baseRevision) return
  const { state, replacements } = delta
  const rolls = replacements.length ? previous.rolls.slice() : previous.rolls
  for (const { roll, index, asset } of replacements) {
    const current = rolls[roll]
    if (!current || current.assets[index]?.id !== asset.id) return
    if (current === previous.rolls[roll]) {
      rolls[roll] = { ...current, assets: current.assets.slice() }
    }
    rolls[roll].assets[index] = asset
  }
  return {
    ...state,
    rolls,
    renderRevisions: Object.keys(state.renderRevisions).length
      ? { ...previous.renderRevisions, ...state.renderRevisions }
      : previous.renderRevisions,
    metadata: Object.keys(state.metadata).length
      ? { ...previous.metadata, ...state.metadata }
      : previous.metadata,
    filteredAssets: delta.reuseFilter ? previous.filteredAssets : state.filteredAssets,
    missingOriginals: delta.reuseMissing ? previous.missingOriginals : state.missingOriginals,
  }
}
