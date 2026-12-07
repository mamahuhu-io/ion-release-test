#!/usr/bin/env python3
"""Run production SSH/SFTP module tests without building the GUI application."""
import os
import re
from pathlib import Path
import shutil
import subprocess
import tempfile

PROJECT = Path(__file__).resolve().parents[2]


def main():
    dav = PROJECT / 'macos/build/WebDAV/IonDAV.xcframework'
    if not dav.exists():
        subprocess.run(['bash', str(PROJECT / 'macos/scripts/build-webdav.sh')], check=True)
    with tempfile.TemporaryDirectory(prefix='ion-sftp-unit-', dir='/tmp') as tmp:
        root = Path(tmp)
        source = root / 'Sources/Ghostty'
        tests = root / 'Tests/GhosttyTests'
        source.mkdir(parents=True)
        tests.mkdir(parents=True)
        for name in ['SSHSyncTargetSetup.swift', 'SSHWebDAVBackend.swift', 'WebDAV/SharedDAVClient.swift', 'WebDAV/SharedDAVHTTPS.swift', 'SSHSyncTargetSetupView.swift', 'SSHSyncExtensionCredentials.swift', 'SSHSyncExtensionProtocol.swift', 'SSHSyncExtensionProcess.swift', 'SSHSyncExtensionTrust.swift', 'SSHSyncExtensionRegistry.swift', 'SSHSyncExtensionBackend.swift', 'SSHSyncExtensionSettingsView.swift', 'WindowAppearanceCoordinator.swift', 'SSHVaultSync.swift', 'SSHVaultCloudKit.swift', 'SSHVaultSyncController.swift', 'SSHVaultSyncView.swift', 'SSHVaultSetup.swift', 'SSHVaultLocalAuthentication.swift', 'SSHAskpass.swift', 'SSHVaultConnection.swift', 'SSHVault.swift', 'SSHHostCatalog.swift', 'SSHSharedModels.swift', 'SSHHostStore.swift', 'SSHSession.swift', 'SSHMultiplexTransport.swift', 'SSHSessionManager.swift', 'SSHCommandLineBridge.swift', 'SFTPActivityRegistry.swift',
                     'SFTPProtocol.swift', 'SFTPConnection.swift', 'SFTPClient.swift', 'SFTPListFilter.swift', 'SFTPFileListInteraction.swift', 'SFTPBrowserModel.swift', 'SFTPTransferQueue.swift', 'SFTPTransferExecutor.swift', 'SFTPSynchronizationAdmission.swift', 'SFTPTransferBatch.swift', 'SFTPDirectoryRefreshPolicy.swift', 'SFTPLocalPath.swift', 'SFTPRecursiveTransfer.swift', 'SFTPRecursiveQueue.swift', 'SFTPDirectorySync.swift', 'SFTPDirectorySyncModel.swift', 'SFTPTextPreview.swift', 'SFTPPreviewKeyboardMonitor.swift', 'SFTPTextPreviewModel.swift', 'SFTPHighlighterProtocol.swift', 'ExtensionFileTrust.swift', 'ExtensionJSON.swift', 'ExtensionProcess.swift', 'SFTPHighlighterProcess.swift', 'SFTPHighlighterSettings.swift', 'SFTPHighlighterClient.swift', 'SFTPDroppedUpload.swift', 'SFTPTransferResume.swift', 'SFTPVerification.swift', 'SFTPConflictResolution.swift']:
            shutil.copy2(PROJECT / 'macos/Sources/Features/SSH' / name, source / Path(name).name)
        for name in ['MobileHost', 'MobileSecrets', 'MobileHostStore', 'MobileVaultBridge', 'MobileSyncTarget', 'MobileCloudSync']:
            shutil.copy2(PROJECT / 'macos/Sources/App/iOS' / (name + '.swift'), source / (name + '.swift'))
        shutil.copy2(PROJECT / 'macos/Sources/Helpers/L10n.swift', source / 'L10n.swift')
        shutil.copy2(PROJECT / 'macos/Sources/Helpers/SSHCloudEnvironment.swift', source / 'SSHCloudEnvironment.swift')
        baseline = os.environ.get('ION_MAINTENANCE_BASELINE_REVISION')
        if baseline and os.environ.get('ION_MAINTENANCE_PERFORMANCE_OUTPUT'):
            for name in ['SFTPTransferQueue.swift', 'SFTPTransferBatch.swift']:
                relative = 'macos/Sources/Features/SSH/' + name
                (source / name).write_bytes(subprocess.check_output(['git', 'show', baseline + ':' + relative], cwd=PROJECT))
        for name in ['BuildRegressionTests.swift', 'SFTPMaintenancePerformanceTests.swift', 'ExtensionInfrastructureTests.swift', 'SSHSyncExtensionTests.swift', 'WindowAppearanceTests.swift', 'SSHVaultPresentationTests.swift', 'SSHVaultSetupTests.swift', 'SSHVaultSyncTests.swift', 'SSHVaultTests.swift', 'SSHHostCatalogTests.swift', 'SSHHostStoreTests.swift', 'SSHSessionTests.swift', 'SSHCommandLineBridgeTests.swift', 'SFTPProtocolTests.swift', 'SFTPBrowserModelTests.swift', 'SFTPDirectoryRefreshTests.swift', 'SFTPTransferQueueTests.swift', 'SFTPVerificationTests.swift', 'SFTPRecursiveTransferTests.swift', 'SFTPDirectorySyncTests.swift', 'SFTPTextPreviewTests.swift', 'SFTPPreviewKeyboardTests.swift', 'SFTPFileListInteractionTests.swift', 'SFTPHighlighterTests.swift', 'SFTPDroppedUploadTests.swift']:
            shutil.copy2(PROJECT / 'macos/Tests' / name, tests / name)
        for name in ['SSHHostManager.swift', 'SSHHostOrganizationViews.swift', 'SSHVaultView.swift']:
            shutil.copy2(PROJECT / 'macos/Sources/Features/SSH' / name, source / name)
        shutil.copy2(PROJECT / 'macos/Tests/SSHHostEditorTests.swift', tests / 'SSHHostEditorTests.swift')
        # The GUI-independent package cannot link the terminal app. Tests use
        # the real editor/model/repository and never initiate terminal actions.
        (source / 'HostManagerConnectionStubs.swift').write_text('''
import Foundation
@MainActor extension SSHHostManagerModel {
    func connectInCurrentTerminal() { }
    func connectInCurrentTerminal(_ host: SSHHost) { }
    func connectInNewWindow() { }
    func connectInNewWindow(_ host: SSHHost) { }
}
''')
        (root / 'IonDAV.xcframework').symlink_to(dav, target_is_directory=True)
        (root / 'Package.swift').write_text('''// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "IonSFTPFoundation", platforms: [.macOS(.v13)],
    targets: [.binaryTarget(name: "IonDAV", path: "IonDAV.xcframework"),
              .target(name: "Ghostty", dependencies: ["IonDAV"], swiftSettings: [.define("ION_MOBILE_TESTS")]), .testTarget(name: "GhosttyTests", dependencies: ["Ghostty"], swiftSettings: [.define("ION_MOBILE_TESTS")])],
    swiftLanguageModes: [.v5])
''')
        env = dict(os.environ, ION_PROJECT_ROOT=str(PROJECT), CLANG_MODULE_CACHE_PATH=str(root / 'modules'),
                   SWIFTPM_MODULECACHE_OVERRIDE=str(root / 'modules'))
        selection = os.environ.get('ION_TEST_FILTER', '')
        if not selection or ('SSHSyncExtension' in selection or 'SSHSyncTargetSetup' in selection):
            # Compile once before timing-sensitive MainActor/highlighter tests.
            fixture = root / 'sync-protocol-fixture'
            subprocess.run(['xcrun', 'swiftc', '-swift-version', '5',
                            str(PROJECT / 'extensions/sync-protocol/examples/LocalFixture.swift'),
                            '-o', str(fixture)], env=env, check=True)
            env['ION_SYNC_FIXTURE_EXECUTABLE'] = str(fixture)
        command = ['xcrun', 'swift', 'test', '--disable-sandbox', '--package-path', str(root),
                   '--scratch-path', str(root / 'build'), '--cache-path', str(root / 'cache')]
        if os.environ.get('ION_TEST_CONFIGURATION') == 'release':
            command += ['-c', 'release']
        filters = [['--filter', os.environ['ION_TEST_FILTER']]] if os.environ.get('ION_TEST_FILTER') else [
            ['--skip', 'SSHHostEditorTests|WindowAppearanceTests|SSHVaultPresentationTests'], ['--filter', 'SSHHostEditorTests|WindowAppearanceTests|SSHVaultPresentationTests']]
        timed = 'SSHSyncExtensionTests.processLimitsTimeoutAndMinimalEnvironment'
        if selection != timed and (not selection or re.search(selection, 'SSHSyncExtensionTests/processLimitsTimeoutAndMinimalEnvironment')):
            # Keep the original strict timeout assertion, but do not include unrelated
            # MainActor crypto work in its wall clock. The isolated invocation is mandatory.
            filters[0] += ['--skip', timed]
            filters.append(['--filter', timed])
        # AppKit responder and idle timing checks need their own process: the
        # concurrent crypto tests can occupy MainActor beyond the test timeout.
        # Both invocations are mandatory; a failure stops the runner.
        for selection in filters:
            subprocess.run(command + selection, env=env, check=True)


if __name__ == '__main__':
    main()
