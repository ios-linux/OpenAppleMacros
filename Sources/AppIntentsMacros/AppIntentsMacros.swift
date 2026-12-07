import OpenAppleMacrosBase
import SwiftSyntaxBuilder

private let kIntentExcludedAttrs: Set<String> = [
    "Parameter", "IntentParameter",
    "Dependency", "AppDependency",
    "Environment", "Transient",
]

private let kEntityExcludedAttrs: Set<String> = [
    "Property", "EntityProperty",
    "ComputedProperty", "DeferredProperty",
    "Dependency", "AppDependency",
    "Environment", "Transient",
]

private func attributeBaseName(_ attr: AttributeSyntax) -> String {
    if let ident = attr.attributeName.as(IdentifierTypeSyntax.self) {
        return ident.name.trimmed.text
    }
    if let member = attr.attributeName.as(MemberTypeSyntax.self) {
        return member.name.trimmed.text
    }
    return attr.attributeName.trimmedDescription
}

private func isEligibleStoredInstanceVar(
    _ member: some DeclSyntaxProtocol,
    excludedAttrs: Set<String>,
    skipId: Bool
) -> Bool {
    guard let varDecl = member.as(VariableDeclSyntax.self),
          varDecl.bindingSpecifier.tokenKind == .keyword(.var) else {
        return false
    }
    for mod in varDecl.modifiers {
        let k = mod.name.tokenKind
        if k == .keyword(.static) || k == .keyword(.class) {
            return false
        }
    }
    for elem in varDecl.attributes {
        if case .attribute(let attr) = elem, excludedAttrs.contains(attributeBaseName(attr)) {
            return false
        }
    }
    guard varDecl.bindings.count == 1, let binding = varDecl.bindings.first else {
        return false
    }
    // Computed properties (any accessor block) are never wrapped.
    if binding.accessorBlock != nil {
        return false
    }
    if skipId,
       let ident = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.trimmed.text,
       ident == "id" {
        return false
    }
    return true
}

private func schemaArgumentText(_ node: AttributeSyntax) -> String? {
    guard case .argumentList(let args) = node.arguments else { return nil }
    for arg in args where arg.label?.trimmed.text == "schema" {
        return arg.expression.trimmedDescription
    }
    return nil
}

private func declHasStoredVar(_ decl: some DeclGroupSyntax, named name: String) -> Bool {
    for item in decl.memberBlock.members {
        guard let v = item.decl.as(VariableDeclSyntax.self) else { continue }
        for b in v.bindings {
            if b.pattern.as(IdentifierPatternSyntax.self)?.identifier.trimmed.text == name {
                return true
            }
        }
    }
    return false
}

// MARK: - @AppIntent(schema:) and @AppIntent(_ traits:)

public struct AppIntentMacro: MemberAttributeMacro, ExtensionMacro {
    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingAttributesFor member: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [AttributeSyntax] {
        guard schemaArgumentText(node) != nil else { return [] }
        guard isEligibleStoredInstanceVar(member, excludedAttrs: kIntentExcludedAttrs, skipId: false) else {
            return []
        }
        return ["@AppIntents.IntentParameter"]
    }

    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [ExtensionDeclSyntax] {
        guard let schema = schemaArgumentText(node) else {
            return [try ExtensionDeclSyntax("extension \(type.trimmed): AppIntents.ToolIntent {}")]
        }

        var conformances: [String] = ["AppIntents.AppIntent", "AppIntents.AssistantSchemaIntent"]
        if schema.contains(".system.search") || schema.contains("searchInApp") {
            conformances.append("AppIntents.ShowInAppSearchResultsIntent")
        } else if schema.contains(".audio.playAudio") || schema.hasSuffix(".play") {
            conformances.append("AppIntents.AudioPlaybackIntent")
        } else if schema.contains(".open") && declHasStoredVar(declaration, named: "target") {
            conformances.append("AppIntents.OpenIntent")
        } else if schema.contains(".delete") && declHasStoredVar(declaration, named: "entities") {
            conformances.append("AppIntents.DeleteIntent")
        }

        let confList = conformances.joined(separator: ", ")
        return [
            try ExtensionDeclSyntax(
                """
                extension \(type.trimmed): \(raw: confList) {
                    static let __appSchemaIntent = AppIntents.AppSchema(\(raw: schema))
                }
                """
            )
        ]
    }
}

// MARK: - @AppEntity(schema:)

public struct AppEntityMacro: MemberAttributeMacro, ExtensionMacro {
    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingAttributesFor member: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [AttributeSyntax] {
        guard isEligibleStoredInstanceVar(member, excludedAttrs: kEntityExcludedAttrs, skipId: true) else {
            return []
        }
        return ["@AppIntents.EntityProperty"]
    }

    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [ExtensionDeclSyntax] {
        let schema = schemaArgumentText(node) ?? ""
        var conformances: [String] = ["AppIntents.AppEntity", "AppIntents.AssistantSchemaEntity"]
        if schema.contains(".files.file") {
            conformances.append("AppIntents.FileEntity")
        }
        let confList = conformances.joined(separator: ", ")
        return [
            try ExtensionDeclSyntax(
                """
                extension \(type.trimmed): \(raw: confList) {
                    static let __appSchemaEntity = AppIntents.AppSchema(\(raw: schema))
                }
                """
            )
        ]
    }
}

