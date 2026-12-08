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

private func availabilityPrefix(of declaration: some DeclGroupSyntax) -> String {
    declaration.attributes.compactMap { $0.as(AttributeSyntax.self) }.filter {
        $0.attributeName.trimmed.description.split(separator: ".").last == "available"
    }.map { "\($0.trimmed)\n" }.joined()
}

private func requestedProtocolNames(_ protocols: [TypeSyntax]) -> Set<String> {
    Set(protocols.map {
        let desc = $0.trimmedDescription
        let afterColon = desc.split(separator: ":").last.map(String.init) ?? desc
        return afterColon.split(separator: ".").last.map(String.init) ?? afterColon
    })
}

private func unbackticked(_ value: String) -> String {
    guard value.count >= 2, value.first == "`", value.last == "`" else { return value }
    return String(value.dropFirst().dropLast())
}

private func accessPrefix(of declaration: some DeclGroupSyntax) -> String {
    declaration.modifiers.first {
        let k = $0.name.tokenKind
        return k == .keyword(.public) || k == .keyword(.package)
    }.map { "\($0.name.trimmed.text) " } ?? ""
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
        let avail = availabilityPrefix(of: declaration)
        let needed = requestedProtocolNames(protocols)
        let shouldAdd: (String) -> Bool = { name in needed.isEmpty || needed.contains(name) }

        guard let schema = schemaArgumentText(node) else {
            guard shouldAdd("ToolIntent") else { return [] }
            return [try ExtensionDeclSyntax("\(raw: avail)extension \(type.trimmed): AppIntents.ToolIntent {}")]
        }

        var conformances: [String] = []
        if shouldAdd("AppIntent") { conformances.append("AppIntents.AppIntent") }
        if shouldAdd("AssistantSchemaIntent") { conformances.append("AppIntents.AssistantSchemaIntent") }
        if (schema.contains(".system.search") || schema.contains("searchInApp")), shouldAdd("ShowInAppSearchResultsIntent") {
            conformances.append("AppIntents.ShowInAppSearchResultsIntent")
        } else if (schema.contains(".audio.playAudio") || schema.hasSuffix(".play")), shouldAdd("AudioPlaybackIntent") {
            conformances.append("AppIntents.AudioPlaybackIntent")
        } else if schema.contains(".open") && declHasStoredVar(declaration, named: "target"), shouldAdd("OpenIntent") {
            conformances.append("AppIntents.OpenIntent")
        } else if schema.contains(".delete") && declHasStoredVar(declaration, named: "entities"), shouldAdd("DeleteIntent") {
            conformances.append("AppIntents.DeleteIntent")
        }

        let inheritClause = conformances.isEmpty ? "" : ": \(conformances.joined(separator: ", "))"
        return [
            try ExtensionDeclSyntax(
                """
                \(raw: avail)extension \(type.trimmed)\(raw: inheritClause) {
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
        // Emit unqualified `@Property` (resolved via `AppEntity.Property = EntityProperty`)
        // rather than `@AppIntents.EntityProperty`: unqualified member lookup forces Swift to
        // expand the type's `@attached(extension)` conformance (`extension T: AppEntity`) before
        // other same-file `@AppEntity` / `@UnionValue` (`Sendable`) types check `_IntentValue`
        // constraints on properties referencing `T`.
        return ["@Property"]
    }

    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [ExtensionDeclSyntax] {
        let avail = availabilityPrefix(of: declaration)
        let schema = schemaArgumentText(node) ?? ""
        let needed = requestedProtocolNames(protocols)
        let shouldAdd: (String) -> Bool = { name in needed.isEmpty || needed.contains(name) }

        var extensions: [ExtensionDeclSyntax] = []
        if shouldAdd("AppEntity") {
            extensions.append(
                try ExtensionDeclSyntax("\(raw: avail)extension \(type.trimmed): AppIntents.AppEntity {}")
            )
        }
        if schema.contains(".files.file"), shouldAdd("FileEntity") {
            extensions.append(
                try ExtensionDeclSyntax("\(raw: avail)extension \(type.trimmed): AppIntents.FileEntity {}")
            )
        }
        let schemaInherit = shouldAdd("AssistantSchemaEntity") ? ": AppIntents.AssistantSchemaEntity" : ""
        extensions.append(
            try ExtensionDeclSyntax(
                """
                \(raw: avail)extension \(type.trimmed)\(raw: schemaInherit) {
                    static let __appSchemaEntity = AppIntents.AppSchema(\(raw: schema))
                }
                """
            )
        )
        return extensions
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
        let avail = availabilityPrefix(of: declaration)
        let schema = schemaArgumentText(node) ?? ""
        let needed = requestedProtocolNames(protocols)
        let shouldAdd: (String) -> Bool = { name in needed.isEmpty || needed.contains(name) }

        var conformances: [String] = []
        if shouldAdd("AppEnum") { conformances.append("AppIntents.AppEnum") }
        if shouldAdd("AssistantSchemaEnum") { conformances.append("AppIntents.AssistantSchemaEnum") }
        let inheritClause = conformances.isEmpty ? "" : ": \(conformances.joined(separator: ", "))"

        return [
            try ExtensionDeclSyntax(
                """
                \(raw: avail)extension \(type.trimmed)\(raw: inheritClause) {
                    static let __appSchemaEnum = AppIntents.AppSchema(\(raw: schema))
                }
                """
            )
        ]
    }
}

// MARK: - @UnionValue (plugin type name: `_UnionValueMacro`)

private struct UnionCase {
    let name: String
    let displayName: String
    let payloadType: String?
}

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

        let avail = availabilityPrefix(of: declaration)
        let access = accessPrefix(of: declaration)
        let needed = requestedProtocolNames(protocols)
        let shouldAdd: (String) -> Bool = { name in needed.isEmpty || needed.contains(name) }

        var cases: [UnionCase] = []
        for member in enumDecl.memberBlock.members {
            if let caseDecl = member.decl.as(EnumCaseDeclSyntax.self) {
                for elem in caseDecl.elements {
                    let rawName = elem.name.trimmed.text
                    let payload = elem.parameterClause?.parameters.first?.type.trimmedDescription
                    cases.append(UnionCase(
                        name: rawName,
                        displayName: unbackticked(rawName),
                        payloadType: payload
                    ))
                }
            }
        }

        let typeName = type.trimmedDescription
        let valueTypesBody = cases.compactMap { c -> String? in
            guard let pt = c.payloadType else { return nil }
            return "            (\(pt)).self"
        }.joined(separator: ",\n")

        let asIntentValueBody = cases.map { c -> String in
            if c.payloadType != nil {
                return "        case .\(c.name)(let value):\n            return value"
            } else {
                return "        case .\(c.name):\n            return \"\(c.displayName)\""
            }
        }.joined(separator: "\n")

        let casesBody = cases.map { "        case \($0.name)" }.joined(separator: "\n")
        let caseReps = cases.map { "            .\($0.name): \"\($0.displayName)\"" }.joined(separator: ",\n")

        var conformances: [String] = []
        if shouldAdd("_IntentValueRepresentable") { conformances.append("AppIntents._IntentValueRepresentable") }
        if shouldAdd("AppUnionValue") { conformances.append("AppIntents.AppUnionValue") }
        let inheritClause = conformances.isEmpty ? "" : ": \(conformances.joined(separator: ", "))"

        return [
            try ExtensionDeclSyntax(
                """
                \(raw: avail)extension \(type.trimmed)\(raw: inheritClause) {
                    \(raw: access)typealias ValueType = Self
                    \(raw: access)typealias UnwrappedType = Self
                    \(raw: access)typealias Specification = AppIntents.EmptyResolverSpecification<Self>

                    nonisolated \(raw: access)static var defaultResolverSpecification: AppIntents.EmptyResolverSpecification<Self> {
                        AppIntents.EmptyResolverSpecification()
                    }

                    nonisolated \(raw: access)static var allIntentValueTypes: [any AppIntents._IntentValue.Type] {
                        [
                \(raw: valueTypesBody)
                        ]
                    }

                    nonisolated \(raw: access)var asIntentValue: any AppIntents._IntentValue {
                        switch self {
                \(raw: asIntentValueBody)
                        }
                    }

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
        let avail = availabilityPrefix(of: declaration)
        let schema = schemaArgumentText(node) ?? ""
        let needed = requestedProtocolNames(protocols)
        let shouldAdd: (String) -> Bool = { name in needed.isEmpty || needed.contains(name) }

        var conformances: [String] = []
        if shouldAdd("AssistantSchemaIntent") { conformances.append("AppIntents.AssistantSchemaIntent") }
        if schema.contains(".system.search"), shouldAdd("ShowInAppSearchResultsIntent") {
            conformances.append("AppIntents.ShowInAppSearchResultsIntent")
        }
        let inheritClause = conformances.isEmpty ? "" : ": \(conformances.joined(separator: ", "))"

        return [
            try ExtensionDeclSyntax(
                """
                \(raw: avail)extension \(type.trimmed)\(raw: inheritClause) {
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
        // Emit unqualified `@Property` (resolved via `AppEntity.Property = EntityProperty`)
        // rather than `@AppIntents.EntityProperty`: unqualified member lookup forces Swift to
        // expand the type's `@attached(extension)` conformance (`extension T: AppEntity`) before
        // other same-file `@AppEntity` / `@UnionValue` (`Sendable`) types check `_IntentValue`
        // constraints on properties referencing `T`.
        return ["@Property"]
    }

    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [ExtensionDeclSyntax] {
        let avail = availabilityPrefix(of: declaration)
        let schema = schemaArgumentText(node) ?? ""
        let needed = requestedProtocolNames(protocols)
        let shouldAdd: (String) -> Bool = { name in needed.isEmpty || needed.contains(name) }

        var extensions: [ExtensionDeclSyntax] = []
        if shouldAdd("AppEntity") {
            extensions.append(
                try ExtensionDeclSyntax("\(raw: avail)extension \(type.trimmed): AppIntents.AppEntity {}")
            )
        }
        let schemaInherit = shouldAdd("AssistantSchemaEntity") ? ": AppIntents.AssistantSchemaEntity" : ""
        extensions.append(
            try ExtensionDeclSyntax(
                """
                \(raw: avail)extension \(type.trimmed)\(raw: schemaInherit) {
                    static let __assistantSchemaEntity = AppIntents.AssistantSchema(\(raw: schema))
                }
                """
            )
        )
        return extensions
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
        let avail = availabilityPrefix(of: declaration)
        let schema = schemaArgumentText(node) ?? ""
        let needed = requestedProtocolNames(protocols)
        let shouldAdd: (String) -> Bool = { name in needed.isEmpty || needed.contains(name) }

        let inheritClause = shouldAdd("AssistantSchemaEnum") ? ": AppIntents.AssistantSchemaEnum" : ""
        return [
            try ExtensionDeclSyntax(
                """
                \(raw: avail)extension \(type.trimmed)\(raw: inheritClause) {
                    static let __assistantSchemaEnum = AppIntents.AssistantSchema(\(raw: schema))
                }
                """
            )
        ]
    }
}
