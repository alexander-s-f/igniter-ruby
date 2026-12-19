# frozen_string_literal: true

require "spec_helper"
require "open3"
require_relative "../../examples/catalog"

RSpec.describe "examples runner" do
  def run_cli(*args)
    Open3.capture3(RbConfig.ruby, File.expand_path("../../examples/run.rb", __dir__), *args)
  end

  it "lists the active smoke examples" do
    stdout, stderr, status = run_cli("list")

    expect(status.success?).to eq(true), stderr
    expect(stdout).to include("smoke", "contracts/basic_pricing")
    expect(stdout).not_to include("smoke       basic_pricing")
    IgniterExamples.smoke.each { |example| expect(stdout).to include(example.id) }
  end

  it "runs a single active example by id" do
    stdout, stderr, status = run_cli("run", "contracts/basic_pricing")

    expect(status.success?).to eq(true), stderr
    expect(stdout).to include("PASSED", "Summary: 1 passed, 0 failed, 0 skipped")
  end

  it "runs all examples, including repeated requests" do
    stdout, stderr, status = run_cli("smoke")

    expect(status.success?).to eq(true), stderr
    expect(stdout).to include("Summary: #{IgniterExamples.smoke.size} passed, 0 failed, 0 skipped")
    expect(stdout).to include("Lost reply: effect failed, queued=1", "Explicit retry: requested, queued=1")
  end

  it "rejects paths outside the catalog" do
    stdout, stderr, status = run_cli("run", "../examples/contracts/basic_pricing")

    expect(status.success?).to eq(false)
    expect(stderr).to include("Unknown example")
    expect(stdout).to be_empty
  end
end
