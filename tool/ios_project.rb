# Adds what yt-dlp and "Share → Arion" need to the Xcode project. Run once, after
# tool/ios_python.py, on the machine that builds (it has the xcodeproj gem,
# which comes with CocoaPods).
require 'xcodeproj'

project = Xcodeproj::Project.open(File.join(__dir__, '..', 'ios', 'Runner.xcodeproj'))
target = project.targets.find { |t| t.name == 'Runner' }
abort 'No Runner target' unless target
exit if target.shell_script_build_phases.any? { |p| p.name == 'Install Python' }

runner = project.main_group['Runner']
target.add_file_references([runner.new_file('YtDlpBridge.m')])
runner.new_file('YtDlpBridge.h')

# Folders copied into the app as they are.
%w[python/app python/app_packages].each do |path|
  folder = project.main_group.new_file(path)
  folder.last_known_file_type = 'folder'
  target.resources_build_phase.add_file_reference(folder)
end

framework = project.main_group.new_file('Python.xcframework')
target.frameworks_build_phase.add_file_reference(framework)
embed = target.copy_files_build_phases.find { |p| p.name == 'Embed Frameworks' } || target.new_copy_files_build_phase('Embed Frameworks')
embed.symbol_dst_subfolder_spec = :frameworks
embed.add_file_reference(framework).settings = { 'ATTRIBUTES' => %w[CodeSignOnCopy RemoveHeadersOnCopy] }

script = target.new_shell_script_build_phase('Install Python')
script.shell_script = <<~SH
  set -e
  # An unsigned build has no identity; SideStore signs everything again.
  export EXPANDED_CODE_SIGN_IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:--}"
  source "$PROJECT_DIR/Python.xcframework/build/utils.sh"
  install_python Python.xcframework app app_packages
SH
script.always_out_of_date = '1'
# Right after the files are copied, before anything is embedded or signed.
target.build_phases.delete(script)
target.build_phases.insert(target.build_phases.index(target.resources_build_phase) + 1, script)

target.build_configurations.each do |config|
  config.build_settings['ENABLE_USER_SCRIPT_SANDBOXING'] = 'NO'
  # Python's script copies one architecture's library; Intel simulators are
  # left out.
  config.build_settings['EXCLUDED_ARCHS[sdk=iphonesimulator*]'] = 'x86_64'
  config.build_settings['CLANG_WARN_QUOTED_INCLUDE_IN_FRAMEWORK_HEADER'] = 'NO'
  config.build_settings['FRAMEWORK_SEARCH_PATHS'] = ['$(inherited)', '$(PROJECT_DIR)']
  config.build_settings['HEADER_SEARCH_PATHS'] = ['$(inherited)', '"$(BUILT_PRODUCTS_DIR)/Python.framework/Headers"']
end

# "Share → Arion": a second small program inside the app.
share = project.new_target(:app_extension, 'Share', :ios, '15.0')
project.build_configurations.each { |c| share.add_build_configuration(c.name, c.type) }
folder = project.main_group.new_group('Share', 'Share')
share.add_file_references([folder.new_file('ShareViewController.swift')])
folder.new_file('Info.plist')
# For the version numbers, which have to match the app's.
generated = project.files.find { |f| f.path.to_s.end_with?('Generated.xcconfig') }
abort 'No Generated.xcconfig' unless generated
share.build_configurations.each do |config|
  config.base_configuration_reference = generated
  config.build_settings.merge!(
    'PRODUCT_BUNDLE_IDENTIFIER' => 'io.github.bakuretsubaka.arion.share',
    'PRODUCT_NAME' => '$(TARGET_NAME)',
    'INFOPLIST_FILE' => 'Share/Info.plist',
    'SWIFT_VERSION' => '5.0',
    'TARGETED_DEVICE_FAMILY' => '1,2',
    'SKIP_INSTALL' => 'YES',
    # Opening the app isn't among the calls meant for extensions.
    'APPLICATION_EXTENSION_API_ONLY' => 'NO'
  )
end
target.add_dependency(share)
plugins = target.new_copy_files_build_phase('Embed App Extensions')
plugins.symbol_dst_subfolder_spec = :plug_ins
plugins.add_file_reference(share.product_reference).settings = { 'ATTRIBUTES' => %w[RemoveHeadersOnCopy] }
# Before Flutter's own script phases, or Xcode sees a cycle.
target.build_phases.delete(plugins)
target.build_phases.insert(target.build_phases.index(target.resources_build_phase) + 1, plugins)
project.save
