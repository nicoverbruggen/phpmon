//
//  Valet+Version.swift
//  PHP Monitor
//
//  Copyright © 2026 Nico Verbruggen. All rights reserved.
//

import Foundation

extension Valet {
    /**
     Prefers the version recorded in Composer's `installed.json` when it differs from
     `valet --version` (for example, if a Valet release forgot to bump its CLI string).
     */
    nonisolated static func resolveVersion(
        reportedByCli cliVersion: VersionNumber,
        container: Container
    ) async -> VersionNumber {
        let composerVersion = await runBlocking {
            composerInstalledVersion(for: container)
        }
        if let composerVersion, composerVersion != cliVersion {
            Log.warn(
                "Valet CLI reported \(cliVersion.text), but Composer installed.json reports " +
                "\(composerVersion.text); using Composer's version."
            )
            return composerVersion
        }
        return cliVersion
    }

    nonisolated static func composerInstalledVersion(for container: Container) -> VersionNumber? {
        guard let packageDirectory = try? container.paths.valetPackageDirectory() else {
            return nil
        }
        let installedJsonPath = URL(fileURLWithPath: packageDirectory)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("composer/installed.json")
            .path

        guard let contents = try? container.filesystem.getStringFromFile(installedJsonPath),
              let installed = try? JSONDecoder().decode(ComposerInstalledPackages.self, from: Data(contents.utf8)),
              let rawVersion = installed.packages.first(where: { $0.name == "laravel/valet" })?.version,
              rawVersion.range(of: #"^v?\d+\.\d+\.\d+$"#, options: .regularExpression) != nil else {
            return nil
        }

        return try? VersionNumber.parse(rawVersion)
    }
}

private nonisolated struct ComposerInstalledPackage: Decodable {
    let name: String?
    let version: String?
}

private nonisolated struct ComposerInstalledPackages: Decodable {
    let packages: [ComposerInstalledPackage]

    private enum CodingKeys: String, CodingKey {
        case packages
    }

    init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: CodingKeys.self),
           let packages = try? container.decode([ComposerInstalledPackage].self, forKey: .packages) {
            self.packages = packages
            return
        }
        let container = try decoder.singleValueContainer()
        self.packages = try container.decode([ComposerInstalledPackage].self)
    }
}
