import Foundation

extension EPUBPublication {
    /// 出版物内の XHTML / SVG / XML 文書を、Core 内部と同じ堅牢化済みの解析で木にする
    /// (外部実体なし・実体爆弾と深い木の遮断・名前付き HTML 実体の救済)。
    ///
    /// Parses an XHTML / SVG / XML resource into a tree with the same hardening Core
    /// uses internally (no external entities, entity-bomb and depth limits, HTML
    /// named-entity rescue).
    public func documentRoot(at containerPath: String) throws -> WashiXMLElement {
        try WashiXML.rootElement(from: resource(at: containerPath).data)
    }
}
