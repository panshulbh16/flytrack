import Foundation
import Security
import CryptoKit
let args = CommandLine.arguments
guard args.count >= 2 else {exit(1)}
let query:[String:Any]=[kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"FlightNudge private Apple sandbox",kSecAttrAccount as String:"com.flightnudge.ios.staging",kSecAttrSynchronizable as String:false]
func readItem()->Data?{
 var q=query
 q[kSecReturnData as String]=true
 var result:CFTypeRef?
 let rc=SecItemCopyMatching(q as CFDictionary,&result)
 if rc == errSecItemNotFound {return nil}
 guard rc==errSecSuccess else {print("Keychain status",rc);exit(2)}
 return result as? Data
}
if args[1]=="check"{print(readItem()==nil ? "empty":"configured");exit(0)}
if args[1]=="load"{
 guard isatty(STDOUT_FILENO)==0, ProcessInfo.processInfo.environment["FN_SANDBOX_IMPORT"]=="1",let value=readItem() else {exit(3)}
 FileHandle.standardOutput.write(value);exit(0)
}
guard args[1]=="store", args.count==4, args[2].range(of:"^[A-Z0-9]{10}$",options:.regularExpression) != nil, UUID(uuidString:args[3]) != nil,readItem()==nil else {exit(4)}
let file=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads/SubscriptionKey_\(args[2]).p8")
let key=try String(contentsOf:file,encoding:.utf8)
_ = try P256.Signing.PrivateKey(pemRepresentation:key)
let data=try JSONSerialization.data(withJSONObject:["APPLE_IAP_PRIVATE_KEY":key,"APPLE_IAP_KEY_ID":args[2],"APPLE_IAP_ISSUER_ID":args[3]])
var q=query
q[kSecValueData as String]=data
q[kSecAttrAccessible as String]=kSecAttrAccessibleWhenUnlockedThisDeviceOnly
let rc=SecItemAdd(q as CFDictionary,nil)
guard rc==errSecSuccess,readItem()==data else {print("Keychain status",rc);exit(5)}
print("stored and verified")
