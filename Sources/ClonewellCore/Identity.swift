import Foundation

/// The app's name, slug and identifiers, kept in one place (the name has had no trademark search yet).
public enum ClonewellIdentity {
    public static let name = "Clonewell"
    public static let slug = "clonewell"
    public static let appBundleID = "com.macloving.clonewell"
    public static let teamID = "YOURTEAMID"

    /// The privileged helper: a launch daemon registered with `SMAppService.daemon(plistName:)`.
    public static let helperBundleID = "com.macloving.clonewell.helper"
    public static let helperMachService = "com.macloving.clonewell.helper"
    public static let helperPlistName = "com.macloving.clonewell.helper.plist"
    public static let helperExecutableName = "ClonewellHelper"

    /// Logging subsystem. Log lines never contain file contents, file names or full paths.
    public static let logSubsystem = "com.macloving.clonewell"

    /// Code requirement the helper demands of every XPC caller: the Clonewell app, signed by this team.
    public static let appCodeRequirement =
        "identifier \"\(appBundleID)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(teamID)\""

    /// Code requirement the app demands of the helper it talks to.
    public static let helperCodeRequirement =
        "identifier \"\(helperBundleID)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(teamID)\""

    /// The hidden folder Clonewell keeps at the root of every copy (safety archive, run state).
    public static let destinationFolderName = ".Clonewell"
}
