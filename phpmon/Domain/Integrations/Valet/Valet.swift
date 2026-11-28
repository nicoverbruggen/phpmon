//
//  Valet.swift
//  PHP Monitor
//
//  Created by Nico Verbruggen on 29/11/2021.
//  Copyright © 2025 Nico Verbruggen. All rights reserved.
//

import Foundation

/**
 This class is responsible for handling the state of Valet throughout PHP Monitor. A singleton instance is created
 and accessible throughout the lifecycle of the app, unless the user has decided to not use Valet. In that case,
 only a restricted subset of functionality is available in the app.
 */
class Valet {

    enum FeatureFlag {
        case isolatedSites
    }

    static var shared: Valet { App.shared.container.valet }

    /// The dependency container.
    let container: Container

    lazy var scanner: DomainScanner = ValetDomainScanner(container)

    /// The version of Valet that was detected.
    var version: VersionNumber?

    /// The latest version of Valet, checked via Packagist, if possible.
    var latestVersion: VersionNumber?

    /// The Valet configuration file.
    var config: Valet.Configuration!

    /// A cached list of sites that were detected after analyzing the paths set up for Valet.
    var sites: [ValetSite] = []

    /// A cached list of proxies that were detecting after analyzing the Nginx paths.
    var proxies: [ValetProxy] = []

    /// Whether we're busy with some blocking operation.
    var isBusy: Bool = false

    /// Various feature flags. Enabled based on the installed Valet version.
    var features: [FeatureFlag] = []

    /// When initialising the Valet singleton, assume no sites or proxies loaded.
    /// We will load the version later.
    init(container: Container = App.shared.container) {
        self.container = container
        self.version = nil
        self.sites = []
        self.proxies = []
    }

    /// If marketing mode is enabled, you can tinker around with the site list
    /// without actually modifying items on your local system.
    public func checkForMarketingMode() {
        if ProcessInfo.processInfo.environment["PHPMON_MARKETING_MODE"] != nil {
            Log.info("Using a fake list of sites for Marketing Mode!")
            scanner = FakeDomainScanner()
        }
    }

    static var installed: Bool {
        return self.shared.installed
    }

    lazy var installed: Bool = {
        return container.filesystem.fileExists(container.paths.binPath.appending("/valet"))
        && container.filesystem.anyExists("~/.config/valet")
    }()

    /**
     Check if a particular feature is enabled.
     */
    public static func enabled(feature: FeatureFlag) -> Bool {
        return self.shared.features.contains(feature)
    }

    /**
     Retrieve a list of all domains, including sites & proxies.
     */
    public static func getDomainListable() -> [ValetListable] {
        shared.getDomainListable()
    }

    func getDomainListable() -> [ValetListable] {
        sites + proxies
    }

    /**
     Retrieve a list of all domains, including sites & proxies
     that have expired certificates.
     */
    public static func getExpiredDomainListable() -> [ValetListable] {
        return self.shared.expiredDomains
    }

    var expiredDomains: [ValetListable] {
        (sites + proxies).filter { item in
            if let expiry = item.getListableCertificateExpiryDate() {
                return expiry < Date()
            }
            return false
        }
    }

    /**
     Updates the internal version number of Laravel Valet.
     If this version number cannot be determined, it fails,
     and the app cannot start.
     */
    public func updateVersionNumber() async {
        let output = await container.shell.pipe("valet --version").out

        // Failure condition #1: does not contain Laravel Valet
        if !output.contains("Laravel Valet") {
            return
        }

        // Failure condition #2: version cannot be parsed
        let versionString = output
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "Laravel Valet")[1]
            .trimmingCharacters(in: .whitespaces)

        guard let extracted = VersionExtractor.from(versionString),
              let cliVersion = try? VersionNumber.parse(extracted) else {
            self.version = nil
            return
        }

