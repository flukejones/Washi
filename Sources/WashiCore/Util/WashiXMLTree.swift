import Foundation

// FoundationXML の XMLDocument は macOS 専用のため、XMLParser(全プラットフォーム)
// から組み立てる最小の DOM。WashiCore が使う範囲(要素・テキスト・名前空間・属性)だけを持つ。

public class WashiXMLNode {
    public enum Kind: Sendable { case element, text }

    public let kind: Kind
    public fileprivate(set) weak var parent: WashiXMLElement?

    fileprivate init(kind: Kind) { self.kind = kind }

    /// 要素では子孫テキストの連結、テキストでは本文。
    public var stringValue: String { "" }

    func detach() {
        parent?.removeChild(self)
    }
}

public final class WashiXMLText: WashiXMLNode {
    public fileprivate(set) var text: String

    fileprivate init(_ text: String) {
        self.text = text
        super.init(kind: .text)
    }

    override public var stringValue: String { text }
}

public final class WashiXMLElement: WashiXMLNode {
    public struct Attribute: Sendable {
        public let name: String
        public let localName: String
        public let uri: String?
        public let value: String
    }

    public let name: String
    public let localName: String
    public let uri: String?
    public let attributes: [Attribute]
    public private(set) var children: [WashiXMLNode] = []

    fileprivate init(name: String, localName: String, uri: String?, attributes: [Attribute]) {
        self.name = name
        self.localName = localName
        self.uri = uri
        self.attributes = attributes
        super.init(kind: .element)
    }

    override public var stringValue: String {
        // 深い木で再帰しないよう明示スタックで文書順に走査する
        var result = ""
        var stack: [WashiXMLNode] = children.reversed()
        while let node = stack.popLast() {
            if let element = node as? WashiXMLElement {
                stack.append(contentsOf: element.children.reversed())
            } else {
                result += node.stringValue
            }
        }
        return result
    }

    /// 修飾名(`epub:type` 等)で引く。名前空間宣言は属性に含まない。
    public func attribute(forName name: String) -> String? {
        attributes.first { $0.name == name }?.value
    }

    public func attribute(forLocalName localName: String, uri: String) -> String? {
        attributes.first { $0.localName == localName && $0.uri == uri }?.value
    }

    /// 直下の子要素のうちローカル名と名前空間 URI が一致するもの。
    public func elements(forLocalName localName: String, uri: String) -> [WashiXMLElement] {
        children.compactMap { node in
            guard let element = node as? WashiXMLElement,
                  element.localName == localName, element.uri == uri else { return nil }
            return element
        }
    }

    func deepCopy() -> WashiXMLElement {
        let copy = WashiXMLElement(
            name: name, localName: localName, uri: uri, attributes: attributes)
        for child in children {
            if let element = child as? WashiXMLElement {
                copy.append(element.deepCopy())
            } else {
                copy.append(WashiXMLText(child.stringValue))
            }
        }
        return copy
    }

    fileprivate func append(_ node: WashiXMLNode) {
        node.parent = self
        children.append(node)
    }

    fileprivate func removeChild(_ node: WashiXMLNode) {
        guard let index = children.firstIndex(where: { $0 === node }) else { return }
        children.remove(at: index)
        node.parent = nil
    }
}

/// XMLParser の SAX イベントから WashiXMLElement の木を作る。名前空間は
/// shouldProcessNamespaces に頼らず自前で解決する(属性の名前空間を得るため)。
final class WashiXMLTreeBuilder: NSObject, XMLParserDelegate {
    private static let xmlNamespace = "http://www.w3.org/XML/1998/namespace"

    private var scopes: [[String: String]] = [["xml": WashiXMLTreeBuilder.xmlNamespace]]
    private var stack: [WashiXMLElement] = []
    private var pendingText = ""
    private(set) var root: WashiXMLElement?

    static func parse(_ data: Data) throws -> WashiXMLElement {
        let builder = WashiXMLTreeBuilder()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        parser.delegate = builder
        guard parser.parse(), let root = builder.root else {
            throw EPUBError.malformed(
                parser.parserError?.localizedDescription ?? "XML にルート要素がない")
        }
        return root
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String]) {
        flushText()
        var scope = scopes[scopes.count - 1]
        for (name, value) in attributeDict {
            if name == "xmlns" {
                scope[""] = value
            } else if name.hasPrefix("xmlns:") {
                scope[String(name.dropFirst(6))] = value
            }
        }
        scopes.append(scope)

        let (elementPrefix, localName) = Self.split(elementName)
        let elementURI = scope[elementPrefix ?? ""].flatMap { $0.isEmpty ? nil : $0 }
        let attributes = attributeDict.compactMap { name, value -> WashiXMLElement.Attribute? in
            guard name != "xmlns", !name.hasPrefix("xmlns:") else { return nil }
            let (prefix, local) = Self.split(name)
            // 接頭辞なし属性は名前空間を持たない(XML Namespaces §6.2)
            let uri = prefix.flatMap { scope[$0] }
            return .init(name: name, localName: local, uri: uri, value: value)
        }
        let element = WashiXMLElement(
            name: elementName, localName: localName, uri: elementURI, attributes: attributes)
        if let parent = stack.last {
            parent.append(element)
        } else if root == nil {
            root = element
        }
        stack.append(element)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        flushText()
        stack.removeLast()
        scopes.removeLast()
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        pendingText += string
    }

    // 要素間の空白だけのテキストはこちらで届く(インライン間の空白を保つ)
    func parser(_ parser: XMLParser, foundIgnorableWhitespace whitespaceString: String) {
        pendingText += whitespaceString
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        pendingText += String(decoding: CDATABlock, as: UTF8.self)
    }

    private func flushText() {
        guard !pendingText.isEmpty else { return }
        stack.last?.append(WashiXMLText(pendingText))
        pendingText = ""
    }

    private static func split(_ qualifiedName: String) -> (prefix: String?, localName: String) {
        guard let colon = qualifiedName.firstIndex(of: ":") else { return (nil, qualifiedName) }
        return (String(qualifiedName[..<colon]),
                String(qualifiedName[qualifiedName.index(after: colon)...]))
    }
}
