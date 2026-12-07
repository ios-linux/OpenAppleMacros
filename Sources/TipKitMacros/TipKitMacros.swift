import FoundationMacros
import OpenAppleMacrosBase
import SwiftSyntaxBuilder

public struct ParameterMacro: PeerMacro, AccessorMacro {
    private static func binding(_ declaration: some DeclSyntaxProtocol) throws -> (VariableDeclSyntax, PatternBindingSyntax, TokenSyntax, TypeSyntax) {
        guard let variable = declaration.as(VariableDeclSyntax.self),
              variable.bindings.count == 1,
              let binding = variable.bindings.first,
              let identifier = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier,
              let type = binding.typeAnnotation?.type.trimmed else {
            throw MacroError("@Parameter requires a single variable with an explicit type annotation")
        }
        return (variable, binding, identifier, type)
    }

    public static func expansion(
        of node: AttributeSyntax,
        providingPeersOf declaration: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        let (variable, binding, identifier, type) = try binding(declaration)
        let name = identifier.trimmed.text
        let rawName = name.hasPrefix("`") && name.hasSuffix("`") ? String(name.dropFirst().dropLast()) : name

        let defaultExpr: String
        if let initVal = binding.initializer?.value.trimmed {
            defaultExpr = initVal.description
        } else if type.is(OptionalTypeSyntax.self) || type.is(ImplicitlyUnwrappedOptionalTypeSyntax.self) {
            defaultExpr = "nil"
        } else {
            throw MacroError("@Parameter requires an initial value for non-optional property '\(rawName)'")
        }

        // Preserve access & static modifiers; drop redundant `nonisolated` before emitting `nonisolated(unsafe)`.
        let modifiers = variable.modifiers.filter { $0.name.trimmed.text != "nonisolated" }
        let modPrefix = modifiers.isEmpty ? "" : "\(modifiers.trimmedDescription) "

        let optionsSuffix: String
        if case .argumentList(let args) = node.arguments, !args.isEmpty {
            optionsSuffix = ", \(args.trimmedDescription)"
        } else {
            optionsSuffix = ""
        }

        return [
            """
            \(raw: modPrefix)nonisolated(unsafe) var $\(raw: rawName): TipKit.Tips.Parameter<\(type)> = TipKit.Tips.Parameter(Self.self, \(literal: "+" + rawName), \(raw: defaultExpr)\(raw: optionsSuffix))
            """
        ]
    }

    public static func expansion(
        of node: AttributeSyntax,
        providingAccessorsOf declaration: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [AccessorDeclSyntax] {
        let (_, _, identifier, _) = try binding(declaration)
        let name = identifier.trimmed.text
        let rawName = name.hasPrefix("`") && name.hasSuffix("`") ? String(name.dropFirst().dropLast()) : name
        return [
            "get { $\(raw: rawName).wrappedValue }",
            "set { $\(raw: rawName).wrappedValue = newValue }",
        ]
    }
}

private final class UnqualifyPredicateExpressions: SyntaxRewriter {
    override func visit(_ node: MemberAccessExprSyntax) -> ExprSyntax {
        if node.base?.as(DeclReferenceExprSyntax.self)?.baseName.text == "Foundation",
           node.declName.baseName.text == "PredicateExpressions" {
            return ExprSyntax(DeclReferenceExprSyntax(baseName: .identifier("PredicateExpressions")))
        }
        return super.visit(node)
    }
}

public struct RuleMacro: SwiftSyntaxMacros.ExpressionMacro {
    public static func expansion(
        of node: some FreestandingMacroExpansionSyntax,
        in context: some MacroExpansionContext
    ) throws -> ExprSyntax {
        let predicate = try PredicateMacro.expansion(of: node, in: context)
        guard let closure = predicate.as(FunctionCallExprSyntax.self)?
            .arguments.first?.expression.as(ClosureExprSyntax.self) else {
            throw MacroError("#Rule failed to build predicate closure")
        }
        let rewritten = UnqualifyPredicateExpressions().rewrite(closure).cast(ClosureExprSyntax.self)
        return "TipKit.Tips.Rule(\(node.arguments)) \(rewritten)"
    }
}
