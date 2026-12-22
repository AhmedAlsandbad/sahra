/// The app's version, kept in step with `version:` in pubspec.yaml.
const kAppVersion = '1.3.0';

/// The release build number, passed in by CI with
/// `--dart-define=SAHRA_BUILD=<run number>`. Empty in local builds.
const kAppBuild = String.fromEnvironment('SAHRA_BUILD');

/// "Version 1.0.0 (build 52)", or "(local build)" outside CI.
String appVersionLabel({required bool ar, String version = kAppVersion, String build = kAppBuild}) {
  final b = build.trim();
  if (ar) return b.isEmpty ? 'الإصدار $version (نسخة محلية)' : 'الإصدار $version (بيلد $b)';
  return b.isEmpty ? 'Version $version (local build)' : 'Version $version (build $b)';
}
