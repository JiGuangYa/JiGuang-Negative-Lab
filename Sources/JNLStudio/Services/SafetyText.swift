import Foundation

/// Use the same table as the web host for file operations.
package func safetyText(_ key: String, _ fallback: String) -> String {
    L10n.catalogueTitle("windows." + key, fallback: fallback)
}
