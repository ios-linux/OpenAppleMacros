import OpenAppleMacrosBase

package var all: [any Macro.Type] {
    [
        AppIntentMacro.self,
        AppEntityMacro.self,
        AppEnumMacro.self,
        _UnionValueMacro.self,
        AssistantIntentMacro.self,
        AssistantEntityMacro.self,
        AssistantEnumMacro.self,
    ]
}
