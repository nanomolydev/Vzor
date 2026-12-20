/// Which build this is: test builds pass --dart-define=VZOR_BUILD="<commit> <day.month>" (android-test,
/// tv-live, ios-test, mac-test, the quick scripts); releases leave it empty. A beta and the release
/// both said "2.9.19+31", so a report or a room member couldn't tell which code ran (20.12).
const kBuild = String.fromEnvironment('VZOR_BUILD');

/// [version] with the build after it, when there is one: "2.9.19+31 (5d4b61b 20.12)".
String withBuild(String version) => kBuild.isEmpty ? version : '$version ($kBuild)';
