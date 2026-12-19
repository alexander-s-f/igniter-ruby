# frozen_string_literal: true

require "open3"
require_relative "catalog"

examples = IgniterExamples.smoke
case ARGV
in ["list"]
  examples.each { |example| puts "smoke  #{example.id} — #{example.question}" }
  exit
in ["smoke"]
  selected = examples
in ["run", id]
  selected = examples.select { |example| example.id == id }
  abort "Unknown example. Use: ruby examples/run.rb list" if selected.empty?
else
  abort "Usage: ruby examples/run.rb list | smoke | run ID"
end

passed = selected.count do |example|
  puts "\n#{example.id} — #{example.question}"
  output, status = Open3.capture2e(RbConfig.ruby, example.full_path, *example.command_args)
  puts output
  missing = example.expected_fragments - output.lines(chomp: true)
  success = status.success? && missing.empty?
  warn "Missing: #{missing.join(", ")}" unless missing.empty?
  puts(success ? "PASSED" : "FAILED")
  success
end

failed = selected.size - passed
puts "\nSummary: #{passed} passed, #{failed} failed, 0 skipped"
exit 1 if failed.positive?
