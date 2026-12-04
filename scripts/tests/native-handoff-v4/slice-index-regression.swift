import Foundation

let base = Data([0, 1, 2, 3, 4, 5, 6])
var ciphertext = base[2..<6]
precondition(ciphertext.startIndex == 2)
for i in [0, ciphertext.count / 2, ciphertext.count - 1] {
    ciphertext[ciphertext.index(ciphertext.startIndex, offsetBy: i)] ^= 1
}
precondition(Array(ciphertext) == [3, 3, 5, 4])
var tag = base[3..<6]
precondition(tag.startIndex == 3)
tag[tag.startIndex] ^= 1
precondition(Array(tag) == [2, 4, 5])
print("PASS nonzero-startIndex synthetic mutation regression")
