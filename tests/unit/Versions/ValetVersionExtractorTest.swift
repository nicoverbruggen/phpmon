//
//  ValetTest.swift
//  PHP Monitor
//
//  Created by Nico Verbruggen on 29/11/2021.
//  Copyright © 2025 Nico Verbruggen. All rights reserved.
//

import Testing
import Foundation

class ValetVersionExtractorTest {
    @Test func test_can_determine_valet_version_regardless_of_deprecations() async {
        let output = """
        Deprecated: Return type of Tightenco\\Collect\\Support\\Collection::offsetExists($key) should either be compatible with ArrayAccess::offsetExists(mixed $offset): bool, or the #[\\ReturnTypeWillChange] attribute should be used to temporarily suppress the notice in /Users/dummy/.composer/vendor/tightenco/collect/src/Collect/Support/Collection.php on line 1789

        Deprecated: Return type of Tightenco\\Collect\\Support\\Collection::offsetGet($key) should either be compatible with ArrayAccess::offsetGet(mixed $offset): mixed, or the #[\\ReturnTypeWillChange] attribute should be used to temporarily suppress the notice in /Users/dummy/.composer/vendor/tightenco/collect/src/Collect/Support/Collection.php on line 1800

        Deprecated: Return type of Tightenco\\Collect\\Support\\Collection::offsetSet($key, $value) should either be compatible with ArrayAccess::offsetSet(mixed $offset, mixed $value): void, or the #[\\ReturnTypeWillChange] attribute should be used to temporarily suppress the notice in /Users/dummy/.composer/vendor/tightenco/collect/src/Collect/Support/Collection.php on line 1812

        Deprecated: Return type of Tightenco\\Collect\\Support\\Collection::offsetUnset($key) should either be compatible with ArrayAccess::offsetUnset(mixed $offset): void, or the #[\\ReturnTypeWillChange] attribute should be used to temporarily suppress the notice in /Users/dummy/.composer/vendor/tightenco/collect/src/Collect/Support/Collection.php on line 1827

        Deprecated: Return type of Tightenco\\Collect\\Support\\Collection::count() should either be compatible with Countable::count(): int, or the #[\\ReturnTypeWillChange] attribute should be used to temporarily suppress the notice in /Users/dummy/.composer/vendor/tightenco/collect/src/Collect/Support/Collection.php on line 1768

        Deprecated: Return type of Tightenco\\Collect\\Support\\Collection::getIterator() should either be compatible with IteratorAggregate::getIterator(): Traversable, or the #[\\ReturnTypeWillChange] attribute should be used to temporarily suppress the notice in /Users/dummy/.composer/vendor/tightenco/collect/src/Collect/Support/Collection.php on line 1747

        Deprecated: Return type of Tightenco\\Collect\\Support\\Collection::jsonSerialize() should either be compatible with JsonSerializable::jsonSerialize(): mixed, or the #[\\ReturnTypeWillChange] attribute should be used to temporarily suppress the notice in /Users/dummy/.composer/vendor/tightenco/collect/src/Collect/Support/Collection.php on line 1716
        Laravel Valet 3.3.0
        """

        let versionString = output
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "Laravel Valet")[1]
            .trimmingCharacters(in: .whitespaces)

        let version = try! VersionNumber.parse(VersionExtractor.from(versionString)!)

        #expect(version.major == 3)
    }

    @Test func composer_v2_installed_version_wins_over_stale_valet_cli_version() async {
        let container = makeContainer(
            cliOutput: "Laravel Valet 4.13.0",
            installedJson: #"{"packages":[{"name":"laravel/valet","version":"v4.14.0"}]}"#
        )

        await container.valet.updateVersionNumber()

        #expect(container.valet.version == VersionNumber(major: 4, minor: 14, patch: 0))
    }

    @Test func composer_v1_installed_version_wins_over_stale_valet_cli_version() async {
        let container = makeContainer(
            cliOutput: "Laravel Valet 4.13.0",
            installedJson: #"[{"name":"laravel/valet","version":"4.14.0"}]"#
        )

        await container.valet.updateVersionNumber()

        #expect(container.valet.version == VersionNumber(major: 4, minor: 14, patch: 0))
    }

    @Test(arguments: ["dev-main", "4.x-dev", "4.14.0-beta.1", nil])
    func falls_back_to_cli_version_when_composer_metadata_is_missing_or_non_release(
        _ composerVersion: String?
    ) async {
        let json = composerVersion.map { #"{"packages":[{"name":"laravel/valet","version":"\#($0)"}]}"# }
        let container = makeContainer(cliOutput: "Laravel Valet 4.13.0", installedJson: json)

        await container.valet.updateVersionNumber()

        #expect(container.valet.version == VersionNumber(major: 4, minor: 13, patch: 0))
    }

    @Test func broken_valet_cli_still_fails_even_when_installed_json_exists() async {
        let container = makeContainer(
            cliOutput: "Composer detected issues in your platform",
            installedJson: #"{"packages":[{"name":"laravel/valet","version":"v4.14.0"}]}"#
        )

        await container.valet.updateVersionNumber()

        #expect(container.valet.version == nil)
    }

    private func makeContainer(cliOutput: String, installedJson: String?) -> Container {
        let vendorRoot = "/Users/fake/.composer/vendor"
        var files: [String: FakeFile] = [
            "/opt/homebrew/bin/valet": .fake(.symlink, "\(vendorRoot)/laravel/valet/valet"),
            "\(vendorRoot)/laravel/valet/valet": .fake(.binary)
        ]
        if let installedJson {
            files["\(vendorRoot)/composer/installed.json"] = .fake(.text, installedJson)
        }
        return Container.fake(
            shell: ["valet --version": .instant(cliOutput)],
            files: files
        )
    }
}
