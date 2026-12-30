#!/usr/bin/env ruby
# Generates CarLinkPad.xcodeproj from the source tree. Run: ruby tools/generate_project.rb
# Needs the xcodeproj gem (gem install xcodeproj). Re-run after adding or removing a Swift file.
require "xcodeproj"

root = File.expand_path("..", __dir__)
app = File.join(root, "CarLinkPad")
project = Xcodeproj::Project.new(File.join(root, "CarLinkPad.xcodeproj"))
target = project.new_target(:application, "CarLinkPad", :ios, "12.0")

common = {
  "PRODUCT_BUNDLE_IDENTIFIER" => "com.carlinkpad.receiver",
  "PRODUCT_NAME" => "CarLinkPad",
  "SWIFT_VERSION" => "5.0",
  "TARGETED_DEVICE_FAMILY" => "1,2",            # iPhone and iPad
  "IPHONEOS_DEPLOYMENT_TARGET" => "12.0",
  "ARCHS" => "arm64",
  "VALID_ARCHS" => "arm64",
  "ENABLE_BITCODE" => "NO",                     # Bitcode is gone and breaks sideload signing
  "SWIFT_OBJC_BRIDGING_HEADER" => "CarLinkPad/App/CarLinkPad-Bridging-Header.h",
  "INFOPLIST_FILE" => "CarLinkPad/App/Info.plist",
  "CODE_SIGN_ENTITLEMENTS" => "CarLinkPad/App/CarLinkPad.entitlements",
  "CODE_SIGN_STYLE" => "Automatic",
  "CLANG_ENABLE_MODULES" => "YES",
  "SWIFT_PRECOMPILE_BRIDGING_HEADER" => "NO",
  "TDS_IDENTITY_DIR" => "$(SRCROOT)/.local/Identity",
}
target.build_configurations.each do |config|
  config.build_settings.merge!(common)
  if config.name == "Release"
    config.build_settings["SWIFT_OPTIMIZATION_LEVEL"] = "-O"
    config.build_settings["SWIFT_COMPILATION_MODE"] = "wholemodule"
  else
    config.build_settings["SWIFT_OPTIMIZATION_LEVEL"] = "-Onone"
  end
end

group = project.main_group.new_group("CarLinkPad", "CarLinkPad")
Dir.chdir(app) do
  Dir.glob("**/*.swift").sort.each do |path|
    parent = path.split("/")[0..-2].inject(group) { |g, name| g[name] || g.new_group(name, name) }
    target.add_file_references([parent.new_file(File.basename(path))])
  end
end

["App/Info.plist", "App/CarLinkPad-Bridging-Header.h"].each { |f| group.new_file(f) }
resources = target.resources_build_phase
resources.add_file_reference(group.new_file("App/LaunchScreen.storyboard"))
identity = project.main_group.new_reference("CarLinkPad/Identity")
identity.set_last_known_file_type("folder")
resources.add_file_reference(identity)

copy = target.new_shell_script_build_phase("Copy accessory identity")
copy.shell_script = <<~SH
  set -e
  SRC="${TDS_IDENTITY_DIR:-$SRCROOT/.local/Identity}"
  DEST="$SRCROOT/CarLinkPad/Identity"
  for f in certificate.p7b leaf.cer private.x963; do
    [ -f "$SRC/$f" ] && cp -f "$SRC/$f" "$DEST/$f" || true
  done
SH
target.build_phases.move(copy, 0)

project.save
puts "wrote CarLinkPad.xcodeproj (#{target.source_build_phase.files.count} Swift files)"
