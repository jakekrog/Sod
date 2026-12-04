import Foundation
import JavaScriptCore

/// Owns the `JSContext` and everything that touches it.
///
/// **Not thread-safe, and deliberately not made so here.** `JSContext` must not
/// be used concurrently; ``Sod`` is an `actor` and owns exactly one of these, so
/// serialization is the actor's job and this type stays free of its own locking.
/// Nothing outside the package gets a reference to the context, and no state is
/// shared between instances.
final class JSRuntime {
    private let context: JSContext

    /// `(schema, json) => resultJSON`, compiled once by `loadZod`. Held here
    /// rather than on `globalThis` so a bundle can't replace it.
    private var safeParseFunction: JSValue?

    /// Names of schemas registered so far, for a useful error on a typo'd lookup.
    private(set) var registeredSchemaNames: Set<String> = []

    init() throws {
        guard let context = JSContext() else {
            throw SodRuntimeError.scriptEvaluationFailed("could not create a JSContext")
        }
        self.context = context
    }

    /// Runs `body` against the context, turning a JS exception into a thrown
    /// Swift error.
    ///
    /// JavaScriptCore doesn't throw: with no custom `exceptionHandler`, it stores
    /// an uncaught exception in this context's `exception` and the call returns
    /// undefined. Reading it per context keeps instances from seeing each
    /// other's errors.
    private func checked(_ description: String, _ body: () -> JSValue?) throws -> JSValue {
        context.exception = nil
        let result = body()
        if let exception = context.exception {
            context.exception = nil
            let message = exception.toString() ?? "unknown JavaScript exception"
            throw SodRuntimeError.scriptEvaluationFailed("\(description): \(message)")
        }
        guard let result else {
            throw SodRuntimeError.scriptEvaluationFailed("\(description): script produced no value")
        }
        return result
    }

    /// Evaluates a script, turning a JS exception into a thrown Swift error.
    @discardableResult
    func evaluate(_ script: String, context description: String) throws -> JSValue {
        try checked(description) { context.evaluateScript(script) }
    }

    /// Loads a consumer-supplied Zod bundle, defining `globalThis.z`.
    ///
    /// Must run before any schema bundle: those are compiled with Zod marked
    /// external and read it from `globalThis.z` at evaluation time, so the
    /// reverse order fails on the first `z.object(...)` call.
    func loadZod(source: String) throws {
        try evaluate(source, context: "loading the Zod bundle")

        guard let z = context.objectForKeyedSubscript("z"), !z.isUndefined else {
            throw SodRuntimeError.scriptEvaluationFailed(
                "the Zod bundle did not define globalThis.z"
            )
        }

        // Consumer bundles register themselves here. Defined up front so a
        // bundle can be evaluated before anything reads the registry.
        try evaluate(
            "globalThis.__sodSchemas = globalThis.__sodSchemas || {};",
            context: "initialising the schema registry"
        )

        // The value arrives as a string argument and goes through JSON.parse,
        // so it is only ever data: no input reaches the script source.
        safeParseFunction = try evaluate(
            """
            (function (schema, json) {
              var result = schema.safeParse(JSON.parse(json));
              if (result.success) { return JSON.stringify({ success: true }); }
              return JSON.stringify({ success: false, issues: result.error.issues });
            })
            """,
            context: "compiling the validation function"
        )
    }

    /// Evaluates a consumer schema bundle and records the schema names it added.
    ///
    /// A bundle must add or replace at least one schema. Replacing counts, so
    /// registering the same names again still works (last write wins).
    func register(source: String) throws {
        let before = try evaluate(
            "Object.assign({}, globalThis.__sodSchemas)",
            context: "reading the schema registry"
        )
        try evaluate(source, context: "registering a schema bundle")

        let registry = try evaluate("globalThis.__sodSchemas", context: "reading the schema registry")
        let names = try evaluate(
            "Object.keys(globalThis.__sodSchemas)",
            context: "reading the schema registry"
        ).toArray() as? [String] ?? []

        // isEqual(to:) is JavaScript's ===.
        let changed = names.contains { name in
            !registry.objectForKeyedSubscript(name).isEqual(to: before.objectForKeyedSubscript(name))
        }
        guard changed else {
            throw SodRuntimeError.scriptEvaluationFailed(
                "the bundle registered no schemas — it must assign to globalThis.__sodSchemas"
            )
        }
        registeredSchemaNames = Set(names)
    }

    /// Runs `schema.safeParse(JSON.parse(jsonValue))` and returns Zod's result
    /// as JSON.
    ///
    /// The JSON round-trip is the boundary: the value crosses as a string
    /// argument and is parsed as data, never evaluated as code, and Zod's result
    /// comes back as data. Nothing in the consumer's JS gets a handle on
    /// anything Swift-side — the context has no host bridge at all. Invalid JSON
    /// throws a `SyntaxError`, surfaced as a ``SodRuntimeError``.
    func safeParse(schemaName: String, jsonValue: String) throws -> String {
        guard registeredSchemaNames.contains(schemaName) else {
            throw SodRuntimeError.schemaNotRegistered(schemaName)
        }
        guard let safeParseFunction else {
            throw SodRuntimeError.scriptEvaluationFailed("Zod has not been loaded")
        }

        let description = "validating against \"\(schemaName)\""
        let schema = try checked(description) {
            context.objectForKeyedSubscript("__sodSchemas")?.objectForKeyedSubscript(schemaName)
        }
        let result = try checked(description) {
            safeParseFunction.call(withArguments: [schema, jsonValue])
        }
        guard result.isString, let json = result.toString() else {
            throw SodRuntimeError.malformedValidationResult("result was not a string")
        }
        return json
    }
}