// MARK: - @AppEnum(schema:)

public struct AppEnumMacro: ExtensionMacro {
    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [ExtensionDeclSyntax] {
        let schema = schemaArgumentText(node) ?? ""
        return [
            try ExtensionDeclSyntax(
                """
                extension \(type.trimmed): AppIntents.AppEnum, AppIntents.AssistantSchemaEnum {
                    static let __appSchemaEnum = AppIntents.AppSchema(\(raw: schema))
                }
                """
            )
        ]
    }
}

// MARK: - @UnionValue (plugin type name: `_UnionValueMacro`)

public struct _UnionValueMacro: ExtensionMacro {
    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [ExtensionDeclSyntax] {
        guard let enumDecl = declaration.as(EnumDeclSyntax.self) else {
            throw MacroError("@UnionValue can only be applied to an enum")
        }

        let access = enumDecl.modifiers.first {
            let k = $0.name.tokenKind
            return k == .keyword(.public) || k == .keyword(.package) || k == .keyword(.internal)
        }.map { "\($0.name.trimmed.text) " } ?? ""

        var caseNames: [String] = []
        for member in enumDecl.memberBlock.members {
            if let caseDecl = member.decl.as(EnumCaseDeclSyntax.self) {
                for elem in caseDecl.elements {
                    caseNames.append(elem.name.trimmed.text)
                }
            }
        }

        let casesBody = caseNames.map { "        case \($0)" }.joined(separator: "\n")
        let caseReps = caseNames.map { "            .\($0): \"\($0)\"" }.joined(separator: ",\n")
        let typeName = type.trimmedDescription

        return [
            try ExtensionDeclSyntax(
                """
                extension \(type.trimmed): AppIntents._IntentValueRepresentable, AppIntents.AppUnionValue {
                    \(raw: access)enum Cases: String, AppIntents.AppUnionValueCasesProviding {
                        \(raw: access)typealias UnionValue = \(raw: typeName)
                \(raw: casesBody)
                        \(raw: access)static var typeDisplayRepresentation: AppIntents.TypeDisplayRepresentation { "\(raw: typeName)" }
                        \(raw: access)static var caseDisplayRepresentations: [Self: AppIntents.DisplayRepresentation] {
                            [
                \(raw: caseReps)
                            ]
                        }
                    }
                }
                """
            )
        ]
    }
}

// MARK: - Legacy iOS 18 @AssistantIntent / @AssistantEntity / @AssistantEnum

public struct AssistantIntentMacro: MemberAttributeMacro, ExtensionMacro {
    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingAttributesFor member: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [AttributeSyntax] {
        guard isEligibleStoredInstanceVar(member, excludedAttrs: kIntentExcludedAttrs, skipId: false) else {
            return []
        }
        return ["@AppIntents.IntentParameter"]
    }

    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [ExtensionDeclSyntax] {
        let schema = schemaArgumentText(node) ?? ""
        var conformances = ["AppIntents.AssistantSchemaIntent"]
        if schema.contains(".system.search") {
            conformances.append("AppIntents.ShowInAppSearchResultsIntent")
        }
        return [
            try ExtensionDeclSyntax(
                """
                extension \(type.trimmed): \(raw: conformances.joined(separator: ", ")) {
                    static let __assistantSchemaIntent = AppIntents.AssistantSchema(\(raw: schema))
                }
                """
            )
        ]
    }
}

public struct AssistantEntityMacro: MemberAttributeMacro, ExtensionMacro {
    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingAttributesFor member: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [AttributeSyntax] {
        guard isEligibleStoredInstanceVar(member, excludedAttrs: kEntityExcludedAttrs, skipId: true) else {
            return []
        }
        return ["@AppIntents.EntityProperty"]
    }

    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [ExtensionDeclSyntax] {
        let schema = schemaArgumentText(node) ?? ""
        return [
            try ExtensionDeclSyntax(
                """
                extension \(type.trimmed): AppIntents.AppEntity, AppIntents.AssistantSchemaEntity {
                    static let __assistantSchemaEntity = AppIntents.AssistantSchema(\(raw: schema))
                }
                """
            )
        ]
    }
}

public struct AssistantEnumMacro: ExtensionMacro {
    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [ExtensionDeclSyntax] {
        let schema = schemaArgumentText(node) ?? ""
        return [
            try ExtensionDeclSyntax(
                """
                extension \(type.trimmed): AppIntents.AssistantSchemaEnum {
                    static let __assistantSchemaEnum = AppIntents.AssistantSchema(\(raw: schema))
                }
                """
            )
        ]
    }
}
