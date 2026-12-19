# frozen_string_literal: true

require "spec_helper"
require "open3"
require "timeout"
require_relative "../../examples/catalog"

RSpec.describe "active example scripts" do
  def run_example(example)
    Timeout.timeout(example.timeout) do
      Open3.capture3(RbConfig.ruby, example.full_path, *example.command_args)
    end
  end

  it "registers every contract example exactly once" do
    paths = Dir[File.expand_path("../../examples/contracts/*.rb", __dir__)]
    expect(IgniterExamples.smoke.map(&:full_path)).to match_array(paths)
  end

  IgniterExamples.smoke.each do |example|
    it "runs #{example.id} without the development bundle" do
      stdout, stderr, status = if defined?(Bundler)
                                 Bundler.with_unbundled_env { run_example(example) }
                               else
                                 run_example(example)
                               end

      expect(status.success?).to eq(true), stderr
      expect(stdout.lines(chomp: true)).to include(*example.expected_fragments)
    end
  end
end
