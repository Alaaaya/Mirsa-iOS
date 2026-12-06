open class XCTestCase { public init() {} }
public func XCTAssertNil<T>(_ x:T?,file:StaticString=#file,line:UInt=#line) { precondition(x == nil,"expected nil",file:file,line:line) }
public func XCTAssertEqual<T:Equatable>(_ a:T,_ b:T,file:StaticString=#file,line:UInt=#line) { precondition(a == b,"expected equal",file:file,line:line) }
public func XCTFail(_ s:String,file:StaticString=#file,line:UInt=#line) { preconditionFailure(s,file:file,line:line) }
public func XCTUnwrap<T>(_ x:T?,file:StaticString=#file,line:UInt=#line)throws->T { guard let x else { preconditionFailure("nil unwrap",file:file,line:line) };return x }

public func XCTAssertNotNil<T>(_ x:T?,file:StaticString=#file,line:UInt=#line) { precondition(x != nil,"expected nonnil",file:file,line:line) }
