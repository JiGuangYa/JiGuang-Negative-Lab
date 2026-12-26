import Foundation
import JNLCore

/// An album filled by hand. It only names its photos: they stay in their
/// rolls, and one photo can be in several albums, once in each.
///
/// - A photo in the trash is not shown and keeps its place; restored, it is
///   back where it was. Once the trash is emptied, its place means nothing.
/// - A virtual copy is a photo of its own. Made from a photo of the album that
///   is open, it follows its original.
/// - Moving a photo to another roll changes nothing here.
/// - Deleting an album, or taking a photo out of it, never deletes a photo.
package struct PhotoAlbum: Codable, Equatable, Identifiable, Sendable {
    package var id = UUID()
    package var name: String
    /// In the order of the album.
    package var photos: [UUID] = []

    package init(id: UUID = UUID(), name: String, photos: [UUID] = []) {
        self.id = id
        self.name = name
        self.photos = photos
    }

    /// Those that are not in it yet go to the end.
    mutating func add(_ ids: [UUID]) {
        var known = Set(photos)
        photos += ids.filter { known.insert($0).inserted }
    }

    /// Takes the photos out of the row and puts them down together before or
    /// after another one, in the order of the album. The other one may be one
    /// of them; without one they go to the end.
    mutating func place(_ ids: Set<UUID>, at target: UUID?, after: Bool) {
        let moving = photos.filter(ids.contains)
        let index = target.flatMap { photos.firstIndex(of: $0) }.map { $0 + (after ? 1 : 0) } ?? photos.count
        let before = photos[..<index].count { !ids.contains($0) }
        photos.removeAll(where: ids.contains)
        photos.insert(contentsOf: moving, at: before)
    }
}

package struct PhotoAlbumDocument: Codable, Sendable {
    package static let currentSchemaVersion = 1
    package var schemaVersion = currentSchemaVersion
    package var albums: [PhotoAlbum]

    package init(albums: [PhotoAlbum]) { self.albums = albums }

    /// Damaged entries lose what cannot be meant, never the whole file.
    package var usable: [PhotoAlbum] {
        var seen = Set<UUID>()
        return albums.filter { seen.insert($0.id).inserted }.map { PhotoAlbum(id: $0.id, name: $0.name, photos: unique($0.photos)) }
    }

    private func unique(_ ids: [UUID]) -> [UUID] {
        var seen = Set<UUID>()
        return ids.filter { seen.insert($0).inserted }
    }
}

/// Where the selected photos of an album go.
package enum AlbumStep: String, CaseIterable, Codable, Hashable, Sendable {
    case earlier, later, first, last
}
