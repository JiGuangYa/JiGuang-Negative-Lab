import Foundation

package extension LibraryStore {
    /// Updates the proof without writing anything into the library catalog.
    func setSoftProof(enabled: Bool? = nil, profilePath: String? = nil,
                      intent: SoftProofIntent? = nil, gamutWarning: Bool? = nil) {
        var next = softProofSettings
        if let enabled { next.enabled = enabled }
        if let profilePath { next.profilePath = profilePath.isEmpty ? nil : profilePath }
        if let intent { next.intent = intent }
        if let gamutWarning { next.gamutWarning = gamutWarning }
        softProofSettings = next
    }

    func chooseSoftProofProfile() {
        let urls = platform.choose(.softProofProfile)
        guard let url = urls.first else { return }
        do {
            _ = try SoftProofProfile.read(url)
            setSoftProof(enabled: true, profilePath: url.path)
            statusNotice = StudioMessage("softProof.loaded", "软打样配置已加载：%@", url.lastPathComponent)
        } catch let error as SoftProofError {
            softProofError = error
            alert = StudioMessage(error.code, error.localizedDescription)
        } catch {
            softProofError = .unreadableProfile
            alert = StudioMessage(SoftProofError.unreadableProfile.code, "无法读取软打样配置")
        }
    }

    func softProofPreferences() -> SoftProofPreferences? {
        guard softProofSettings.isConfigured || softProofSettings.enabled else { return nil }
        return SoftProofPreferences(softProofSettings, error: softProofError?.code)
    }

    /// Loads and validates the profile immediately before the transform. A
    /// moved or edited profile therefore cannot reuse a stale transform.
    func softProof(_ image: StudioImage, for asset: FilmAsset) throws -> StudioImage {
        guard softProofSettings.enabled else { return image }
        guard selectedAssetID == asset.id, !isSourceMissing(asset) else { throw SoftProofError.stalePhoto }
        guard let url = softProofSettings.profileURL else { throw SoftProofError.missingProfile }
        let profile = try SoftProofProfile.read(url)
        return try pipeline.softProof(image, profile: profile, intent: softProofSettings.intent,
                                      gamutWarning: softProofSettings.gamutWarning)
    }
}

private extension SoftProofError {
    var localizedDescription: String {
        switch self {
        case .missingProfile: "请先选择打印机或相纸 ICC 配置"
        case .unreadableProfile: "软打样 ICC 配置无法读取"
        case .malformedProfile(let detail): "软打样 ICC 配置损坏（%@）".replacingOccurrences(of: "%@", with: detail)
        case .unsupportedAdapter: "当前平台不支持软打样转换"
        case .transformUnavailable: "软打样转换无法创建"
        case .stalePhoto: "原片已变化，请等待预览更新"
        }
    }
}
