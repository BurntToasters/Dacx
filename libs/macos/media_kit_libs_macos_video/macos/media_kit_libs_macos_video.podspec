Pod::Spec.new do |s|
  s.name = 'media_kit_libs_macos_video'
  s.version = '1.1.5'
  s.summary = 'Dacx universal libmpv framework provider for media_kit.'
  s.description = 'A locally assembled universal Mpv.framework with source receipts and license notices.'
  s.homepage = 'https://github.com/BurntToasters/Dacx'
  s.license = { :file => '../LICENSE' }
  s.author = { 'Hitesh Kumar Saini' => 'saini123hitesh@gmail.com' }
  s.source = { :path => '.' }
  s.source_files = 'Classes/**/*.swift'
  s.dependency 'FlutterMacOS'
  s.resource_bundles = {
    'media_kit_libs_macos_video_privacy' => ['Resources/PrivacyInfo.xcprivacy']
  }
  s.vendored_frameworks = 'Frameworks/Mpv.xcframework'
  s.platform = :osx, '15.0'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
  s.swift_version = '5.0'
end
