#!/usr/bin/env ruby
# Generates TDSCarKitReceiver.xcodeproj. Needs: gem install xcodeproj.
require "xcodeproj"
root = __dir__
project = Xcodeproj::Project.new(File.join(root, "TDSCarKitReceiver.xcodeproj"))
target = project.new_target(:application, "TDSCarKitReceiver", :ios, "12.0")

# Sender-only files (BLE bootstrap, same-device probe, the browser display, and the private CoreAccessories
# transport) run on the iPhone companion, not this iPad receiver. They are excluded from the build.
excluded = %w[BLEBootstrap.swift SameDeviceProbe.swift CarPlayControlBrowser.swift LocalWebDisplay.swift
              DirectAccessoryTransport.m DirectAccessoryTransport.h]
group = project.main_group.new_group("TDSCarKit")
swift = []
Dir.chdir(root) do
  (Dir.glob("App/*.swift") + Dir.glob("Sources/TDSCarKitCore/**/*.swift")).sort.each do |path|
    next if excluded.include?(File.basename(path))
    swift << path
  end
end
swift.each { |p| target.add_file_references([group.new_file(p)]) }
target.add_file_references([group.new_file("Sources/CTDSCarKitCrypto/TDSCarKitCrypto.c")])
group.new_file("Sources/CTDSCarKitCrypto/include/TDSCarKitCrypto.h")
group.new_file("App/Info.plist")
resources = target.resources_build_phase
resources.add_file_reference(group.new_file("App/LaunchScreen.storyboard"))
identity = project.main_group.new_reference("Identity")
identity.set_last_known_file_type("folder")
resources.add_file_reference(identity)

settings = {
  "PRODUCT_BUNDLE_IDENTIFIER" => "com.tdscarkit.receiver",
  "PRODUCT_NAME" => "TDSCarKit",
  "SWIFT_VERSION" => "5.0",
  "TARGETED_DEVICE_FAMILY" => "1,2",
  "IPHONEOS_DEPLOYMENT_TARGET" => "12.0",
  "ARCHS" => "arm64", "VALID_ARCHS" => "arm64",
  "ENABLE_BITCODE" => "NO",
  "INFOPLIST_FILE" => "App/Info.plist",
  "CODE_SIGN_ENTITLEMENTS" => "App/TDSCarKit.entitlements",
  "CODE_SIGN_STYLE" => "Automatic",
  "CLANG_ENABLE_MODULES" => "YES",
  "SWIFT_INCLUDE_PATHS" => "$(SRCROOT)/Sources/CTDSCarKitCrypto/include",
  "HEADER_SEARCH_PATHS" => "$(SRCROOT)/Sources/CTDSCarKitCrypto/include",
  "GCC_C_LANGUAGE_STANDARD" => "c11",
  "TDS_IDENTITY_DIR" => "$(SRCROOT)/.local/Identity",
}
target.build_configurations.each do |c|
  c.build_settings.merge!(settings)
  c.build_settings["SWIFT_OPTIMIZATION_LEVEL"] = c.name == "Release" ? "-O" : "-Onone"
  c.build_settings["SWIFT_COMPILATION_MODE"] = "wholemodule" if c.name == "Release"
end

copy = target.new_shell_script_build_phase("Copy accessory identity")
copy.shell_script = <<~SH
  set -e
  SRC="${TDS_IDENTITY_DIR:-$SRCROOT/.local/Identity}"; DEST="$SRCROOT/Identity"
  for f in certificate.p7b leaf.cer private.x963; do [ -f "$SRC/$f" ] && cp -f "$SRC/$f" "$DEST/$f" || true; done
SH
target.build_phases.move(copy, 0)
project.save
puts "wrote TDSCarKitReceiver.xcodeproj (#{swift.count} Swift + 1 C file)"
