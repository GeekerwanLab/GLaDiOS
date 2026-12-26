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

struct CopyLine: Encodable {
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
        if !parts.contains(where:{ !$0.isEmpty }) || parts.count != args.count+1 { return .visitChildren }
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
        let pos=node.positionAfterSkippingLeadingTrivia
        rows.append(CopyLine(file:file,line:lookup.location(for:pos).line,offset:pos.utf8Offset,
                             length:node.endPositionBeforeTrailingTrivia.utf8Offset-pos.utf8Offset,
                             call:call,label:label,context:context,
                             parts:parts,arguments:args,literal:node.trimmedDescription,segments:segments))
        return .visitChildren
    }
}

let encoder=JSONEncoder()
encoder.outputFormatting = [.withoutEscapingSlashes]
for directory in CommandLine.arguments.dropFirst(productOnly ? 2 : 1) {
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
