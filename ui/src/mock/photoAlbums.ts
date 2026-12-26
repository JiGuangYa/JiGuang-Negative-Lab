import type { PhotoAlbumState, StudioState } from '../bridge/generated/studio'

/** The page never sees which photos an album holds; the mock keeps them here. */
type Album = PhotoAlbumState & { photos: string[] }
export const albumsOf = (s: Pick<StudioState, 'photoAlbums'>) => s.photoAlbums as Album[]
export const openAlbum = (s: StudioState) =>
  s.selectedSection === 'smartAlbum' ? albumsOf(s).find((x) => x.id === s.selectedAlbumID) : undefined
export const newAlbum = (name: string, photos: string[]): Album =>
  ({ id: crypto.randomUUID().toUpperCase(), name, holds: false, photos: [...new Set(photos)] })
export const withPhotos = (s: StudioState, id: string, change: (photos: string[]) => string[]) =>
  albumsOf(s).map((x) => (x.id === id ? { ...x, photos: change(x.photos) } : x))
/** As PhotoAlbum.place in Swift. */
export function placed(photos: string[], ids: string[], target?: string, after = true) {
  const at = target ? photos.indexOf(target) + (after ? 1 : 0) : photos.length
  const before = photos.slice(0, at).filter((x) => !ids.includes(x)).length
  return photos.filter((x) => !ids.includes(x)).toSpliced(before, 0, ...photos.filter((x) => ids.includes(x)))
}
export const marked = (s: StudioState): StudioState => ({
  ...s,
  photoAlbums: albumsOf(s).map((x) => ({ ...x, holds: s.selectedSection !== 'trash' && s.selectedAssetIDs.length > 0 && s.selectedAssetIDs.every((id) => x.photos.includes(id)) })),
  albumOrder: (openAlbum(s) && s.albumOrder) || undefined,
})
