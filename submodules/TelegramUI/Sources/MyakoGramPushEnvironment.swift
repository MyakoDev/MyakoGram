import Foundation

// Read the profile embedded by the final signer (including AltStore), rather
// than assuming that an optimized build uses the production APNs environment.
// This is diagnostic information, not a way to grant missing entitlements.
func myakoGramPushEnvironment(profileData: Data?) -> String? {
    guard let profileData,
          let start = profileData.range(of: Data("<?xml".utf8)),
          let end = profileData.range(of: Data("</plist>".utf8), in: start.lowerBound ..< profileData.endIndex),
          let plist = try? PropertyListSerialization.propertyList(from: profileData.subdata(in: start.lowerBound ..< end.upperBound), options: [], format: nil),
          let dictionary = plist as? [String: Any],
          let entitlements = dictionary["Entitlements"] as? [String: Any],
          let environment = entitlements["aps-environment"] as? String,
          environment == "development" || environment == "production" else {
        return nil
    }
    return environment
}

let myakoGramCurrentPushEnvironment: String? = {
    let data = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision").flatMap { try? Data(contentsOf: $0) }
    return myakoGramPushEnvironment(profileData: data)
}()