        self.version = await Self.resolveVersion(reportedByCli: cliVersion, container: container)
    }

    /**
     We don't want to load the initial config.json file as soon as the class is initialised.
     
     Instead, we'll defer the loading of the configuration file once the initial app checks
     have passed: otherwise the file might not exist, leading to a crash.
     
     Since version 5.2, it is no longer possible for an invalid file to crash the app.
     If the JSON is invalid when the app launches, an alert will be presented, however.
     */
    public func loadConfiguration() async {
        let container = self.container

        if let parsed = await runBlocking({ Self.parseConfiguration(container) }) {
            config = parsed
        }
    }

    /**
     Reads and decodes the Valet `config.json` file. This performs blocking file I/O,
     so callers must invoke it via `runBlocking` to keep the main actor free. It does
     **not** mutate any shared state; the caller is responsible for assigning the
     result to `config` on the main actor.
     */
    private nonisolated static func parseConfiguration(_ container: Container) -> Valet.Configuration? {
        do {
            return try JSONDecoder().decode(
                Valet.Configuration.self,
                from: container.filesystem
                    .getStringFromFile("~/.config/valet/config.json")
                    .data(using: .utf8)!
            )
        } catch {
            Log.err(error)
            return nil
        }
    }

    /**
     Reloads the list of sites, assuming that the list isn't being reloaded at the time.
     (We don't want to do duplicate or parallel work!)
     */
    public func reloadSites() async {
        // Claim the reload before suspending. A second call must not replace the
        // configuration while the first scan is building sites from it.
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }

        await loadConfiguration()
        await resolvePaths()
    }

    /**
     Depending on the version of Valet that is active, the feature set of PHP Monitor will change.
     
     In version 6.0, support for Valet 2.x will be dropped, but until then features are evaluated by using the helper
     `enabled(feature)`, which contains information about the feature set of the version of Valet that is currently
     in use. This allows PHP Monitor to do different things when Valet 3.0 is enabled.
     */
    public func evaluateFeatureSupport() {
        guard let version = self.version else {
            Log.err("Cannot determine features, as the version was not determined.")
            return
        }

        switch version.major {
        case 2:
            Log.info("You are running Valet v2. Support for site isolation is disabled.")
        case 3, 4:
            Log.info("You are running Valet v\(version.major). Support for site isolation is available.")
            self.features.append(.isolatedSites)
        default:
            Log.err("This version of Valet is not supported.")
        }
    }

    /**
     Checks if the version of Valet is more recent than the minimum version required for PHP Monitor to function.
     Should this procedure fail, the user will get an alert notifying them that the version of Valet they have
     installed is not recent enough.
     */
    public func validateVersion() {
        guard let version = self.version else {
            Log.err("Cannot validate Valet version if no Valet version was determined.")
            return
        }

        if container.phpEnvs.phpInstall == nil {
            Log.info("Cannot validate Valet version if no PHP version is linked.")
            return
        }

        // 1. Evaluate feature support
        self.evaluateFeatureSupport()

        // 2. Notify user if the version is too old (but major version is OK)
        if version.text.versionCompare(Constants.MinimumRecommendedValetVersion) == .orderedAscending {
            let recommended = Constants.MinimumRecommendedValetVersion
            Log.warn("Valet version \(version.text) is too old! (recommended: \(recommended))")
            self.notifyAboutOutdatedValetVersion(version)
        } else {
            Log.info("Valet version \(version.text) is recent enough, OK " +
                     "(recommended: \(Constants.MinimumRecommendedValetVersion))")
        }
    }

    /**
     Determine if any platform issues are detected when running `valet --version`.
     */
    public func hasPlatformIssues() async -> Bool {
        return await container.shell.pipe("valet --version")
            .out.contains("Composer detected issues in your platform")
    }

    /**
     Determine if there is a newer version of Laravel Valet available.
     Checks by verifying the latest version via Packagist (Composer).
     */
    public func checkForUpdates() async {
        if let currentVersion = self.version,
            let latestVersion = try? await Packagist.getLatestStableVersion(packageName: "laravel/valet", container: container) {
            self.latestVersion = latestVersion

            if latestVersion.isNewerThan(currentVersion) {
                Log.info("The latest version of Valet is \(latestVersion.text); current is \(currentVersion.text).")

                // Update the menu so this update is visible.
                MainMenu.shared.rebuild()
            } else {
                Log.info("You are running the latest version of Valet (\(latestVersion.text)).")
            }
        } else {
            Log.warn("Could not check for latest version of Valet.")
        }
    }

    /**
     Determine if PHP-FPM is configured correctly.

     For PHP 5.6, we'll check if `valet.sock` is included in the main `php-fpm.conf` file, but for more recent
     versions of PHP, we can just check for the existence of the `valet-fpm.conf` file. If the check here fails,
     that means that Valet won't work properly.
     */
    func phpFpmConfigurationValid() async -> Bool {
        guard let version = container.phpEnvs.currentInstall?.version else {
            Log.info("Cannot check PHP-FPM status: no version of PHP is active")
            return true
        }

        if version.short == "5.6" {
            // The main PHP config file should contain `valet.sock` and then we're probably fine?
            let fileName = "\(container.paths.etcPath)/php/5.6/php-fpm.conf"
            return await container.shell.pipe("cat \(fileName)").out
                .contains("valet.sock")
        }

        // Make sure to check if valet-fpm.conf exists. If it does, we should be fine :)
        return container.filesystem
            .fileExists("\(container.paths.etcPath)/php/\(version.short)/php-fpm.d/valet-fpm.conf")
    }

    /**
     Returns a count of how many sites are linked and parked.
     */
    private func countPaths() async -> Int {
        return await scanner.resolveSiteCount(paths: config.paths)
    }

    /**
     Resolves all paths and creates linked or parked site instances that can be referenced later.
     */
    private func resolvePaths() async {
        // The scanner performs its blocking directory/certificate I/O on the concurrent
        // pool and only builds the site/proxy models here on the main actor.
        let scannedSites = await scanner
            .resolveSitesFrom(paths: config.paths)
            .sorted {
                $0.absolutePath < $1.absolutePath
            }

        let scannedProxies = await scanner
            .resolveProxies(
                directoryPath: "~/.config/valet/Nginx".replacingTildeWithHomeDirectory
            )

        let resolvedSites = await sitesIncludingDefault(from: scannedSites)

        self.sites = resolvedSites
        self.proxies = scannedProxies
        Log.info("\(self.sites.count) sites & \(self.proxies.count) proxies have been scanned.")
    }

    /// Returns the scanned sites with the configured default site included at the front,
    /// unless it is already present in the list.
    private func sitesIncludingDefault(from sites: [ValetSite]) async -> [ValetSite] {
        guard let defaultPath = config.defaultSite,
              let defaultSite = await scanner.resolveSite(path: defaultPath),
              !sites.contains(where: {
                  $0.absolutePath == defaultSite.absolutePath && $0.name == defaultSite.name
              })
        else {
            return sites
        }

        return [defaultSite] + sites
    }

    // `nonisolated` + `Sendable`: decoded on a Dispatch queue (the config file
    // read is blocking I/O) and handed back to the main actor. All-immutable storage.
    nonisolated struct Configuration: Decodable, Sendable {
        /// Top level domain suffix. Usually "test" but can be set to something else.
        /// - Important: Does not include the actual dot. ("test", not ".test"!)
        let tld: String

        /// The paths that need to be checked.
        let paths: [String]

        /// The loopback address. Optional.
        let loopback: String?

        /// The default site that is served if the domain is not found. Optional.
        let defaultSite: String?

        // swiftlint:disable nesting
        private enum CodingKeys: String, CodingKey {
            case tld, paths, loopback, defaultSite = "default"
        }
        // swiftlint:enable nesting
    }

}
