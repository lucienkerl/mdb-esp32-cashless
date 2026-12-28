#!/usr/bin/env ruby
# frozen_string_literal: true

# One changelog for both mobile apps. The "App Release" workflow runs this once
# and hands the result to the iOS and the Android job, so the App Store and Play
# show the same bullets for the same version:
#
#   ruby scripts/app_release_notes.rb --print                  # preview, both apps
#   ruby scripts/app_release_notes.rb --platforms ios          # write iOS only
#   ruby scripts/app_release_notes.rb --since ios-v1.0.261227-2405
#
# Range: commits touching ios/ or android/ (only the platforms being released)
# since the OLDER of the platforms' last release tags (`ios-v*`, `android-v*`).
# The older one, so that nothing either store has not shipped yet is missing.
# A platform without any release tag is ignored; with none at all the last 40
# commits are used.
#
# Same bullets, two budgets: App Store Connect takes 4000 characters, Play 500.
# The bullet list is identical, Play folds the tail into "…and N more" when it
# does not fit. Authoring rules (`Release-Note-DE:`, `Release-Note: skip`) are
# the shared ones in docs/ios/release-notes.md; the engine is
# scripts/lib/release_notes_core.rb.
#
# Writes
#   ios/fastlane/metadata/<locale>/release_notes.txt
#   android/fastlane/metadata/android/<locale>/changelogs/default.txt
# which is what the iOS `release` and the Android `closed`/`release` lanes
# upload when they run with notes:keep.

require "optparse"
require "fileutils"
require_relative "lib/release_notes_core"

PLATFORMS = {
  "ios" => ReleaseNotesCore::Config.new(
    label: "iOS",
    tag_glob: "ios-v*",
    pathspec: ":(top)ios/",
    pathspec_label: "ios/",
    char_limit: 4000, # App Store Connect hard limit for whatsNew
    default_max_bullets: 20,
    plumbing_words: [],
    output_path: ->(root, locale) { File.join(root, "ios", "fastlane", "metadata", locale, "release_notes.txt") }
  ),
  "android" => ReleaseNotesCore::Config.new(
    label: "Android",
    tag_glob: "android-v*",
    pathspec: ":(top)android/",
    pathspec_label: "android/",
    char_limit: 500, # Play hard limit for a changelog
    default_max_bullets: 20,
    plumbing_words: [],
    output_path: lambda { |root, locale|
      File.join(root, "android", "fastlane", "metadata", "android", locale, "changelogs", "default.txt")
    }
  )
}.freeze

# Wording rules for the shared bullets: both toolchains' plumbing is noise, and
# a leading "iOS"/"Android" is dropped because the text goes to both stores.
def combined_config(platforms)
  ReleaseNotesCore::Config.new(
    label: "App",
    tag_glob: platforms.map { |p| PLATFORMS[p].tag_glob }.join(" / "),
    pathspec: platforms.map { |p| PLATFORMS[p].pathspec },
    pathspec_label: platforms.map { |p| PLATFORMS[p].pathspec_label }.join(" + "),
    char_limit: 4000,
    default_max_bullets: 20,
    plumbing_words: %w[
      CFBundle\w* Info\.plist pbxproj xcodeproj xcconfig xcscheme entitlements
      Snapfile Deliverfile xcodegen podfile codesign
      build\.gradle gradle proguard keystore versionCode versionName
      AndroidManifest signingConfig Supplyfile aab r8 minify
    ],
    prefix_strip: /\A(?:iOS|Android)\s+/,
    paren_suffix: /\s*\(\s*(?:ios|android)\s*\)\s*\z/i
  )
end

# The older of the given tags: the one that is an ancestor of the others.
def oldest_tag(tags)
  tags.min_by do |tag|
    ReleaseNotesCore.git("rev-list", "--count", tag).strip.to_i
  end
end

options = { print_only: false, platforms: PLATFORMS.keys, max: 20 }
OptionParser.new do |opts|
  opts.banner = "Usage: app_release_notes.rb [options]"
  opts.on("--platforms LIST", "ios, android or ios,android (default)") do |v|
    options[:platforms] = v.split(",").map(&:strip).reject(&:empty?)
  end
  opts.on("--since REF", "Diff against REF instead of the platforms' last release tags") { |v| options[:since] = v }
  opts.on("--max N", Integer, "Maximum bullets (default 20)") { |v| options[:max] = v }
  opts.on("--print", "Print only; do not write the metadata files") { options[:print_only] = true }
  opts.on("-h", "--help") { puts(opts); exit(0) }
end.parse!

unknown = options[:platforms] - PLATFORMS.keys
abort("app_release_notes: unknown platform(s) #{unknown.join(', ')}") unless unknown.empty?
abort("app_release_notes: no platform given") if options[:platforms].empty?

platforms = options[:platforms]
config = combined_config(platforms)
root = ReleaseNotesCore.repo_root

since = options[:since]
if since.to_s.empty?
  tags = platforms.map { |p| ReleaseNotesCore.previous_tag(PLATFORMS[p]) }.reject(&:empty?)
  since = tags.empty? ? nil : oldest_tag(tags)
end
range_label = since.to_s.empty? ? "last #{config.max_fallback_commits} commits" : "#{since}..HEAD"

commits = ReleaseNotesCore.read_commits(config, since)
entries = ReleaseNotesCore.build_entries(config, commits)
warn("app_release_notes: range #{range_label} — #{commits.length} commit(s) touching " \
     "#{config.pathspec_label}, #{entries.length} bullet(s)")

# Nothing user-facing since the last release: keep the committed notes rather
# than replacing the live text with the generic fallback line.
if entries.empty? && !options[:print_only]
  warn("app_release_notes: no user-facing commits in #{range_label} — keeping the committed notes")
  options[:print_only] = true
end

summary = ["### Release notes (one changelog for #{platforms.join(' + ')})", "",
           "Range: `#{range_label}` — #{commits.length} commit(s) touching `#{config.pathspec_label}`."]

platforms.each do |platform|
  target = PLATFORMS[platform]
  rendered, kept, overflow = ReleaseNotesCore.fit(target, entries, options[:max])
  note = overflow.positive? ? " (#{kept} shown, #{overflow} folded into a summary line)" : ""
  summary += ["", "#### #{target.label} — #{target.char_limit} characters max#{note}"]

  rendered.each do |locale, text|
    warn("--- #{platform} #{locale} ---")
    warn(text)
    summary += ["", "**#{locale}**", "", "```", text, "```"]
    next if options[:print_only]

    path = target.output_path.call(root, locale)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, "#{text}\n", encoding: Encoding::UTF_8)
  end
end

if (path = ENV["GITHUB_STEP_SUMMARY"].to_s) != ""
  File.open(path, "a") { |f| f.puts(summary.join("\n")) }
end
