import Foundation
public struct Account: Codable, Sendable {
 public var email = "owner@example.test", password = "", passwordToken = "token", directoryServicesIdentifier = "123", store = "143443", firstName = "Test", lastName = "Owner"
 public init() {}
 public init(email:String,password:String,appleId:String,store:String,firstName:String,lastName:String,passwordToken:String,directoryServicesIdentifier:String,cookie:[String]) {
 self.email=email;self.password=password;self.store=store;self.firstName=firstName;self.lastName=lastName;self.passwordToken=passwordToken;self.directoryServicesIdentifier=directoryServicesIdentifier
 }
}
public struct Software: Sendable {
 public init(id:Int64,bundleID:String,name:String,version:String,price:Double?,artistName:String,sellerName:String,description:String,averageUserRating:Double,userRatingCount:Int,artworkUrl:String,screenshotUrls:[String],minimumOsVersion:String,releaseDate:String,primaryGenreName:String) { self.id=id;self.bundleID=bundleID;self.name=name;self.version=version;self.price=price;self.artworkUrl=artworkUrl }
 public var id: Int64 = 1
 public var bundleID = "test.app", name = "Test", version = "1", price: Double? = 0, artworkUrl = ""
 public init() {}
}
public struct DownloadOutput: Sendable {
 public struct Sinf: Sendable { public var sinf: Data; public init(sinf: Data) { self.sinf = sinf } }
 public var downloadURL: String; public var sinfs: [Sinf]; public var iTunesMetadata: Data
 public init(downloadURL: String, sinfs: [Sinf], iTunesMetadata: Data) { self.downloadURL = downloadURL; self.sinfs = sinfs; self.iTunesMetadata = iTunesMetadata }
}
public enum Configuration {
 public static func storeId(for: String) -> String? { "143443" }
 public static func countryCode(for: String) -> String? { "DE" }
}
public enum AuthenticationError: Error { case verificationCodeRequired }
public struct AuthenticationServiceError: Error {}
public enum ApplePackageError: Error { case licenseRequired }
public struct StoreProductDiagnostic: Error {
 public enum CommerceAction { case termsRequired, accountSetupRequired, subscriptionRequired }
 public var commerceAction: CommerceAction? = nil
 public var failureType: String? = nil
 public var stage: String
 public var customerMessage: String? = nil
 public var requiresLicense: Bool
 public var requiresReauthentication: Bool { isSessionExpired || requiresImmediateReauthentication }
 public var isSessionExpired: Bool
 public var requiresImmediateReauthentication: Bool
 public init(stage: String = "manifest", license: Bool = false, expired: Bool = false, immediate: Bool = false) { self.stage=stage; requiresLicense=license; isSessionExpired=expired; requiresImmediateReauthentication=immediate }
}
public struct StorefrontMetadataMissing: Error {}

public enum EntityType: String, Sendable { case iPhone, iPad, mac; public var catalogEntity: String { rawValue } }
