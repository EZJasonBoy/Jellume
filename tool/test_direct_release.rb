# Check the release dependency graph without a GitHub token or a workflow run.
require 'yaml'
require 'tmpdir'
require 'digest'
require 'open3'
require 'fileutils'

def workflow(name)
  path = File.expand_path("../.github/workflows/#{name}.yml", __dir__)
  YAML.safe_load(File.read(path))
end

ci = workflow('ci')
direct = workflow('direct-release')
# YAML 1.1 parsers treat the unquoted key "on" as true.
events = direct.fetch('on') { direct.fetch(true) }
raise 'Unexpected release triggers' unless events.keys.sort == %w[push workflow_dispatch]
raise 'Unexpected push branches' unless events.dig('push', 'branches') == ['main']
raise 'CI must be callable' unless ci.fetch('on') { ci.fetch(true) }.key?('workflow_call')

jobs = direct.fetch('jobs')
gate = jobs.fetch('ci')
raise 'Must run local CI' unless gate['uses'] == './.github/workflows/ci.yml'
raise 'CI cannot inherit credentials' if gate.key?('secrets')
[ci, direct].each do |workflow|
  raise 'Default token must be read-only' unless workflow['permissions'] == { 'contents' => 'read' }
end
raise 'Build must wait for CI' unless jobs.dig('build', 'needs') == 'ci'
ios = jobs.fetch('ios')
raise 'IPA must use the allocated version' unless ios['needs'] == 'build' &&
  ios.dig('env', 'VERSION_NAME') == '${{ needs.build.outputs.version_name }}' &&
  ios.dig('env', 'VERSION_CODE') == '${{ needs.build.outputs.version_code }}'
raise 'IPA build must run without signing credentials' if ios.key?('environment') || ios.key?('permissions')
raise 'Release must wait for both platforms' unless jobs.dig('release', 'needs').sort == %w[build ci ios]
raise 'Missing IPA download' unless jobs.dig('release', 'steps').any? { |step|
  step.dig('with', 'name') == '${{ needs.ios.outputs.artifact }}' &&
    step.dig('with', 'path') == '.tmp/direct-release'
}
raise 'Missing signing environment' unless jobs.dig('release', 'environment') == 'android-direct'
%w[build ios release].each do |name|
  job = jobs.fetch(name)
  guard = "github.repository == 'eater-altria/Jellume' && github.ref == 'refs/heads/main'"
  raise "Unexpected #{name} guard" unless job['if'] == guard
  checkout = job.fetch('steps').find { |step| step['uses'].to_s.start_with?('actions/checkout@') }
  raise "Wrong #{name} revision" unless checkout.dig('with', 'ref') == '${{ github.sha }}'
end

# Exercise draft publishing without contacting Git or GitHub.
Dir.mktmpdir do |root|
  script = File.expand_path('publish_direct_release.sh', __dir__)
  env = { 'GITHUB_SHA' => 'source', 'RELEASE_TAG' => 'direct-v1.2.3+4-gabc',
          'VERSION_NAME' => '1.2.3', 'VERSION_CODE' => '4' }
  publish = lambda do
    Open3.capture3(env, 'bash', '-c', <<~'BASH', 'test', script, chdir: root)
      git() {
        case "$1" in
          ls-remote) echo "$RELEASE_TAG" ;;
          rev-parse) echo "$GITHUB_SHA" ;;
          fetch|show) return 0 ;;
          *) return 1 ;;
        esac
      }
      gh() {
        echo "$*" >> calls
        [[ "$2" != view ]]
      }
      source "$1"
    BASH
  end
  FileUtils.mkdir_p("#{root}/.tmp/direct-build")
  File.write("#{root}/.tmp/direct-build/pubspec.yaml", '')
  dir = '.tmp/direct-release'
  Dir.mkdir("#{root}/#{dir}")
  calls = "#{root}/calls"
  assets = %w[direct-arm64.apk direct-armv7.apk ios-unsigned.ipa].flat_map do |suffix|
    name = "Jellume-1.2.3-#{suffix}"
    path = "#{dir}/#{name}"
    File.write("#{root}/#{path}", name)
    File.write("#{root}/#{path}.sha256", "#{Digest::SHA256.hexdigest(name)}  #{name}\n")
    [path, "#{path}.sha256"]
  end
  _, error, status = publish.call
  raise error unless status.success?
  commands = File.readlines(calls)
  upload = commands.find { |line| line.start_with?('release upload ') }
  raise 'Incomplete release upload' unless upload && (assets - upload.split).empty?
  raise 'Draft was not published after upload' unless commands.last.include?('--draft=false')
  File.delete(calls)
  ipa = "#{root}/#{dir}/Jellume-1.2.3-ios-unsigned.ipa"
  File.write(ipa, 'corrupt')
  raise 'Accepted corrupt IPA' if publish.call.last.success? || File.exist?(calls)
  File.delete(ipa)
  raise 'Accepted missing IPA' if publish.call.last.success? || File.exist?(calls)
end
