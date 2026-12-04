// Re-exports the logic module so hosts need only `import AmazoflowSDK`.
// In the CocoaPods pod both targets compile into one module named AmazoflowSDK, so there is no
// separate AmazoflowCore module to import there; the guard keeps that build working.
#if canImport(AmazoflowCore)
@_exported import AmazoflowCore
#endif
