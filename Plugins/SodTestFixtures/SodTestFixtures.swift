import Foundation
import PackagePlugin

/// Generates SodTests' fixtures with `sod-build` at build time, so no built Zod
/// is ever committed to the repository.
///
/// Runs `node npm/dist/cli.js build` against the repo's `sod.config.js` into
/// this plugin's work directory. SwiftPM picks the outputs up as test resources.
/// The command re-runs only when a declared input changes: the fixture schemas,
/// the config, the installed Zod, or the built `sod-build` itself.
///
/// Needs `npm install` at the package root first. Consumers never run this:
/// SwiftPM doesn't build a dependency's test targets or their plugins.
@main
struct SodTestFixtures: BuildToolPlugin {
    private static let outputNames = ["zod.bundle.js", "zod.bundle.version", "schemas.bundle.js"]

    func createBuildCommands(context: PluginContext, target: Target) async throws -> [Command] {
        let packageDir = context.package.directoryURL
        let cli = packageDir.appending(components: "npm", "dist", "cli.js")
        let zodManifest = packageDir.appending(components: "node_modules", "zod", "package.json")

        for required in [cli, zodManifest] where !FileManager.default.fileExists(atPath: required.path) {
            throw PluginError.notInstalled(missing: required.path)
        }

        let workDir = context.pluginWorkDirectoryURL
        let outDir = workDir.appending(component: "Fixtures")
        // `sod build` writes a temporary zod shim to os.tmpdir(); the plugin
        // sandbox only allows writes inside the work directory.
        let tmpDir = workDir.appending(component: "tmp")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let inputs = [packageDir.appending(component: "sod.config.js"), zodManifest]
            + (try files(in: packageDir.appending(component: "fixtures")))
            + (try files(in: packageDir.appending(components: "npm", "dist")))

        return [
            .buildCommand(
                displayName: "Generating Sod test fixtures",
                executable: try node(packageDir: packageDir),
                arguments: [cli.path, "build", "--cwd", packageDir.path, "--out", outDir.path],
                environment: ["TMPDIR": tmpDir.path],
                inputFiles: inputs,
                outputFiles: Self.outputNames.map { outDir.appending(component: $0) }
            ),
        ]
    }

    /// The Node that ran `npm install`, as recorded by the root `postinstall`.
    ///
    /// Plugins can't search the user's PATH (`context.tool(named:)` only sees
    /// the toolchain), and Xcode's PATH wouldn't include version managers such
    /// as nvm anyway. The recorded path works everywhere, and it's the same Node
    /// that installed node_modules.
    private func node(packageDir: URL) throws -> URL {
        let recordFile = packageDir.appending(components: "node_modules", ".sod-node-path")
        guard
            let recorded = try? String(contentsOf: recordFile, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
            FileManager.default.isExecutableFile(atPath: recorded)
        else {
            throw PluginError.nodeNotRecorded(recordFile: recordFile.path)
        }
        return URL(fileURLWithPath: recorded)
    }

    private func files(in directory: URL) throws -> [URL] {
        try FileManager.default
            .contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            .sorted { $0.path < $1.path }
    }
}

enum PluginError: Error, CustomStringConvertible {
    case notInstalled(missing: String)
    case nodeNotRecorded(recordFile: String)

    var description: String {
        switch self {
        case let .notInstalled(missing):
            "SodTests generates its fixtures with sod-build, but \(missing) is missing. "
                + "Run `npm install` at the package root."
        case let .nodeNotRecorded(recordFile):
            "SodTests generates its fixtures with the Node that ran `npm install`, but \(recordFile) "
                + "is missing or names a Node that no longer exists (after switching Node versions, say). "
                + "Run `npm install` at the package root."
        }
    }
}
