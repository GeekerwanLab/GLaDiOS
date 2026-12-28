// Read the Swift syntax tree, including nested string interpolations and
// call-site argument names. Never use application logs or user databases.
import Foundation
import SwiftParser
import SwiftSyntax

let productOnly = CommandLine.arguments.dropFirst().first == "--product"

struct CopySegment: Encodable {
    let offset: Int
    let length: Int
}

let interfaceOnly = CommandLine.arguments.dropFirst().first == "--interface"

struct StoredCopy: Encodable {
    let offset: Int
    let end: Int
    let value: Int
    let name: String
    let type: String?
}

struct CopyLine: Encodable {
    let stored: StoredCopy?
    let pair: Int?
    let argument: Int?
    let file: String
    let line: Int
    let offset: Int
    let length: Int
    let call: String
    let label: String
    let context: String
    let parts: [String]
    let arguments: [String]
    let literal: String
    let segments: [CopySegment]?
}
final class CopyVisitor: SyntaxVisitor {
    let file: String
    let lookup: SourceLocationConverter
    var rows = [CopyLine]()
    init(file: String, tree: SourceFileSyntax) {
        self.file = file
        lookup = SourceLocationConverter(fileName: file, tree: tree)
        super.init(viewMode:.sourceAccurate)
    }
    override func visit(_ node: StringLiteralExprSyntax) -> SyntaxVisitorContinueKind {
        var segments: [CopySegment]?
        if productOnly {
            let tokens = node.segments.compactMap { $0.as(StringSegmentSyntax.self)?.content }
            guard tokens.contains(where: { $0.text.contains("BCD") || $0.text.contains("iDeck") })
                else { return .visitChildren }
            segments = tokens.map {
                let start = $0.positionAfterSkippingLeadingTrivia.utf8Offset
                return CopySegment(offset: start, length: $0.endPositionBeforeTrailingTrivia.utf8Offset - start)
            }
        }
        var parts = [String](), args = [String]()
        if let text = node.representedLiteralValue { parts = [text] }
        else {
            var last = ""
            for s in node.segments {
                if let literal = s.as(StringSegmentSyntax.self) {
                    last += literal.content.text
                } else if let arg = s.as(ExpressionSegmentSyntax.self) {
                    parts.append(last)
                    args.append(arg.trimmedDescription)
                    last = ""
                }
            }
            parts.append(last)
        }
        // An empty literal is meaningful to the bilingual checks. It must
        // not make one half of a deckText pair disappear from the scan.
        if parts.count != args.count + 1 { return .visitChildren }
        if interfaceOnly {
            // The Dock uses compact numeric dates in Chinese and abbreviated
            // month names in English. Some alerts contain only title marks.
            let month = file == "BCDDock.swift" && parts.count == 1
                && parts[0].range(of: #"^[0-9]{4}\.[0-9]{2}$"#, options: .regularExpression) != nil
            if !month && !parts.contains(where: { $0.contains(where: { $0 >= "一" && $0 <= "鿿" || "，。：！？；、（）「」《》".contains($0) }) }) {
                return .visitChildren
            }
        }
        var stored: StoredCopy?
        if interfaceOnly {
            var ancestor = node.parent
            while let current = ancestor {
                if current.is(FunctionDeclSyntax.self) || current.is(AccessorBlockSyntax.self) { break }
                if let binding = current.as(PatternBindingSyntax.self),
                   let decl = current.parent?.parent?.as(VariableDeclSyntax.self),
                   decl.modifiers.contains(where: { $0.name.text == "static" }),
                   decl.bindingSpecifier.text == "let", let value = binding.initializer?.value {
                    stored = StoredCopy(offset: decl.bindingSpecifier.positionAfterSkippingLeadingTrivia.utf8Offset,
                                        end: value.endPositionBeforeTrailingTrivia.utf8Offset,
                                        value: value.positionAfterSkippingLeadingTrivia.utf8Offset,
                                        name: binding.pattern.trimmedDescription,
                                        type: binding.typeAnnotation?.type.trimmedDescription)
                    break
                }
                ancestor = current.parent
            }
        }
        var parent=node.parent, label="", call="", context=""
        for _ in 0..<12 {
            guard let p=parent else { break }
            if let arg=p.as(LabeledExprSyntax.self), label.isEmpty {
                label=arg.label?.text ?? ""
            }
            if let c=p.as(FunctionCallExprSyntax.self), call.isEmpty {
                if let m=c.calledExpression.as(MemberAccessExprSyntax.self) { call=m.declName.baseName.text }
                else if let n=c.calledExpression.as(DeclReferenceExprSyntax.self) { call=n.baseName.text }
                else { call="expression" }
            }
            if let b=p.as(PatternBindingSyntax.self) {
                context=b.pattern.trimmedDescription; break
            }
            if let f=p.as(FunctionDeclSyntax.self) {
                context=f.name.text;break
            }
            if p.is(CodeBlockItemListSyntax.self) && !call.isEmpty { break }
            parent=p.parent
        }
        var pair: Int?, argument: Int?
        if let expression = node.parent?.as(LabeledExprSyntax.self),
           let invocation = expression.parent?.parent?.as(FunctionCallExprSyntax.self),
           invocation.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName.text == "deckText" {
            pair = invocation.positionAfterSkippingLeadingTrivia.utf8Offset
            argument = invocation.arguments.first?.id == expression.id ? 0 : 1
        }
        let pos=node.positionAfterSkippingLeadingTrivia
        rows.append(CopyLine(stored:stored,pair:pair,argument:argument,file:file,line:lookup.location(for:pos).line,offset:pos.utf8Offset,
                             length:node.endPositionBeforeTrailingTrivia.utf8Offset-pos.utf8Offset,
                             call:call,label:label,context:context,
                             parts:parts,arguments:args,literal:node.trimmedDescription,segments:segments))
        return .visitChildren
    }
}

let encoder=JSONEncoder()
encoder.outputFormatting = [.withoutEscapingSlashes]
for directory in CommandLine.arguments.dropFirst((productOnly || interfaceOnly) ? 2 : 1) {
    let base = URL(fileURLWithPath:directory,isDirectory:true).standardizedFileURL
    let names = FileManager.default.enumerator(atPath:base.path)!.compactMap { $0 as? String }
        .filter { $0.hasSuffix(".swift") && (!productOnly || !$0.hasSuffix(".generated.swift")) }.sorted()
    for file in names {
        try autoreleasepool {
            let tree = Parser.parse(source:try String(contentsOf:base.appendingPathComponent(file),encoding:.utf8))
            let visitor=CopyVisitor(file:file,tree:tree)
            visitor.walk(tree)
            var data=try encoder.encode(visitor.rows)
            data.append(10)
            FileHandle.standardOutput.write(data)
        }
    }
}
