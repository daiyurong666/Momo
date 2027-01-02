// Linux 模拟专用最小 Combine 接口：只为直接编译项目里的 PeachLibraryStore.swift。
public protocol ObservableObject: AnyObject {}

public final class ObservableObjectPublisher {
    public init() {}
    public func send() {}
}

@propertyWrapper
public struct Published<Value> {
    public var wrappedValue: Value
    public init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
    public init(initialValue: Value) { self.wrappedValue = initialValue }
    public var projectedValue: Published<Value> { self }
}

public extension ObservableObject {
    var objectWillChange: ObservableObjectPublisher { ObservableObjectPublisher() }
}
