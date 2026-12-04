Pod::Spec.new do |s|
  s.name             = 'AmazoflowSDK'
  s.version          = '0.1.0'
  s.summary          = 'AmazoFlow native iOS SDK: identity, events, device profile, durable offline outbox and push-open attribution.'
  s.homepage         = 'https://amazoflow.com'
  # Proprietary placeholder: replace with the real license terms before publishing the pod.
  s.license          = { :type => 'Proprietary', :text => 'All rights reserved.' }
  s.author           = { 'AmazoFlow' => 'https://amazoflow.com' }
  s.source           = { :git => 'https://github.com/vaneyck/amazoflow-ios.git', :tag => "v#{s.version}" }

  s.platform         = :ios, '13.0'
  s.swift_version    = '5.9'

  # One pod, one module: the SwiftPM targets AmazoflowCore and AmazoflowSDK compile together as AmazoflowSDK.
  s.source_files     = 'Sources/AmazoflowCore/**/*.swift', 'Sources/AmazoflowSDK/**/*.swift'
  s.resource_bundles = { 'AmazoflowSDK' => ['Sources/AmazoflowSDK/PrivacyInfo.xcprivacy'] }
  s.frameworks       = 'UIKit', 'UserNotifications'
end
