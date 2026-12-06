public let kSecRandomDefault: Int = 0
public let errSecSuccess: Int32 = 0
public func SecRandomCopyBytes(_ source: Int, _ count: Int, _ output: UnsafeMutableRawPointer) -> Int32 {
 output.initializeMemory(as: UInt8.self, repeating: 17, count: count)
 return 0
}
