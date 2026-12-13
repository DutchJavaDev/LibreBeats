/// Release metadata supplied by the frontend release workflow.
///
/// The defaults keep local builds aligned with the current pubspec version.
const appReleaseVersion = String.fromEnvironment(
  'LIBREBEATS_VERSION',
  defaultValue: '0.1.0',
);

const appReleaseBuildNumber = String.fromEnvironment('LIBREBEATS_BUILD_NUMBER');

const appIsPrerelease =
    bool.fromEnvironment('LIBREBEATS_IS_PRERELEASE', defaultValue: false);

/// Shows the GitHub run number for prereleases, where builds share a semantic
/// version, and keeps production labels equal to their release version.
String get appVersionLabel =>
    appIsPrerelease && appReleaseBuildNumber.isNotEmpty
        ? '$appReleaseVersion · build $appReleaseBuildNumber'
        : appReleaseVersion;
